import Cocoa
import SwiftUI

/// Commands that need the window (menus, panels, alerts), given by the controller.
struct MontageActions {
    var copy: () -> Void = {}
    var saveAs: () -> Void = {}
    var gif: () -> Void = {}
    var share: () -> Void = {}
    var finder: () -> Void = {}
    var delete: () -> Void = {}
    var savePreset: () -> Void = {}
    var rename: (String) -> String = { $0 }
}

struct MontageView: View {
    @ObservedObject var model: MontageModel
    let actions: MontageActions
    @State private var name = ""
    @FocusState private var naming: Bool

    var body: some View {
        VStack(spacing: 0) {
            topBar
            HStack(spacing: 10) {
                VStack(spacing: 0) {
                    canvasBar
                    preview
                    MontageTransport(model: model, playhead: model.playhead)
                }
                .montageCard()
                MontageInspector(model: model).frame(width: 340).montageCard()
            }
            .padding(.horizontal, 10)
            VStack(spacing: 0) {
                timelineBar
                MontageTimeline(model: model).frame(height: MontageTimelineView.height(for: model))
            }
            .padding(.bottom, 8)
            .montageCard()
            .padding(10)
        }
        .background(Color(nsColor: MontageStyle.window))
        .environment(\.colorScheme, .dark)
        .onAppear { name = model.project.outputURL.deletingPathExtension().lastPathComponent }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            // The hidden text gives the field the width of the name
            Text(name.isEmpty ? "Nom de la vidéo" : name).font(.system(size: 13, weight: .semibold)).lineLimit(1).opacity(0)
                .padding(.trailing, 8).frame(minWidth: 60, maxWidth: 320, alignment: .leading).fixedSize(horizontal: name.count < 45, vertical: true)
                .overlay {
                    TextField("Nom de la vidéo", text: $name)
                        .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(SettingsColor.ink).focused($naming)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(naming ? SettingsColor.control : .clear))
                .onSubmit { naming = false }
                .onChange(of: naming) { _, on in if !on { name = actions.rename(name) } }
                .help("Nom de la vidéo")
            icon("folder", "Afficher dans le Finder", actions.finder)
            icon("trash", "Mettre la vidéo à la corbeille", actions.delete)
            Spacer()
            icon("arrow.uturn.backward", "Annuler (⌘Z)") { model.undo() }.disabled(!model.canUndo)
            icon("arrow.uturn.forward", "Rétablir (⇧⌘Z)") { model.redo() }.disabled(!model.canRedo)
            presets
            quality
            export
        }
        .padding(.leading, 84).padding(.trailing, 12).frame(height: 52)
    }

    private func icon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(MontageActionStyle(kind: .quiet)).help(help).accessibilityLabel(help)
    }

    private func menuLabel(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(SettingsColor.muted)
        }
    }

    private var presets: some View {
        Menu {
            Button("Aucun habillage") { model.apply(VideoStyle()) }
            Button("Parker") { model.apply(Self.parker) }
            Button("Réseaux sociaux (vertical)") { var s = Self.parker; s.aspect = .vertical; s.background = .animated; model.apply(s) }
            if !model.presets.isEmpty {
                Divider()
                ForEach(model.presets) { p in Button(p.name) { model.apply(p.style) } }
                Menu("Supprimer un préréglage") { ForEach(model.presets) { p in Button(p.name) { model.deletePreset(p.id) } } }
            }
            Divider()
            Button("Enregistrer le style actuel…", action: actions.savePreset)
        } label: { menuLabel("Préréglages", "wand.and.stars") }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle(kind: .quiet)).fixedSize()
    }

    static var parker: VideoStyle {
        var s = VideoStyle()
        s.background = .wallpaper
        s.padding = 0.35
        s.rounding = 0.3
        s.shadow = 0.6
        s.cameraShape = .squircle
        s.clickRipple = true
        return s
    }

    private var quality: some View {
        let source = Int(min(model.scene.canvasSize.width, model.scene.canvasSize.height))
        return Menu {
            ForEach([("Full HD (1080p)", 1080), ("QHD (1440p)", 1440), ("Maximum (4K)", 0)], id: \.1) { title, value in
                Toggle(title, isOn: Binding(get: { model.project.effectiveExportHeight == value }, set: { _ in model.change { $0.exportMaxHeight = value } }))
            }
        } label: {
            let limit = model.project.effectiveExportHeight
            menuLabel("\(limit > 0 ? min(limit, source) : source)p", "film")
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle()).fixedSize().help("Taille de la vidéo exportée")
    }

    @ViewBuilder private var export: some View {
        if let p = model.exportProgress {
            HStack(spacing: 8) {
                ProgressView(value: p).progressViewStyle(.linear).tint(SettingsColor.accent).frame(width: 90)
                Text("Export \(Int(p * 100)) %").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(SettingsColor.ink)
                icon("xmark", "Arrêter l'export") { model.cancelExport() }
            }
        } else {
            Menu {
                Button("Copier la vidéo", systemImage: "doc.on.doc", action: actions.copy)
                Button("Enregistrer sous… (MP4)", systemImage: "film", action: actions.saveAs)
                Button("Exporter en GIF", systemImage: "photo.stack", action: actions.gif)
                Button("Partager…", systemImage: "square.and.arrow.up", action: actions.share)
                Button("Afficher dans le Finder", systemImage: "folder", action: actions.finder)
            } label: { HStack(spacing: 6) { Image(systemName: "square.and.arrow.up"); Text("Exporter") } }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle(kind: .primary)).fixedSize()
            .disabled(!model.loaded)
        }
    }

    // MARK: Over the video

    private var canvasBar: some View {
        HStack(spacing: 4) {
            if model.cropping {
                Text("Déplace le cadre et ses points").font(.system(size: 12)).foregroundStyle(SettingsColor.muted).padding(.leading, 6)
                Spacer()
                Button("Tout l'écran") { model.changeEdit { $0.crop = CropRect() } }.buttonStyle(MontageActionStyle())
                Button("Terminé") { setCropping(false) }.buttonStyle(MontageActionStyle(kind: .primary))
            } else {
                Menu {
                    ForEach(CanvasAspect.allCases, id: \.self) { a in
                        Toggle(a.title, isOn: Binding(get: { model.style.aspect == a }, set: { _ in model.changeEdit { $0.style.aspect = a } }))
                    }
                } label: { menuLabel(model.style.aspect.short, "aspectratio") }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle(kind: .quiet)).fixedSize().help("Format de la vidéo")
                Button { setCropping(true) } label: { Label("Recadrer", systemImage: "crop") }.buttonStyle(MontageActionStyle(kind: .quiet))
                Menu {
                    ForEach(FrameKind.allCases, id: \.self) { f in
                        Toggle(f == .none ? "Aucun" : f == .window ? "Fenêtre Mac" : "Navigateur",
                               isOn: Binding(get: { model.style.frame == f }, set: { _ in model.changeEdit { $0.style.frame = f } }))
                    }
                } label: { menuLabel("Cadre", "macwindow") }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle(kind: .quiet)).fixedSize()
                Menu {
                    ForEach(ShapeKind.allCases, id: \.self) { k in Button(k.title, systemImage: k.symbol) { model.addShape(k) } }
                } label: { menuLabel("Formes", "square.on.circle") }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle(kind: .quiet)).fixedSize()
                Spacer()
                Menu {
                    ForEach([(1, "Pleine"), (2, "Moitié"), (4, "Quart")], id: \.0) { value, title in
                        Toggle(title, isOn: Binding(get: { model.previewQuality == value }, set: { _ in model.previewQuality = value; model.refreshNow() }))
                    }
                } label: { menuLabel("Aperçu : " + (model.previewQuality == 1 ? "pleine" : model.previewQuality == 2 ? "moitié" : "quart"), "eye") }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle(kind: .quiet)).fixedSize()
                .help("Définition de l'aperçu seulement. Baisse-la si la lecture saccade, l'export ne change pas.")
            }
        }
        .disabled(!model.loaded)
        .padding(.horizontal, 8).frame(height: 46)
    }

    private func setCropping(_ on: Bool) {
        model.player.pause()
        model.selection = .none
        model.cropping = on
        model.refreshNow()
    }

    private var preview: some View {
        ZStack {
            MontagePreview(model: model).padding(.horizontal, 14)
            if let error = model.loadError {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 22)).foregroundStyle(SettingsColor.muted)
                    Text("Impossible d'ouvrir la vidéo").font(.system(size: 14, weight: .semibold)).foregroundStyle(SettingsColor.ink)
                    MontageNote("Raison : \(error).")
                }
            } else if !model.loaded {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Timeline bar

    private var timelineBar: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Zoom", systemImage: "plus.magnifyingglass") { model.addZoom() }
                Button("Zooms depuis les clics", systemImage: "wand.and.stars") { model.zoomOnClicks() }.disabled(model.input?.clicks.isEmpty ?? true)
                Button("Scène", systemImage: "person.crop.rectangle") { model.addScene() }.disabled(!model.hasCamera)
                Menu("Forme") { ForEach(ShapeKind.allCases, id: \.self) { k in Button(k.title, systemImage: k.symbol) { model.addShape(k) } } }
                Button("Sous-titres…", systemImage: "captions.bubble") { model.selection = .none; model.tab = .transcription }
            } label: { HStack(spacing: 6) { Image(systemName: "plus"); Text("Ajouter") } }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle()).fixedSize()
            MontageCutButtons(model: model, playhead: model.playhead)
            Spacer()
            Button { model.timelineZoom = max(1, model.timelineZoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(MontageActionStyle(kind: .quiet)).help("Dézoomer la timeline").accessibilityLabel("Dézoomer la timeline")
            Slider(value: Binding(get: { log2(model.timelineZoom) }, set: { model.timelineZoom = pow(2, $0) }), in: 0...log2(20.0))
                .controlSize(.mini).frame(width: 110).tint(SettingsColor.accent).accessibilityLabel("Zoom de la timeline")
            Button { model.timelineZoom = min(20, model.timelineZoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(MontageActionStyle(kind: .quiet)).help("Zoomer la timeline (⌘ + molette)").accessibilityLabel("Zoomer la timeline")
        }
        .disabled(!model.loaded || model.cropping)
        .padding(.horizontal, 10).frame(height: 44)
    }
}

/// Buttons that depend on the playhead, apart so that the whole window is not redrawn while playing.
private struct MontageCutButtons: View {
    @ObservedObject var model: MontageModel
    @ObservedObject var playhead: Playhead
    var body: some View {
        Button { model.split() } label: { Label("Couper", systemImage: "scissors") }
            .buttonStyle(MontageActionStyle()).disabled(!model.canSplit).help("Couper à la tête de lecture (⌘B)")
        let marked = model.edit.markers.contains { abs($0 - playhead.time) < 0.1 }
        Button { model.toggleMarker() } label: { Label(marked ? "Retirer le repère" : "Repère", systemImage: marked ? "flag.slash" : "flag") }
            .buttonStyle(MontageActionStyle()).help("Poser ou retirer un repère (M)")
        if case .clip(let i) = model.selection, model.segments.count > 1, model.segments.indices.contains(i) {
            let removed = model.segments[i].removed
            Button { model.toggleRemoved(i) } label: { Label(removed ? "Remettre" : "Retirer", systemImage: removed ? "arrow.uturn.backward" : "trash") }
                .buttonStyle(MontageActionStyle()).help("⌫")
        }
    }
}

private struct MontageTransport: View {
    @ObservedObject var model: MontageModel
    @ObservedObject var playhead: Playhead
    var body: some View {
        ZStack {
            HStack {
                Text("\(MontageFormat.time(model.finalTime(playhead.time))) \(Text("/ \(MontageFormat.time(model.finalDuration))").foregroundColor(SettingsColor.muted))")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(SettingsColor.ink)
                Spacer()
                Menu {
                    ForEach([0.5, 1, 1.5, 2], id: \.self) { r in
                        Toggle(MontageFormat.speed(r), isOn: Binding(get: { model.playbackRate == r }, set: { _ in model.setPlaybackRate(r) }))
                    }
                } label: { Text(MontageFormat.speed(model.playbackRate)) }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MontageActionStyle(kind: .quiet)).fixedSize()
                .help("Vitesse de lecture dans l'éditeur (la vidéo ne change pas)")
            }
            HStack(spacing: 14) {
                button("backward.end.fill", "Point précédent") { model.jump(-1) }
                Button { model.togglePlay() } label: {
                    Image(systemName: playhead.playing ? "pause.fill" : "play.fill").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(nsColor: MontageStyle.window)).frame(width: 36, height: 36).background(Circle().fill(SettingsColor.ink))
                }
                .buttonStyle(.plain).help("Lecture (Espace)").accessibilityLabel(playhead.playing ? "Pause" : "Lecture")
                button("forward.end.fill", "Point suivant") { model.jump(1) }
            }
        }
        .disabled(!model.loaded || model.cropping)
        .padding(.horizontal, 16).frame(height: 54)
    }
    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(SettingsColor.muted).frame(width: 30, height: 30).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

extension CanvasAspect {
    var short: String {
        switch self {
        case .auto: return "Auto"
        case .wide: return "16:9"
        case .vertical: return "9:16"
        case .square: return "1:1"
        case .classic: return "4:3"
        case .portrait: return "4:5"
        }
    }
    var title: String {
        switch self {
        case .auto: return "Auto (comme l'enregistrement)"
        case .wide: return "16:9 · YouTube, présentation"
        case .vertical: return "9:16 · Story, Reel, TikTok"
        case .square: return "1:1 · Carré"
        case .classic: return "4:3"
        case .portrait: return "4:5 · Post LinkedIn, Instagram"
        }
    }
}

private extension View {
    func montageCard() -> some View {
        clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(SettingsColor.groupFill))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(SettingsColor.groupStroke, lineWidth: 1))
    }
}
