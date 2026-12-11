import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// Screen recording via ScreenCaptureKit samples written by `PartWriter` (crash-safe fragmented movies).
/// Pause and the mic toggle split the take into parts (one stream each); stop glues them into one MP4.
@MainActor
final class Recorder: ObservableObject {
    static let shared = Recorder()
    static let waveBars = 22

    @Published private(set) var isRecording = false
    @Published private(set) var isPaused = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var micAvailable = false
    @Published private(set) var micOn = false
    @Published private(set) var micLevels = [Float](repeating: 0, count: Recorder.waveBars)
    @Published private(set) var micSilent = false   // mic is on, but no samples arrive
    private(set) var asGIF = false

    /// One piece of the take; `system`/`mic` say which audio tracks it has, in that order (nil = count the tracks).
    struct Part {
        let url: URL
        var system: Bool?
        var mic: Bool?
    }

    private var stream: SCStream?
    private var sink: PartWriter?
    private var area: (rect: CGRect, screen: NSScreen)?
    private var fileURL: URL?
    private var parts: [Part] = []
    private var recordedBefore: TimeInterval = 0    // duration of the finished parts
    private var partStart: Date?
    private var switching = false
    private var preparing = false   // frame editor / setup / countdown on screen
    private var micPeak: Float = 0
    private var lastMicSample: Date?
    private var ticker: Timer?
    private var chrome: [NSWindow] = []
    private var controlPanel: NSPanel?
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var cancelled = false
    private var hidDesktop = false
    /// The countdown before the first frame: stop, cancel, the hotkey and Esc all abort it.
    private(set) var countingDown = false
    private var abortCountdown = false
    var onStateChange: (() -> Void)?

    func toggle(gif: Bool) {
        if isRecording { Task { await stop() } }
        else if countingDown { abortCountdown = true }
        else { Task { await start(gif: gif) } }
    }

    func start(gif: Bool) async {
        guard !isRecording, !preparing else { return }
        preparing = true
        defer { preparing = false }
        guard Capture.hasPermission() else { Capture.showPermissionAlert(); return }
        // Pick the area like a screenshot: drag from any point, click a window, or Return for the whole screen.
        // The frame stays editable afterwards while the setup panel is open.
        guard let sel = await SelectionController.run(mode: .area, hint: gif ? "Запис GIF" : "Запис відео") else { return }
        let (screen, picked) = sel.screenAndRect
        guard picked.width >= 16, picked.height >= 16 else { return }
        let area = RecordingArea(screen: screen, rect: picked)
        let editor = AreaEditor(area: area)
        editor.show()
        cancelled = false
        CameraBubble.shared.raised = true
        let chosen = await RecordingSetup.run(gif: gif, area: area)
        CameraBubble.shared.raised = false
        editor.close()
        guard let chosenGIF = chosen else { CameraBubble.shared.hide(); return }

        var rect = area.rect.integral   // display-local top-left points
        // Encoders want even pixel dimensions.
        rect.size.width -= rect.width.truncatingRemainder(dividingBy: 2)
        rect.size.height -= rect.height.truncatingRemainder(dividingBy: 2)
        guard rect.width >= 16, rect.height >= 16 else { CameraBubble.shared.hide(); return }
        showBorder(rect: rect, on: screen)
        asGIF = chosenGIF
        micAvailable = !asGIF && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        micOn = micAvailable && Prefs.recordMic
        micLevels = [Float](repeating: 0, count: Self.waveBars)
        if Prefs.recordMic, !asGIF, !micAvailable {
            HUD.error("Немає доступу до мікрофона — пишу без нього")
        }
        if Prefs.recordHideDesktop, !DesktopIcons.shared.isHidden {
            hidDesktop = true
            await DesktopIcons.shared.hide(announce: false)   // covered before the first frame
        }
        showControlPanel(rect: rect, on: screen)
        abortCountdown = false
        countingDown = true
        let esc = HotKeyCenter.shared.registerTemporary(keyCode: 53) { [weak self] in self?.abortCountdown = true }
        let counted = await Countdown.run(seconds: Prefs.recordCountdown, on: screen) { [weak self] in self?.abortCountdown ?? true }
        HotKeyCenter.shared.unregisterTemporary(esc)
        countingDown = false
        guard counted else {
            tearDownChrome()
            restoreScene()
            HUD.show("Запис скасовано", symbol: "xmark.circle")
            return
        }
        let gif = asGIF

        do {
            try await begin(rect: rect, screen: screen, gif: gif)
        } catch {
            tearDownChrome()
            restoreScene()
            HUD.error("Запис не стартував: \(error.localizedDescription)")
        }
    }

