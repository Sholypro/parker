import Cocoa
import SwiftUI

// Building blocks of the montage window (SwiftUI, Parker's navy and blue).

struct MontageSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var format: (Double) -> String = { "\(Int(($0 * 100).rounded())) %" }
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(SettingsColor.ink)
                .frame(width: 104, alignment: .leading).lineLimit(1)
            GeometryReader { g in
                let f = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
                let w = g.size.width - 14
                ZStack(alignment: .leading) {
                    Capsule().fill(SettingsColor.line.opacity(0.7)).frame(height: 4)
                    Capsule().fill(SettingsColor.accent).frame(width: 7 + w * f, height: 4)
                    Circle().fill(SettingsColor.ink).frame(width: 14, height: 14).offset(x: w * f)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    let k = min(max(Double((d.location.x - 7) / max(w, 1)), 0), 1)
                    value = range.lowerBound + k * (range.upperBound - range.lowerBound)
                })
            }
            .frame(height: 20)
            Text(format(value)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                .foregroundStyle(SettingsColor.muted).frame(width: 44, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { d in
            let step = (range.upperBound - range.lowerBound) / 20
            value = min(max(value + (d == .increment ? step : -step), range.lowerBound), range.upperBound)
        }
    }
}

struct MontageToggle: View {
    let title: String
    var help: String?
    @Binding var isOn: Bool
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(SettingsColor.ink)
                if let help { MontageNote(help) }
            }
            Spacer(minLength: 12)
            Button { isOn.toggle() } label: {
                Capsule().fill(isOn ? SettingsColor.accent : SettingsColor.line).frame(width: 34, height: 20)
                    .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(SettingsColor.ink).padding(3) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isOn ? "Activé" : "Désactivé")
        }
    }
}

struct MontageNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(SettingsColor.muted).fixedSize(horizontal: false, vertical: true)
    }
}

struct MontageHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(SettingsColor.muted) }
}

struct MontageLine: View { var body: some View { Rectangle().fill(SettingsColor.groupStroke).frame(height: 1) } }

/// Choices side by side, the chosen one in blue.
struct MontageChoices<T: Hashable>: View {
    let options: [(T, String, String?)]      // value, title, symbol
    let selected: T
    var columns = 2
    let pick: (T) -> Void
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(options.indices, id: \.self) { i in
                let (value, title, symbol) = options[i]
                Button { pick(value) } label: {
                    HStack(spacing: 6) {
                        if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .medium)) }
                        if !title.isEmpty { Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85) }
                    }
                    .foregroundStyle(value == selected ? SettingsColor.ink : SettingsColor.muted)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(value == selected ? SettingsColor.navSelectedFill : SettingsColor.control))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(value == selected ? SettingsColor.accent : .clear, lineWidth: 1.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == selected ? .isSelected : [])
            }
        }
    }
}

struct MontageActionStyle: ButtonStyle {
    enum Kind { case primary, normal, quiet }
    var kind: Kind = .normal
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: kind == .primary ? .semibold : .medium)).lineLimit(1)
            .foregroundStyle(SettingsColor.ink)
            .padding(.horizontal, 11).frame(minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(kind == .primary ? SettingsColor.accent : (kind == .normal ? SettingsColor.control : .clear)))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

struct MontageColor: View {
    let title: String
    @Binding var color: RGB
    var body: some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(SettingsColor.ink)
            Spacer()
            ColorPicker("", selection: Binding(get: { Color(nsColor: color.nsColor) }, set: { color = RGB(NSColor($0)) }), supportsOpacity: false)
                .labelsHidden()
        }
    }
}

extension RGB { var swiftUI: Color { Color(nsColor: nsColor) } }

// MARK: - Right panel

