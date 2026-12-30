import Cocoa
import AVFoundation

/// `Parker --selftest-montage`: exports a fake recording with every kind of edit and checks the
/// pixels, the size and the duration of the result. Run by the Mac CI.
enum MontageSelfTest {
    static func run() -> Int32 {
        let semaphore = DispatchSemaphore(value: 0)
        var code: Int32 = 1
        Task.detached {
            do { code = try await test() } catch { print("SELFTEST error: \(error)") }
            semaphore.signal()
        }
        semaphore.wait()
        return code
    }

    private static func writeSound(to url: URL, seconds: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 48_000)),
              let data = buffer.floatChannelData else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) { data[0][i] = sin(Float(i) * 0.05) * 0.2; data[1][i] = data[0][i] }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private static func join(video: URL, sound: URL, to url: URL) async throws {
        let composition = AVMutableComposition()
        for (file, type) in [(video, AVMediaType.video), (sound, .audio)] {
            let asset = AVURLAsset(url: file)
            guard let source = try await asset.loadTracks(withMediaType: type).first,
                  let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileReadUnknown) }
            try track.insertTimeRange(try await source.load(.timeRange), of: source, at: .zero)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileWriteUnknown) }
        session.outputURL = url
        session.outputFileType = .mp4
        await session.export()
        guard session.status == .completed else { throw session.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func test() async throws -> Int32 {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parker-montage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var project = RecordingProject.create(outputURL: folder.appendingPathComponent("out.mp4"))
        // Left half green, right half grey: a zoom on the left shows only green
        try await CameraSelfTest.writeVideo(to: project.screenURL, size: CGSize(width: 1280, height: 720), color: (90, 90, 90), start: 0, duration: 4,
                                            paint: { ctx, _ in
            ctx.setFillColor(CGColor(srgbRed: 0.35, green: 0.35, blue: 0.35, alpha: 1)); ctx.fill(CGRect(x: 640, y: 0, width: 640, height: 720))
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0.8, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 720))
        })
        try await CameraSelfTest.writeVideo(to: project.cameraURL, size: CGSize(width: 640, height: 480), color: (230, 20, 20), start: 0, duration: 4)
        project.hasCamera = true
        project.layout = CameraLayout(centerX: 0.9, centerY: 0.85, size: 0.2, visible: true)

        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("SELFTEST \(ok ? "ok  " : "FAIL") \(name) \(detail)")
            if !ok { failures += 1 }
        }
        typealias Pixel = (r: Int, g: Int, b: Int)
        func isRed(_ p: Pixel) -> Bool { p.r > 150 && p.g < 90 }
        func isGreen(_ p: Pixel) -> Bool { p.g > 150 && p.r < 90 }
        func isBlue(_ p: Pixel) -> Bool { p.b > 170 && p.r < 90 && p.g < 90 }
        func export(_ edit: EditSettings, _ more: (inout RecordingProject) -> Void = { _ in }) async throws -> (AVURLAsset, CGSize, Double) {
            var p = project
            p.edit = edit
            more(&p)
            p.save()
            try await RecordingRenderer().render(p)
            let copy = folder.appendingPathComponent("\(UUID().uuidString).mp4")
            try FileManager.default.copyItem(at: p.outputURL, to: copy)
            let asset = AVURLAsset(url: copy)
            let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? .zero
            return (asset, size, try await asset.load(.duration).seconds)
        }
        func pixel(_ asset: AVAsset, _ t: Double, _ x: Double, _ y: Double) async throws -> Pixel {
            let g = AVAssetImageGenerator(asset: asset)
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            let image = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
            var v = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(data: &v, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            let w = Double(image.width), h = Double(image.height)
            ctx?.draw(image, in: CGRect(x: -(x * w).rounded(.down), y: -((1 - y) * h).rounded(.down), width: w, height: h))
            return (Int(v[0]), Int(v[1]), Int(v[2]))
        }

        // Background, margin, corners, shadow, border, frame
        var e = EditSettings()
        e.style.background = .color
        e.style.color = RGB(0, 0, 1)
        e.style.padding = 0.6
        e.style.rounding = 0.6
        e.style.border = true
        e.style.shadow = 0
        var (video, size, seconds) = try await export(e)
        var p = try await pixel(video, 1, 0.01, 0.02)
        check("fond de couleur dans la marge", isBlue(p), "\(p)")
        p = try await pixel(video, 1, 0.3, 0.5)
        check("écran au centre", isGreen(p), "\(p)")
        p = try await pixel(video, 1, 0.9, 0.85)
        check("bulle caméra", isRed(p), "\(p)")
        check("taille inchangée", size == CGSize(width: 1280, height: 720), "\(size)")

        for (kind, name) in [(BackgroundKind.wallpaper, "fond Parker"), (.gradient, "dégradé"), (.animated, "fond animé")] {
            e.style.background = kind
            e.style.frame = kind == .gradient ? .browser : .window
            (video, _, _) = try await export(e)
            p = try await pixel(video, 1, 0.01, 0.02)
            check(name, p.r + p.g + p.b > 60, "\(p)")
        }

        // Format, crop
        e = EditSettings()
        e.style.aspect = .square
        e.crop = CropRect(x: 0, y: 0, w: 0.5, h: 1)
        (video, size, _) = try await export(e)
        check("format carré", size.width == size.height && size.width >= 720, "\(size)")
        p = try await pixel(video, 1, 0.8, 0.3)
        check("recadrage", isGreen(p) || p.r + p.g + p.b < 60, "\(p)")
        p = try await pixel(video, 1, 0.6, 0.5)
        check("recadrage, contenu", isGreen(p), "\(p)")

        // Zoom on the left, scenes
        e = EditSettings()
        e.zooms = [ZoomSegment(start: 0.5, end: 3, amount: 3, auto: false, x: 0.1, y: 0.5)]
        (video, _, _) = try await export(e)
        p = try await pixel(video, 0.2, 0.7, 0.4)
        check("avant le zoom", !isGreen(p), "\(p)")
        p = try await pixel(video, 1.8, 0.7, 0.4)
        check("pendant le zoom", isGreen(p), "\(p)")

        for kind in SceneKind.allCases {
            e = EditSettings()
            e.scenes = [SceneSegment(start: 1, end: 3, kind: kind, fadeIn: 0.2, fadeOut: 0.2)]
            (video, _, _) = try await export(e)
            let corner = try await pixel(video, 2, 0.05, 0.1), right = try await pixel(video, 2, 0.8, 0.5), bubble = try await pixel(video, 2, 0.9, 0.85)
            let ok: Bool
            switch kind {
            case .standard: ok = isGreen(corner) && isRed(bubble)
            case .cameraOnly: ok = isRed(corner) && isRed(right)
            case .hideCamera: ok = isGreen(corner) && !isRed(bubble)
            case .split: ok = !isRed(corner) && isRed(right)
            case .floating: ok = isRed(right)
            }
            check("scène \(kind.rawValue)", ok, "\(corner) \(right) \(bubble)")
            let after = try await pixel(video, 3.6, 0.05, 0.1)
            check("retour après \(kind.rawValue)", isGreen(after), "\(after)")
        }

        // Shapes, captions, shortcuts
        e = EditSettings()
        e.shapes = [ShapeSegment(start: 0, end: 4, kind: .rectangle, x1: 0.2, y1: 0.2, x2: 0.4, y2: 0.6, color: RGB(1, 0, 0), thickness: 1, filled: true),
                    ShapeSegment(start: 0, end: 4, kind: .arrow), ShapeSegment(start: 0, end: 4, kind: .ellipse),
                    ShapeSegment(start: 0, end: 4, kind: .text, text: "Bonjour"),
                    ShapeSegment(start: 0, end: 4, kind: .blur, x1: 0.45, y1: 0.1, x2: 0.55, y2: 0.2)]
        e.captions = [Caption(start: 0, end: 4, text: "Une phrase de sous-titre")]
        e.style.captionColor = RGB(1, 1, 1)
        (video, _, _) = try await export(e)
        p = try await pixel(video, 1, 0.2, 0.4)
        check("contour de forme", p.r > 180 && p.g < 90, "\(p)")
        p = try await pixel(video, 1, 0.5, 0.15)
        check("zone floutée", p.g > p.r + 20 && p.r > 20, "\(p)")
        var white = 0, dark = 0
        for i in 0..<30 {
            p = try await pixel(video, 1, 0.38 + 0.008 * Double(i), 0.915)
            if min(p.r, p.g, p.b) > 180 { white += 1 }
            if max(p.r, p.g, p.b) < 80 { dark += 1 }
        }
        check("sous-titre", white > 0 && dark > 0, "\(white) clairs, \(dark) foncés")

        // Cuts and speed: 1 s normal + 1 s removed + 2 s at 2x = 2 s
        e = EditSettings()
        (video, _, seconds) = try await export(e) {
            $0.segments = [Segment(start: 0, end: 1), Segment(start: 1, end: 2, removed: true), Segment(start: 2, end: 4, speed: 2)]
        }
        check("coupe et vitesse", abs(seconds - 2) < 0.15, "\(seconds) s")
        // A zoom of the recording's third second lands at 1.25 s in the finished video
        e.zooms = [ZoomSegment(start: 2.05, end: 3.9, amount: 3, auto: false, x: 0.1, y: 0.5)]
        (video, _, _) = try await export(e) {
            $0.segments = [Segment(start: 0, end: 1), Segment(start: 1, end: 2, removed: true), Segment(start: 2, end: 4, speed: 2)]
        }
        let before = try await pixel(video, 0.8, 0.7, 0.4), during = try await pixel(video, 1.5, 0.7, 0.4)
        check("zoom calé après une coupe", !isGreen(before) && isGreen(during), "\(before) \(during)")

        // A real recording: the sound goes on after the last image of the screen
        let silent = folder.appendingPathComponent("silent.mp4"), voice = folder.appendingPathComponent("voice.caf")
        try FileManager.default.moveItem(at: project.screenURL, to: silent)
        try writeSound(to: voice, seconds: 5.5)
        try await join(video: silent, sound: voice, to: project.screenURL)
        for track in try await AVURLAsset(url: project.screenURL).loadTracks(withMediaType: .video) {
            print("SELFTEST piste image : \(try await track.load(.timeRange).end.seconds) s")
        }
        for (name, edit) in [("sans montage", EditSettings()), ("avec montage", { var e = EditSettings(); e.style = MontageView.parker; return e }())] {
            (video, _, seconds) = try await export(edit)
            check("son plus long que l'image, \(name)", abs(seconds - 5.5) < 0.2, "\(seconds) s")
            p = try await pixel(video, 5.2, 0.3, 0.5)
            check("dernière image gardée, \(name)", isGreen(p), "\(p)")
        }

        // The sound also starts before the first image of the screen
        try await CameraSelfTest.writeVideo(to: project.screenURL, size: CGSize(width: 1280, height: 720), color: (0, 204, 25), start: 0.4, duration: 3)
        for (name, edit) in [("sans montage", EditSettings()), ("avec montage", { var e = EditSettings(); e.style = MontageView.parker; return e }())] {
            (video, _, seconds) = try await export(edit)
            p = try await pixel(video, 0.1, 0.3, 0.5)
            check("image en retard au début, \(name)", isGreen(p), "\(p) \(seconds) s")
            p = try await pixel(video, 2, 0.3, 0.5)
            check("suite de la vidéo, \(name)", isGreen(p), "\(p)")
        }

        // Old projects (without the new settings) still open
        let old = #"{"id":"x","outputPath":"/tmp/a.mp4","hasCamera":true,"layout":{"centerX":0.8,"centerY":0.8,"size":0.2,"visible":true},"trimStart":0,"segments":[{"start":0,"end":2,"removed":false}]}"#
        check("ancien projet lisible", (try? JSONDecoder().decode(RecordingProject.self, from: Data(old.utf8))) != nil)

        // Transcription helpers
        var sound = [Float](repeating: 0, count: 16_000 * 6)
        for i in 16_000..<32_000 { sound[i] = sin(Float(i) * 0.1) * 0.3 }
        for i in 64_000..<80_000 { sound[i] = sin(Float(i) * 0.1) * 0.3 }
        let parts = Transcriber.speechParts(sound)
        check("découpe de la parole", parts.count == 2, "\(parts)")

        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: project.folder)
        print("SELFTEST montage: \(failures) échec(s)")
        return failures == 0 ? 0 : 1
    }
}
