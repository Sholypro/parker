import Cocoa
import AVFoundation
import SwiftUI

/// Colors of the editing window and of the video thumbnail (same values as Parker's settings).
enum MontageStyle {
    static let ink = NSColor(srgbRed: 0.961, green: 0.969, blue: 0.992, alpha: 1)      // #F5F7FD
    static let muted = NSColor(srgbRed: 0.651, green: 0.694, blue: 0.784, alpha: 1)    // #A6B1C8
    static let window = NSColor(srgbRed: 0.067, green: 0.094, blue: 0.153, alpha: 1)   // #111827
    static let field = NSColor(srgbRed: 0.106, green: 0.141, blue: 0.224, alpha: 1)    // #1B2439
    static let accent = NSColor(srgbRed: 0.184, green: 0.329, blue: 0.965, alpha: 1)   // #2F54F6
    static let line = NSColor(srgbRed: 0.259, green: 0.306, blue: 0.4, alpha: 1)       // #424E66
    static let handle = NSColor(srgbRed: 1, green: 0.78, blue: 0.161, alpha: 1)        // #FFC729
}

/// Button of the editor and the thumbnail: primary (blue), secondary (field + border) or ghost.
/// Reacts to the first click even when its window is not active.
final class MontageButton: NSButton {
    enum Kind { case primary, secondary, ghost }
    private let kind: Kind
    private var label = ""
    private var symbol: String?

    init(_ title: String, symbol: String?, kind: Kind, target: AnyObject?, action: Selector?) {
        self.kind = kind
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .regularSquare
        wantsLayer = true
        layer?.cornerRadius = 9
        imagePosition = .imageLeading
        imageHugsTitle = true
        setContentHuggingPriority(.required, for: .horizontal)
        set(title: title, symbol: symbol)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func set(title: String, symbol: String?) {
        label = title
        self.symbol = symbol
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold)) }
        refresh()
        invalidateIntrinsicContentSize()
    }

    override var isEnabled: Bool { didSet { refresh() } }

    private func refresh() {
        switch kind {
        case .primary: layer?.backgroundColor = MontageStyle.accent.cgColor; layer?.borderWidth = 0
        case .secondary:
            layer?.backgroundColor = MontageStyle.field.cgColor
            layer?.borderWidth = 1
            layer?.borderColor = MontageStyle.line.withAlphaComponent(0.7).cgColor
        case .ghost: layer?.backgroundColor = NSColor.clear.cgColor; layer?.borderWidth = 0
        }
        contentTintColor = MontageStyle.ink
        attributedTitle = NSAttributedString(string: image == nil ? label : " " + label, attributes: [
            .foregroundColor: MontageStyle.ink,
            .font: NSFont.systemFont(ofSize: 13, weight: kind == .primary ? .semibold : .medium),
        ])
        alphaValue = isEnabled ? 1 : 0.45
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 26, height: 33)
    }

    override func mouseDown(with event: NSEvent) {
        layer?.opacity = 0.75
        super.mouseDown(with: event)
        layer?.opacity = 1
    }
}

/// Montage window, opened from the video card's "Modifier": background and
/// frame, zooms, camera scenes, shapes, cuts, speeds and captions, then export. Edits are saved
/// as they are made; the finished video is written on export, or when the window closes.
final class RecordingEditorController: NSObject, NSWindowDelegate {
    private static var open: [RecordingEditorController] = []

    private let model: MontageModel
    private var window: MontageWindow?

    private init(project: RecordingProject, onRendered: @escaping (URL, URL?) -> Void) {
        model = MontageModel(project: project)
        super.init()
        model.onRendered = onRendered
        model.onFailure = { [weak self] error, actions in self?.explainFailure(error, actions) }
        model.onIdle = { [weak self] in self?.releaseIfClosed() }
    }

    /// Opens the editor (one at a time). `rendered`: the finished video already matches the project.
    static func present(_ project: RecordingProject, rendered: Bool = false, onRendered: @escaping (URL, URL?) -> Void) {
        open.forEach { $0.window?.close() }
        // The window that just closed may have saved newer edits of the same recording
        let controller = RecordingEditorController(project: RecordingProject.reload(project), onRendered: onRendered)
        controller.model.setAlreadyRendered(rendered && FileManager.default.fileExists(atPath: project.outputPath))
        open.append(controller)
        controller.show()
    }

