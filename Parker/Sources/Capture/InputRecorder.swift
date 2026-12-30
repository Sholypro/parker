import Cocoa

/// Follows the mouse during a recording (position 30 times per second, clicks), so the editor
/// can zoom where things happen. Nothing leaves the project folder.
///
/// Keyboard: only if "Enregistrer les raccourcis" was turned on in the editor, and only
/// combinations with ⌘ or ⌃. Typed text and passwords are never read nor written.
final class InputRecorder {
    static var recordsShortcuts: Bool {
        get { UserDefaults.standard.bool(forKey: "recordShortcuts") }
        set { UserDefaults.standard.set(newValue, forKey: "recordShortcuts") }
    }

    private var timer: Timer?
    private var monitors: [Any] = []
    private var track = InputTrack()   // recording queue only
    private var lastPoint: InputTrack.Point?

    /// Main thread. `seconds` is called on `queue` and gives the recording time (nil: paused).
    func start(area: NSRect, queue: DispatchQueue, seconds: @escaping () -> Double?) {
        stop()
        guard area.width > 0, area.height > 0 else { return }
        queue.async { self.track = InputTrack(); self.lastPoint = nil }

        func mouse() -> (Double, Double) {
            let p = NSEvent.mouseLocation
            return (Double((p.x - area.minX) / area.width), Double(1 - (p.y - area.minY) / area.height))
        }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            let (x, y) = mouse()
            queue.async {
                guard let self, let t = seconds() else { return }
                // A mouse that does not move is written once per second only
                if let last = self.lastPoint, abs(last.x - x) < 0.0005, abs(last.y - y) < 0.0005, t - last.t < 1 {
                    self.heldUntil = t
                    return
                }
                if let last = self.lastPoint, let held = self.heldUntil, held > last.t {
                    self.track.moves.append(.init(t: held, x: last.x, y: last.y))
                }
                self.heldUntil = nil
                let point = InputTrack.Point(t: t, x: x, y: y)
                self.track.moves.append(point)
                self.lastPoint = point
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        if let clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            let (x, y) = mouse()
            guard (0...1).contains(x), (0...1).contains(y) else { return }
            queue.async {
                guard let self, let t = seconds() else { return }
                self.track.clicks.append(.init(t: t, x: x, y: y))
            }
        }) { monitors.append(clicks) }

        guard Self.recordsShortcuts, AXIsProcessTrusted() else { return }
        if let keys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let label = Self.label(for: event) else { return }
            queue.async {
                guard let self, let t = seconds() else { return }
                self.track.keys.append(.init(t: t, label: label))
            }
        }) { monitors.append(keys) }
    }

    private var heldUntil: Double?

    func stop() {
        timer?.invalidate()
        timer = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
    }

    /// Recording queue, once everything is stopped.
    func save(to url: URL) {
        if let last = lastPoint, let held = heldUntil, held > last.t {
            track.moves.append(.init(t: held, x: last.x, y: last.y))
        }
        guard !track.moves.isEmpty, let data = try? JSONEncoder().encode(track) else { return }
        try? data.write(to: url, options: .atomic)
        track = InputTrack()
        lastPoint = nil
        heldUntil = nil
    }

    /// "⌘ ⇧ P", or nil when it is not a shortcut (typed text is ignored: ⌥ alone writes
    /// special characters on many keyboards, so it needs another modifier).
    private static func label(for event: NSEvent) -> String? {
        let m = event.modifierFlags
        guard m.contains(.command) || m.contains(.control) else { return nil }
        var parts: [String] = []
        if m.contains(.control) { parts.append("⌃") }
        if m.contains(.option) { parts.append("⌥") }
        if m.contains(.shift) { parts.append("⇧") }
        if m.contains(.command) { parts.append("⌘") }
        let named: [UInt16: String] = [36: "↩", 48: "⇥", 49: "Espace", 51: "⌫", 53: "Échap", 117: "⌦",
                                       123: "←", 124: "→", 125: "↓", 126: "↑"]
        if let name = named[event.keyCode] {
            parts.append(name)
        } else if let key = event.charactersIgnoringModifiers?.uppercased(), !key.isEmpty,
                  key.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 0xF700 }) {
            parts.append(key)
        } else {
            return nil
        }
        return parts.joined(separator: " ")
    }
}
