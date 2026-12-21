import Cocoa

/// The capture overlays (area, window, color picker) and what keeps them from getting stuck.
///
/// Before: each selector kept its overlay window itself and only its owner could close it.
/// Pressing a capture shortcut again while an overlay was open replaced the selector, the old
/// one was freed, and its overlay stayed on screen for good: dimmed, or almost invisible for the
/// window capture, swallowing every click on that display. With several displays the overlay
/// only covered one of them, so clicking another display took the keyboard away and Escape no
/// longer reached it.
///
/// A session now owns the overlay windows (one per display), the cursor and the safety nets:
/// - only one overlay at a time: opening a new one cancels the previous one;
/// - Escape always closes it, even when another app has the keyboard;
/// - plugging, unplugging or rearranging displays closes it;
/// - it closes by itself after 3 minutes, in case anything else goes wrong.
final class OverlaySession {
    private(set) static var current: OverlaySession?

    /// Closes the overlay that is open, if any, as if Escape was pressed.
    static func cancelCurrent() {
        current?.cancel()
    }

    private(set) var windows: [KeyableOverlayWindow] = []
    private(set) var isFinished = false
    private let cursor: NSCursor
    private let onCancel: () -> Void
    private var cursorPushed = false
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var watchdog: DispatchWorkItem?

    init(cursor: NSCursor, onCancel: @escaping () -> Void) {
        OverlaySession.cancelCurrent()
        self.cursor = cursor
        self.onCancel = onCancel
        OverlaySession.current = self
    }

    /// A full-screen overlay window for `screen`, owned by the session.
    func makeWindow(for screen: NSScreen, background: NSColor = .clear) -> KeyableOverlayWindow {
        let window = KeyableOverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .screenSaver
        window.backgroundColor = background
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        windows.append(window)
        return window
    }

    /// Puts every overlay on screen and gives the keyboard to the one under the mouse.
    func present() {
        guard !isFinished else { return }
        for window in windows { window.orderFrontRegardless() }
        let mouse = NSEvent.mouseLocation
        if let key = windows.first(where: { $0.frame.contains(mouse) }) ?? windows.first {
            SpaceSafeFocus.present(key, firstResponder: key.contentView)
        }
        cursor.push()
        cursorPushed = true

        // Escape, whichever window has the keyboard
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            self?.cancel()
            return nil
        }) {
            monitors.append(local)
        }
        // Also when another app took the keyboard (works once Accessibility is allowed)
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return }
            DispatchQueue.main.async { self?.cancel() }
        }) {
            monitors.append(global)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.cancel()
        })
        let work = DispatchWorkItem { [weak self] in self?.cancel() }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: work)
    }

    /// Gives the keyboard to the overlay under the mouse (several displays).
    func focus(_ window: NSWindow?, responder: NSResponder?) {
        guard !isFinished, let window, !window.isKeyWindow else { return }
        window.makeKey()
        if let responder { window.makeFirstResponder(responder) }
    }

    /// Closes the overlay and reports a cancellation to its owner.
    func cancel() {
        guard !isFinished else { return }
        end()
        onCancel()
    }

    /// Closes the overlay (windows, cursor, Escape watchers). Safe to call more than once.
    func end() {
        guard !isFinished else { return }
        isFinished = true
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        watchdog?.cancel()
        watchdog = nil
        if OverlaySession.current === self { OverlaySession.current = nil }
    }
}
