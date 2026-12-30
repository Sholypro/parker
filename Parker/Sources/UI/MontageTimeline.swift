import Cocoa
import Combine
import SwiftUI

/// Tracks under the video: clips, zooms, scenes, shapes and captions, on one time ruler.
/// Click an empty track to add a segment, drag a segment to move it, its edges to resize it.
final class MontageTimelineView: NSView {
    private enum Row: Equatable { case clips, zooms, scenes, shapes(Int), captions }
    private enum Drag {
        case playhead, trimStart, trimEnd, cut(Int)
        case move(MontageSelection, grab: Double, start: Double, end: Double)
        case left(MontageSelection, end: Double), right(MontageSelection, start: Double)
    }
    private struct Item { var target: MontageSelection; var start: Double; var end: Double; var title: String; var detail: String }

    static let rulerHeight: CGFloat = 30, rowHeight: CGFloat = 42, gap: CGFloat = 6, header: CGFloat = 112

    private let model: MontageModel
    private var bag: Set<AnyCancellable> = []
    private var drag: Drag?
    private var offset: CGFloat = 0
    private var hover: NSPoint?
    private var lastTime = 0.0

    init(model: MontageModel) {
        self.model = model
        super.init(frame: .zero)
        model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.needsDisplay = true }.store(in: &bag)
        model.playhead.$time.receive(on: RunLoop.main).sink { [weak self] t in self?.playheadMoved(t) }.store(in: &bag)
        setAccessibilityLabel("Timeline du montage")
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    static func height(for model: MontageModel) -> CGFloat {
        CGFloat(rows(model).count) * (rowHeight + gap) + rulerHeight + 4
    }

    private static func rows(_ model: MontageModel) -> [Row] {
        var rows: [Row] = [.clips, .zooms]
        if model.hasCamera { rows.append(.scenes) }
        rows += (0..<(shapeLanes(model).values.max().map { $0 + 1 } ?? 0)).map { .shapes($0) }
        if !model.edit.captions.isEmpty { rows.append(.captions) }
        return rows
    }
    private var rows: [Row] { Self.rows(model) }

    /// Shapes shown at the same time get their own line (4 at most), so none hides another.
    private static func shapeLanes(_ model: MontageModel) -> [String: Int] {
        var ends: [Double] = [], lanes: [String: Int] = [:]
        for s in model.edit.shapes.sorted(by: { $0.start < $1.start }) {
            if let i = ends.firstIndex(where: { $0 <= s.start + 0.001 }) { ends[i] = s.end; lanes[s.id] = i }
            else if ends.count < 4 { lanes[s.id] = ends.count; ends.append(s.end) }
            else { lanes[s.id] = 3; ends[3] = max(ends[3], s.end) }
        }
        return lanes
    }

    private var viewWidth: CGFloat { max(1, bounds.width - Self.header - 14) }
    private var fullWidth: CGFloat { viewWidth * CGFloat(model.timelineZoom) }
    private var scroll: CGFloat { min(max(0, offset), fullWidth - viewWidth) }
    private func x(_ t: Double) -> CGFloat { Self.header + CGFloat(t / max(model.duration, 0.01)) * fullWidth - scroll }
    private func time(_ x: CGFloat) -> Double {
        min(max(Double((x - Self.header + scroll) / fullWidth) * model.duration, 0), model.duration)
    }
    private func rowRect(_ i: Int) -> NSRect {
        NSRect(x: 0, y: Self.rulerHeight + CGFloat(i) * (Self.rowHeight + Self.gap), width: bounds.width, height: Self.rowHeight)
    }

    private func playheadMoved(_ t: Double) {
        // Zoomed in while playing: the view follows
        if model.playhead.playing, model.timelineZoom > 1.01 {
            let px = x(t)
            if px > bounds.width - 30 || px < Self.header { offset = scroll + px - Self.header - viewWidth * 0.15 }
        }
        lastTime = t
        needsDisplay = true
    }

    private func items(_ row: Row) -> [Item] {
        let e = model.edit
        switch row {
        case .clips: return []
        case .zooms: return e.zooms.map { Item(target: .zoom($0.id), start: $0.start, end: $0.end, title: $0.auto ? "Zoom auto" : "Zoom", detail: MontageFormat.decimal($0.amount) + "x") }
        case .scenes: return e.scenes.map { Item(target: .scene($0.id), start: $0.start, end: $0.end, title: "Scène", detail: $0.kind.title) }
        case .shapes(let lane):
            let lanes = Self.shapeLanes(model)
            return e.shapes.filter { lanes[$0.id] == lane }.map { Item(target: .shape($0.id), start: $0.start, end: $0.end, title: $0.kind.title, detail: "") }
        case .captions: return e.captions.map { Item(target: .caption($0.id), start: $0.start, end: $0.end, title: $0.text, detail: "") }
        }
    }

