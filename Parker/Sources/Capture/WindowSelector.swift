import Cocoa

/// Selection of a window to capture, on every display (see OverlaySession).
class WindowSelector {
    private let completion: (Result<CGImage, Error>) -> Void
    private var session: OverlaySession?

    init(completion: @escaping (Result<CGImage, Error>) -> Void) {
        self.completion = completion
        OverlaySession.cancelCurrent()
    }

    func show() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            completion(.failure(CaptureError.noDisplay))
            return
        }
        let completion = self.completion
        let session = OverlaySession(cursor: .pointingHand) {
            completion(.failure(CaptureError.cancelled))
        }
        self.session = session
        let windowList = WindowSelector.listOnScreenWindows()
        for screen in screens {
            // Almost transparent, but it must catch the clicks
            let window = session.makeWindow(for: screen, background: NSColor.black.withAlphaComponent(0.01))
            let view = WindowSelectorView(frame: screen.frame, windows: windowList) { [self] result in
                self.finish(result)
            }
            view.onHover = { [weak session, weak window, weak view] in
                session?.focus(window, responder: view)
            }
            window.contentView = view
        }
        session.present()
    }

    private func finish(_ result: Result<CGWindowID, Error>) {
        guard let session, !session.isFinished else { return }
        session.end()
        switch result {
        case .success(let windowID):
            // The overlay is gone; the window is captured off the main thread
            let includeShadow = Defaults.shared.includeWindowShadow
            let completion = self.completion
            ScreenGrabber.inBackground({
                ScreenGrabber.capture(windowID: windowID, includeShadow: includeShadow)
            }, completion: { image in
                guard let image else {
                    ScreenGrabber.reportFailureIfNeeded()
                    completion(.failure(CaptureError.captureFailed))
                    return
                }
                completion(.success(image))
            })
        case .failure(let error):
            completion(.failure(error))
        }
    }

    static func listOnScreenWindows() -> [[String: Any]] {
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return windowList.filter { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { return false }
            guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            let width = bounds["Width"] ?? 0
            let height = bounds["Height"] ?? 0
            return width > 50 && height > 50
        }
    }
}

class WindowSelectorView: NSView {
    private var highlightedWindowInfo: [String: Any]?
    private var highlightRect: CGRect = .zero
    private let completion: (Result<CGWindowID, Error>) -> Void
    private var windowInfoList: [[String: Any]] = []
    /// Called when the mouse comes over this display (it then takes the keyboard).
    var onHover: (() -> Void)?

    init(frame: NSRect, windows: [[String: Any]], completion: @escaping (Result<CGWindowID, Error>) -> Void) {
        self.completion = completion
        super.init(frame: frame)
        windowInfoList = windows
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) { onHover?() }

    override func mouseExited(with event: NSEvent) {
        highlightedWindowInfo = nil
        highlightRect = .zero
        needsDisplay = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            completion(.failure(CaptureError.cancelled))
        }
    }

    override func mouseMoved(with event: NSEvent) {
        onHover?()
        let mouseLocation = NSEvent.mouseLocation
        // Convert NS global to CG global (origin top-left of primary display)
        let ph = NSScreen.primaryHeight
        let cgMouseY = ph - mouseLocation.y

        // The overlay window's screen — needed to convert CG global → view-local
        guard let screen = self.window?.screen ?? NSScreen.main else { return }

        highlightedWindowInfo = nil
        highlightRect = .zero

        for info in windowInfoList {
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let windowRect = CGRect(
                x: boundsDict["X"] ?? 0,
                y: boundsDict["Y"] ?? 0,
                width: boundsDict["Width"] ?? 0,
                height: boundsDict["Height"] ?? 0
            )
            if windowRect.contains(CGPoint(x: mouseLocation.x, y: cgMouseY)) {
                highlightedWindowInfo = info
                // Convert CG global rect → NS global → view-local
                highlightRect = CGRect(
                    x: windowRect.origin.x - screen.frame.origin.x,
                    y: ph - windowRect.origin.y - windowRect.height - screen.frame.origin.y,
                    width: windowRect.width,
                    height: windowRect.height
                )
                break
            }
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        mouseMoved(with: event)
        guard let windowInfo = highlightedWindowInfo,
              let windowID = windowInfo[kCGWindowNumber as String] as? CGWindowID else {
            completion(.failure(CaptureError.cancelled))
            return
        }
        completion(.success(windowID))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        guard highlightRect != .zero else { return }

        // Draw highlight border around the hovered window
        NSColor.systemBlue.withAlphaComponent(0.3).setFill()
        let highlightPath = NSBezierPath(roundedRect: highlightRect, xRadius: 4, yRadius: 4)
        highlightPath.fill()

        NSColor.systemBlue.setStroke()
        highlightPath.lineWidth = 3
        highlightPath.stroke()

        // Show window name label
        if let name = highlightedWindowInfo?[kCGWindowOwnerName as String] as? String {
            let attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .backgroundColor: NSColor.black.withAlphaComponent(0.75)
            ]
            let labelPoint = NSPoint(x: highlightRect.minX + 6, y: highlightRect.maxY + 4)
            (name as NSString).draw(at: labelPoint, withAttributes: attrs)
        }
    }
}
