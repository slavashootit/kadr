import AppKit
import KadrLogic
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static var openEditors: [EditorWindowController] = []

    static func open(_ item: CaptureItem) {
        guard item.image != nil else { return }
        // A screenshot that was edited and saved before opens with its layers, not as a flat picture.
        var restored: EditorProject?
        var item = item
        if let u = item.fileURL, let saved = EditorProject.load(for: u) {
            restored = saved.project
            item = CaptureItem(image: saved.base, scale: saved.project.scale, fileURL: u, screenRect: item.screenRect)
        }
        let c = EditorWindowController(item: item)
        if let restored { c.model.restore(restored) } else if let u = item.fileURL, !EditedName.isEdited(u), !u.path.hasPrefix(Storage.tempDir.path) {
            c.originalURL = u   // the clean file this editing session started from
        }
        openEditors.append(c)
        c.window?.center()
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func openFile(_ url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { HUD.error("Не вдалося відкрити зображення"); return }
        var scale: CGFloat = 1
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
           let dpi = (props[kCGImagePropertyDPIWidth as String] as? NSNumber)?.doubleValue, dpi > 72 {
            scale = CGFloat((dpi / 72).rounded())
        }
        open(CaptureItem(image: img, scale: max(1, scale), fileURL: url))
    }

    let model: EditorModel
    let canvas: CanvasView
    /// The untouched file next to which the edited copy and its ".kadr" layers are saved (nil: embedded in the project).
    var originalURL: URL?

    init(item: CaptureItem) {
        model = EditorModel(item: item)
        canvas = CanvasView(model: model)
        let vis = NSScreen.withMouse.visibleFrame
        let pts = item.pointSize
        let w = min(max(pts.width + 80, 860), vis.width * 0.92)
        let h = min(max(pts.height + 150, 520), vis.height * 0.92)
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: w, height: h),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = item.fileURL?.lastPathComponent ?? "Kadr — редактор"
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 760, height: 420)
        win.backgroundColor = NSColor(white: 0.13, alpha: 1)
        win.appearance = NSAppearance(named: .darkAqua)
        super.init(window: win)
        win.delegate = self
        win.contentView = NSHostingView(rootView: EditorRootView(model: model, canvas: canvas) { [weak self] cmd in self?.handle(cmd) }.tint(Brand.key))
        canvas.onCommand = { [weak self] cmd in self?.handle(cmd) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func handle(_ cmd: EditorCommand) {
        canvas.commitText()
        switch cmd {
        case .copy:
            // Copy finishes the edit: keep the saved file in sync, then close.
            guard let img = model.render() else { return }
            Clipboard.copy(img, scale: model.scale)
            if model.dirty, Prefs.afterSave { save(quiet: true) }
            model.dirty = false
            HUD.show("Скопійовано")
            window?.close()
        case .save:
            _ = save()
        case .saveAs:
            saveAs()
        case .pin:
            guard let img = model.render() else { return }
            PinWindow.pin(img, scale: model.scale)
        case .share:
            guard let img = model.render() else { return }
            let url = Storage.newURL(ext: Storage.imageExt, in: Storage.tempDir)
            try? Storage.write(img, scale: model.scale, to: url)
            let picker = NSSharingServicePicker(items: [url])
            picker.show(relativeTo: CGRect(x: canvas.bounds.maxX - 40, y: 0, width: 1, height: 1), of: canvas, preferredEdge: .minY)
        case .reveal:
            if let url = save() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .ocr:
            guard let img = model.render() else { return }
            Task { await OCR.copyText(from: img) }
        case .resetCrop:
            model.pushUndo()
            model.crop = model.imageRect
        case .done:
            guard let img = model.render() else { return }
            Clipboard.copy(img, scale: model.scale)
            // A failed save keeps the window open: the edit lives only in the clipboard otherwise.
            guard save(quiet: true) != nil else { return }
            HUD.show("Збережено й скопійовано")
            window?.close()
        }
    }

    @discardableResult
    private func save(quiet: Bool = false) -> URL? {
        guard let img = model.render() else { return nil }
        let item = model.item
        let url: URL
        if let u = item.fileURL, !u.path.hasPrefix(Storage.tempDir.path) {
            // The original stays untouched: the edit goes next to it as "… (ред.)" and later saves update that copy.
            url = EditedName.url(for: u)
        } else {
            url = Storage.newURL(ext: Storage.imageExt)
        }
        do {
            try Storage.write(img, scale: model.scale, to: url)
            EditorProject.write(model: model, flat: url, original: originalURL)
            item.fileURL = url
            History.add(url)
            model.dirty = false
            window?.title = url.lastPathComponent
            if !quiet { HUD.show("Збережено", detail: url.lastPathComponent) }
            return url
        } catch {
            HUD.error("Не вдалося зберегти: \(error.localizedDescription)")
            return nil
        }
    }

    private func saveAs() {
        guard let window, let img = model.render() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = model.item.fileURL?.deletingPathExtension().lastPathComponent ?? "Kadr"
        panel.directoryURL = Storage.folder()
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            do {
                try Storage.write(img, scale: self.model.scale, to: url)
                History.add(url)
                self.model.dirty = false
                HUD.show("Збережено", detail: url.lastPathComponent)
            } catch {
                HUD.error("Не вдалося зберегти")
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitText()
        guard model.dirty else { return true }
        let a = NSAlert()
        a.messageText = "Зберегти зміни?"
        a.informativeText = "Анотації буде втрачено, якщо не зберегти."
        a.addButton(withTitle: "Зберегти")
        a.addButton(withTitle: "Не зберігати")
        a.addButton(withTitle: "Скасувати")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save() != nil
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        Self.openEditors.removeAll { $0 === self }
    }
}

// MARK: - SwiftUI chrome

private struct CanvasHost: NSViewRepresentable {
    let view: CanvasView
    func makeNSView(context: Context) -> CanvasView { view }
    func updateNSView(_ nsView: CanvasView, context: Context) {}
}

private struct EditorRootView: View {
    @ObservedObject var model: EditorModel
    let canvas: CanvasView
    let command: (EditorCommand) -> Void
    @Local private var showBackground = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(white: 0.17))
            Divider()
            CanvasHost(view: canvas)
            Divider()
            statusBar
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(white: 0.17))
        }
        .onChange(of: model.color) { model.styleChanged() }
        .onChange(of: model.strokeWidth) { model.styleChanged() }
    }

    private func hideSensitive() async {
        HUD.show("Шукаю пошти, телефони й картки…", symbol: "text.viewfinder", seconds: 3)
        do {
            if let summary = try await model.blurSensitive() {
                HUD.show("Розмито", symbol: "eye.slash", detail: summary, seconds: 5,
                         action: (title: "Скасувати", run: { model.undo() }))
            } else {
                HUD.show("Чутливого не знайшов", symbol: "checkmark.circle", detail: "Пошти, телефони й номери карток на знімку не видно")
            }
        } catch {
            HUD.error("Не вдалося розпізнати текст: \(error.localizedDescription)")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            // Tools, colours and width scroll sideways in a narrow window instead of pushing anything off-screen.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        ForEach(Tool.allCases) { t in
                            Button { model.tool = t } label: {
                                Image(systemName: t.symbol)
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(width: 28, height: 26)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(model.tool == t ? Brand.key.opacity(0.18) : Color.clear))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(model.tool == t ? Brand.key : Color.clear, lineWidth: 1))
                                    .foregroundStyle(model.tool == t ? Brand.key : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .help(t.title)
                        }
                    }

                    Divider().frame(height: 22)

                    HStack(spacing: 4) {
                        ForEach(Array(EditorModel.palette.enumerated()), id: \.offset) { i, c in
                            Button { model.color = c } label: {
                                Circle().fill(Color(cgColor: c))
                                    .frame(width: 16, height: 16)
                                    .overlay(Circle().stroke(Color.white.opacity(model.color == c ? 1 : 0.25), lineWidth: model.color == c ? 2 : 1))
                            }
                            .buttonStyle(.plain)
                            .help("Колір \(i + 1)")
                        }
                        ColorPicker("", selection: $model.color, supportsOpacity: true).labelsHidden().frame(width: 28)
                    }
                }
                .padding(.vertical, 1)
            }

            // Outside the scrolling strip, so the width is always visible whatever the window size.
            Divider().frame(height: 22)
            widthControl

            Button { Task { await hideSensitive() } } label: {
                Label("Сховати чутливе", systemImage: "eye.slash").labelStyle(.titleAndIcon)
            }
            .help("Розмити пошти, телефони й номери карток")

            Button { showBackground.toggle() } label: {
                Image(systemName: "photo.artframe")
                    .foregroundStyle(model.background.enabled ? Brand.key : Color.primary)
            }
            .help("Фон, відступи, тінь")
            .popover(isPresented: $showBackground, arrowEdge: .bottom) { BackgroundPanel(model: model) }

            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo).help("Скасувати (⌘Z)")
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!model.canRedo).help("Повторити (⇧⌘Z)")

            Menu {
                Button("Зберегти як…") { command(.saveAs) }
                Button("Показати у Finder") { command(.reveal) }
                Button("Закріпити поверх вікон") { command(.pin) }
                Button("Поділитися…") { command(.share) }
                Button("Розпізнати текст (OCR)") { command(.ocr) }
                Divider()
                Button("Скинути обрізку") { command(.resetCrop) }
                Button("Видалити всі анотації") { model.clearAll() }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 30)
        }
    }

    /// Stroke width / text size: a slider with a live dot preview instead of S·M·L·XL.
    private var widthControl: some View {
        HStack(spacing: 8) {
            Circle().fill(Color(cgColor: model.color))
                .frame(width: max(3, min(model.strokeWidth * 1.3, 22)), height: max(3, min(model.strokeWidth * 1.3, 22)))
                .frame(width: 24, height: 24)
            Slider(value: $model.strokeWidth, in: 1...24, step: 0.5) { editing in model.styleEditing = editing }
                .controlSize(.small)
                .frame(width: 96)
            Text("\(Int(model.strokeWidth.rounded()))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .trailing)
        }
        .help("Товщина / розмір тексту")
    }

    /// Bottom bar: the finishing actions live here, large and always visible whatever the window width.
    private var statusBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.tool.title).foregroundStyle(.secondary)
                let s = model.documentSize
                Text("\(Int(s.width)) × \(Int(s.height)) px · 1–8 кольори · Shift — рівно · ⌫ — видалити")
                    .monospacedDigit().foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 11))
            .layoutPriority(-1)
            Spacer(minLength: 8)
            Button { command(.copy) } label: { Label("Копіювати", systemImage: "doc.on.doc").padding(.horizontal, 4) }
                .help("⌘C — скопіювати й закрити")
            Button { command(.save) } label: { Label("Зберегти", systemImage: "square.and.arrow.down").padding(.horizontal, 4) }
                .keyboardShortcut("s", modifiers: .command)
                .help("⌘S — зберегти")
            Button { command(.done) } label: { Label("Готово", systemImage: "checkmark").padding(.horizontal, 6) }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.brandProminent)
                .help("⌘⏎ — зберегти, скопіювати й закрити")
        }
        .controlSize(.large)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct BackgroundPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Фон і відступи", isOn: $model.background.enabled).toggleStyle(.switch)
            Group {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 8), count: 4), spacing: 8) {
                    ForEach(BackgroundStyle.presets.indices, id: \.self) { i in
                        let colors = BackgroundStyle.presets[i].map { Color(cgColor: $0) }
                        Button { model.background.preset = i; model.background.enabled = true } label: {
                            RoundedRectangle(cornerRadius: 7)
                                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 34, height: 34)
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white, lineWidth: model.background.preset == i ? 2 : 0))
                        }
                        .buttonStyle(.plain)
                    }
                }
                LabeledContent("Відступ") {
                    Slider(value: $model.background.padding, in: 8...200).frame(width: 150)
                }
                LabeledContent("Заокруглення") {
                    Slider(value: $model.background.cornerRadius, in: 0...40).frame(width: 150)
                }
                Toggle("Тінь", isOn: $model.background.shadow)
            }
            .disabled(!model.background.enabled)
        }
        .padding(16)
        .frame(width: 260)
        .onChange(of: model.background) { model.dirty = true }
    }
}