    private func show() {
        let window = MontageWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 880),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        window.title = model.project.outputURL.deletingPathExtension().lastPathComponent
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty unified toolbar gives a 52 pt title bar: the window buttons sit centered in the top bar
        window.toolbar = NSToolbar(identifier: "ParkerMontage")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = MontageStyle.window
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 1020, height: 680)
        window.delegate = self
        window.onKey = { [weak self] key in self?.handle(key) ?? false }
        if let screen = NSScreen.main {
            let v = screen.visibleFrame
            window.setContentSize(NSSize(width: min(1320, v.width - 40), height: min(880, v.height - 40)))
        }
        window.contentView = MontageHost(rootView: MontageView(model: model, actions: actions))
        window.center()
        self.window = window
        SpaceSafeFocus.present(window, firstResponder: nil)
        if #available(macOS 14.0, *) { NSApp.activate() }
        window.makeFirstResponder(nil)
        Task { await model.load() }
    }

    // MARK: - Keyboard

    private func handle(_ key: MontageWindow.Key) -> Bool {
        if model.cropping {
            guard key == .escape || key == .enter else { return false }
            model.cropping = false
            model.refreshNow()
            return true
        }
        switch key {
        case .space: model.togglePlay()
        case .delete: model.deleteSelection()
        case .undo: model.undo()
        case .redo: model.redo()
        case .cut: model.split()
        case .copy: copyVideo()
        case .save: saveAs()
        case .marker: model.toggleMarker()
        case .left: model.step(-1)
        case .right: model.step(1)
        case .escape: model.selection = .none
        case .enter: return false
        }
        return true
    }

    // MARK: - Actions

    private var actions: MontageActions {
        MontageActions(
            copy: { [weak self] in self?.copyVideo() },
            saveAs: { [weak self] in self?.saveAs() },
            gif: { [weak self] in self?.exportGIF() },
            share: { [weak self] in self?.share() },
            finder: { [weak self] in
                self?.model.whenReady { if let url = self?.model.project.outputURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
            },
            delete: { [weak self] in self?.deleteVideo() },
            savePreset: { [weak self] in self?.savePreset() },
            rename: { [weak self] raw in
                let name = self?.model.rename(raw) ?? raw
                self?.window?.title = name
                return name
            })
    }

    private func copyVideo() {
        model.whenReady { [model] in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([model.project.outputURL as NSURL])
            Toast.show(message: "Vidéo copiée")
        }
    }

    private func saveAs() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = model.project.outputURL.lastPathComponent
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [model] response in
            guard response == .OK, let dest = panel.url else { return }
            model.whenReady {
                let source = model.project.outputURL
                guard dest.standardizedFileURL != source.standardizedFileURL else { return Toast.show(message: "Vidéo enregistrée") }
                do {
                    if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                    try FileManager.default.copyItem(at: source, to: dest)
                    Toast.show(message: "Vidéo enregistrée")
                } catch {
                    Toast.show(message: "Impossible d'enregistrer la vidéo : \(RecordingProblem.explain(error))", style: .error, duration: 6)
                }
            }
        }
    }

    private func exportGIF() {
        model.whenReady { [model] in
            Toast.showActivity(message: "Conversion en GIF…", state: .working)
            GIFExporter.exportToGIF(videoURL: model.project.outputURL, maxWidth: Defaults.shared.gifMaxWidth,
                                    fps: Defaults.shared.gifFrameRate) { result in
                switch result {
                case .success(let url):
                    Defaults.shared.addRecentCapture(url)
                    Toast.show(message: "GIF enregistré : \(url.lastPathComponent)")
                case .failure(let error):
                    Toast.show(message: "Échec de l'export GIF : \(RecordingProblem.explain(error))", style: .error, duration: 6)
                }
            }
        }
    }

    private func share() {
        model.whenReady { [weak self] in
            guard let self, let view = self.window?.contentView else { return }
            let corner = NSRect(x: view.bounds.maxX - 110, y: view.isFlipped ? 10 : view.bounds.maxY - 42, width: 96, height: 32)
            NSSharingServicePicker(items: [self.model.project.outputURL]).show(relativeTo: corner, of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
        }
    }

    private func savePreset() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Nom du préréglage"
        alert.informativeText = "Garde le fond, les marges, la caméra et les textes pour tes prochaines vidéos."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Démo produit"
        alert.accessoryView = field
        alert.addButton(withTitle: "Enregistrer")
        alert.addButton(withTitle: "Annuler")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [model] response in
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, !name.isEmpty else { return }
            model.savePreset(named: name)
            Toast.show(message: "Préréglage enregistré")
        }
    }

    private func deleteVideo() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Mettre cette vidéo à la corbeille ?"
        alert.informativeText = "La vidéo et son montage seront dans la corbeille du Mac, tu pourras encore les récupérer."
        alert.addButton(withTitle: "Mettre à la corbeille")
        alert.addButton(withTitle: "Annuler")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let output = self.model.project.outputURL, folder = self.model.project.folder
            self.model.cancelExport()
            self.deleted = true
            self.window?.close()
            let fm = FileManager.default
            do {
                if fm.fileExists(atPath: output.path) { try fm.trashItem(at: output, resultingItemURL: nil) }
                try fm.trashItem(at: folder, resultingItemURL: nil)
                Defaults.shared.removeRecentCapture(output)
                Toast.show(message: "Vidéo mise à la corbeille")
            } catch {
                Toast.show(message: "Impossible de supprimer la vidéo : \(RecordingProblem.explain(error))", style: .error, duration: 6)
            }
        }
    }

    /// Says why the video could not be prepared and offers a way out, instead of a silent failure.
    private func explainFailure(_ error: Error, _ actions: [() -> Void]) {
        let reason = RecordingProblem.explain(error)
        guard let window, window.isVisible else {
            Toast.show(message: "Préparation de la vidéo impossible : \(reason)", style: .error, duration: 6)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "La vidéo n'a pas pu être préparée"
        alert.informativeText = "Raison : \(reason).\n\nTu peux réessayer, ou utiliser la vidéo telle qu'elle a été enregistrée (sans le montage ni la caméra)."
        alert.addButton(withTitle: "Réessayer")
        alert.addButton(withTitle: "Utiliser la vidéo d'origine")
        alert.addButton(withTitle: "Fermer")
        alert.beginSheetModal(for: window) { [model] response in
            if response == .alertFirstButtonReturn { model.retry(actions) }
            if response == .alertSecondButtonReturn { model.useOriginal(actions) }
        }
    }

    // MARK: - Window

    private var deleted = false

    func windowWillClose(_ notification: Notification) {
        window = nil
        if deleted {
            model.discard()
        } else {
            model.close()
            // The finished video is brought up to date in the background
            if !model.isRendered && !(model.isRendering && model.renderIsCurrent) { model.startRender() }
        }
        releaseIfClosed()
    }

    /// The controller stays alive after its window closes until the video is written.
    private func releaseIfClosed() {
        guard window == nil, !model.isRendering else { return }
        Self.open.removeAll { $0 === self }
    }

    static func format(_ seconds: Double) -> String { MontageFormat.time(seconds) }
}

