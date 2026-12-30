import Cocoa

// Everything the editor adds on top of a recording. All times are seconds of the original
// recording, all positions are fractions with the origin at the top left, so an edit survives
// cuts, speed changes and any export size.

struct RGB: Codable, Equatable, Hashable {
    var r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    init(hex: UInt32) {
        self.init(Double((hex >> 16) & 255) / 255, Double((hex >> 8) & 255) / 255, Double(hex & 255) / 255)
    }
    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? .white
        self.init(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    func ci(_ alpha: Double = 1) -> CIColor { CIColor(red: r, green: g, blue: b, alpha: alpha) }
    func cg(_ alpha: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) }
}

enum BackgroundKind: String, Codable, CaseIterable { case none, desktop, wallpaper, image, color, gradient, animated }
enum CanvasAspect: String, Codable, CaseIterable {
    case auto, wide, vertical, square, classic, portrait
    var ratio: Double? {
        switch self {
        case .auto: return nil
        case .wide: return 16.0 / 9
        case .vertical: return 9.0 / 16
        case .square: return 1
        case .classic: return 4.0 / 3
        case .portrait: return 4.0 / 5
        }
    }
}
enum FrameKind: String, Codable, CaseIterable {
    case none, window, browser
    /// Height of the title bar, as a fraction of the framed width.
    var bar: Double { self == .none ? 0 : (self == .window ? 0.026 : 0.036) }
}
enum CameraShape: String, Codable, CaseIterable {
    case circle, squircle, rounded
    var corner: Double { self == .circle ? 0.5 : (self == .squircle ? 0.34 : 0.14) }
}

struct VideoStyle: Codable, Equatable {
    // Background
    var background: BackgroundKind = .none
    var wallpaper = 0
    var animated = 0
    var imagePath: String?
    var desktopPath: String?
    var color = RGB(hex: 0x2F54F6)
    var gradientA = RGB(hex: 0x2F54F6)
    var gradientB = RGB(hex: 0x9B6BFF)
    var gradientAngle = 135.0
    var backgroundBlur = 0.0
    // Screen
    var padding = 0.0
    var rounding = 0.0
    var squircle = true
    var shadow = 0.5
    var motionBlur = 0.5
    var border = false
    var borderWidth = 0.3
    var borderColor = RGB(1, 1, 1)
    var notch = false
    var frame: FrameKind = .none
    var aspect: CanvasAspect = .auto
    // Camera
    var cameraShape: CameraShape = .circle
    var cameraMirror = true
    var cameraRing = true
    var cameraShadow = 0.5
    var cameraShrinkOnZoom = true
    // Sound
    var volume = 1.0
    var muted = false
    // Mouse
    var clickRipple = false
    var cursorHalo = false
    var cursorColor = RGB(hex: 0xFFC729)
    // Keyboard
    var showKeys = false
    var keysSize = 0.5
    // Captions
    var showCaptions = true
    var captionSize = 0.4
    var captionTop = false
    var captionBox = true
    var captionColor = RGB(1, 1, 1)

    /// The screen is drawn as it was recorded: nothing around it, nothing on it.
    var isPlain: Bool {
        padding == 0 && rounding == 0 && !border && !notch && frame == .none && aspect == .auto
            && !clickRipple && !cursorHalo
    }
}

struct CropRect: Codable, Equatable {
    var x = 0.0, y = 0.0, w = 1.0, h = 1.0
    var isFull: Bool { x < 0.001 && y < 0.001 && w > 0.999 && h > 0.999 }
}

protocol TimedSegment: Codable, Equatable, Identifiable {
    var id: String { get }
    var start: Double { get set }
    var end: Double { get set }
}

struct ZoomSegment: TimedSegment {
    var id = UUID().uuidString
    var start: Double
    var end: Double
    var amount = 1.6
    /// true: follows the mouse. false: stays on (x, y).
    var auto = true
    var x = 0.5
    var y = 0.5
}

enum SceneKind: String, Codable, CaseIterable { case standard, cameraOnly, hideCamera, split, floating }

