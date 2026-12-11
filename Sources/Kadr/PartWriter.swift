import AVFoundation
import ScreenCaptureKit

/// Writes one part of a take (between pauses) from ScreenCaptureKit samples.
///
/// The file is a fragmented QuickTime movie: a new fragment lands on disk every 2 seconds, so a crash or a
/// power cut leaves a file that still opens up to the last fragment (a plain MP4 keeps its index only at
/// the end and is unreadable after a crash). On stop the parts are glued into one MP4 (`Recorder.join`).
///
/// Every call touching the writer runs on `queue`, the same queue ScreenCaptureKit delivers samples on.
final class PartWriter: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "kadr.recorder.samples")
    let url: URL
    let hasSystemAudio: Bool
    let hasMic: Bool
    var onStop: ((Error?) -> Void)?
    var onMicLevel: ((Float) -> Void)?

    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let systemAudio: AVAssetWriterInput?
    private let mic: AVAssetWriterInput?
    private var started = false
    private var finishing = false
    private var reportedFailure = false
    /// The last real frame, repeated while the screen does not change, so a still screen keeps its length.
    private var lastFrame: CMSampleBuffer?
    private var lastVideoTime = CMTime.invalid
    private static let repeatAfter = CMTime(value: 1, timescale: 2)

    init(url: URL, width: Int, height: Int, fps: Int, hevc wantHEVC: Bool, systemAudio: Bool, mic: Bool) throws {
        self.url = url
        hasSystemAudio = systemAudio
        hasMic = mic
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(value: 2, timescale: 1)

        // Hardware H.264 stops at 4096×2304; a larger area (a 5K screen at native size) is written as HEVC.
        let hevc = wantHEVC || width > 4096 || height > 2304
        let pixelsPerSecond = Double(width * height * max(fps, 1))
        let bitrate = min(max(pixelsPerSecond * (hevc ? 0.045 : 0.075), 4_000_000), 80_000_000)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps * 2,
        ]
        if !hevc { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)

        // System sound and microphone stay separate tracks, as ScreenCaptureKit's own recorder writes them.
        func audioInput(channels: Int, bitrate: Int) -> AVAssetWriterInput {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: bitrate,
            ])
            i.expectsMediaDataInRealTime = true
            return i
        }
        self.systemAudio = systemAudio ? audioInput(channels: 2, bitrate: 192_000) : nil
        self.mic = mic ? audioInput(channels: 1, bitrate: 128_000) : nil
        super.init()
        if let s = self.systemAudio { writer.add(s) }
        if let m = self.mic { writer.add(m) }
        guard writer.startWriting() else { throw writer.error ?? KadrError.writeFailed }
    }

    // MARK: Samples

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finishing, sb.isValid else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sb)
        switch type {
        case .screen:
            if Self.isCompleteFrame(sb) {
                if !started {
                    writer.startSession(atSourceTime: time)
                    started = true
                }
                if video.isReadyForMoreMediaData, video.append(sb) {
                    lastFrame = sb
                    lastVideoTime = time
                }
            } else {
                repeatLastFrame(upTo: time)
            }
        case .audio:
            guard started else { return }
            repeatLastFrame(upTo: time)
            if let systemAudio, systemAudio.isReadyForMoreMediaData { systemAudio.append(sb) }
        case .microphone:
            onMicLevel?(AudioLevel.level(of: sb))
            guard started else { return }
            if let mic, mic.isReadyForMoreMediaData { mic.append(sb) }
        @unknown default:
            return
        }
        if writer.status == .failed { reportFailure(writer.error) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { onStop?(error) }

    private static func isCompleteFrame(_ sb: CMSampleBuffer) -> Bool {
        guard CMSampleBufferGetImageBuffer(sb) != nil,
              let info = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int else { return false }
        return SCFrameStatus(rawValue: raw) == .complete
    }

    /// Keeps a still screen in the file: ScreenCaptureKit sends no new picture while nothing changes.
    private func repeatLastFrame(upTo time: CMTime, force: Bool = false) {
        guard started, let last = lastFrame, lastVideoTime.isValid, time.isValid,
              force || CMTimeCompare(CMTimeSubtract(time, lastVideoTime), Self.repeatAfter) >= 0,
              CMTimeCompare(time, lastVideoTime) > 0, video.isReadyForMoreMediaData else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: last, sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing, sampleBufferOut: &copy)
        if let copy, video.append(copy) { lastVideoTime = time }
    }

    private func reportFailure(_ error: Error?) {
        guard !reportedFailure else { return }
        reportedFailure = true
        onStop?(error ?? KadrError.writeFailed)
    }

    // MARK: Finish

    /// Call after the stream stopped. A part that never got a frame is removed.
    func finish() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                self.finishing = true
                guard self.started, self.writer.status == .writing else {
                    if self.writer.status == .writing { self.writer.cancelWriting() }
                    try? FileManager.default.removeItem(at: self.url)
                    c.resume()
                    return
                }
                let end = CMClockGetTime(CMClockGetHostTimeClock())
                self.repeatLastFrame(upTo: end, force: true)
                self.lastFrame = nil
                self.video.markAsFinished()
                self.systemAudio?.markAsFinished()
                self.mic?.markAsFinished()
                self.writer.endSession(atSourceTime: end)
                self.writer.finishWriting { c.resume() }
            }
        }
    }
}
