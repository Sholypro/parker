import Cocoa
import AVFoundation
import ScreenCaptureKit
import ThinkingOrbsKit

class ScreenRecorder: NSObject {
    private var stream: SCStream?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?      // sound played by the Mac
    private var micInput: AVAssetWriterInput?        // microphone (second track, mixed at the end)
    private let sampleQueue = DispatchQueue(label: "parker.recorder.samples")
    private let lock = NSLock()
    private var _isRecording = false
    private var _isPaused = false

    private var isRecording: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _isRecording }
        set { lock.lock(); _isRecording = newValue; lock.unlock() }
    }
    private var isPaused: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _isPaused }
        set { lock.lock(); _isPaused = newValue; lock.unlock() }
    }

    // Timestamp remapping state
    private var firstSampleTime: CMTime?
    // Camera time line, measured only on the host clock (never compared with the screen's own
    // timestamps): zero when the first screen frame arrived, pauses removed.
    private var firstSampleHost: CMTime?
    private var cameraPauseBegin: CMTime?
    private var cameraPaused: CMTime = .zero
    private var cameraFrameCount = 0
    private var cameraFirstSeconds: Double?
    private var pauseBeginTime: CMTime?
    private var totalPausedCMTime: CMTime = .zero

    private var startTime: Date?
    private var totalPausedDuration: TimeInterval = 0
    private var pauseStartDate: Date?
    private var recordingURL: URL?
    private var toolbarWindow: NSWindow?
    private var pauseButton: NSButton?
    private var timerLabel: NSTextField?
    private var statusDot: NSView?
    private var statusLabel: NSTextField?
    private var updateTimer: Timer?
    private var borderWindow: NSWindow?
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var gifButton: NSButton?

    private var activeAreaSelector: AreaSelector?

    // Webcam bubble: a real window kept in the video (see makeFilter)
    private let cameraBubble = CameraBubble()
    private var bubbleWindowID: CGWindowID?
    private var cameraButton: NSButton?
    private var recordingDisplay: SCDisplay?
    private var recordingArea: NSRect = .zero   // Cocoa coordinates, where the bubble starts

    var onRecordingFinished: ((URL) -> Void)?
    /// MP4 recording done: the editor opens on it (trim, move the camera, share).
    var onProjectFinished: ((RecordingProject) -> Void)?
    /// The recording was stopped: the files are being closed (show it right away).
    var onFinalizing: (() -> Void)?
    /// The recording could not be finished: plain-language reason.
    var onRecordingFailed: ((String) -> Void)?

    // Editable recording: screen file + camera file written separately
    private var project: RecordingProject?
    private var cameraWriter: AVAssetWriter?
    private var cameraWriterInput: AVAssetWriterInput?
    private var cameraWriterFailed = false
    // Mouse path and clicks (and shortcuts, if the option is on), for the editor's zooms
    private let inputRecorder = InputRecorder()
    private var inputPauseBegin: CMTime?
    private var inputPaused: CMTime = .zero

    func startFullscreen() {
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                // The screen chosen last time (still connected), otherwise the one under the mouse
                let saved = Defaults.shared.recordDisplayID
                guard let display = content.displays.first(where: { saved != nil && $0.displayID == saved })
                        ?? displayForMouseLocation(content.displays) else {
                    throw CaptureError.noDisplay
                }
                _ = await prepareCamera(display: display, cropRect: nil)
                // Camera, microphone and sound are chosen in the setup bar, then Start
                await MainActor.run { self.showReadyBar(display: display, cropRect: nil) }
            } catch {
                NSLog("Recording failed: \(error)")
                await handleStartFailure()
            }
        }
    }

    func startArea() {
        let selector = AreaSelector { [weak self] result in
            self?.activeAreaSelector = nil
            guard let self = self else { return }
            switch result {
            case .success(let (rect, _)):
                Task {
                    do {
                        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                        guard let display = self.display(containing: rect, in: content.displays)
                                ?? self.displayForMouseLocation(content.displays) else {
                            throw CaptureError.noDisplay
                        }
                        _ = await self.prepareCamera(display: display, cropRect: rect)
                        await MainActor.run { self.showReadyBar(display: display, cropRect: rect) }
                    } catch {
                        NSLog("Area recording failed: \(error)")
                        await self.handleStartFailure()
                    }
                }
            case .failure:
                break
            }
        }
        activeAreaSelector = selector
        selector.show()
    }

    /// Excludes Parker's own application (toolbar, area border, toasts, thumbnails) from the video.
    /// `sharingType = .none` is ignored by ScreenCaptureKit on macOS 15+, so the filter is the only
    /// reliable way to keep these windows out of the recording (same approach as ScreenGrabber).
    /// The webcam bubble is excluded too: the camera is recorded in its own file and drawn at the
    /// end, so it can be moved or resized in the editor after the recording.
    private func makeFilter(display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        return SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
    }

    // MARK: - Setup bar (camera, microphone, Mac sound, then Start)

    private var setupPanel: RecordingSetupPanel?
    private var readyLocalMonitor: Any?
    private var readyGlobalMonitor: Any?
    private var pendingStart: (() -> Void)?

    private func showReadyBar(display: SCDisplay, cropRect: CGRect?) {
        if let crop = cropRect, borderWindow == nil {
            showAreaBorder(cgRect: crop)
        }
        pendingStart = { [weak self] in
            Task {
                guard let self = self else { return }
                do {
                    // The bubble may have been turned on or off in the bar: read the windows again
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    // Full screen: the screen may have been changed in the bar
                    let chosen = cropRect == nil ? (self.recordingDisplay.flatMap { current in
                        content.displays.first { $0.displayID == current.displayID }
                    } ?? display) : display
                    let filter = self.makeFilter(display: chosen, content: content)
                    try await self.startRecording(filter: filter, display: chosen, cropRect: cropRect)
                } catch {
                    NSLog("Recording failed: \(error)")
                    await self.handleStartFailure()
                }
            }
        }

        let panel = RecordingSetupPanel()
        panel.onStart = { [weak self] in self?.readyStartClicked() }
        panel.onCancel = { [weak self] in self?.readyCancelClicked() }
        panel.onCameraChange = { [weak self] device in self?.setupCameraChanged(device) }
        if cropRect == nil {
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            panel.screens = NSScreen.screens.compactMap { screen in
                guard let id = screen.deviceDescription[key] as? CGDirectDisplayID else { return nil }
                let size = screen.frame.size
                return (id, "\(screen.localizedName)  (\(Int(size.width)) × \(Int(size.height)))")
            }
            panel.selectedScreen = display.displayID
            panel.onScreenChange = { [weak self] id in self?.setupScreenChanged(id) }
        }
        panel.show(near: recordingArea)
        setupPanel = panel

        readyLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.setupPanel != nil else { return event }
            switch event.keyCode {
            case 36, 76: self.readyStartClicked(); return nil   // Return / Enter
            case 53: self.readyCancelClicked(); return nil      // Escape
            default: return event
            }
        }
        readyGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            DispatchQueue.main.async { self?.readyCancelClicked() }
        }
    }

    private func setupCameraChanged(_ device: AVCaptureDevice?) {
        guard let device else {
            cameraBubble.hide()
            bubbleWindowID = nil
            return
        }
        CameraBubble.requestAccess { [weak self] granted in
            guard let self = self, self.setupPanel != nil else { return }
            guard granted else {
                self.setupPanel?.cameraDidFail()
                self.reportCameraDenied()
                return
            }
            if self.cameraBubble.isVisible {
                self.cameraBubble.switchCamera(to: device)
            } else if self.cameraBubble.show(in: self.recordingArea) {
                self.bubbleWindowID = self.cameraBubble.windowID
            } else {
                self.setupPanel?.cameraDidFail()
                Toast.show(message: "Aucune caméra trouvée", style: .error)
            }
        }
    }

    /// Another screen chosen in the bar (full screen): the bar and the camera bubble move to it.
    private func setupScreenChanged(_ id: CGDirectDisplayID) {
        Defaults.shared.recordDisplayID = id
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let display = content.displays.first(where: { $0.displayID == id }) else { return }
            await MainActor.run {
                guard self.setupPanel != nil else { return }
                self.recordingDisplay = display
                self.recordingArea = self.cocoaArea(display: display, cropRect: nil)
                self.setupPanel?.move(near: self.recordingArea)
                if self.cameraBubble.isVisible {
                    self.cameraBubble.hide()
                    self.cameraBubble.resetLastFrame()
                    if self.cameraBubble.show(in: self.recordingArea) {
                        self.bubbleWindowID = self.cameraBubble.windowID
                    }
                }
            }
        }
    }

    private func readyStartClicked() {
        guard setupPanel != nil else { return }
        let start = pendingStart
        dismissReadyBar()
        start?()
    }

    private func readyCancelClicked() {
        guard setupPanel != nil else { return }
        dismissReadyBar()
        borderWindow?.orderOut(nil)
        borderWindow = nil
        hideCamera()
    }

    private func dismissReadyBar() {
        pendingStart = nil
        setupPanel?.close()
        setupPanel = nil
        if let monitor = readyLocalMonitor { NSEvent.removeMonitor(monitor); readyLocalMonitor = nil }
        if let monitor = readyGlobalMonitor { NSEvent.removeMonitor(monitor); readyGlobalMonitor = nil }
    }

    // MARK: - Webcam bubble

    /// Remembers where the recording happens and, if the camera option is on, shows the bubble
    /// before the stream starts. Returns true when the bubble is on screen (content must be re-read).
    private func prepareCamera(display: SCDisplay, cropRect: CGRect?) async -> Bool {
        let area = await MainActor.run { () -> NSRect in
            let area = self.cocoaArea(display: display, cropRect: cropRect)
            self.recordingDisplay = display
            self.recordingArea = area
            self.cameraBubble.resetLastFrame()
            return area
        }
        guard Defaults.shared.recordWithCamera else { return false }
        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.main.async {
                CameraBubble.requestAccess { continuation.resume(returning: $0) }
            }
        }
        guard granted else {
            await MainActor.run { self.reportCameraDenied() }
            return false
        }
        let shown = await MainActor.run { () -> Bool in
            guard self.cameraBubble.show(in: area) else {
                Toast.show(message: "Aucune caméra trouvée", style: .error)
                return false
            }
            self.bubbleWindowID = self.cameraBubble.windowID
            return true
        }
        if shown {
            // Let the window server list the new window before reading the shareable content
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return shown
    }

    private func cocoaArea(display: SCDisplay, cropRect: CGRect?) -> NSRect {
        if let crop = cropRect {
            let ph = NSScreen.primaryHeight
            return NSRect(x: crop.minX, y: ph - crop.maxY, width: crop.width, height: crop.height)
        }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let screen = NSScreen.screens.first { ($0.deviceDescription[key] as? CGDirectDisplayID) == display.displayID }
        return (screen ?? NSScreen.main)?.frame ?? .zero
    }

    private func reportCameraDenied() {
        Toast.show(message: "Autorise Parker à utiliser la caméra", style: .error, duration: 3)
        CameraBubble.openCameraPrivacySettings()
    }

    /// Camera button / C key during a recording.
    private func toggleCamera() {
        guard isRecording else { return }
        if cameraBubble.isVisible {
            cameraBubble.hide()
            bubbleWindowID = nil
            Defaults.shared.recordWithCamera = false
            updateCameraButton()
            refreshStreamFilter()
            return
        }
        CameraBubble.requestAccess { [weak self] granted in
            guard let self = self, self.isRecording else { return }
            guard granted else { self.reportCameraDenied(); return }
            guard self.cameraBubble.show(in: self.recordingArea) else {
                Toast.show(message: "Aucune caméra trouvée", style: .error)
                return
            }
            self.bubbleWindowID = self.cameraBubble.windowID
            Defaults.shared.recordWithCamera = true
            self.updateCameraButton()
            self.refreshStreamFilter()
        }
    }

    /// Re-reads the windows on screen so the bubble enters (or leaves) the running video.
    private func refreshStreamFilter() {
        guard let stream = stream, let display = recordingDisplay else { return }
        Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
            let filter = self.makeFilter(display: display, content: content)
            try? await stream.updateContentFilter(filter)
        }
    }

    private func updateCameraButton() {
        let on = cameraBubble.isVisible
        cameraButton?.contentTintColor = on ? .systemBlue : .white.withAlphaComponent(0.5)
        cameraButton?.toolTip = on ? "Masquer la caméra" : "Afficher la caméra"
    }

    private func hideCamera() {
        cameraBubble.hide()
        bubbleWindowID = nil
        recordingDisplay = nil
    }

    /// Cleans up a half-started recording and tells the user why nothing happens.
    @MainActor
    private func handleStartFailure() {
        if let stream = stream {
            Task { try? await stream.stopCapture() }
        }
        stream = nil
        isRecording = false
        isPaused = false
        if let writer = assetWriter {
            if writer.status == .writing {
                writer.cancelWriting()
            }
            // Only remove the file this writer created (empty or partial).
            try? FileManager.default.removeItem(at: writer.outputURL)
        }
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        micInput = nil
        recordingURL = nil
        project = nil
        cameraWriter?.cancelWriting()
        cameraWriter = nil
        cameraWriterInput = nil
        cameraBubble.setFrameHandler(queue: nil, nil)

        hideCamera()
        Toast.show(message: "Impossible de lancer l'enregistrement", style: .error)
        if !CGPreflightScreenCaptureAccess() {
            PermissionAssistant.shared.show()
        }
    }

    /// Display holding the center of a rect given in CG global coordinates.
    private func display(containing cgRect: CGRect, in displays: [SCDisplay]) -> SCDisplay? {
        let center = CGPoint(x: cgRect.midX, y: cgRect.midY)
        return displays.first(where: { $0.frame.contains(center) })
    }

    /// Video size in pixels: the display's real pixel density (1x on most ultra-wide monitors,
    /// 2x on Retina) instead of a fixed 2x, kept within the H.264 limit (4096 x 2304), within the
    /// "Qualité vidéo" setting (1080p, 1440p by default, or the screen's full resolution), and even.
    private static func videoSize(points: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        var width = points.width * scale
        var height = points.height * scale
        let limit = Defaults.shared.recordMaxHeight
        let quality = limit > 0 ? CGFloat(limit) / max(height, 1) : 1
        let fit = min(1, 4096 / max(width, 1), 2304 / max(height, 1), quality)
        width *= fit
        height *= fit
        return (max(2, Int(width) & ~1), max(2, Int(height) & ~1))
    }

    private func displayForMouseLocation(_ displays: [SCDisplay]) -> SCDisplay? {
        let mouse = NSEvent.mouseLocation
        let ph = NSScreen.primaryHeight
        // Convert NS mouse to CG coords for comparison with SCDisplay frames (CG coords)
        let cgMouse = CGPoint(x: mouse.x, y: ph - mouse.y)
        for d in displays {
            let frame = CGRect(x: CGFloat(d.frame.origin.x),
                               y: CGFloat(d.frame.origin.y),
                               width: CGFloat(d.width),
                               height: CGFloat(d.height))
            if frame.contains(cgMouse) { return d }
        }
        return displays.first
    }

    private func startRecording(filter: SCContentFilter, display: SCDisplay, cropRect: CGRect? = nil) async throws {
        let config = SCStreamConfiguration()
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = true

        if let crop = cropRect {
            // cropRect is in CG global coords; sourceRect needs display-relative coords
            let displayOrigin = CGPoint(x: CGFloat(display.frame.origin.x),
                                        y: CGFloat(display.frame.origin.y))
            let sourceRect = CGRect(
                x: crop.origin.x - displayOrigin.x,
                y: crop.origin.y - displayOrigin.y,
                width: crop.width,
                height: crop.height
            )
            config.sourceRect = sourceRect
            let size = Self.videoSize(points: crop.size, scale: CGFloat(filter.pointPixelScale))
            config.width = size.width
            config.height = size.height
        } else {
            let size = Self.videoSize(points: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
            config.width = size.width
            config.height = size.height
        }

        // Sound played by the Mac (option in the setup bar)
        let withSystemAudio = Defaults.shared.recordSystemAudio
        config.capturesAudio = withSystemAudio
        config.sampleRate = 48000
        config.channelCount = 2

        // Microphone (macOS 15+): captured by the same stream, so it stays in sync with the image
        var withMicrophone = false
        if #available(macOS 15.0, *), Defaults.shared.recordMicrophone,
           AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let mic = MicLevelMonitor.preferredMicrophone() {
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = mic.uniqueID
            withMicrophone = true
        }

        let recFormatter = DateFormatter()
        recFormatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss.SSS"
        let filename = "Recording \(recFormatter.string(from: Date()))"
        let output = Defaults.shared.captureDirectory.appendingPathComponent("\(filename).mp4")
        let project = RecordingProject.create(outputURL: output)
        self.project = project
        let url = project.screenURL
        recordingURL = url
        cameraWriter = nil
        cameraWriterInput = nil
        cameraWriterFailed = false
        await MainActor.run {
            self.cameraBubble.setFrameHandler(queue: self.sampleQueue) { [weak self] buffer, clock in
                self?.handleCameraFrame(buffer, clock: clock)
            }
        }

        let writer = try AVAssetWriter(url: url, fileType: .mp4)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: config.width,
            AVVideoHeightKey: config.height,
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        writer.add(vInput)
        self.videoInput = vInput

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128000,
        ]
        if withSystemAudio {
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            writer.add(aInput)
            self.audioInput = aInput
        } else {
            self.audioInput = nil
        }
        if withMicrophone {
            let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96000,
            ])
            mInput.expectsMediaDataInRealTime = true
            writer.add(mInput)
            self.micInput = mInput
        } else {
            self.micInput = nil
        }

        self.assetWriter = writer

        writer.startWriting()

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        // One serial queue for every sample: the timing state below is shared by all of them
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if withSystemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        }
        if #available(macOS 15.0, *), withMicrophone {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
        }
        try await stream.startCapture()

        self.stream = stream
        self.isRecording = true
        self.isPaused = false
        self.startTime = Date()
        self.totalPausedDuration = 0
        self.pauseStartDate = nil
        self.firstSampleTime = nil
        self.pauseBeginTime = nil
        self.totalPausedCMTime = .zero
        self.firstSampleHost = nil
        self.cameraPauseBegin = nil
        self.cameraPaused = .zero
        self.cameraFrameCount = 0
        self.cameraFirstSeconds = nil
        self.inputPauseBegin = nil
        self.inputPaused = .zero

        let areaRect = cropRect
        await MainActor.run {
            showRecordingToolbar()
            inputRecorder.start(area: recordingArea, queue: sampleQueue) { [weak self] in self?.inputSeconds() }
            if let rect = areaRect, borderWindow == nil {
                showAreaBorder(cgRect: rect)
            }
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false

        if let pauseStart = pauseStartDate {
            totalPausedDuration += Date().timeIntervalSince(pauseStart)
            pauseStartDate = nil
        }
        let layout = currentCameraLayout()
        // Immediate feedback: the toolbar goes, the card says the video is being finished
        dismissToolbar()
        inputRecorder.stop()
        onFinalizing?()

        Task {
            let result = await finishWriting(layout: layout)
            await MainActor.run {
                switch result {
                case .success(let project): onProjectFinished?(project)
                case .failure(let error): onRecordingFailed?(RecordingProblem.explain(error))
                }
            }
        }
    }

    /// Bubble position at the end of the recording, as a fraction of the recorded area.
    private func currentCameraLayout() -> CameraLayout {
        var layout = CameraLayout()
        let area = recordingArea
        guard let bubble = cameraBubble.currentFrame, area.width > 0, area.height > 0 else { return layout }
        func clamp(_ v: Double, _ lo: Double = 0, _ hi: Double = 1) -> Double { min(max(v, lo), hi) }
        layout.centerX = clamp(Double((bubble.midX - area.minX) / area.width))
        layout.centerY = clamp(Double(1 - (bubble.midY - area.minY) / area.height))
        layout.size = clamp(Double(bubble.width / min(area.width, area.height)), CameraLayout.minSize, CameraLayout.maxSize)
        return layout
    }

    /// Stops the stream, closes the screen and camera files, mixes the sound, saves the project.
    /// Every step has a time limit: the end of a recording can no longer hang.
    private func finishWriting(layout: CameraLayout) async -> Result<RecordingProject, Error> {
        if let stream {
            // ScreenCaptureKit sometimes never answers: give it 5 seconds
            _ = await withTaskGroup(of: Bool.self) { group -> Bool in
                group.addTask { (try? await stream.stopCapture()) != nil }
                group.addTask { try? await Task.sleep(nanoseconds: 5_000_000_000); return false }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
        }
        stream = nil
        await MainActor.run { self.cameraBubble.setFrameHandler(queue: nil, nil) }

        // Close everything from the sample queue, after the last sample already queued
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sampleQueue.async {
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                self.micInput?.markAsFinished()
                self.cameraWriterInput?.markAsFinished()
                if let project = self.project { self.inputRecorder.save(to: project.inputURL) }
                continuation.resume()
            }
        }
        await assetWriter?.finishWriting()
        var hasCamera = false
        if let cameraWriter {
            await cameraWriter.finishWriting()
            hasCamera = cameraWriter.status == .completed
        }
        self.cameraWriter = nil
        self.cameraWriterInput = nil

        // Microphone + Mac sound: two tracks, mixed into one so every player hears both
        if audioInput != nil, micInput != nil, let url = recordingURL {
            _ = await AudioMixdown.mergeAudioTracks(of: url)
        }

        guard var project = project else { return .failure(RecordingProblem.unreadableRecording) }
        guard assetWriter?.status == .completed else {
            self.project = nil
            if firstSampleTime == nil { return .failure(RecordingProblem.noFrames) }
            return .failure(assetWriter?.error ?? RecordingProblem.unreadableRecording)
        }
        project.hasCamera = hasCamera && cameraFrameCount > 0
        project.cameraFrames = cameraFrameCount
        project.cameraFirstSeconds = cameraFirstSeconds
        project.layout = layout
        project.save()
        self.project = nil
        return .success(project)
    }

    /// Recording time of now, on the same clock as the camera. nil while paused or before the
    /// first screen frame. Sample queue only.
    private func inputSeconds() -> Double? {
        guard isRecording, let start = firstSampleHost else { return nil }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if isPaused {
            if inputPauseBegin == nil { inputPauseBegin = now }
            return nil
        }
        if let begin = inputPauseBegin {
            inputPaused = CMTimeAdd(inputPaused, CMTimeSubtract(now, begin))
            inputPauseBegin = nil
        }
        return max(0, CMTimeSubtract(CMTimeSubtract(now, start), inputPaused).seconds)
    }

    /// Camera frame (sample queue): written to the project's camera file on the screen's time line.
    private func handleCameraFrame(_ buffer: CMSampleBuffer, clock: CMClock?) {
        guard isRecording, !cameraWriterFailed, let imageBuffer = buffer.imageBuffer else { return }
        // Camera time = host time since the first screen frame arrived, minus pauses.
        // The screen's own timestamps are never used here: whatever clock they are on, the
        // camera cannot end up outside the video (the cause of the camera missing in the editor).
        _ = clock
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        guard let start = firstSampleHost else { return }
        if isPaused {
            if cameraPauseBegin == nil { cameraPauseBegin = now }
            return
        }
        if let begin = cameraPauseBegin {
            cameraPaused = CMTimeAdd(cameraPaused, CMTimeSubtract(now, begin))
            cameraPauseBegin = nil
        }
        let time = CMTimeSubtract(CMTimeSubtract(now, start), cameraPaused)
        guard time.seconds >= 0 else { return }

        if cameraWriter == nil {
            guard let project = project,
                  let writer = try? AVAssetWriter(url: project.cameraURL, fileType: .mp4) else {
                cameraWriterFailed = true
                return
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: CVPixelBufferGetWidth(imageBuffer) & ~1,
                AVVideoHeightKey: CVPixelBufferGetHeight(imageBuffer) & ~1,
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { cameraWriterFailed = true; return }
            writer.add(input)
            guard writer.startWriting() else { cameraWriterFailed = true; return }
            writer.startSession(atSourceTime: .zero)
            cameraWriter = writer
            cameraWriterInput = input
        }
        guard let input = cameraWriterInput, input.isReadyForMoreMediaData else { return }
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        if let copy = try? CMSampleBuffer(copying: buffer, withNewTiming: [timing]), input.append(copy) {
            cameraFrameCount += 1
            if cameraFirstSeconds == nil { cameraFirstSeconds = time.seconds }
        }
    }

    /// Recording time of a host-clock timestamp: starts at zero, pauses removed.
    /// nil while paused or before the start. Called on the sample queue only.
    private func remap(_ pts: CMTime) -> CMTime? {
        if firstSampleTime == nil {
            firstSampleTime = pts
            firstSampleHost = CMClockGetTime(CMClockGetHostTimeClock())
            assetWriter?.startSession(atSourceTime: .zero)
        }
        if isPaused {
            if pauseBeginTime == nil {
                pauseBeginTime = pts
            }
            return nil
        }
        if let begin = pauseBeginTime {
            let gap = CMTimeSubtract(pts, begin)
            totalPausedCMTime = CMTimeAdd(totalPausedCMTime, gap)
            pauseBeginTime = nil
        }
        guard let first = firstSampleTime else { return nil }
        let remapped = CMTimeSubtract(CMTimeSubtract(pts, first), totalPausedCMTime)
        return remapped.value >= 0 ? remapped : nil
    }

    func togglePause() {
        if isPaused {
            if let pauseStart = pauseStartDate {
                totalPausedDuration += Date().timeIntervalSince(pauseStart)
                pauseStartDate = nil
            }
            isPaused = false
            DispatchQueue.main.async {
                self.pauseButton?.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Mettre en pause")
                self.pauseButton?.contentTintColor = .white.withAlphaComponent(0.85)
                self.statusLabel?.stringValue = "En cours"
                self.statusDot?.layer?.backgroundColor = NSColor.systemRed.cgColor
                self.resumeDotPulse()
            }
        } else {
            pauseStartDate = Date()
            isPaused = true
            DispatchQueue.main.async {
                self.pauseButton?.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Reprendre")
                self.pauseButton?.contentTintColor = .systemGreen
                self.statusLabel?.stringValue = "En pause"
                self.statusDot?.layer?.removeAnimation(forKey: "pulse")
                self.statusDot?.layer?.backgroundColor = NSColor.systemYellow.cgColor
                self.statusDot?.layer?.opacity = 1.0
            }
        }
    }

    // MARK: - Recording Toolbar

    private func showRecordingToolbar() {
        let screen = screenForMouseLocation() ?? NSScreen.main
        guard let screen = screen else { return }

        let toolbarWidth: CGFloat = 388
        let toolbarHeight: CGFloat = 64

        let window = NSWindow(
            contentRect: NSRect(
                x: screen.frame.midX - toolbarWidth / 2,
                y: screen.frame.maxY - toolbarHeight - 12,
                width: toolbarWidth,
                height: toolbarHeight
            ),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: NSSize(width: toolbarWidth, height: toolbarHeight)))
        effectView.blendingMode = .behindWindow
        effectView.material = .hudWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 14
        effectView.layer?.masksToBounds = true

        var x: CGFloat = 16

        // Recording status dot
        let dot = NSView(frame: NSRect(x: x, y: 30, width: 10, height: 10))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        effectView.addSubview(dot)
        statusDot = dot
        resumeDotPulse()
        x += 16

        // Status label
        let status = NSTextField(labelWithString: "En cours")
        status.textColor = .white.withAlphaComponent(0.6)
        status.font = .systemFont(ofSize: 10, weight: .medium)
        status.frame = NSRect(x: x, y: 38, width: 70, height: 14)
        effectView.addSubview(status)
        statusLabel = status

        // Timer
        let timer = NSTextField(labelWithString: "00:00")
        timer.textColor = .white
        timer.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        timer.frame = NSRect(x: x, y: 18, width: 70, height: 20)
        effectView.addSubview(timer)
        timerLabel = timer
        x += 76

        // Divider
        addDivider(to: effectView, x: x)
        x += 13

        // Pause button + shortcut
        let pauseBtn = makeToolbarButton(
            icon: "pause.fill", tooltip: "Mettre en pause",
            action: #selector(pauseClicked), tint: .white.withAlphaComponent(0.85)
        )
        let pauseCol = makeButtonColumn(button: pauseBtn, shortcut: "P", x: x)
        effectView.addSubview(pauseCol)
        pauseButton = pauseBtn
        x += 48

        // Stop button + shortcut
        let stopBtn = makeToolbarButton(
            icon: "stop.fill", tooltip: "Arrêter l'enregistrement",
            action: #selector(stopClicked), tint: .systemRed
        )
        let stopCol = makeButtonColumn(button: stopBtn, shortcut: "S", x: x)
        effectView.addSubview(stopCol)
        x += 48

        // Divider
        addDivider(to: effectView, x: x)
        x += 13

        // GIF toggle + shortcut
        let gifBtn = makeToolbarButton(
            icon: "photo.badge.arrow.down", tooltip: "Exporter en GIF (activer ou désactiver)",
            action: #selector(exportGIFClicked), tint: .white.withAlphaComponent(0.5)
        )
        gifButton = gifBtn
        let gifCol = makeButtonColumn(button: gifBtn, shortcut: "G", x: x)
        effectView.addSubview(gifCol)
        x += 48

        // Webcam bubble toggle + shortcut
        let cameraBtn = makeToolbarButton(
            icon: "video.circle", tooltip: "Afficher la caméra",
            action: #selector(cameraClicked), tint: .white.withAlphaComponent(0.5)
        )
        cameraButton = cameraBtn
        let cameraCol = makeButtonColumn(button: cameraBtn, shortcut: "C", x: x)
        effectView.addSubview(cameraCol)
        updateCameraButton()

        window.contentView = effectView

        window.alphaValue = 0
        window.orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            window.animator().alphaValue = 1.0
        }
        toolbarWindow = window

        // Global key monitor for hotkeys
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.isRecording else { return event }
            let char = event.charactersIgnoringModifiers?.lowercased()
            if char == "p" {
                self.togglePause()
                return nil
            }
            if char == "s" || event.keyCode == 53 { // S or Escape
                self.stopClicked()
                return nil
            }
            if char == "g" {
                self.exportGIFClicked()
                return nil
            }
            if char == "c" {
                self.toggleCamera()
                return nil
            }
            return event
        }

        // The local monitor only sees keys while Parker is active. During a recording the user is
        // usually in another app, so Escape is also watched globally (needs the Accessibility
        // permission to receive events; without it this monitor stays silent).
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.isRecording, event.keyCode == 53 else { return }
            DispatchQueue.main.async {
                self.stopClicked()
            }
        }

        updateTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self = self, self.isRecording, let start = self.startTime else {
                timer.invalidate()
                return
            }
            let totalElapsed = Date().timeIntervalSince(start)
            let currentPauseDuration = self.isPaused ? Date().timeIntervalSince(self.pauseStartDate ?? Date()) : 0
            let activeTime = Int(totalElapsed - self.totalPausedDuration - currentPauseDuration)
            let minutes = max(0, activeTime) / 60
            let seconds = max(0, activeTime) % 60
            DispatchQueue.main.async {
                self.timerLabel?.stringValue = String(format: "%02d:%02d", minutes, seconds)
            }
        }
    }

    private func makeToolbarButton(icon: String, tooltip: String, action: Selector, tint: NSColor) -> NSButton {
        let btn = NSButton(frame: NSRect(x: 4, y: 16, width: 36, height: 36))
        btn.bezelStyle = .accessoryBarAction
        btn.isBordered = false
        btn.imagePosition = .imageOnly
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        btn.image = NSImage(systemSymbolName: icon, accessibilityDescription: tooltip)?.withSymbolConfiguration(config)
        btn.contentTintColor = tint
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8
        return btn
    }

    private func makeButtonColumn(button: NSButton, shortcut: String, x: CGFloat) -> NSView {
        let col = NSView(frame: NSRect(x: x, y: 0, width: 44, height: 64))

        button.frame = NSRect(x: 4, y: 18, width: 36, height: 36)
        col.addSubview(button)

        let label = NSTextField(labelWithString: shortcut)
        label.font = .systemFont(ofSize: 9, weight: .medium)
        label.textColor = .white.withAlphaComponent(0.3)
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 4, width: 44, height: 12)
        col.addSubview(label)

        return col
    }

    private func addDivider(to view: NSView, x: CGFloat) {
        let div = NSView(frame: NSRect(x: x, y: 16, width: 1, height: 32))
        div.wantsLayer = true
        div.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        view.addSubview(div)
    }

    private func resumeDotPulse() {
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.3
        pulse.duration = 0.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        statusDot?.layer?.add(pulse, forKey: "pulse")
    }

    private func dismissToolbar() {
        updateTimer?.invalidate()
        updateTimer = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = globalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            globalKeyMonitor = nil
        }
        toolbarWindow?.orderOut(nil)
        toolbarWindow = nil
        borderWindow?.orderOut(nil)
        borderWindow = nil
        hideCamera()
        cameraButton = nil
        pauseButton = nil
        gifButton = nil
        timerLabel = nil
        statusDot = nil
        statusLabel = nil
    }

    private func showAreaBorder(cgRect: CGRect) {
        // Convert CG rect to NS screen coordinates
        let ph = NSScreen.primaryHeight
        let nsRect = NSRect(
            x: cgRect.origin.x,
            y: ph - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )

        let center = NSPoint(x: nsRect.midX, y: nsRect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
                ?? NSScreen.screens.first(where: { $0.frame.intersects(nsRect) })
                ?? NSScreen.main else { return }

        // No `screen:` argument here: with it, AppKit reads contentRect relative to that screen's
        // origin, which shifted the whole overlay on any display that is not the main one.
        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.setFrame(screen.frame, display: false)
        window.level = .floating
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.sharingType = .none  // Don't appear in the recording
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let localRect = NSRect(
            x: nsRect.origin.x - screen.frame.origin.x,
            y: nsRect.origin.y - screen.frame.origin.y,
            width: nsRect.width,
            height: nsRect.height
        )

        let borderView = RecordingBorderView(frame: NSRect(origin: .zero, size: screen.frame.size), recordingRect: localRect)
        window.contentView = borderView
        window.orderFront(nil)
        self.borderWindow = window
    }

    private func screenForMouseLocation() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) })
    }

    private var shouldExportGIF = false

    @objc private func pauseClicked() { togglePause() }
    @objc private func stopClicked() {
        if shouldExportGIF {
            stopAndExportGIF()
        } else {
            stopRecording()
        }
    }
    @objc private func cameraClicked() { toggleCamera() }
    @objc private func exportGIFClicked() {
        shouldExportGIF.toggle()
        gifButton?.contentTintColor = shouldExportGIF ? .systemPurple : .white.withAlphaComponent(0.5)
        Toast.show(message: shouldExportGIF ? "Export en GIF à l'arrêt" : "Enregistrement en MP4", style: .info)
    }

    private func stopAndExportGIF() {
        guard isRecording else { return }
        isRecording = false
        shouldExportGIF = false

        let layout = currentCameraLayout()
        dismissToolbar()
        inputRecorder.stop()
        Toast.showActivity(message: "Finalisation de l'enregistrement…", state: .working)
        Task {
            let result = await finishWriting(layout: layout)
            let project = try? result.get()
            // The GIF is made from the finished video (camera drawn in), next to it
            var source = recordingURL
            if let project {
                await MainActor.run { Toast.showActivity(message: "Préparation de la vidéo pour le GIF…", state: .working) }
                if (try? await RecordingRenderer().render(project)) != nil {
                    source = project.outputURL
                } else {
                    source = project.screenURL
                }
            }

            await MainActor.run {
                guard let url = source, FileManager.default.fileExists(atPath: url.path) else {
                    var reason = "fichier introuvable"
                    if case .failure(let error) = result { reason = RecordingProblem.explain(error) }
                    Toast.show(message: "Échec de l'export GIF : \(reason)", style: .error, duration: 6)
                    return
                }

                Toast.showActivity(message: "Conversion en GIF…", state: .working)
                let maxW = Defaults.shared.gifMaxWidth
                let fps = Defaults.shared.gifFrameRate
                GIFExporter.exportToGIF(videoURL: url, maxWidth: maxW, fps: fps) { [weak self] result in
                    switch result {
                    case .success(let gifURL):
                        Defaults.shared.addRecentCapture(gifURL)
                        Toast.show(message: "GIF enregistré : \(gifURL.lastPathComponent)")
                        self?.onRecordingFinished?(gifURL)
                    case .failure(let error):
                        Toast.show(message: "Échec de l'export GIF : \(RecordingProblem.explain(error)). La vidéo est gardée en MP4.",
                                   style: .error, duration: 6)
                        Defaults.shared.addRecentCapture(url)
                        self?.onRecordingFinished?(url)
                    }
                }
            }
        }
    }
}