struct SceneSegment: TimedSegment {
    var id = UUID().uuidString
    var start: Double
    var end: Double
    var kind: SceneKind = .cameraOnly
    var fadeIn = 0.3
    var fadeOut = 0.3
}

enum ShapeKind: String, Codable, CaseIterable { case rectangle, ellipse, arrow, blur, text }

struct ShapeSegment: TimedSegment {
    var id = UUID().uuidString
    var start: Double
    var end: Double
    var kind: ShapeKind = .rectangle
    // From one corner to the other (for an arrow: from the tail to the tip)
    var x1 = 0.35, y1 = 0.35, x2 = 0.65, y2 = 0.65
    var color = RGB(hex: 0xFFC729)
    var thickness = 0.4
    var filled = false
    var text = "Texte"

    var rect: CGRect { CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1)) }
}

struct Caption: TimedSegment {
    var id = UUID().uuidString
    var start: Double
    var end: Double
    var text: String
}

struct EditSettings: Codable, Equatable {
    var style = VideoStyle()
    var crop = CropRect()
    var zooms: [ZoomSegment] = []
    var scenes: [SceneSegment] = []
    var shapes: [ShapeSegment] = []
    var captions: [Caption] = []
    var markers: [Double] = []

    /// True when the frames must be drawn (otherwise the recording can be copied as it is).
    var needsDrawing: Bool {
        !style.isPlain || !crop.isFull || !zooms.isEmpty || !scenes.isEmpty || !shapes.isEmpty
            || (style.showCaptions && !captions.isEmpty) || style.showKeys
    }
}

// MARK: - Mouse and keyboard shortcuts recorded next to the video

struct InputTrack: Codable {
    struct Point: Codable { var t: Double; var x: Double; var y: Double }
    struct Key: Codable { var t: Double; var label: String }
    var moves: [Point] = []
    var clicks: [Point] = []
    /// Only combinations with ⌘ or ⌃, and only when the option is on. Never typed text.
    var keys: [Key] = []

    static func load(from url: URL) -> InputTrack? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(InputTrack.self, from: data)
    }

    func position(at t: Double) -> CGPoint? {
        guard !moves.isEmpty else { return nil }
        var lo = 0, hi = moves.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if moves[mid].t <= t { lo = mid } else { hi = mid - 1 }
        }
        let a = moves[lo]
        guard lo + 1 < moves.count, moves[lo + 1].t > a.t else { return CGPoint(x: a.x, y: a.y) }
        let b = moves[lo + 1]
        let f = min(max((t - a.t) / (b.t - a.t), 0), 1)
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }
}

/// Smooth path of the mouse, followed by automatic zooms without shaking.
struct FocusPath {
    private var points: [CGPoint] = []
    private static let rate = 30.0

    init(_ track: InputTrack?) {
        guard let track, let last = track.moves.last else { return }
        let count = min(Int(last.t * Self.rate) + 2, 30 * 3600 * 3)
        points = (0..<count).map { track.position(at: Double($0) / Self.rate) ?? CGPoint(x: 0.5, y: 0.5) }
        for _ in 0..<2 { points = Self.average(points, radius: 12) }
    }

    private static func average(_ p: [CGPoint], radius: Int) -> [CGPoint] {
        guard p.count > 1 else { return p }
        var sx = [0.0], sy = [0.0]
        for q in p { sx.append(sx[sx.count - 1] + q.x); sy.append(sy[sy.count - 1] + q.y) }
        return p.indices.map { i in
            let a = max(0, i - radius), b = min(p.count, i + radius + 1)
            return CGPoint(x: (sx[b] - sx[a]) / Double(b - a), y: (sy[b] - sy[a]) / Double(b - a))
        }
    }

    var isEmpty: Bool { points.isEmpty }

