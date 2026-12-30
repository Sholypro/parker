import Cocoa
import AVFoundation
import Combine
import SwiftUI

/// The video being edited, with handles on it: camera bubble, selected shape, crop.
final class MontagePreviewView: NSView {
    private let model: MontageModel
    private let playerLayer = AVPlayerLayer()
    private let overlay: MontageOverlay
    private var bag: Set<AnyCancellable> = []

    init(model: MontageModel) {
        self.model = model
        overlay = MontageOverlay(model: model)
        super.init(frame: .zero)
        wantsLayer = true
        playerLayer.player = model.player
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
        addSubview(overlay)
        model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.overlay.refresh() }.store(in: &bag)
        model.playhead.$time.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.model.selection != .none || self.model.snapshotFrame != nil else { return }
            self.overlay.refresh()
        }.store(in: &bag)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        overlay.frame = bounds
        CATransaction.commit()
    }
}

struct MontagePreview: NSViewRepresentable {
    let model: MontageModel
    func makeNSView(context: Context) -> MontagePreviewView { MontagePreviewView(model: model) }
    func updateNSView(_ view: MontagePreviewView, context: Context) {}
}

final class MontageOverlay: NSView {
    private enum Drag {
        case camera(dx: CGFloat, dy: CGFloat), cameraSize
        case shape(id: String, from: CGPoint, original: ShapeSegment), shapeStart(String), shapeEnd(String)
        case crop(edges: Int, from: CGPoint, original: CropRect)   // 1 left, 2 right, 4 top, 8 bottom, 0 move
    }
    private let model: MontageModel
    private var drag: Drag?
    private var hoveringCamera = false

    init(model: MontageModel) {
        self.model = model
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func refresh() { needsDisplay = true }

    // MARK: Geometry: the same calculation as the drawing code

    private var canvas: CGSize { model.scene.canvasSize }
    private var video: CGRect { AVMakeRect(aspectRatio: canvas, insideRect: bounds) }
    private var state: RenderScene.State { model.scene.state(at: model.playhead.time, canvas: canvas) }

    private func toView(_ r: CGRect) -> CGRect {
        let v = video, k = v.width / canvas.width
        return CGRect(x: v.minX + r.minX * k, y: v.minY + r.minY * k, width: r.width * k, height: r.height * k)
    }

    private var cameraRect: CGRect? {
        let s = state
        guard s.cameraOpacity > 0.5, s.bubble > 0.99 else { return nil }
        return toView(s.camera)
    }

    private var selectedShape: ShapeSegment? {
        guard case .shape(let id) = model.selection, let shape = model.edit.shapes.first(where: { $0.id == id }),
              model.playhead.time >= shape.start - 0.01, model.playhead.time <= shape.end + 0.01 else { return nil }
        return shape
    }

    private func inContent(_ p: CGPoint) -> CGPoint {
        let c = toView(state.content)
        return CGPoint(x: (p.x - c.minX) / max(c.width, 1), y: (p.y - c.minY) / max(c.height, 1))
    }
    private func fromContent(_ x: Double, _ y: Double) -> CGPoint {
        let c = toView(state.content)
        return CGPoint(x: c.minX + x * c.width, y: c.minY + y * c.height)
    }

    private var cropView: CGRect {
        let v = video, c = model.edit.crop
        return CGRect(x: v.minX + c.x * v.width, y: v.minY + c.y * v.height, width: c.w * v.width, height: c.h * v.height)
    }

    // MARK: Drawing

    private func dot(_ p: CGPoint) {
        let r = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: r).fill()
        MontageStyle.accent.setStroke()
        let ring = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 2
        ring.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        if let frame = model.snapshotFrame {
            NSImage(cgImage: frame, size: .zero).draw(in: video, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        guard model.loaded else { return }
        if model.cropping {
            let c = cropView
            let shade = NSBezierPath(rect: video)
            shade.append(NSBezierPath(rect: c).reversed)
            NSColor.black.withAlphaComponent(0.6).setFill()
            shade.fill()
            NSColor.white.withAlphaComponent(0.3).setFill()
            for i in 1...2 {
                NSRect(x: c.minX + c.width * CGFloat(i) / 3, y: c.minY, width: 0.5, height: c.height).fill()
                NSRect(x: c.minX, y: c.minY + c.height * CGFloat(i) / 3, width: c.width, height: 0.5).fill()
            }
            let border = NSBezierPath(rect: c)
            border.lineWidth = 2
            MontageStyle.handle.setStroke()
            border.stroke()
            for x in [c.minX, c.midX, c.maxX] {
                for y in [c.minY, c.midY, c.maxY] where !(x == c.midX && y == c.midY) { dot(CGPoint(x: x, y: y)) }
            }
            return
        }
        if let shape = selectedShape {
            let a = fromContent(shape.x1, shape.y1), b = fromContent(shape.x2, shape.y2)
            if shape.kind != .arrow {
                let box = NSBezierPath(rect: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)))
                box.lineWidth = 1
                box.setLineDash([5, 4], count: 2, phase: 0)
                NSColor.white.withAlphaComponent(0.9).setStroke()
                box.stroke()
            }
            dot(a)
            dot(b)
        }
        if hoveringCamera, drag == nil, let c = cameraRect {
            let corner = c.width * CGFloat(model.style.cameraShape.corner)
            let path = NSBezierPath(roundedRect: c.insetBy(dx: -3, dy: -3), xRadius: corner + 3, yRadius: corner + 3)
            path.lineWidth = 2
            MontageStyle.accent.setStroke()
            path.stroke()
            dot(cameraHandle(c))
        }
    }