    private func begin(rect: CGRect, screen: NSScreen, gif: Bool) async throws {
        area = (rect, screen)
        // With the editor on, keep the MP4 even in GIF mode: the GIF is made on export.
        let keepVideo = !gif || Prefs.afterRecordOpenEditor
        fileURL = Storage.newURL(prefix: "Kadr Recording", ext: "mp4", in: keepVideo ? nil : Storage.tempDir)
        parts = []
        recordedBefore = 0
        elapsed = 0
        isPaused = false

        try await startPart()
        isRecording = true
        Sound.start()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        startInputOverlays(screen: screen)
        onStateChange?()
    }

    /// Starts a stream that writes the next part of the take.
    private func startPart() async throws {
        guard let (rect, screen) = area, let fileURL else { return }
        let gif = asGIF
        let content = try await Capture.content()
        guard let display = Capture.display(for: screen, in: content) else { throw KadrError.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: Capture.excludedWindows(in: content))

        let fullScreen = rect.size == screen.frame.size
        let scale = screen.backingScaleFactor
        let cfg = SCStreamConfiguration()
        if !fullScreen { cfg.sourceRect = rect }
        // GIFs are downscaled on export anyway, so they always capture at native size.
        let out = RecordingArea.outputSize(points: rect.size, scale: scale, shortSide: gif ? 0 : Prefs.recordResolution)
        cfg.width = Int(out.width)
        cfg.height = Int(out.height)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(gif ? min(Prefs.recordFPS, 30) : Prefs.recordFPS))
        cfg.showsCursor = Prefs.recordCursor
        cfg.queueDepth = 6
        cfg.captureResolution = .best
        cfg.colorSpaceName = CGColorSpace.sRGB
        if !gif {
            cfg.capturesAudio = Prefs.recordSystemAudio
            cfg.excludesCurrentProcessAudio = true
            cfg.captureMicrophone = micOn
            if cfg.captureMicrophone, let mic = AudioMeter.microphone(id: Prefs.recordMicID) {
                cfg.microphoneCaptureDeviceID = mic.uniqueID
            }
        }