    private func look(_ row: Row) -> (title: String, symbol: String, color: NSColor) {
        func c(_ hex: UInt32) -> NSColor { RGB(hex: hex).nsColor }
        switch row {
        case .clips: return ("Vidéo", "film", MontageStyle.accent)
        case .zooms: return ("Zoom", "plus.magnifyingglass", c(0x1FA8D8))
        case .scenes: return ("Scène", "person.crop.rectangle", c(0x8B5CF6))
        case .shapes: return ("Formes", "square.on.circle", c(0xE08A2E))
        case .captions: return ("Textes", "captions.bubble", c(0x22A676))
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard model.duration > 0 else { return }
        let area = NSRect(x: Self.header, y: 0, width: bounds.width - Self.header, height: bounds.height)
        drawRulerAndTracks(area)

        // Row names, over whatever scrolled under them
        for (i, row) in rows.enumerated() {
            let r = rowRect(i), l = look(row)
            text(l.title, in: NSRect(x: 40, y: r.midY - 8, width: Self.header - 46, height: 16), size: 12, weight: .medium, color: MontageStyle.muted)
            let badge = NSRect(x: 8, y: r.midY - 12, width: 24, height: 24)
            l.color.withAlphaComponent(0.2).setFill()
            NSBezierPath(roundedRect: badge, xRadius: 7, yRadius: 7).fill()
            symbol(l.symbol, in: badge, size: 11, color: l.color.blended(withFraction: 0.45, of: .white) ?? l.color)
        }
    }

    private func drawRulerAndTracks(_ area: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        area.clip()
        // Ruler
        let perSecond = fullWidth / CGFloat(model.duration)
        let steps: [Double] = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = steps.first { CGFloat($0) * perSecond >= 74 } ?? 600
        var t = (time(Self.header) / step).rounded(.down) * step
        while t <= model.duration, x(t) < bounds.width {
            let px = x(t)
            MontageStyle.line.withAlphaComponent(0.7).setFill()
            NSRect(x: px, y: 20, width: 1, height: 7).fill()
            for k in 1..<4 { NSRect(x: px + CGFloat(step) * perSecond * CGFloat(k) / 4, y: 23, width: 1, height: 4).fill() }
            if px + 34 < bounds.width { text(Self.stamp(t, tenths: step < 1), in: NSRect(x: px + 5, y: 5, width: 70, height: 14), size: 10.5, weight: .medium, color: MontageStyle.muted, mono: true) }
            t += step
        }

        for (i, row) in rows.enumerated() {
            let r = rowRect(i)
            let lane = NSRect(x: x(0), y: r.minY, width: fullWidth, height: r.height)
            NSColor.white.withAlphaComponent(0.05).setFill()
            NSBezierPath(roundedRect: lane, xRadius: 9, yRadius: 9).fill()
            if row == .clips { drawClips(lane) } else {
                let list = items(row), color = look(row).color
                for item in list { drawItem(item, lane: lane, color: color) }
                if row == .zooms || row == .scenes, drag == nil, let p = hover, lane.contains(p), item(at: p) == nil {
                    // Hint: a click here adds a segment
                    let w = min(CGFloat(row == .zooms ? 2.5 : 3) * perSecond, 180)
                    let ghost = NSRect(x: p.x, y: lane.minY + 2, width: w, height: lane.height - 4)
                    let path = NSBezierPath(roundedRect: ghost, xRadius: 8, yRadius: 8)
                    color.withAlphaComponent(0.14).setFill(); path.fill()
                    path.setLineDash([4, 3], count: 2, phase: 0)
                    color.withAlphaComponent(0.8).setStroke(); path.stroke()
                    text(row == .zooms ? "+ Zoom" : "+ Scène", in: ghost.insetBy(dx: 10, dy: 11), size: 11.5, weight: .medium, color: MontageStyle.ink)
                } else if list.isEmpty {
                    text(row == .zooms ? "Clique ici pour ajouter un zoom" : "Clique ici pour ajouter une scène (caméra seule, écran partagé…)",
                         in: NSRect(x: max(lane.minX, Self.header) + 14, y: lane.midY - 8, width: 460, height: 16), size: 11.5, weight: .regular,
                         color: MontageStyle.muted.withAlphaComponent(0.75))
                }
            }
        }

        // Markers
        for m in model.edit.markers {
            let px = x(m)
            MontageStyle.handle.withAlphaComponent(0.5).setFill()
            NSRect(x: px - 0.5, y: 22, width: 1, height: bounds.height - 26).fill()
            MontageStyle.handle.setFill()
            let flag = NSBezierPath()
            flag.move(to: NSPoint(x: px, y: 15)); flag.line(to: NSPoint(x: px + 9, y: 19)); flag.line(to: NSPoint(x: px, y: 23)); flag.close()
            flag.fill()
        }

        // Playhead
        let px = x(min(max(lastTime, 0), model.duration))
        MontageStyle.ink.setFill()
        NSBezierPath(roundedRect: NSRect(x: px - 1, y: 16, width: 2, height: bounds.height - 18), xRadius: 1, yRadius: 1).fill()
        NSBezierPath(roundedRect: NSRect(x: px - 6, y: 10, width: 12, height: 14), xRadius: 4, yRadius: 4).fill()
    }

    private func drawClips(_ lane: NSRect) {
        let accent = MontageStyle.accent
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: lane, xRadius: 9, yRadius: 9).addClip()
        MontageStyle.window.setFill()
        lane.fill()
        let pictures = model.thumbnails
        if !pictures.isEmpty, let ctx = NSGraphicsContext.current?.cgContext {
            let w = max(56, fullWidth / CGFloat(pictures.count) / max(1, CGFloat(model.timelineZoom)))
            var px = lane.minX
            ctx.setAlpha(0.3)
            while px < lane.maxX {
                if px + w > Self.header, px < bounds.width {
                    let image = pictures[min(pictures.count - 1, Int(time(px + w / 2) / model.duration * Double(pictures.count)))]
                    let k = max(w / CGFloat(image.width), lane.height / CGFloat(image.height))
                    let box = CGRect(x: px + (w - CGFloat(image.width) * k) / 2, y: lane.midY - CGFloat(image.height) * k / 2,
                                     width: CGFloat(image.width) * k, height: CGFloat(image.height) * k)
                    ctx.saveGState()
                    ctx.clip(to: CGRect(x: px, y: lane.minY, width: w, height: lane.height))
                    ctx.translateBy(x: 0, y: box.midY * 2)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(image, in: box)
                    ctx.restoreGState()
                }
                px += w
            }
            ctx.setAlpha(1)
        }
        NSGraphicsContext.restoreGraphicsState()

        let segments = model.segments
        for (i, s) in segments.enumerated() {
            let r = NSRect(x: x(s.start), y: lane.minY, width: x(s.end) - x(s.start), height: lane.height).insetBy(dx: segments.count > 1 ? 1 : 0, dy: 0)
            let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: 8, yRadius: 8)
            let selected = model.selection == .clip(i)
            if s.removed {
                NSColor.black.withAlphaComponent(0.66).setFill(); path.fill()
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                NSColor.systemRed.withAlphaComponent(0.35).setStroke()
                var sx = r.minX - r.height
                while sx < r.maxX {
                    let stripe = NSBezierPath()
                    stripe.move(to: NSPoint(x: sx, y: r.maxY)); stripe.line(to: NSPoint(x: sx + r.height, y: r.minY))
                    stripe.lineWidth = 1.5
                    stripe.stroke()
                    sx += 9
                }
                NSGraphicsContext.restoreGraphicsState()
            } else {
                accent.withAlphaComponent(selected ? 0.42 : 0.24).setFill(); path.fill()
            }
            path.lineWidth = selected ? 2 : 1
            (s.removed ? NSColor.systemRed.withAlphaComponent(selected ? 1 : 0.5) : accent.withAlphaComponent(selected ? 1 : 0.7)).setStroke()
            path.stroke()
            var detail = MontageFormat.decimal((s.end - s.start) / (s.speed ?? 1)) + " s"
            if let speed = s.speed { detail += "  ·  " + MontageFormat.speed(speed) }
            label(s.removed ? "Retiré" : "Clip" + (segments.count > 1 ? " \(i + 1)" : ""), detail, in: r)
        }