    /// Resize handle of the bubble: on its edge, toward the middle of the video.
    private func cameraHandle(_ c: CGRect) -> CGPoint {
        let left = c.midX > video.midX, up = c.midY > video.midY
        let d = c.width / 2 * (model.style.cameraShape == .circle ? 0.707 : 0.88)
        return CGPoint(x: c.midX + (left ? -d : d), y: c.midY + (up ? -d : d))
    }

    // MARK: Mouse

    private func near(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat = 11) -> Bool { hypot(a.x - b.x, a.y - b.y) <= d }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let inside = !model.cropping && (cameraRect?.insetBy(dx: -6, dy: -6).contains(p) ?? false)
        if inside != hoveringCamera { hoveringCamera = inside; needsDisplay = true }
        (inside ? NSCursor.openHand : NSCursor.arrow).set()
    }
    override func mouseExited(with event: NSEvent) { hoveringCamera = false; NSCursor.arrow.set(); needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard model.loaded else { return }
        let p = convert(event.locationInWindow, from: nil)
        if model.cropping {
            let c = cropView
            guard c.insetBy(dx: -12, dy: -12).contains(p) else { return }
            var edges = 0
            if abs(p.x - c.minX) < 12 { edges |= 1 } else if abs(p.x - c.maxX) < 12 { edges |= 2 }
            if abs(p.y - c.minY) < 12 { edges |= 4 } else if abs(p.y - c.maxY) < 12 { edges |= 8 }
            drag = .crop(edges: edges, from: p, original: model.edit.crop)
            return
        }
        if let shape = selectedShape {
            let a = fromContent(shape.x1, shape.y1), b = fromContent(shape.x2, shape.y2)
            if near(p, b) { drag = .shapeEnd(shape.id); return }
            if near(p, a) { drag = .shapeStart(shape.id); return }
        }
        if let c = cameraRect {
            if hoveringCamera, near(p, cameraHandle(c)) { model.player.pause(); drag = .cameraSize; return }
            if c.contains(p) {
                model.player.pause()
                drag = .camera(dx: p.x - c.midX, dy: p.y - c.midY)
                return
            }
        }
        // A shape under the mouse: select it and move it
        let t = model.playhead.time, q = inContent(p)
        if let shape = model.edit.shapes.last(where: { t >= $0.start && t <= $0.end && $0.rect.insetBy(dx: -0.01, dy: -0.01).contains(q) }) {
            model.player.pause()
            model.selection = .shape(shape.id)
            drag = .shape(id: shape.id, from: q, original: shape)
            return
        }
        model.togglePlay()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), v = video
        guard v.width > 0, v.height > 0 else { return }
        let q = inContent(p)
        switch drag {
        case .camera(let dx, let dy):
            let r = CGFloat(model.project.layout.size) * min(v.width, v.height) / 2
            let x = min(max(p.x - dx, v.minX + r), v.maxX - r), y = min(max(p.y - dy, v.minY + r), v.maxY - r)
            model.change("camera") {
                $0.layout.centerX = Double((x - v.minX) / v.width)
                $0.layout.centerY = Double((y - v.minY) / v.height)
            }
        case .cameraSize:
            guard let c = cameraRect else { return }
            let half = max(abs(p.x - c.midX), abs(p.y - c.midY)) / (model.style.cameraShape == .circle ? 0.707 : 0.88)
            let size = Double(half * 2 / min(v.width, v.height))
            model.change("camera") { $0.layout.size = min(max(size, CameraLayout.minSize), CameraLayout.maxSize) }
        case .shapeStart(let id): model.updateShape(id, "points") { $0.x1 = Double(min(max(q.x, 0), 1)); $0.y1 = Double(min(max(q.y, 0), 1)) }
        case .shapeEnd(let id): model.updateShape(id, "points") { $0.x2 = Double(min(max(q.x, 0), 1)); $0.y2 = Double(min(max(q.y, 0), 1)) }
        case .shape(let id, let from, let o):
            let r = o.rect
            let dx = min(max(Double(q.x - from.x), -Double(r.minX)), 1 - Double(r.maxX))
            let dy = min(max(Double(q.y - from.y), -Double(r.minY)), 1 - Double(r.maxY))
            model.updateShape(id, "points") { $0.x1 = o.x1 + dx; $0.x2 = o.x2 + dx; $0.y1 = o.y1 + dy; $0.y2 = o.y2 + dy }
        case .crop(let edges, let from, let o):
            let dx = Double((p.x - from.x) / v.width), dy = Double((p.y - from.y) / v.height), least = 0.08
            var c = o
            if edges == 0 {
                c.x = min(max(o.x + dx, 0), 1 - o.w)
                c.y = min(max(o.y + dy, 0), 1 - o.h)
            }
            if edges & 1 != 0 { c.x = min(max(o.x + dx, 0), o.x + o.w - least); c.w = o.x + o.w - c.x }
            if edges & 2 != 0 { c.w = min(max(o.w + dx, least), 1 - o.x) }
            if edges & 4 != 0 { c.y = min(max(o.y + dy, 0), o.y + o.h - least); c.h = o.y + o.h - c.y }
            if edges & 8 != 0 { c.h = min(max(o.h + dy, least), 1 - o.y) }
            model.changeEdit("crop") { $0.crop = c }
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) { drag = nil; needsDisplay = true }
}