        let base = fileURL.deletingPathExtension().lastPathComponent
        let url = fileURL.deletingLastPathComponent().appendingPathComponent("\(base) part\(parts.count + 1).mov")
        try? FileManager.default.removeItem(at: url)
        let fps = gif ? min(Prefs.recordFPS, 30) : Prefs.recordFPS
        let writer = try PartWriter(url: url, width: cfg.width, height: cfg.height, fps: fps, hevc: Prefs.recordHEVC,
                                    systemAudio: cfg.capturesAudio, mic: cfg.captureMicrophone)
        let stream = SCStream(filter: filter, configuration: cfg, delegate: writer)
        try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
        if cfg.capturesAudio { try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue) }
        if cfg.captureMicrophone { try stream.addStreamOutput(writer, type: .microphone, sampleHandlerQueue: writer.queue) }
        // The meter reads the very samples that go into the file, so a moving wave means sound is recorded.
        writer.onMicLevel = { [weak self] level in
            Task { @MainActor in self?.micSample(level) }
        }
        writer.onStop = { [weak self, weak writer] error in
            Task { @MainActor in
                // Only a failure of the live part ends the take; parts stopped on purpose are ignored.
                guard let self, self.isRecording, let writer, self.sink === writer else { return }
                if let error { HUD.error("Запис зупинено", detail: error.localizedDescription) }
                await self.stop()
            }
        }

        try await stream.startCapture()
        self.stream = stream
        self.sink = writer
        parts.append(Part(url: url, system: cfg.capturesAudio, mic: cfg.captureMicrophone))
        partStart = Date()
        lastMicSample = nil
    }

    /// Stops the live stream and waits until its part is written.
    private func stopPart() async {
        guard let stream else { return }
        let writer = sink
        self.stream = nil
        self.sink = nil
        if let d = partStart { recordedBefore += Date().timeIntervalSince(d) }
        partStart = nil
        try? await stream.stopCapture()
        await writer?.finish()
    }

    func togglePause() async {
        isPaused ? await resume() : await pause()
    }

    func pause() async {
        guard isRecording, !isPaused, !switching else { return }
        switching = true
        defer { switching = false }
        isPaused = true
        await stopPart()
        onStateChange?()
    }

    func resume() async {
        guard isRecording, isPaused, !switching else { return }
        switching = true
        defer { switching = false }
        do {
            try await startPart()
            isPaused = false
        } catch {
            HUD.error("Не вдалося продовжити запис: \(error.localizedDescription)")
        }
        onStateChange?()
    }

    /// Mic on/off mid-take: the stream is restarted with the new setting (on pause it applies on resume).
    func toggleMic() {
        guard micAvailable, !switching else { return }
        micOn.toggle()
        guard isRecording, !isPaused else { return }
        switching = true   // set before the task starts, so a quick second tap is ignored
        Task {
            defer { switching = false }
            await stopPart()
            do {
                try await startPart()
            } catch {
                isPaused = true
                HUD.error("Запис на паузі: \(error.localizedDescription)")
                onStateChange?()
            }
        }
    }

    private func micSample(_ level: Float) {
        micPeak = max(micPeak, level)
        lastMicSample = Date()
    }

    private func tick() {
        let now = recordedBefore + (partStart.map { Date().timeIntervalSince($0) } ?? 0)
        // The panel shows whole seconds: publishing only then keeps it from redrawing 20 times a second.
        if Int(now) != Int(elapsed) {
            elapsed = now
            onStateChange?()
        }
        guard micAvailable else { return }
        let live = micOn && stream != nil
        micLevels.removeFirst()
        micLevels.append(live ? micPeak : 0)
        micPeak = 0
        // A fresh part gets a moment to deliver its first mic samples.
        let silent = live && (lastMicSample ?? partStart).map { Date().timeIntervalSince($0) > 1.5 } == true
        if silent != micSilent { micSilent = silent }
    }

    func cancel() async {
        if countingDown { abortCountdown = true; return }
        cancelled = true
        await stop()
    }

    func stop() async {
        if countingDown { abortCountdown = true; return }
        guard isRecording else { return }
        while switching { try? await Task.sleep(nanoseconds: 50_000_000) }
        guard isRecording else { return }
        isRecording = false
        isPaused = false
        ticker?.invalidate()
        ticker = nil
        stopInputOverlays()
        tearDownChrome()
        restoreScene()
        onStateChange?()

        await stopPart()
        let recorded = parts.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        parts = []
        area = nil

        guard let url = fileURL else { return }
        fileURL = nil
        if cancelled {
            recorded.forEach { try? FileManager.default.removeItem(at: $0.url) }
            HUD.show("Запис скасовано", symbol: "xmark.circle")
            return
        }
        guard !recorded.isEmpty else { HUD.error("Файл запису не створився"); return }
        if recorded.count > 1 { HUD.show("Склеюю запис…", symbol: "hourglass", seconds: 60) }
        do {
            try await Self.join(recorded, into: url)
        } catch {
            HUD.error("Не вдалося склеїти частини запису — вони лишились у теці", detail: error.localizedDescription)
            NSWorkspace.shared.activateFileViewerSelecting(recorded.map(\.url))
            return
        }

        if Prefs.afterRecordOpenEditor {
            History.add(url)
            VideoEditorWindowController.open(url, gif: asGIF)
        } else if asGIF {
            HUD.show("Конвертую в GIF…", symbol: "hourglass", seconds: 60)
            do {
                let tmp = try await GIFExporter.export(video: url)
                let dest = Storage.newURL(prefix: "Kadr Recording", ext: "gif")
                try FileManager.default.moveItem(at: tmp, to: dest)
                try? FileManager.default.removeItem(at: url)
                deliver(dest)
            } catch {
                HUD.error("GIF не вийшов: \(error.localizedDescription)")
                deliver(url)
            }
        } else {
            deliver(url)
        }
    }

    /// Glues the parts into one MP4 without re-encoding, then deletes them. System sound and microphone keep
    /// their own tracks; a part recorded without one of them gets real silence there (an empty stretch would be
    /// an edit-list gap that many editors pull the following sound into).
    static func join(_ parts: [Part], into dest: URL) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        let comp = AVMutableComposition()
        guard let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw KadrError.writeFailed
        }
        // Tracks only weakly reference their asset, so the assets are kept alive until the export ends.
        var assets: [AVURLAsset] = []
        defer { withExtendedLifetime(assets) {} }
        struct Clip { let video: AVAssetTrack; let range: CMTimeRange; var audio: [AVAssetTrack?] }
        var clips: [Clip] = []
        var formats: [CMFormatDescription?] = [nil, nil]   // [system, microphone]
        for part in parts {
            let asset = AVURLAsset(url: part.url)
            assets.append(asset)
            guard let v = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let vr = try await v.load(.timeRange)
            guard vr.duration > .zero else { continue }
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let hasSystem = part.system ?? (tracks.count >= 1)
            let hasMic = part.mic ?? (tracks.count >= 2)
            var it = tracks.makeIterator()
            let roles: [AVAssetTrack?] = [hasSystem ? it.next() : nil, hasMic ? it.next() : nil]
            for (i, t) in roles.enumerated() where formats[i] == nil {
                if let t { formats[i] = try await t.load(.formatDescriptions).first }
            }
            clips.append(Clip(video: v, range: vr, audio: roles))
        }
        guard let first = clips.first else { throw KadrError.writeFailed }
        cv.preferredTransform = try await first.video.load(.preferredTransform)

        let audioTracks: [AVMutableCompositionTrack?] = formats.map { f in
            f == nil ? nil : comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        }
        var fillers: [URL] = []
        defer { fillers.forEach { try? fm.removeItem(at: $0) } }
        var cursor = CMTime.zero
        for clip in clips {
            try cv.insertTimeRange(clip.range, of: clip.video, at: cursor)
            for role in 0..<2 {
                guard let target = audioTracks[role], let format = formats[role] else { continue }
                var source = clip.audio[role]
                var sourceRange: CMTimeRange
                if let s = source {
                    // Keep sound and picture in step: audio placed at its own offset from the first frame.
                    let ar = try await s.load(.timeRange)
                    sourceRange = ar.intersection(clip.range)
                } else {
                    let url = try await silence(duration: clip.range.duration, like: format)
                    fillers.append(url)
                    let asset = AVURLAsset(url: url)
                    assets.append(asset)
                    source = try await asset.loadTracks(withMediaType: .audio).first
                    sourceRange = CMTimeRange(start: .zero, duration: clip.range.duration)
                    if let s = source { sourceRange = (try await s.load(.timeRange)).intersection(sourceRange) }
                }
                guard let s = source, sourceRange.duration > .zero else { continue }
                let offset = clip.audio[role] == nil ? .zero : CMTimeSubtract(sourceRange.start, clip.range.start)
                try target.insertTimeRange(sourceRange, of: s, at: CMTimeAdd(cursor, CMTimeMaximum(offset, .zero)))
            }
            cursor = CMTimeAdd(cursor, clip.range.duration)
        }

        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else { throw KadrError.writeFailed }
        do {
            try await session.export(to: dest, as: .mp4)
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        parts.forEach { try? fm.removeItem(at: $0.url) }
    }

    /// Parts left by a take that never reached "Стоп" (Kadr quit, crashed or the Mac lost power).
    /// They are fragmented movies, readable up to the last 2 seconds: offer to glue them.
    static func recoverInterrupted() {
        let fm = FileManager.default
        var groups: [URL: [(n: Int, url: URL)]] = [:]
        for dir in [Storage.folder(), Storage.tempDir] {
            for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension.lowercased() == "mov" {
                let name = u.deletingPathExtension().lastPathComponent
                guard let r = name.range(of: #" part(\d+)$"#, options: .regularExpression),
                      let n = Int(name[r].dropFirst(5)) else { continue }
                groups[dir.appendingPathComponent(String(name[..<r.lowerBound])), default: []].append((n, u))
            }
        }
        guard !groups.isEmpty else { return }
        HUD.show(groups.count == 1 ? "Знайдено перерваний запис" : "Знайдено перервані записи: \(groups.count)",
                 symbol: "exclamationmark.arrow.circlepath",
                 detail: "Kadr закрився посеред запису. Збережене до збою можна склеїти у відео.",
                 seconds: 20,
                 action: ("Зберегти", {
                     Task { @MainActor in
                         var saved: [URL] = []
                         for (base, list) in groups {
                             let parts = list.sorted { $0.n < $1.n }.map { Part(url: $0.url, system: nil, mic: nil) }
                             var dest = Storage.folder().appendingPathComponent(base.lastPathComponent + ".mp4")
                             var n = 2
                             while FileManager.default.fileExists(atPath: dest.path) {
                                 dest = Storage.folder().appendingPathComponent("\(base.lastPathComponent) (\(n)).mp4"); n += 1
                             }
                             do { try await join(parts, into: dest); History.add(dest); saved.append(dest) }
                             catch { HUD.error("Не вдалося відновити запис", detail: error.localizedDescription) }
                         }
                         if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
                     }
                 }))
    }

    /// A temporary AAC file of digital silence in the same sample rate and channel count as `format`.
    private static func silence(duration: CMTime, like format: CMFormatDescription) async throws -> URL {
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        let rate = asbd?.mSampleRate ?? 48_000
        let channels = Int(max(1, asbd?.mChannelsPerFrame ?? 2))
        let url = Storage.newURL(prefix: "Kadr Silence", ext: "m4a", in: Storage.tempDir)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
        ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? KadrError.writeFailed }
        writer.startSession(atSourceTime: .zero)

        var pcm = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                              mBytesPerPacket: UInt32(2 * channels), mFramesPerPacket: 1,
                                              mBytesPerFrame: UInt32(2 * channels), mChannelsPerFrame: UInt32(channels),
                                              mBitsPerChannel: 16, mReserved: 0)
        var fmt: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &pcm, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fmt)
        guard let fmt else { throw KadrError.writeFailed }

        // Slightly longer than the gap: the composition trims it, and AAC priming never leaves a hole.
        let total = Int((duration.seconds + 0.2) * rate)
        let chunk = 4096
        var written = 0
        while written < total {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            let frames = min(chunk, total - written)
            let bytes = frames * 2 * channels
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                               customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
            guard let block else { throw KadrError.writeFailed }
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: fmt, sampleCount: frames,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(rate)),
                                                                 packetDescriptions: nil, sampleBufferOut: &sample)
            guard let sample, input.append(sample) else { throw writer.error ?? KadrError.writeFailed }
            written += frames
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? KadrError.writeFailed }
        return url
    }

    private func deliver(_ url: URL) {
        History.add(url)
        if Prefs.afterCopy { Clipboard.copy(file: url) }
        if Prefs.afterRecord == "panel" {
            QuickAccess.shared.show(CaptureItem(video: url))
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            HUD.show("Запис збережено", detail: url.lastPathComponent)
        }
    }

    /// Undo what the recording session changed on screen (camera bubble, hidden icons).
    private func restoreScene() {
        CameraBubble.shared.hide()
        if hidDesktop { DesktopIcons.shared.show(); hidDesktop = false }
    }

    var elapsedString: String {
        let s = Int(elapsed)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Chrome (border + control panel), excluded from the capture

    private func showBorder(rect: CGRect, on screen: NSScreen) {
        let g = screen.globalRect(fromTopLeft: rect)
        let border = NSWindow(contentRect: g.insetBy(dx: -3, dy: -3), styleMask: .borderless, backing: .buffered, defer: false)
        border.identifier = Exclusion.identifier
        border.isReleasedWhenClosed = false
        border.level = .screenSaver
        border.backgroundColor = .clear
        border.isOpaque = false
        border.ignoresMouseEvents = true
        border.hasShadow = false
        border.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let bv = NSView(frame: CGRect(origin: .zero, size: border.frame.size))
        bv.wantsLayer = true
        let dash = CAShapeLayer()
        dash.path = CGPath(rect: bv.bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        dash.fillColor = nil
        dash.strokeColor = NSColor.systemRed.cgColor
        dash.lineWidth = 2
        dash.lineDashPattern = [8, 5]
        bv.layer?.addSublayer(dash)
        border.contentView = bv
        if rect.size != screen.frame.size { border.orderFrontRegardless(); chrome.append(border) }
    }

    private func showControlPanel(rect: CGRect, on screen: NSScreen) {
        let g = screen.globalRect(fromTopLeft: rect)
        let host = NSHostingView(rootView: RecordingControls(recorder: self))
        let size = host.fittingSize
        var origin = CGPoint(x: g.midX - size.width / 2, y: g.minY - size.height - 12)
        if origin.y < screen.visibleFrame.minY + 4 { origin.y = min(g.maxY + 12, screen.visibleFrame.maxY - size.height - 4) }
        if origin.y + size.height > screen.visibleFrame.maxY || rect.size == screen.frame.size {
            origin = CGPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 20)
        }
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = Exclusion.identifier
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = host
        panel.orderFrontRegardless()
        controlPanel = panel
        chrome.append(panel)
    }

    /// Drawing on the screen while recording (strokes are part of the video).
    func toggleDraw() {
        guard isRecording, let (_, screen) = area else { return }
        if RecordingDraw.shared.active { RecordingDraw.shared.pause() } else {
            RecordingDraw.shared.start(on: screen, above: controlPanel) { [weak self] in await self?.refreshExclusions() }
        }
    }

    /// Windows that appear mid-recording (the drawing tool strip) must be left out of the live stream too.
    private func refreshExclusions() async {
        guard let stream, let (_, screen) = area, let content = try? await Capture.content(),
              let display = Capture.display(for: screen, in: content) else { return }
        let filter = SCContentFilter(display: display, excludingWindows: Capture.excludedWindows(in: content))
        try? await stream.updateContentFilter(filter)
    }

    private func tearDownChrome() {
        RecordingDraw.shared.stop()
        chrome.forEach { $0.orderOut(nil) }
        chrome.removeAll()
        controlPanel = nil
    }

    // MARK: Click & keystroke overlays (these ARE recorded)

    private func startInputOverlays(screen: NSScreen) {
        if Prefs.recordClicks {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { e in
                let right = e.type == .rightMouseDown
                Task { @MainActor in ClickRipple.show(at: NSEvent.mouseLocation, right: right) }
            }
        }
        if Prefs.recordKeys {
            if !AXIsProcessTrusted() {
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                AXIsProcessTrustedWithOptions(opts)
            }
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { e in
                let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
                let combo = KeyCombo(keyCode: UInt32(e.keyCode), modifiers: KeyCombo.carbon(mods), key: KeyCombo.keyName(for: e)).display
                Task { @MainActor in KeystrokeHUD.show(combo, on: screen) }
            }
        }
    }

    private func stopInputOverlays() {
        if let m = clickMonitor { NSEvent.removeMonitor(m) }
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        clickMonitor = nil
        keyMonitor = nil
        KeystrokeHUD.hide()
    }
}

