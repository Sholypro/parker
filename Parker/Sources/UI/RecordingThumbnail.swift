import Cocoa
import AVFoundation

/// Card shown as soon as a screen recording is stopped. It always says what is happening:
///
/// 1. "Finalisation de l'enregistrement…" while the files are closed and the sound mixed;
/// 2. "Préparation de la vidéo · 42 %" while the finished video is written;
/// 3. "Prête · 0:39 · 1440p · 84 Mo" with Copier, Modifier and the export menu;
/// or a plain-language failure. When the finished video cannot be written, the recording itself
/// is used instead (the video is never lost), and the card says so.
final class RecordingThumbnailController: NSObject {
    private static var live: [RecordingThumbnailController] = []
    /// The card opened at "Stop", waiting for its recording.
    private static weak var waiting: RecordingThumbnailController?

    private enum Stage {
        case finalizing
        case preparing
        case ready(note: String?)
        case failed(String)
    }

    /// Called each time the finished video is written, with the previous URL when it was renamed.
    private var onRendered: ((URL, URL?) -> Void)?
    private var project: RecordingProject?
    private var panel: NSPanel?
    private var card: RecordingCardView?
    private let player = AVPlayer()
    private var loopObserver: NSObjectProtocol?

    private var stage: Stage = .finalizing
    private var renderer: RecordingRenderer?
    private var pendingAction: (() -> Void)?
    private var progressTimer: Timer?
    private var finalizingSince = Date()

    private var isReady: Bool { if case .ready = stage { return true } else { return false } }

    // MARK: - Entry points

    /// "Stop" was pressed: the card appears at once, before the files are ready.
    static func showFinalizing() {
        live.forEach { $0.closePanel() }
        let controller = RecordingThumbnailController()
        live.append(controller)
        waiting = controller
        controller.present()
        controller.setStage(.finalizing)
    }

    /// The recording is closed: preview, then the finished video is written.
    static func show(_ project: RecordingProject, onRendered: @escaping (URL, URL?) -> Void) {
        let controller: RecordingThumbnailController
        if let card = waiting, card.panel != nil {
            controller = card
        } else {
            live.forEach { $0.closePanel() }
            controller = RecordingThumbnailController()
            live.append(controller)
            controller.present()
        }
        waiting = nil
        controller.project = project
        controller.onRendered = onRendered
        controller.card?.fileURL = project.outputURL
        Task { await controller.loadPreview() }
        controller.startRender()
    }

    /// The recording could not be finished at all.
    static func recordingFailed(_ reason: String) {
        let controller: RecordingThumbnailController
        if let card = waiting, card.panel != nil {
            controller = card
        } else {
            controller = RecordingThumbnailController()
            live.append(controller)
            controller.present()
        }
        waiting = nil
        controller.setStage(.failed("L'enregistrement n'a pas pu être finalisé : \(reason)."))
    }

    // MARK: - Panel