struct MontageInspector: View {
    @ObservedObject var model: MontageModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(MontageTab.allCases, id: \.self) { tab in
                    let on = model.tab == tab
                    Button { model.tab = tab; model.selection = .none } label: {
                        Text(tab == .style ? "Style" : tab == .transcription ? "Transcription" : "Clips")
                            .font(.system(size: 12, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? SettingsColor.ink : SettingsColor.muted)
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? SettingsColor.accent : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SettingsColor.control))
            .padding(12)

            if hasSegmentPanel {
                scrolling { MontageSegmentPanel(model: model) }
            } else {
                switch model.tab {
                case .style:
                    styleTabs
                    MontageLine()
                    scrolling { MontageStylePanel(model: model) }
                case .transcription: MontageTranscriptPanel(model: model)
                case .clips: scrolling { MontageClipsPanel(model: model) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var hasSegmentPanel: Bool {
        switch model.selection {
        case .none: return false
        case .caption: return model.tab != .transcription
        case .clip: return model.tab != .clips
        default: return true
        }
    }

    private func scrolling<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16, content: content).padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var styleTabs: some View {
        HStack(spacing: 4) {
            ForEach(StyleTab.allCases, id: \.self) { tab in
                let on = model.styleTab == tab
                Button { model.styleTab = tab } label: {
                    Image(systemName: tab.symbol).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(on ? SettingsColor.navSelectedText : SettingsColor.muted)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? SettingsColor.navSelectedFill : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(tab.title).accessibilityLabel(tab.title)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}

extension StyleTab {
    var symbol: String {
        switch self {
        case .background: return "photo"
        case .camera: return "video"
        case .sound: return "speaker.wave.2"
        case .cursor: return "cursorarrow"
        case .keyboard: return "keyboard"
        case .captions: return "captions.bubble"
        }
    }
    var title: String {
        switch self {
        case .background: return "Fond et écran"
        case .camera: return "Caméra"
        case .sound: return "Son"
        case .cursor: return "Souris"
        case .keyboard: return "Raccourcis clavier"
        case .captions: return "Sous-titres"
        }
    }
}

// MARK: - Style

struct MontageStylePanel: View {
    @ObservedObject var model: MontageModel

    var body: some View {
        switch model.styleTab {
        case .background: background
        case .camera: camera
        case .sound: sound
        case .cursor: cursor
        case .keyboard: keyboard
        case .captions: captions
        }
    }

    @ViewBuilder private var background: some View {
        let style = model.style
        MontageHeading("Arrière-plan")
        MontageChoices(options: [(BackgroundKind.none, "Aucun", nil), (.wallpaper, "Parker", nil), (.gradient, "Dégradé", nil), (.color, "Couleur", nil),
                                 (.animated, "Animé", nil), (.image, "Image", nil), (.desktop, "Bureau", nil)],
                       selected: style.background, columns: 4) { model.setBackground($0) }
        switch style.background {
        case .none, .desktop: EmptyView()
        case .wallpaper: swatches(selected: style.wallpaper) { i in model.changeEdit { $0.style.wallpaper = i } }
        case .animated: swatches(selected: style.animated) { i in model.changeEdit { $0.style.animated = i } }
        case .color:
            HStack(spacing: 8) {
                ForEach([0x2F54F6, 0x111827, 0xFFC729, 0xF5F7FD, 0x22A676, 0xFF5C8A, 0x8B5CF6] as [UInt32], id: \.self) { hex in
                    let c = RGB(hex: hex)
                    Button { model.changeEdit { $0.style.color = c } } label: {
                        Circle().fill(c.swiftUI).frame(width: 26, height: 26)
                            .overlay(Circle().stroke(style.color == c ? SettingsColor.ink : SettingsColor.groupStroke, lineWidth: style.color == c ? 2 : 1))
                    }.buttonStyle(.plain).accessibilityLabel("Couleur \(String(hex, radix: 16))")
                }
            }
            MontageColor(title: "Autre couleur", color: model.bind(\.color))
        case .gradient:
            grid(count: SceneRenderer.gradients.count, selected: SceneRenderer.gradients.firstIndex { $0.0 == style.gradientA && $0.1 == style.gradientB }) { i in
                let g = SceneRenderer.gradients[i]
                LinearGradient(colors: [g.0.swiftUI, g.1.swiftUI], startPoint: .topLeading, endPoint: .bottomTrailing)
            } pick: { i in
                let g = SceneRenderer.gradients[i]
                model.changeEdit { $0.style.gradientA = g.0; $0.style.gradientB = g.1 }
            }
            MontageColor(title: "Première couleur", color: model.bind(\.gradientA))
            MontageColor(title: "Deuxième couleur", color: model.bind(\.gradientB))
            MontageSlider(title: "Angle", value: model.bind(\.gradientAngle), range: 0...360) { "\(Int($0))°" }
        case .image:
            Button("Choisir une autre image…") { model.chooseBackgroundImage() }.buttonStyle(MontageActionStyle())
        }
        if style.background == .image || style.background == .desktop {
            MontageSlider(title: "Flou du fond", value: model.bind(\.backgroundBlur))
        }

        MontageLine()
        MontageHeading("Écran")
        MontageSlider(title: "Marge", value: model.bind(\.padding))
        MontageSlider(title: "Coins arrondis", value: model.bind(\.rounding))
        MontageChoices(options: [(true, "Squircle", nil), (false, "Rond", nil)], selected: style.squircle) { v in model.changeEdit { $0.style.squircle = v } }
        MontageSlider(title: "Ombre", value: model.bind(\.shadow))
        MontageSlider(title: "Flou de mouvement", value: model.bind(\.motionBlur))
        MontageLine()
        MontageToggle(title: "Bordure", isOn: model.bind(\.border))
        if style.border {
            MontageSlider(title: "Épaisseur", value: model.bind(\.borderWidth))
            MontageColor(title: "Couleur", color: model.bind(\.borderColor))
        }
        MontageLine()
        MontageToggle(title: "Encoche du MacBook", help: "Dessine l'encoche en haut de l'écran.", isOn: model.bind(\.notch))
    }

    private func swatches(selected: Int, pick: @escaping (Int) -> Void) -> some View {
        grid(count: SceneRenderer.wallpapers.count, selected: selected) { i in
            let p = SceneRenderer.wallpapers[i]
            ZStack {
                p.base.swiftUI
                ForEach(p.blobs.indices, id: \.self) { b in
                    let blob = p.blobs[b]
                    RadialGradient(colors: [blob.0.swiftUI, blob.0.swiftUI.opacity(0)], center: UnitPoint(x: blob.1, y: blob.2), startRadius: 0, endRadius: 80 * blob.3)
                }
            }
        } pick: { pick($0) }
    }

    private func grid<V: View>(count: Int, selected: Int?, @ViewBuilder _ tile: @escaping (Int) -> V, pick: @escaping (Int) -> Void) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(0..<count, id: \.self) { i in
                Button { pick(i) } label: {
                    tile(i).frame(height: 46).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(selected == i ? SettingsColor.ink : SettingsColor.groupStroke, lineWidth: selected == i ? 2 : 1))
                }
                .buttonStyle(.plain).accessibilityLabel("Fond \(i + 1)")
            }
        }
    }

    @ViewBuilder private var camera: some View {
        if model.hasCamera {
            MontageToggle(title: "Afficher la caméra", isOn: Binding(get: { model.project.layout.visible }, set: { v in model.change { $0.layout.visible = v } }))
            if model.project.layout.visible {
                MontageHeading("Forme")
                MontageChoices(options: [(CameraShape.circle, "Rond", "circle"), (.squircle, "Squircle", "app"), (.rounded, "Carré", "square")],
                               selected: model.style.cameraShape, columns: 3) { v in model.changeEdit { $0.style.cameraShape = v } }
                MontageSlider(title: "Taille", value: Binding(get: { model.project.layout.size }, set: { v in model.change("size") { $0.layout.size = v } }),
                              range: CameraLayout.minSize...CameraLayout.maxSize)
                MontageHeading("Position")
                MontageChoices(options: [("0.12 0.18", "", "arrow.up.left"), ("0.88 0.18", "", "arrow.up.right"),
                                         ("0.12 0.82", "", "arrow.down.left"), ("0.88 0.82", "", "arrow.down.right")],
                               selected: "", columns: 4) { v in
                    let p = v.split(separator: " ").compactMap { Double($0) }
                    model.change { $0.layout.centerX = p[0]; $0.layout.centerY = p[1] }
                }
                MontageNote("Tu peux aussi déplacer et redimensionner la bulle directement sur la vidéo.")
                MontageLine()
                MontageToggle(title: "Contour blanc", isOn: model.bind(\.cameraRing))
                MontageSlider(title: "Ombre", value: model.bind(\.cameraShadow))
                MontageToggle(title: "Réduire pendant les zooms", isOn: model.bind(\.cameraShrinkOnZoom))
            }
            MontageToggle(title: "Effet miroir", isOn: model.bind(\.cameraMirror))
        } else {
            MontageNote(model.cameraMissing ? "La vidéo de la caméra est introuvable ou illisible."
                        : "Cette vidéo a été enregistrée sans caméra. Active la caméra dans la barre d'enregistrement pour la prochaine.")
        }
    }

    @ViewBuilder private var sound: some View {
        if model.hasSound {
            MontageToggle(title: "Couper le son", isOn: Binding(get: { model.style.muted }, set: { v in model.changeEdit { $0.style.muted = v }; model.updateSound() }))
            if !model.style.muted {
                MontageSlider(title: "Volume", value: Binding(get: { model.style.volume }, set: { v in model.changeEdit("volume") { $0.style.volume = v }; model.updateSound() }))
            }
        } else {
            MontageNote("Cette vidéo n'a pas de son. Le micro et le son du Mac s'activent dans la barre d'enregistrement.")
        }
    }

    @ViewBuilder private var cursor: some View {
        if model.input == nil {
            MontageNote("Cette vidéo date d'avant le suivi de la souris. Les effets marcheront sur les prochains enregistrements.")
        }
        Group {
            MontageToggle(title: "Montrer les clics", help: "Une onde à chaque clic.", isOn: model.bind(\.clickRipple))
            MontageToggle(title: "Halo autour du curseur", isOn: model.bind(\.cursorHalo))
            MontageColor(title: "Couleur", color: model.bind(\.cursorColor))
            MontageLine()
            MontageHeading("Zooms")
            Button { model.zoomOnClicks() } label: { Label("Créer les zooms depuis les clics", systemImage: "wand.and.stars") }
                .buttonStyle(MontageActionStyle())
            MontageNote("Remplace les zooms de la timeline par un zoom à chaque série de clics.")
        }
        .disabled(model.input == nil)
        .opacity(model.input == nil ? 0.45 : 1)
    }

    @State private var recordsShortcuts = InputRecorder.recordsShortcuts
    @ViewBuilder private var keyboard: some View {
        let keys = model.input?.keys.count ?? 0
        MontageToggle(title: "Afficher les raccourcis", help: keys > 0 ? "\(keys) raccourci\(keys > 1 ? "s" : "") dans cette vidéo."
                      : "Aucun raccourci enregistré dans cette vidéo.", isOn: model.bind(\.showKeys))
            .disabled(keys == 0).opacity(keys == 0 ? 0.5 : 1)
        if model.style.showKeys { MontageSlider(title: "Taille", value: model.bind(\.keysSize)) }
        MontageLine()
        MontageToggle(title: "Enregistrer les raccourcis", help: "Pour les prochaines vidéos. Seules les combinaisons avec ⌘ ou ⌃ sont gardées, sur ton Mac. Le texte que tu tapes n'est jamais lu.",
                      isOn: Binding(get: { recordsShortcuts }, set: { v in
                          recordsShortcuts = v
                          InputRecorder.recordsShortcuts = v
                          if v, !AXIsProcessTrusted() {
                              Toast.show(message: "Autorise Parker dans Réglages Système > Confidentialité > Accessibilité", style: .info, duration: 6)
                          }
                      }))
    }

    @ViewBuilder private var captions: some View {
        if model.edit.captions.isEmpty {
            MontageNote("Les sous-titres viennent de la transcription de la vidéo.")
            Button("Ouvrir la transcription") { model.tab = .transcription }.buttonStyle(MontageActionStyle())
        } else {
            MontageToggle(title: "Afficher les sous-titres", isOn: model.bind(\.showCaptions))
            if model.style.showCaptions {
                MontageSlider(title: "Taille", value: model.bind(\.captionSize))
                MontageChoices(options: [(false, "En bas", nil), (true, "En haut", nil)], selected: model.style.captionTop) { v in model.changeEdit { $0.style.captionTop = v } }
                MontageToggle(title: "Fond derrière le texte", isOn: model.bind(\.captionBox))
                MontageColor(title: "Couleur du texte", color: model.bind(\.captionColor))
            }
        }
    }
}

// MARK: - Selected segment

struct MontageSegmentPanel: View {
    @ObservedObject var model: MontageModel

    var body: some View {
        HStack {
            Button { model.selection = .none } label: { Label("Terminé", systemImage: "checkmark") }.buttonStyle(MontageActionStyle(kind: .quiet))
            Spacer()
            if case .clip = model.selection {} else {
                Button { model.deleteSelection() } label: { Label("Supprimer", systemImage: "trash") }.buttonStyle(MontageActionStyle(kind: .quiet))
            }
        }
        .padding(.horizontal, -10)
        switch model.selection {
        case .none: EmptyView()
        case .clip(let i): MontageClipCard(model: model, index: i)
        case .zoom(let id): if let z = model.edit.zooms.first(where: { $0.id == id }) { zoom(z) }
        case .scene(let id): if let s = model.edit.scenes.first(where: { $0.id == id }) { scene(s) }
        case .shape(let id): if let s = model.edit.shapes.first(where: { $0.id == id }) { shape(s) }
        case .caption(let id):
            if let c = model.edit.captions.first(where: { $0.id == id }) {
                MontageHeading("Texte")
                TextField("", text: Binding(get: { c.text }, set: { v in model.updateCaption(id) { $0.text = v } }), axis: .vertical).montageField()
            }
        }
    }

    @ViewBuilder private func zoom(_ z: ZoomSegment) -> some View {
        MontageSlider(title: "Zoom", value: Binding(get: { z.amount }, set: { v in model.updateZoom(z.id) { $0.amount = v } }), range: 1.1...4) {
            String(format: "%.1fx", $0)
        }
        MontageHeading("Mode de zoom")
        MontageChoices(options: [(true, "Auto", "cursorarrow.motionlines"), (false, "Manuel", "scope")], selected: z.auto) { v in model.updateZoom(z.id, "mode") { $0.auto = v } }
        if z.auto {
            MontageNote(model.focus.isEmpty ? "Cette vidéo n'a pas de suivi de souris : le zoom reste au centre. Passe en Manuel pour choisir l'endroit."
                        : "Le zoom suit la souris tout seul, sans à-coups.")
        } else {
            MontageNote("Place le point là où il faut zoomer.")
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(SettingsColor.control)
                    if !model.thumbnails.isEmpty {
                        let i = min(model.thumbnails.count - 1, Int((z.start + z.end) / 2 / max(model.duration, 0.01) * Double(model.thumbnails.count)))
                        Image(decorative: model.thumbnails[i], scale: 1).resizable().opacity(0.75)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    Circle().stroke(SettingsColor.ink, lineWidth: 2).background(Circle().fill(SettingsColor.accent)).frame(width: 18, height: 18)
                        .offset(x: z.x * g.size.width - 9, y: z.y * g.size.height - 9)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    model.updateZoom(z.id, "point") {
                        $0.x = min(max(d.location.x / g.size.width, 0), 1)
                        $0.y = min(max(d.location.y / g.size.height, 0), 1)
                    }
                })
            }
            .aspectRatio(model.source.width / max(model.source.height, 1), contentMode: .fit)
            .accessibilityLabel("Point du zoom")
        }
    }

    @ViewBuilder private func scene(_ s: SceneSegment) -> some View {
        MontageHeading("Disposition de la caméra")
        MontageChoices(options: SceneKind.allCases.map { ($0, $0.title, $0.symbol) }, selected: s.kind) { v in model.updateScene(s.id, "kind") { $0.kind = v } }
        MontageNote(s.kind.help)
        MontageLine()
        MontageHeading("Transition")
        MontageSlider(title: "Entrée", value: Binding(get: { s.fadeIn }, set: { v in model.updateScene(s.id, "in") { $0.fadeIn = v } }), range: 0...1.5) { String(format: "%.1f s", $0) }
        MontageSlider(title: "Sortie", value: Binding(get: { s.fadeOut }, set: { v in model.updateScene(s.id, "out") { $0.fadeOut = v } }), range: 0...1.5) { String(format: "%.1f s", $0) }
    }

    @ViewBuilder private func shape(_ s: ShapeSegment) -> some View {
        MontageHeading("Forme")
        MontageChoices(options: ShapeKind.allCases.map { ($0, $0.title, $0.symbol) }, selected: s.kind, columns: 3) { v in model.updateShape(s.id, "kind") { $0.kind = v } }
        if s.kind == .text {
            TextField("Texte", text: Binding(get: { s.text }, set: { v in model.updateShape(s.id, "text") { $0.text = v } }), axis: .vertical).montageField()
        }
        if s.kind == .blur {
            MontageNote("Cache ce qui est dessous (e-mail, nom, montant…). La zone reste fixe : vérifie que l'information n'en sort pas si la page défile.")
        } else {
            MontageColor(title: "Couleur", color: Binding(get: { s.color }, set: { v in model.updateShape(s.id, "color") { $0.color = v } }))
            if s.kind != .text {
                MontageSlider(title: "Épaisseur", value: Binding(get: { s.thickness }, set: { v in model.updateShape(s.id, "line") { $0.thickness = v } }))
            }
            if s.kind == .rectangle || s.kind == .ellipse {
                MontageToggle(title: "Remplir", isOn: Binding(get: { s.filled }, set: { v in model.updateShape(s.id, "fill") { $0.filled = v } }))
            }
        }
        MontageNote("Déplace la forme et ses points directement sur la vidéo.")
    }
}

extension View {
    func montageField() -> some View {
        textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(SettingsColor.ink).padding(9)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SettingsColor.control))
    }
}