        // Trimmed ends and their handles
        let a = x(model.project.trimStart), b = x(model.trimEnd)
        NSColor.black.withAlphaComponent(0.62).setFill()
        NSRect(x: lane.minX, y: lane.minY, width: max(0, a - lane.minX), height: lane.height).fill()
        NSRect(x: b, y: lane.minY, width: max(0, lane.maxX - b), height: lane.height).fill()
        for (hx, left) in [(a, true), (b - 8, false)] {
            let box = NSRect(x: hx, y: lane.minY, width: 8, height: lane.height)
            MontageStyle.handle.setFill()
            NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5).fill()
            NSColor.black.withAlphaComponent(0.45).setFill()
            NSRect(x: box.midX - 0.75, y: box.midY - 6, width: 1.5, height: 12).fill()
            _ = left
        }
    }

    private func drawItem(_ item: Item, lane: NSRect, color: NSColor) {
        let r = NSRect(x: x(item.start), y: lane.minY, width: max(6, x(item.end) - x(item.start)), height: lane.height)
        guard r.maxX > Self.header, r.minX < bounds.width else { return }
        let selected = model.selection == item.target
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: 8, yRadius: 8)
        MontageStyle.window.setFill(); path.fill()
        color.withAlphaComponent(selected ? 0.5 : 0.28).setFill(); path.fill()
        path.lineWidth = selected ? 2 : 1
        color.withAlphaComponent(selected ? 1 : 0.7).setStroke(); path.stroke()
        color.setFill()
        for gx in [r.minX + 4, r.maxX - 7] where r.width > 24 {
            NSBezierPath(roundedRect: NSRect(x: gx, y: r.midY - 8, width: 3, height: 16), xRadius: 1.5, yRadius: 1.5).fill()
        }
        label(item.title, item.detail, in: r)
    }

    private func label(_ title: String, _ detail: String, in r: NSRect) {
        let left = max(r.minX, Self.header) + 14
        let width = r.maxX - left - 12
        guard width > 18 else { return }
        let string = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: MontageStyle.ink])
        if !detail.isEmpty {
            string.append(NSAttributedString(string: "   " + detail, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: MontageStyle.ink.withAlphaComponent(0.65)]))
        }
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        string.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: string.length))
        string.draw(with: NSRect(x: left, y: r.midY - 8, width: width, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func text(_ s: String, in r: NSRect, size: CGFloat, weight: NSFont.Weight, color: NSColor, mono: Bool = false) {
        let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: font, .foregroundColor: color])
    }

    private func symbol(_ name: String, in r: NSRect, size: CGFloat, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let s = image.size
        image.draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static func stamp(_ t: Double, tenths: Bool) -> String {
        let s = Int(t + 0.0001)
        let base = String(format: "%d:%02d", s / 60, s % 60)
        return tenths ? base + String(format: ".%d", Int(((t - Double(s)) * 10).rounded()) % 10) : base
    }

    // MARK: Mouse

    private func item(at p: NSPoint) -> Item? {
        guard let i = rows.indices.first(where: { rowRect($0).contains(p) }) else { return nil }
        // The last one drawn is on top
        return items(rows[i]).last { p.x >= x($0.start) - 3 && p.x <= x($0.end) + 3 }
    }

    /// Sticks to the playhead, the markers and the cuts when close to them.
    private func snap(_ t: Double, withPlayhead: Bool = true) -> Double {
        var stops = model.edit.markers + model.segments.map(\.start) + [0, model.duration]
        if withPlayhead { stops.append(lastTime) }
        guard let near = stops.min(by: { abs($0 - t) < abs($1 - t) }), abs(x(near) - x(t)) < 6 else { return t }
        return near
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard model.loaded, !model.cropping else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard p.x > Self.header - 8 else { return }
        let t = time(p.x)
        guard p.y >= Self.rulerHeight, let i = rows.indices.first(where: { rowRect($0).contains(p) }) else {
            drag = .playhead
            model.player.pause()
            return model.seek(snap(t, withPlayhead: false))
        }
        if rows[i] == .clips {
            let a = x(model.project.trimStart), b = x(model.trimEnd)
            if p.x >= a - 4, p.x <= a + 11 { drag = .trimStart; return }
            if p.x >= b - 11, p.x <= b + 4 { drag = .trimEnd; return }
            let segments = model.segments
            if let cut = segments.dropLast().indices.first(where: { abs(x(segments[$0].end) - p.x) <= 4 }) { drag = .cut(cut); return }
            model.selection = segments.firstIndex { t >= $0.start && t < $0.end }.map { .clip($0) } ?? .none
            drag = .playhead
            model.player.pause()
            return model.seek(t)
        }
        if let hit = item(at: p) {
            model.selection = hit.target
            let edge = min(9, (x(hit.end) - x(hit.start)) / 4)
            if p.x <= x(hit.start) + edge { drag = .left(hit.target, end: hit.end) }
            else if p.x >= x(hit.end) - edge { drag = .right(hit.target, start: hit.start) }
            else { drag = .move(hit.target, grab: t, start: hit.start, end: hit.end) }
            if lastTime < hit.start || lastTime > hit.end { model.player.pause(); model.seek((hit.start + hit.end) / 2) }
            return
        }
        switch rows[i] {
        case .zooms: model.addZoom(at: t)
        case .scenes: model.addScene(at: t)
        default: model.selection = .none; model.seek(t)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), t = time(p.x)
        switch drag {
        case .playhead: model.seek(snap(t, withPlayhead: false))
        case .trimStart: model.setTrim(start: snap(t, withPlayhead: false))
        case .trimEnd: model.setTrim(end: snap(t, withPlayhead: false))
        case .cut(let i): model.moveCut(i, to: t)
        case .left(let target, let end): model.place(target, start: snap(t), end: end)
        case .right(let target, let start): model.place(target, start: start, end: snap(t))
        case .move(let target, let grab, let start, let end):
            let a = snap(start + t - grab)
            model.place(target, start: a, end: a + (end - start))
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) { drag = nil; needsDisplay = true }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let hit = item(at: p) { model.selection = hit.target }
        else if rowRect(0).contains(p) {
            let t = time(p.x)
            model.selection = model.segments.firstIndex { t >= $0.start && t < $0.end }.map { .clip($0) } ?? .none
        }
        guard model.selection != .none else { return }
        let menu = NSMenu()
        var title = "Supprimer"
        if case .clip(let i) = model.selection { title = model.segments[i].removed ? "Remettre dans la vidéo" : "Retirer de la vidéo" }
        let item = NSMenuItem(title: title, action: #selector(deleteFromMenu), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    @objc private func deleteFromMenu() { model.deleteSelection() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hover = p
        needsDisplay = true
        var edges: [CGFloat] = []
        if let i = rows.indices.first(where: { rowRect($0).contains(p) }) {
            if rows[i] == .clips { edges = [x(model.project.trimStart) + 4, x(model.trimEnd) - 4] + model.segments.dropLast().map { x($0.end) } }
            else { edges = items(rows[i]).flatMap { [x($0.start) + 3, x($0.end) - 3] } }
        }
        (edges.contains { abs($0 - p.x) < 7 } ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
    }
    override func mouseExited(with event: NSEvent) { hover = nil; NSCursor.arrow.set(); needsDisplay = true }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            zoom(by: 1 + event.scrollingDeltaY * 0.01, around: convert(event.locationInWindow, from: nil).x)
        } else {
            let d = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            offset = min(max(0, scroll - d * (event.hasPreciseScrollingDeltas ? 1 : 12)), fullWidth - viewWidth)
            needsDisplay = true
        }
    }
    override func magnify(with event: NSEvent) { zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil).x) }

    private func zoom(by k: CGFloat, around px: CGFloat) {
        let t = time(px)
        model.timelineZoom = min(max(model.timelineZoom * Double(max(0.5, k)), 1), 20)
        offset = CGFloat(t / max(model.duration, 0.01)) * fullWidth - (px - Self.header)
        needsDisplay = true
    }
}