    private func present() {
        let size = RecordingCardView.size
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let left = Defaults.shared.thumbnailPosition.lowercased().contains("left")
        let x = left ? visible.minX + 20 : visible.maxX - size.width - 20
        let target = NSRect(x: x, y: visible.minY + 20, width: size.width, height: size.height)

        let panel = CardPanel(contentRect: target, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.sharingType = .none

        let card = RecordingCardView(frame: NSRect(origin: .zero, size: size), player: player)
        card.onCopy = { [weak self] in self?.copyClicked() }
        card.onEdit = { [weak self] in self?.editClicked() }
        card.onExport = { [weak self] button in self?.exportClicked(from: button) }
        card.onClose = { [weak self] in self?.closePanel() }
        card.canDrag = { [weak self] in self?.isReady ?? false }
        panel.contentView = card
        self.card = card
        self.panel = panel

        // Slide in from the side
        panel.setFrame(target.offsetBy(dx: left ? -(size.width + 40) : size.width + 40, dy: 0), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    /// The preview shows the camera bubble too, drawn live like in the editor.
    private func loadPreview() async {
        guard let project else { return }
        let asset = AVURLAsset(url: project.screenURL)
        if let duration = try? await asset.load(.duration).seconds {
            await MainActor.run { self.card?.duration = duration }
        }
        guard let built = try? await RecordingComposer.build(project) else { return }
        await MainActor.run {
            let item = AVPlayerItem(asset: built.asset)
            item.videoComposition = built.videoComposition.map {
                RecordingComposer.videoComposition($0, with: project.layout)
            }
            self.player.isMuted = true
            self.player.replaceCurrentItem(with: item)
            self.loopObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                self?.player.seek(to: .zero)
                self?.player.play()
            }
            self.player.play()
            self.card?.showsPreview = true
        }
    }

    // MARK: - Stages

    private func setStage(_ stage: Stage) {
        self.stage = stage
        if case .finalizing = stage { finalizingSince = Date() }
        refresh()
    }

    private func refresh() {
        guard let card else { return }
        switch stage {
        case .finalizing:
            let seconds = Int(Date().timeIntervalSince(finalizingSince))
            let hint = seconds >= 8 ? " (\(seconds) s, une longue vidéo prend un peu plus de temps)" : ""
            card.setStatus("Finalisation de l'enregistrement…" + hint, progress: nil, kind: .working)
            card.setActionsEnabled(copy: false, edit: false, export: false)
            card.setCopyTitle("Copier", symbol: "doc.on.doc")
        case .preparing:
            let percent = Int(((renderer?.progress ?? 0) * 100).rounded())
            card.setStatus("Préparation de la vidéo · \(percent) %", progress: Double(percent) / 100, kind: .working)
            card.setActionsEnabled(copy: true, edit: true, export: true)
            card.setCopyTitle(pendingAction == nil ? "Copier" : "Dès que prête…", symbol: pendingAction == nil ? "doc.on.doc" : "hourglass")
        case .ready(let note):
            card.setStatus(readyDetails() + (note.map { "\n" + $0 } ?? ""), progress: nil, kind: note == nil ? .ready : .warning)
            card.setActionsEnabled(copy: true, edit: true, export: true)
            card.setCopyTitle("Copier", symbol: "doc.on.doc")
        case .failed(let message):
            card.setStatus(message, progress: nil, kind: .error)
            card.setActionsEnabled(copy: false, edit: project != nil, export: false)
            card.setCopyTitle("Copier", symbol: "doc.on.doc")
        }
    }

    /// "Prête · 0:39 · 1440p · 84 Mo"
    private func readyDetails() -> String {
        var parts = ["Prête"]
        if let card, card.duration > 0 { parts.append(RecordingEditorController.format(card.duration)) }
        if let url = project?.outputURL {
            if let track = AVURLAsset(url: url).tracks(withMediaType: .video).first {
                parts.append("\(Int(abs(track.naturalSize.applying(track.preferredTransform).height)))p")
            }
            if let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber {
                parts.append(ByteCountFormatter.string(fromByteCount: bytes.int64Value, countStyle: .file))
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Rendering

    private func startRender() {
        guard var project else { return }
        let renderer = RecordingRenderer()
        self.renderer = renderer
        project.save()
        self.project = project
        let snapshot = project
        setStage(.preparing)
        Task { [self] in
            do {
                try await renderer.render(snapshot)
                await MainActor.run {
                    guard self.renderer === renderer else { return }
                    self.renderer = nil
                    self.finishReady(note: nil, url: snapshot.outputURL)
                }
            } catch is CancellationError {
            } catch {
                let reason = RecordingProblem.explain(error)
                // The video is never lost: the recording itself becomes the result
                let fallback = Self.useRecordingAsIs(snapshot)
                await MainActor.run {
                    guard self.renderer === renderer else { return }
                    self.renderer = nil
                    if fallback {
                        let lost = snapshot.hasCamera && snapshot.layout.visible ? " (sans la bulle caméra)" : ""
                        self.finishReady(note: "Préparation impossible, \(reason). La vidéo d'origine\(lost) est utilisée à la place.",
                                         url: snapshot.outputURL)
                    } else {
                        self.pendingAction = nil
                        self.setStage(.failed("La préparation a échoué : \(reason). Ouvre « Modifier » pour réessayer."))
                        self.releaseIfDone()
                    }
                }
            }
        }
    }

    private func finishReady(note: String?, url: URL) {
        setStage(.ready(note: note))
        onRendered?(url, nil)
        if let action = pendingAction {
            pendingAction = nil
            action()
        }
        releaseIfDone()
    }

    /// Copies the raw recording to the output path when it can be read. Returns true on success.
    private static func useRecordingAsIs(_ project: RecordingProject) -> Bool {
        let fm = FileManager.default
        guard AVURLAsset(url: project.screenURL).isPlayable else { return false }
        let output = project.outputURL
        do {
            try? fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
            try fm.copyItem(at: project.screenURL, to: output)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Actions

    /// Runs `action` now if the video is ready, or as soon as it is.
    private func whenReady(_ action: @escaping () -> Void) {
        switch stage {
        case .ready: action()
        case .preparing:
            pendingAction = action
            refresh()
            Toast.show(message: "C'est noté : ce sera fait dès que la vidéo est prête", style: .info)
        default: break
        }
    }

    private func copyClicked() {
        whenReady { [weak self] in self?.copyNow() }
    }

    private func copyNow() {
        guard let url = project?.outputURL else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        Toast.show(message: "Vidéo copiée")
    }

    private func exportClicked(from button: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, action: action)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        add("Copier la vidéo", "doc.on.doc") { [weak self] in self?.copyClicked() }
        add("Enregistrer sous… (MP4)", "film") { [weak self] in self?.whenReady { self?.saveAs() } }
        add("Exporter en GIF", "photo.stack") { [weak self] in self?.whenReady { self?.exportGIF() } }
        add("Partager…", "square.and.arrow.up") { [weak self] in
            self?.whenReady {
                guard let self, let url = self.project?.outputURL, let card = self.card else { return }
                NSSharingServicePicker(items: [url]).show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                _ = card
            }
        }
        add("Afficher dans le Finder", "folder") { [weak self] in
            self?.whenReady {
                guard let url = self?.project?.outputURL else { return }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func saveAs() {
        guard let source = project?.outputURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = source.lastPathComponent
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let dest = panel.url else { return }
            do {
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: source, to: dest)
                Toast.show(message: "Vidéo enregistrée : \(dest.lastPathComponent)")
            } catch {
                Toast.show(message: "Impossible d'enregistrer : \(RecordingProblem.explain(error))", style: .error)
            }
        }
    }

    private func exportGIF() {
        guard let source = project?.outputURL else { return }
        Toast.showActivity(message: "Conversion en GIF…", state: .working)
        GIFExporter.exportToGIF(videoURL: source, maxWidth: Defaults.shared.gifMaxWidth,
                                fps: Defaults.shared.gifFrameRate) { result in
            switch result {
            case .success(let gifURL):
                Defaults.shared.addRecentCapture(gifURL)
                Toast.show(message: "GIF enregistré : \(gifURL.lastPathComponent)")
            case .failure(let error):
                Toast.show(message: "Échec de l'export GIF : \(RecordingProblem.explain(error))", style: .error)
            }
        }
    }

    private func editClicked() {
        guard let project else { return }
        // The editor writes the video itself from now on
        let wasRendered = isReady
        renderer?.cancel()
        renderer = nil
        pendingAction = nil
        let onRendered = self.onRendered ?? { _, _ in }
        RecordingEditorController.present(project, rendered: wasRendered, onRendered: onRendered)
        closePanel()
    }

    private func closePanel() {
        guard let panel else { return }
        self.panel = nil
        player.pause()
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        loopObserver = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
            self.player.replaceCurrentItem(with: nil)
            self.card = nil
            self.releaseIfDone()
        })
    }

    /// The controller lives until its card is closed and its video is written.
    private func releaseIfDone() {
        guard panel == nil, renderer == nil, Self.waiting !== self else { return }
        progressTimer?.invalidate()
        progressTimer = nil
        Self.live.removeAll { $0 === self }
    }
}

/// Menu item that runs a closure.
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) not implemented") }
    @objc private func run() { handler() }
}

private final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Card view

private final class RecordingCardView: NSView, NSDraggingSource {
    enum StatusKind { case working, ready, warning, error }

    static let size = NSSize(width: 322, height: 262)
    private static let previewRect = NSRect(x: 11, y: 82, width: 300, height: 169)
    private static let statusRect = NSRect(x: 11, y: 50, width: 300, height: 28)

    var onCopy: (() -> Void)?
    var onEdit: (() -> Void)?
    var onExport: ((NSView) -> Void)?
    var onClose: (() -> Void)?
    var canDrag: (() -> Bool)?
    var fileURL: URL?
    var duration: Double = 0 {
        didSet {
            chip.stringValue = RecordingEditorController.format(duration)
            chipBox.isHidden = duration <= 0
            layoutChip()
        }
    }
    /// False until the preview is loaded: a placeholder with a spinner is shown instead.
    var showsPreview = false {
        didSet { placeholder.isHidden = showsPreview }
    }

    private let previewLayer = AVPlayerLayer()
    private let placeholder = NSView()
    private let placeholderSpinner = NSProgressIndicator()
    private let copyButton: MontageButton
    private let editButton: MontageButton
    private let exportButton: MontageButton
    private let closeButton = NSButton()
    private let chipBox = NSView()
    private let chip = NSTextField(labelWithString: "")
    private let statusIcon = NSImageView()
    private let statusSpinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private var dragStart: NSPoint?

    init(frame: NSRect, player: AVPlayer) {
        copyButton = MontageButton("Copier", symbol: "doc.on.doc", kind: .primary, target: nil, action: nil)
        editButton = MontageButton("Modifier", symbol: "pencil", kind: .secondary, target: nil, action: nil)
        exportButton = MontageButton("", symbol: "square.and.arrow.down", kind: .secondary, target: nil, action: nil)
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = MontageStyle.window.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = MontageStyle.line.withAlphaComponent(0.6).cgColor

        // Preview
        let previewHost = NSView(frame: Self.previewRect)
        previewHost.wantsLayer = true
        previewHost.layer?.cornerRadius = 10
        previewHost.layer?.masksToBounds = true
        previewHost.layer?.backgroundColor = NSColor.black.cgColor
        previewLayer.player = player
        previewLayer.videoGravity = .resizeAspect
        previewLayer.frame = previewHost.bounds
        previewHost.layer?.addSublayer(previewLayer)
        addSubview(previewHost)

        // Placeholder until the recording can be shown
        placeholder.frame = Self.previewRect
        placeholder.wantsLayer = true
        placeholder.layer?.cornerRadius = 10
        placeholder.layer?.backgroundColor = MontageStyle.field.cgColor
        placeholderSpinner.style = .spinning
        placeholderSpinner.controlSize = .regular
        placeholderSpinner.appearance = NSAppearance(named: .darkAqua)
        placeholderSpinner.frame = NSRect(x: (Self.previewRect.width - 32) / 2, y: (Self.previewRect.height - 32) / 2, width: 32, height: 32)
        placeholderSpinner.startAnimation(nil)
        placeholder.addSubview(placeholderSpinner)
        addSubview(placeholder)

        // Duration chip
        chipBox.wantsLayer = true
        chipBox.layer?.cornerRadius = 6
        chipBox.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        chipBox.isHidden = true
        chip.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        chip.textColor = MontageStyle.ink
        chipBox.addSubview(chip)
        addSubview(chipBox)

        // Close
        closeButton.isBordered = false
        closeButton.wantsLayer = true
        closeButton.layer?.cornerRadius = 11
        closeButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Fermer")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        closeButton.contentTintColor = MontageStyle.ink
        closeButton.frame = NSRect(x: Self.previewRect.maxX - 28, y: Self.previewRect.maxY - 28, width: 22, height: 22)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Fermer"
        addSubview(closeButton)

        // Status: icon or spinner, text, thin progress bar
        let s = Self.statusRect
        statusSpinner.style = .spinning
        statusSpinner.controlSize = .small
        statusSpinner.appearance = NSAppearance(named: .darkAqua)
        statusSpinner.frame = NSRect(x: s.minX, y: s.maxY - 16, width: 14, height: 14)
        statusSpinner.isDisplayedWhenStopped = false
        addSubview(statusSpinner)
        statusIcon.frame = NSRect(x: s.minX, y: s.maxY - 16, width: 14, height: 14)
        addSubview(statusIcon)
        statusLabel.frame = NSRect(x: s.minX + 20, y: s.minY + 4, width: s.width - 20, height: s.height - 4)
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = MontageStyle.muted
        statusLabel.maximumNumberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        addSubview(statusLabel)
        progressTrack.frame = NSRect(x: s.minX, y: s.minY, width: s.width, height: 3)
        progressTrack.wantsLayer = true
        progressTrack.layer?.cornerRadius = 1.5
        progressTrack.layer?.backgroundColor = MontageStyle.field.cgColor
        progressFill.frame = NSRect(x: 0, y: 0, width: 0, height: 3)
        progressFill.wantsLayer = true
        progressFill.layer?.cornerRadius = 1.5
        progressFill.layer?.backgroundColor = MontageStyle.accent.cgColor
        progressTrack.addSubview(progressFill)
        addSubview(progressTrack)

        // Buttons: Copier | Modifier | export menu
        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        copyButton.toolTip = "Copier la vidéo pour la coller dans Slack, un mail…"
        editButton.target = self
        editButton.action = #selector(editClicked)
        editButton.toolTip = "Couper, déplacer la caméra, choisir la qualité, exporter"
        exportButton.target = self
        exportButton.action = #selector(exportClicked)
        exportButton.toolTip = "Enregistrer, GIF, partager, Finder"
        let iconWidth: CGFloat = 40
        let half = (Self.previewRect.width - iconWidth - 16) / 2
        copyButton.frame = NSRect(x: 11, y: 11, width: half, height: 33)
        editButton.frame = NSRect(x: 11 + half + 8, y: 11, width: half, height: 33)
        exportButton.frame = NSRect(x: Self.previewRect.maxX - iconWidth, y: 11, width: iconWidth, height: 33)
        addSubview(copyButton)
        addSubview(editButton)
        addSubview(exportButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setCopyTitle(_ title: String, symbol: String) { copyButton.set(title: title, symbol: symbol) }

    func setActionsEnabled(copy: Bool, edit: Bool, export: Bool) {
        copyButton.isEnabled = copy
        editButton.isEnabled = edit
        exportButton.isEnabled = export
    }

    func setStatus(_ text: String, progress: Double?, kind: StatusKind) {
        statusLabel.stringValue = text
        switch kind {
        case .working:
            statusIcon.isHidden = true
            statusSpinner.startAnimation(nil)
            statusLabel.textColor = MontageStyle.muted
        case .ready:
            statusSpinner.stopAnimation(nil)
            statusIcon.isHidden = false
            statusIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
            statusIcon.contentTintColor = NSColor.systemGreen
            statusLabel.textColor = MontageStyle.ink
        case .warning:
            statusSpinner.stopAnimation(nil)
            statusIcon.isHidden = false
            statusIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            statusIcon.contentTintColor = NSColor.systemYellow
            statusLabel.textColor = MontageStyle.ink
        case .error:
            statusSpinner.stopAnimation(nil)
            statusIcon.isHidden = false
            statusIcon.image = NSImage(systemSymbolName: "xmark.octagon.fill", accessibilityDescription: nil)
            statusIcon.contentTintColor = NSColor.systemRed
            statusLabel.textColor = NSColor(srgbRed: 1, green: 0.6, blue: 0.58, alpha: 1)
            placeholderSpinner.stopAnimation(nil)
        }
        statusLabel.toolTip = text
        progressTrack.isHidden = progress == nil
        if let progress {
            progressFill.frame.size.width = progressTrack.bounds.width * CGFloat(min(max(progress, 0), 1))
        }
    }

    private func layoutChip() {
        chip.sizeToFit()
        let w = chip.frame.width + 12
        chipBox.frame = NSRect(x: Self.previewRect.minX + 8, y: Self.previewRect.minY + 8, width: w, height: 20)
        chip.setFrameOrigin(NSPoint(x: 6, y: (20 - chip.frame.height) / 2))
    }

    @objc private func copyClicked() { onCopy?() }
    @objc private func editClicked() { onEdit?() }
    @objc private func exportClicked() { onExport?(exportButton) }
    @objc private func closeClicked() { onClose?() }

    // Click on the preview: edit. Drag it: the video file, once written.
    override func mouseDown(with event: NSEvent) {
        dragStart = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let url = fileURL, canDrag?() == true else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        dragStart = nil
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        if let snapshot = bitmapImageRepForCachingDisplay(in: Self.previewRect) {
            cacheDisplay(in: Self.previewRect, to: snapshot)
            let picture = NSImage(size: Self.previewRect.size)
            picture.addRepresentation(snapshot)
            dragging.setDraggingFrame(Self.previewRect, contents: picture)
        } else {
            dragging.setDraggingFrame(Self.previewRect, contents: NSImage(size: Self.previewRect.size))
        }
        let session = beginDraggingSession(with: [dragging], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        if dragStart != nil, editButton.isEnabled, Self.previewRect.contains(convert(event.locationInWindow, from: nil)) {
            onEdit?()
        }
        dragStart = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