// MARK: - Clips

struct MontageClipCard: View {
    @ObservedObject var model: MontageModel
    let index: Int
    var body: some View {
        if model.segments.indices.contains(index) {
            let s = model.segments[index], speed = s.speed ?? 1
            let selected = model.selection == .clip(index)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Clip \(index + 1)").font(.system(size: 13, weight: .semibold)).foregroundStyle(SettingsColor.ink).strikethrough(s.removed)
                    Text("\(MontageFormat.time(s.start)) à \(MontageFormat.time(s.end))").font(.system(size: 11)).monospacedDigit().foregroundStyle(SettingsColor.muted)
                    Spacer()
                    if model.segments.count > 1 {
                        Button { model.toggleRemoved(index) } label: { Image(systemName: s.removed ? "arrow.uturn.backward" : "trash") }
                            .buttonStyle(MontageActionStyle(kind: .quiet)).help(s.removed ? "Remettre dans la vidéo" : "Retirer de la vidéo")
                    }
                }
                if s.removed {
                    MontageNote("Ce passage n'est pas dans la vidéo.")
                } else {
                    MontageChoices(options: [0.5, 1, 1.25, 1.5, 2, 4].map { ($0, MontageFormat.speed($0), nil) }, selected: speed, columns: 6) { model.setSpeed(index, $0) }
                }
                if selected, index + 1 < model.segments.count {
                    Button("Recoller au clip suivant") { model.mergeWithNext(index) }.buttonStyle(MontageActionStyle())
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(SettingsColor.groupFill))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(selected ? SettingsColor.accent : SettingsColor.groupStroke, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
            .onTapGesture { model.selection = .clip(index); model.player.pause(); model.seek(s.start + 0.01) }
        }
    }
}