    func at(_ t: Double) -> CGPoint {
        guard !points.isEmpty else { return CGPoint(x: 0.5, y: 0.5) }
        let f = min(max(t * Self.rate, 0), Double(points.count - 1))
        let i = Int(f), j = min(i + 1, points.count - 1), k = f - Double(i)
        return CGPoint(x: points[i].x + (points[j].x - points[i].x) * k,
                       y: points[i].y + (points[j].y - points[i].y) * k)
    }
}

// MARK: - Time

/// A piece of the recording that stays in the video, at its own speed.
struct KeptPiece: Equatable {
    var start: Double
    var end: Double
    var speed: Double = 1
    var length: Double { (end - start) / max(speed, 0.05) }
}

/// From the time of the finished video to the time of the original recording.
struct TimeMap {
    let pieces: [KeptPiece]
    func source(_ t: Double) -> Double {
        var cursor = 0.0
        for piece in pieces {
            if t < cursor + piece.length { return piece.start + max(0, t - cursor) * piece.speed }
            cursor += piece.length
        }
        return pieces.last?.end ?? t
    }
}

// MARK: - Scene at one moment (shared by the drawing code and the editor's handles)

struct RenderScene {
    var edit = EditSettings()
    var layout = CameraLayout()
    var hasCamera = false
    /// Size of the recorded screen, in pixels.
    var source = CGSize(width: 16, height: 9)
    var input: InputTrack?
    var focus = FocusPath(nil)
    /// nil: the video plays the whole recording (editor preview).
    var map: TimeMap?

    init(project: RecordingProject, source: CGSize, input: InputTrack?, hasCamera: Bool, map: TimeMap?) {
        edit = project.edit ?? EditSettings()
        layout = project.layout
        self.source = source
        self.input = input
        self.hasCamera = hasCamera
        self.map = map
        focus = FocusPath(input)
    }

    /// width / height of the screen with its frame.
    private var cardAspect: CGFloat {
        let content = max(0.05, (source.width * edit.crop.w) / max(1, source.height * edit.crop.h))
        return 1 / (1 / content + edit.style.frame.bar)
    }

    /// Size of the finished video before any quality limit.
    var canvasSize: CGSize {
        let w = source.width * edit.crop.w
        let h = w / cardAspect
        var size = CGSize(width: w, height: h)
        if let ratio = edit.style.aspect.ratio {
            size = CGFloat(ratio) > w / h ? CGSize(width: h * ratio, height: h) : CGSize(width: w, height: w / ratio)
        }
        let fit = min(1, 4096 / max(size.width, 1), 4096 / max(size.height, 1))
        return Self.even(CGSize(width: size.width * fit, height: size.height * fit))
    }

    /// Canvas size with the short side limited to `limit` pixels (0: no limit).
    func outputSize(limit: Int) -> CGSize {
        let size = canvasSize
        let short = min(size.width, size.height)
        guard limit > 0, short > CGFloat(limit) + 1 else { return size }
        let k = CGFloat(limit) / short
        return Self.even(CGSize(width: size.width * k, height: size.height * k))
    }

    static func even(_ s: CGSize) -> CGSize {
        CGSize(width: max(2, (s.width / 2).rounded() * 2), height: max(2, (s.height / 2).rounded() * 2))
    }

    struct State {
        /// Screen with its frame, before and after the zoom (top-left origin, canvas pixels).
        var card = CGRect.zero
        var zoomed = CGRect.zero
        var corner: CGFloat = 0
        var bar: CGFloat = 0
        var cardOpacity: CGFloat = 1
        var camera = CGRect.zero
        var cameraCorner: CGFloat = 0
        var cameraOpacity: CGFloat = 0
        /// 1 while the camera is the small bubble, 0 in the other scenes (ring and shadow fade).
        var bubble: CGFloat = 1
        /// How fast the zoom is moving, for motion blur.
        var zoomSpeed: CGFloat = 0

        var scale: CGFloat { zoomed.width / max(card.width, 1) }
        /// The recorded image alone, under the title bar.
        var content: CGRect {
            CGRect(x: zoomed.minX, y: zoomed.minY + bar * scale, width: zoomed.width, height: zoomed.height - bar * scale)
        }
    }