// MARK: - Recording area border overlay

private class RecordingBorderView: NSView {
    let recordingRect: NSRect

    init(frame: NSRect, recordingRect: NSRect) {
        self.recordingRect = recordingRect
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        // Dim area outside recording region
        context.saveGState()
        context.setFillColor(NSColor.black.withAlphaComponent(0.25).cgColor)

        // Top
        context.fill(NSRect(x: 0, y: recordingRect.maxY, width: bounds.width, height: bounds.height - recordingRect.maxY))
        // Bottom
        context.fill(NSRect(x: 0, y: 0, width: bounds.width, height: recordingRect.origin.y))
        // Left
        context.fill(NSRect(x: 0, y: recordingRect.origin.y, width: recordingRect.origin.x, height: recordingRect.height))
        // Right
        context.fill(NSRect(x: recordingRect.maxX, y: recordingRect.origin.y, width: bounds.width - recordingRect.maxX, height: recordingRect.height))

        context.restoreGState()

        // Red border around recording area
        context.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.8).cgColor)
        context.setLineWidth(2)
        context.stroke(recordingRect.insetBy(dx: -1, dy: -1))

        // Corner brackets for visual clarity
        let bracketLen: CGFloat = 16
        let r = recordingRect
        context.setStrokeColor(NSColor.systemRed.cgColor)
        context.setLineWidth(3)

        // Top-left
        context.move(to: CGPoint(x: r.minX, y: r.maxY - bracketLen))
        context.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        context.addLine(to: CGPoint(x: r.minX + bracketLen, y: r.maxY))
        context.strokePath()

        // Top-right
        context.move(to: CGPoint(x: r.maxX - bracketLen, y: r.maxY))
        context.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        context.addLine(to: CGPoint(x: r.maxX, y: r.maxY - bracketLen))
        context.strokePath()

        // Bottom-left
        context.move(to: CGPoint(x: r.minX, y: r.minY + bracketLen))
        context.addLine(to: CGPoint(x: r.minX, y: r.minY))
        context.addLine(to: CGPoint(x: r.minX + bracketLen, y: r.minY))
        context.strokePath()

        // Bottom-right
        context.move(to: CGPoint(x: r.maxX - bracketLen, y: r.minY))
        context.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        context.addLine(to: CGPoint(x: r.maxX, y: r.minY + bracketLen))
        context.strokePath()
    }
}