struct MontageClipsPanel: View {
    @ObservedObject var model: MontageModel
    var body: some View {
        MontageNote(model.segments.count > 1 ? "Choisis la vitesse de chaque clip, ou retire ceux dont tu n'as pas besoin."
                    : "Place la tête de lecture puis « Couper » (⌘B) pour séparer la vidéo en clips.")
        ForEach(model.segments.indices, id: \.self) { MontageClipCard(model: model, index: $0) }
    }
}

// MARK: - Transcription

struct MontageTranscriptPanel: View {
    @ObservedObject var model: MontageModel
    @AppStorage("captionLanguage") private var language = "fr-FR"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let progress = model.transcription {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Transcription · \(Int(progress * 100)) %").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(SettingsColor.ink)
                    Spacer()
                    Button("Arrêter") { model.cancelTranscription() }.buttonStyle(MontageActionStyle())
                }
            } else {
                MontageChoices(options: Transcriber.languages.map { ($0.1, $0.0, nil) }, selected: language, columns: 3) { language = $0 }
                Button { model.transcribe(language: language) } label: {
                    Label(model.edit.captions.isEmpty ? "Transcrire la vidéo" : "Refaire la transcription", systemImage: "waveform").frame(maxWidth: .infinity)
                }
                .buttonStyle(MontageActionStyle(kind: model.edit.captions.isEmpty ? .primary : .normal))
                .disabled(!model.hasSound)
                MontageNote(!model.hasSound ? "Cette vidéo n'a pas de son."
                            : model.edit.captions.isEmpty ? "Tout se passe sur ton Mac : le son n'est jamais envoyé."
                            : "Clique une phrase pour la corriger. La corbeille retire aussi le passage de la vidéo.")
            }
        }
        .padding(16)
        MontageLine()
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(model.edit.captions) { c in row(c) }
            }
            .padding(10)
        }
    }

    private func row(_ c: Caption) -> some View {
        let selected = model.selection == .caption(c.id), removed = model.isRemoved(c.start, c.end)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(MontageFormat.time(c.start)).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(SettingsColor.muted).frame(width: 34, alignment: .leading)
            if selected {
                TextField("", text: Binding(get: { c.text }, set: { v in model.updateCaption(c.id) { $0.text = v } }), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(SettingsColor.ink)
            } else {
                Text(c.text).font(.system(size: 13)).foregroundStyle(removed ? SettingsColor.muted : SettingsColor.ink).strikethrough(removed)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if selected || removed {
                Button { model.remove(from: c.start, to: c.end, removed: !removed) } label: { Image(systemName: removed ? "arrow.uturn.backward" : "trash") }
                    .buttonStyle(.plain).foregroundStyle(SettingsColor.muted).help(removed ? "Remettre ce passage" : "Retirer ce passage de la vidéo")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? SettingsColor.navSelectedFill : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selection = .caption(c.id); model.player.pause(); model.seek(c.start + 0.02) }
    }
}
