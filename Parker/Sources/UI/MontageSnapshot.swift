import Cocoa
import AVFoundation
import SwiftUI

/// `Parker --render-editor <folder>`: pictures of the montage window with a fake recording,
/// for design review without opening the app.
enum MontageSnapshot {
    static func render(to folder: String) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var finished = false
        Task { @MainActor in
            do { try await pictures(folder) } catch { print("RENDER error: \(error)") }
            finished = true
        }
        let limit = Date().addingTimeInterval(180)
        while !finished, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private static func fakePage(_ ctx: CGContext) {
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ hex: UInt32, _ r: CGFloat = 0) {
            ctx.setFillColor(RGB(hex: hex).cg())
            ctx.addPath(SceneRenderer.path(CGRect(x: x, y: y, width: w, height: h), r, smooth: true))
            ctx.fillPath()
        }
        box(0, 0, 1920, 1080, 0xF7F8FC)
        box(0, 0, 300, 1080, 0xFFFFFF)
        for i in 0..<7 { box(40, 130 + CGFloat(i) * 62, i == 1 ? 210 : 170, 18, i == 1 ? 0x2F54F6 : 0xCBD3E6, 9) }
        box(40, 44, 120, 30, 0x111827, 8)
        box(360, 60, 420, 40, 0x111827, 10)
        for i in 0..<3 {
            let x = 360 + CGFloat(i) * 500
            box(x, 150, 470, 200, 0xFFFFFF, 20)
            box(x + 30, 185, 150, 16, 0xA6B1C8, 8)
            box(x + 30, 225, 220, 44, 0x111827, 10)
            box(x + 30, 295, 110, 18, 0x22A676, 9)
        }
        box(360, 390, 1470, 620, 0xFFFFFF, 20)
        for i in 0..<12 { let h = 120 + CGFloat((i * 137) % 340); box(420 + CGFloat(i) * 115, 950 - h, 64, h, i == 8 ? 0x2F54F6 : 0xC9D5FF, 10) }
    }

    private static func fakePerson(_ ctx: CGContext) {
        ctx.setFillColor(RGB(hex: 0xD9C7B0).cg()); ctx.fill(CGRect(x: 0, y: 0, width: 960, height: 720))
        ctx.setFillColor(RGB(hex: 0x3B4763).cg()); ctx.fillEllipse(in: CGRect(x: 230, y: 470, width: 500, height: 520))
        ctx.setFillColor(RGB(hex: 0xF2B8A0).cg()); ctx.fillEllipse(in: CGRect(x: 350, y: 170, width: 260, height: 330))
        ctx.setFillColor(RGB(hex: 0x4A2F22).cg()); ctx.fillEllipse(in: CGRect(x: 340, y: 140, width: 280, height: 150))
    }

    @MainActor
    private static func pictures(_ folder: String) async throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("Démo produit.mp4")
        var project = RecordingProject.create(outputURL: output)
        defer { try? FileManager.default.removeItem(at: project.folder) }
        try await CameraSelfTest.writeVideo(to: project.screenURL, size: CGSize(width: 1920, height: 1080), color: (0, 0, 0), start: 0, duration: 8, fps: 10, paint: { c, _ in fakePage(c) })
        try await CameraSelfTest.writeVideo(to: project.cameraURL, size: CGSize(width: 960, height: 720), color: (0, 0, 0), start: 0, duration: 8, fps: 10, paint: { c, _ in fakePerson(c) })
        var track = InputTrack()
        for i in 0...240 { let t = Double(i) / 30; track.moves.append(.init(t: t, x: 0.3 + 0.05 * t, y: 0.4 + 0.2 * sin(t))) }
        track.clicks = [.init(t: 1.9, x: 0.4, y: 0.58), .init(t: 2.2, x: 0.41, y: 0.56)]
        track.keys = [.init(t: 1.5, label: "⌘ ⇧ P")]
        try JSONEncoder().encode(track).write(to: project.inputURL)
        project.hasCamera = true
        project.layout = CameraLayout(centerX: 0.86, centerY: 0.78, size: 0.3)

        var e = EditSettings()
        e.style = MontageView.parker
        e.zooms = [ZoomSegment(start: 2.6, end: 3.7, amount: 1.5)]
        e.scenes = [SceneSegment(start: 3.8, end: 6.6, kind: .cameraOnly)]
        project.edit = e
        project.save()

        func shot(_ name: String, at t: Double, _ prepare: (MontageModel) -> Void) async throws {
            let model = MontageModel(project: project)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 880), styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            let host = MontageHost(rootView: MontageView(model: model, actions: MontageActions()))
            window.contentView = host
            window.orderFrontRegardless()
            await model.load()
            prepare(model)
            model.playhead.time = t
            let scene = model.scene
            let built = try await RecordingComposer.build(model.project, draw: true)
            if let base = built.videoComposition {
                let g = AVAssetImageGenerator(asset: built.asset)
                g.videoComposition = RecordingComposer.videoComposition(base, scene: scene, size: scene.outputSize(limit: 1080))
                g.requestedTimeToleranceBefore = .zero
                g.requestedTimeToleranceAfter = .zero
                let frame = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
                model.snapshotFrame = frame
                try png(NSBitmapImageRep(cgImage: frame), "\(folder)/frame-\(name).png")
            }
            try await Task.sleep(nanoseconds: 700_000_000)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try png(rep, "\(folder)/editor-\(name).png")
            }
            model.close()
            window.close()
        }
        try await shot("1-style", at: 1.6) { _ in }
        try await shot("2-zoom", at: 3.15) { $0.selection = .zoom($0.edit.zooms[0].id) }
        try await shot("3-scene", at: 5) { $0.selection = .scene($0.edit.scenes[0].id) }
        try await shot("4-flottant", at: 5) { m in
            m.updateScene(m.edit.scenes[0].id) { $0.kind = .floating }
            m.changeEdit { $0.style.background = .gradient; $0.style.frame = .browser }
            m.selection = .none
            m.styleTab = .camera
        }
        try await shot("5-transcription", at: 1.7) { m in
            m.changeEdit {
                $0.captions = [Caption(start: 0.2, end: 1.4, text: "Bonjour à tous, voici la nouvelle version."),
                               Caption(start: 1.5, end: 3, text: "On commence par le tableau de bord,"), Caption(start: 3.1, end: 5, text: "puis on regarde les chiffres du mois.")]
                $0.style.showKeys = true
            }
            m.remove(from: 3.1, to: 5, removed: true)
            m.tab = .transcription
        }
        try await shot("6-formes", at: 1) { m in
            m.changeEdit {
                $0.style = VideoStyle()
                $0.zooms = []
                $0.shapes = [ShapeSegment(start: 0.4, end: 3, kind: .rectangle, x1: 0.18, y1: 0.13, x2: 0.44, y2: 0.33),
                             ShapeSegment(start: 0.6, end: 4, kind: .arrow, x1: 0.6, y1: 0.6, x2: 0.46, y2: 0.36, color: RGB(hex: 0xFF5C5C)),
                             ShapeSegment(start: 0, end: 8, kind: .blur, x1: 0.02, y1: 0.1, x2: 0.14, y2: 0.3)]
                $0.markers = [1.2, 6]
            }
            m.selection = .shape(m.edit.shapes[0].id)
        }
        try await shot("7-vertical", at: 1) { m in
            m.changeEdit { $0.style.aspect = .vertical; $0.style.background = .animated }
            m.change { $0.segments = [Segment(start: 0, end: 3), Segment(start: 3, end: 5, removed: true), Segment(start: 5, end: 8, speed: 1.5)] }
            m.tab = .clips
            m.selection = .clip(2)
        }
    }

    private static func png(_ rep: NSBitmapImageRep, _ path: String) throws {
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