/// Reacts to the first click even when the window is not active yet.
final class MontageHost: NSHostingView<MontageView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
}

final class MontageWindow: NSWindow {
    enum Key { case space, delete, undo, redo, cut, copy, save, marker, left, right, escape, enter }
    var onKey: ((Key) -> Bool)?

    /// Shortcuts, except while a text is being typed (the text field handles them then).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !(firstResponder is NSText) else { return super.performKeyEquivalent(with: event) }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if mods == [.command, .shift], key == "z" { return onKey?(.redo) ?? false }
        if mods == .command {
            switch key {
            case "z": return onKey?(.undo) ?? false
            case "b": return onKey?(.cut) ?? false
            case "c": return onKey?(.copy) ?? false
            case "s": return onKey?(.save) ?? false
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    // Before the views: a focused button would otherwise take the space bar
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !(firstResponder is NSText), attachedSheet == nil,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            let keys: [UInt16: Key] = [49: .space, 51: .delete, 117: .delete, 123: .left, 124: .right, 53: .escape, 36: .enter]
            if let key = keys[event.keyCode] ?? (event.charactersIgnoringModifiers?.lowercased() == "m" ? .marker : nil), onKey?(key) == true { return }
        }
        // A click outside a text field ends the typing
        if event.type == .leftMouseDown, firstResponder is NSText,
           let hit = contentView?.hitTest(event.locationInWindow), !(hit is NSText), !(hit is NSTextField) {
            makeFirstResponder(nil)
        }
        super.sendEvent(event)
    }
}