private struct RecordingControls: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject private var draw = RecordingDraw.shared

    private let recInk = Color(red: 0x2a / 255, green: 0x07 / 255, blue: 0x05 / 255)

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Circle().fill(recorder.isPaused ? Color.orange : Brand.record).frame(width: 8, height: 8)
                    .opacity(recorder.isRecording ? 1 : 0.4)
                Text(recorder.isRecording ? recorder.elapsedString : "Відлік…")
                    .font(.system(size: 13, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(recorder.isPaused ? Color.orange : Surface.text)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 74, alignment: .leading)

            if recorder.micAvailable {
                MicWave(levels: recorder.micLevels, muted: !recorder.micOn, silent: recorder.micSilent)
                    .help(!recorder.micOn ? "Мікрофон вимкнено" : recorder.micSilent ? "Мікрофон не дає сигналу" : "Рівень мікрофона у записі")
                labeled(recorder.micOn ? "mic.fill" : "mic.slash.fill", recorder.micOn ? "Мікрофон" : "Без мікрофона",
                        tint: recorder.micOn ? Surface.icon : Brand.record) { recorder.toggleMic() }
                    .help(recorder.micOn ? "Вимкнути мікрофон" : "Увімкнути мікрофон")
            }
            labeled(recorder.isPaused ? "play.fill" : "pause", recorder.isPaused ? "Продовжити" : "Пауза", tint: Surface.icon) {
                Task { await recorder.togglePause() }
            }
            .disabled(!recorder.isRecording)
            .opacity(recorder.isRecording ? 1 : 0.4)
            .help(recorder.isPaused ? "Продовжити запис" : "Пауза")

            labeled("pencil.tip", draw.active ? "Малюю" : "Малювати", tint: draw.active ? Brand.ink : Surface.icon, filled: draw.active) {
                recorder.toggleDraw()
            }
            .disabled(!recorder.isRecording)
            .opacity(recorder.isRecording ? 1 : 0.4)
            .help("Малювати на екрані: стрілки, рамки, олівець. Потрапляє у відео")

            Button { Task { await recorder.stop() } } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(recInk).frame(width: 9, height: 9)
                    Text("Зупинити").font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .foregroundStyle(recInk)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.record))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { Task { await recorder.cancel() } } label: {
                Text("Скасувати")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 36)
                    .foregroundStyle(Color(red: 0xae / 255, green: 0xb4 / 255, blue: 0xbb / 255))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Скасувати й видалити запис")
        }
        .padding(8)
        .fixedSize()
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Surface.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Surface.border, lineWidth: 1))
    }

    private func labeled(_ symbol: String, _ title: String, tint: Color, filled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(tint)
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(filled ? Brand.ink : Surface.text)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(filled ? Brand.key : Surface.button))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(filled ? Color.clear : Surface.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Scrolling bars of the recorded mic level: flat when muted, orange when the mic is on but silent.
private struct MicWave: View {
    let levels: [Float]
    let muted: Bool
    let silent: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 1.5) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(color)
                    .frame(width: 2, height: muted ? 2 : max(2, CGFloat(pow(levels[i], 1.6)) * 22))
            }
        }
        .frame(height: 22)
    }

    private var color: Color {
        if muted { return .white.opacity(0.3) }
        if silent { return .orange }
        return Color(red: 0.35, green: 0.9, blue: 0.5)
    }
}