struct MontageTimeline: NSViewRepresentable {
    let model: MontageModel
    func makeNSView(context: Context) -> MontageTimelineView { MontageTimelineView(model: model) }
    func updateNSView(_ view: MontageTimelineView, context: Context) { view.needsDisplay = true }
}

enum MontageFormat {
    static func decimal(_ v: Double) -> String { String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") }
    static func time(_ seconds: Double) -> String {
        let s = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
    static func speed(_ v: Double) -> String {
        (v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v).replacingOccurrences(of: "0$", with: "", options: .regularExpression)
            .replacingOccurrences(of: ".", with: ",")) + "x"
    }
}

extension SceneKind {
    var title: String {
        switch self {
        case .standard: return "Par défaut"
        case .cameraOnly: return "Caméra seule"
        case .hideCamera: return "Caméra masquée"
        case .split: return "Écran partagé"
        case .floating: return "Flottant"
        }
    }
    var symbol: String {
        switch self {
        case .standard: return "pip"
        case .cameraOnly: return "person.crop.rectangle"
        case .hideCamera: return "eye.slash"
        case .split: return "rectangle.split.2x1"
        case .floating: return "rectangle.righthalf.inset.filled"
        }
    }
    var help: String {
        switch self {
        case .standard: return "L'écran avec la bulle caméra."
        case .cameraOnly: return "Affiche uniquement la caméra, en grand."
        case .hideCamera: return "Affiche uniquement l'écran."
        case .split: return "L'écran et la caméra, moitié moitié."
        case .floating: return "L'écran et la caméra côte à côte, avec le fond autour."
        }
    }
}

extension ShapeKind {
    var title: String {
        switch self {
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .arrow: return "Flèche"
        case .blur: return "Flou"
        case .text: return "Texte"
        }
    }
    var symbol: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .blur: return "drop.halffull"
        case .text: return "textformat"
        }
    }
}