    static func ease(_ v: Double) -> Double {
        let x = min(max(v, 0), 1)
        return x * x * x * (x * (x * 6 - 15) + 10)
    }

    private static func lerp(_ a: CGRect, _ b: CGRect, _ f: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * f, y: a.minY + (b.minY - a.minY) * f,
               width: a.width + (b.width - a.width) * f, height: a.height + (b.height - a.height) * f)
    }

    /// 0: no zoom, 1: fully zoomed.
    private func zoomProgress(_ z: ZoomSegment, _ t: Double) -> Double {
        guard t >= z.start, t <= z.end else { return 0 }
        let ramp = max(0.05, min(0.6, (z.end - z.start) / 2))
        return min(Self.ease((t - z.start) / ramp), Self.ease((z.end - t) / ramp))
    }

    private func fit(aspect: CGFloat, in rect: CGRect) -> CGRect {
        var w = rect.width, h = rect.width / aspect
        if h > rect.height { h = rect.height; w = h * aspect }
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    /// Recording position (fractions of the recorded screen) as fractions of the cropped image.
    func cropped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - edit.crop.x) / max(edit.crop.w, 0.01), y: (p.y - edit.crop.y) / max(edit.crop.h, 0.01))
    }

    func state(at t: Double, canvas: CGSize) -> State {
        let style = edit.style
        let full = CGRect(origin: .zero, size: canvas)
        let short = min(canvas.width, canvas.height)
        let margin = CGFloat(style.padding) * 0.25 * short
        let area = full.insetBy(dx: margin, dy: margin)

        var s = State()
        s.card = margin == 0 && style.aspect == .auto ? full : fit(aspect: cardAspect, in: area)
        s.corner = CGFloat(style.rounding) * 0.12 * min(s.card.width, s.card.height)
        s.bar = CGFloat(style.frame.bar) * s.card.width

        // Camera bubble
        let d = (CGFloat(layout.size) * short).rounded()
        s.camera = CGRect(x: CGFloat(layout.centerX) * canvas.width - d / 2,
                          y: CGFloat(layout.centerY) * canvas.height - d / 2, width: d, height: d)
        // Another format (9:16…) never pushes the bubble out of the video
        s.camera.origin.x = min(max(s.camera.minX, 0), max(0, canvas.width - d))
        s.camera.origin.y = min(max(s.camera.minY, 0), max(0, canvas.height - d))
        s.cameraCorner = d * CGFloat(style.cameraShape.corner)
        s.cameraOpacity = hasCamera && layout.visible ? 1 : 0

        // Zoom
        var progress = 0.0
        if let z = edit.zooms.first(where: { t >= $0.start && t <= $0.end }) {
            progress = zoomProgress(z, t)
            let amount = CGFloat(max(1, z.amount))
            var p = z.auto ? cropped(focus.at(t)) : CGPoint(x: z.x, y: z.y)
            p.x = min(max(p.x, 0), 1)
            p.y = min(max(p.y, 0), 1)
            let bar = s.bar / max(s.card.height, 1)
            p.y = bar + p.y * (1 - bar)
            let w = s.card.width * amount, h = s.card.height * amount
            // Big enough to fill the video: no strip of background left on a side
            let boxX = w >= canvas.width ? full : s.card, boxY = h >= canvas.height ? full : s.card
            let target = CGRect(x: min(max(s.card.midX - p.x * w, boxX.maxX - w), boxX.minX),
                                y: min(max(s.card.midY - p.y * h, boxY.maxY - h), boxY.minY), width: w, height: h)
            s.zoomed = Self.lerp(s.card, target, CGFloat(progress))
            let before = zoomProgress(z, t - 1.0 / 30)
            s.zoomSpeed = CGFloat(abs(progress - before)) * (amount - 1)
            if style.cameraShrinkOnZoom, d > 0 {
                // Smaller bubble while zoomed, held by its nearest corner
                let k = 1 - 0.2 * CGFloat(progress), n = d * k
                let x = layout.centerX > 0.5 ? s.camera.maxX - n : s.camera.minX
                let y = layout.centerY > 0.5 ? s.camera.maxY - n : s.camera.minY
                s.camera = CGRect(x: x, y: y, width: n, height: n)
                s.cameraCorner *= k
            }
        } else {
            s.zoomed = s.card
        }

        // Scene
        guard let scene = edit.scenes.first(where: { t >= $0.start && t <= $0.end }), scene.kind != .standard else { return s }
        let length = scene.end - scene.start
        let fadeIn = min(scene.fadeIn, length / 2), fadeOut = min(scene.fadeOut, length / 2)
        let e = CGFloat(min(fadeIn < 0.02 ? 1 : Self.ease((t - scene.start) / fadeIn),
                            fadeOut < 0.02 ? 1 : Self.ease((scene.end - t) / fadeOut)))
        let cameraOn: CGFloat = hasCamera ? 1 : 0
        var target = s
        switch scene.kind {
        case .standard: break
        case .hideCamera:
            target.cameraOpacity = 0
        case .cameraOnly:
            guard hasCamera else { return s }
            target.camera = area
            target.cameraCorner = CGFloat(style.rounding) * 0.12 * min(area.width, area.height)
            target.cardOpacity = 0
        case .split:
            guard hasCamera else { return s }
            let wide = area.width >= area.height
            target.zoomed = wide ? CGRect(x: area.minX, y: area.minY, width: area.width / 2, height: area.height)
                : CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height / 2)
            target.camera = wide ? CGRect(x: area.midX, y: area.minY, width: area.width / 2, height: area.height)
                : CGRect(x: area.minX, y: area.midY, width: area.width, height: area.height / 2)
            target.cameraCorner = 0
            target.corner = 0
            target.bar = 0
        case .floating:
            guard hasCamera else { return s }
            let gap = short * 0.05
            let inner = full.insetBy(dx: gap, dy: gap)
            let wide = canvas.width >= canvas.height
            let screenArea = wide ? CGRect(x: inner.minX, y: inner.minY, width: (inner.width - gap) * 0.68, height: inner.height)
                : CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: (inner.height - gap) * 0.55)
            let cameraArea = wide ? CGRect(x: screenArea.maxX + gap, y: inner.minY, width: inner.maxX - screenArea.maxX - gap, height: inner.height)
                : CGRect(x: inner.minX, y: screenArea.maxY + gap, width: inner.width, height: inner.maxY - screenArea.maxY - gap)
            target.zoomed = fit(aspect: cardAspect, in: screenArea)
            target.camera = fit(aspect: wide ? 0.8 : 1.25, in: cameraArea)
            target.corner = short * 0.03
            target.cameraCorner = short * 0.03
        }
        // Sizes that belong to the drawn screen are kept relative to its unzoomed size
        if scene.kind == .split || scene.kind == .floating {
            target.card = target.zoomed
            target.bar = CGFloat(scene.kind == .split ? 0 : style.frame.bar) * target.card.width
            target.cameraOpacity = cameraOn
            target.zoomSpeed = 0
        }
        if scene.kind == .cameraOnly { target.cameraOpacity = cameraOn }
        target.bubble = scene.kind == .hideCamera ? 1 : 0

        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
        var out = s
        out.card = Self.lerp(s.card, target.card, e)
        out.zoomed = Self.lerp(s.zoomed, target.zoomed, e)
        out.corner = mix(s.corner, target.corner)
        out.bar = mix(s.bar, target.bar)
        out.cardOpacity = mix(s.cardOpacity, target.cardOpacity)
        out.camera = Self.lerp(s.camera, target.camera, e)
        out.cameraCorner = mix(s.cameraCorner, target.cameraCorner)
        out.cameraOpacity = mix(s.cameraOpacity, target.cameraOpacity)
        out.bubble = mix(1, target.bubble)
        out.zoomSpeed = mix(s.zoomSpeed, target.zoomSpeed)
        return out
    }
}