extension ScreenRecorder: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard isRecording, sampleBuffer.isValid else { return }

        // Only complete screen frames carry new pixels. Idle/blank/suspended frames have no
        // image buffer and would make the writer fail (same check as ScrollFrameSource).
        if type == .screen {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete,
                  sampleBuffer.imageBuffer != nil
            else { return }
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let remapped = remap(pts) else { return }

        guard CMSampleBufferGetFormatDescription(sampleBuffer) != nil else { return }
        let timingInfo = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
            presentationTimeStamp: remapped,
            decodeTimeStamp: .invalid
        )

        switch type {
        case .screen:
            guard let videoInput = videoInput, videoInput.isReadyForMoreMediaData else { return }
            if let remappedBuffer = try? CMSampleBuffer(copying: sampleBuffer, withNewTiming: [timingInfo]) {
                videoInput.append(remappedBuffer)
            }
        case .audio:
            guard let audioInput = audioInput, audioInput.isReadyForMoreMediaData else { return }
            if let remappedBuffer = try? CMSampleBuffer(copying: sampleBuffer, withNewTiming: [timingInfo]) {
                audioInput.append(remappedBuffer)
            }
        case .microphone:
            guard let micInput = micInput, micInput.isReadyForMoreMediaData else { return }
            if let remappedBuffer = try? CMSampleBuffer(copying: sampleBuffer, withNewTiming: [timingInfo]) {
                micInput.append(remappedBuffer)
            }
        @unknown default:
            break
        }
    }
}