@MainActor
enum ClickRipple {
    static func show(at p: CGPoint, right: Bool) {
        let d: CGFloat = 54
        let w = NSPanel(contentRect: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.level = .screenSaver
        w.backgroundColor = .clear
        w.isOpaque = false
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSView(frame: CGRect(x: 0, y: 0, width: d, height: d))
        v.wantsLayer = true
        let ring = CAShapeLayer()
        ring.frame = v.bounds
        ring.path = CGPath(ellipseIn: v.bounds.insetBy(dx: 4, dy: 4), transform: nil)
        let color = right ? NSColor.systemBlue : NSColor.systemYellow
        ring.fillColor = color.withAlphaComponent(0.35).cgColor
        ring.strokeColor = color.cgColor
        ring.lineWidth = 3
        v.layer?.addSublayer(ring)
        w.contentView = v
        w.orderFrontRegardless()

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.4
        scale.toValue = 1.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.45
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        ring.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        ring.position = CGPoint(x: d / 2, y: d / 2)
        ring.add(group, forKey: "ripple")
        Task { @MainActor in try? await Task.sleep(nanoseconds: 500_000_000); w.orderOut(nil) }
    }
}

@MainActor
enum KeystrokeHUD {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String, on screen: NSScreen) {
        hideWork?.cancel()
        let host = NSHostingView(rootView:
            Text(text).font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.75))))
        let size = host.fittingSize
        let frame = CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.minY + 80, width: size.width, height: size.height)
        let p = panel ?? {
            let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.level = .screenSaver
            p.backgroundColor = .clear
            p.isOpaque = false
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            return p
        }()
        panel = p
        p.contentView = host
        p.setFrame(frame, display: true)
        p.orderFrontRegardless()
        let work = DispatchWorkItem { Task { @MainActor in KeystrokeHUD.panel?.orderOut(nil) } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    static func hide() { panel?.orderOut(nil) }
}
