import Cocoa
import AVFoundation
import CoreImage
import VideoToolbox

/// Where the webcam bubble sits in the final video. Coordinates are fractions of the video,
/// origin top-left, so they survive any video size.
struct CameraLayout: Codable, Equatable {
    var centerX: Double = 0.88
    var centerY: Double = 0.82
    /// Diameter as a fraction of the video's smaller side.
    var size: Double = 0.22
    var visible: Bool = true

    static let minSize = 0.10
    static let maxSize = 0.50
}

/// A piece of the recording between two cuts. `removed` pieces are left out of the video.
struct Segment: Codable, Equatable {
    var start: Double
    var end: Double
    var removed: Bool = false
    /// Playing speed of the piece (nil: normal).
    var speed: Double?
}

/// One screen recording kept editable: the screen video (sound included) and, if the camera
/// was on, the camera video recorded separately, so the bubble can be moved after the fact.
/// Files live in ~/Library/Application Support/Parker/Projects/<id>/.
/// The finished video (what the history, copy and share use) is `outputURL`.
struct RecordingProject: Codable {
    var id: String
    var outputPath: String
    var hasCamera: Bool
    var layout: CameraLayout
    var trimStart: Double = 0
    /// nil: until the end.
    var trimEnd: Double?
    /// Cuts in the middle (nil: one piece).
    var segments: [Segment]?
    /// Diagnostics: camera frames written, and the time of the first one in the recording.
    var cameraFrames: Int?
    var cameraFirstSeconds: Double?
    /// Export quality chosen in the editor: maximum height in pixels. nil: default (1440p), 0: as recorded.
    var exportMaxHeight: Int?
    /// Background, zooms, scenes, shapes, captions… (nil: never edited).
    var edit: EditSettings?
    static let defaultExportHeight = 1440
    /// Height limit actually applied to the finished video (0: none).
    var effectiveExportHeight: Int { exportMaxHeight ?? Self.defaultExportHeight }

    /// Pieces covering the whole recording.
    func allSegments(duration: Double) -> [Segment] {
        guard let segments, !segments.isEmpty else { return [Segment(start: 0, end: duration)] }
        return segments
    }

    /// What ends up in the video: kept pieces inside the start and end handles, in order.
    func keptPieces(duration: Double) -> [KeptPiece] {
        let lo = max(0, trimStart)
        let hi = min(trimEnd ?? duration, duration)
        var result: [KeptPiece] = []
        for segment in allSegments(duration: duration) where !segment.removed {
            let s = max(segment.start, lo)
            let e = min(segment.end, hi)
            let speed = segment.speed ?? 1
            guard e - s > 0.01 else { continue }
            if let last = result.last, abs(last.end - s) < 0.01, last.speed == speed {
                result[result.count - 1].end = e
            } else {
                result.append(KeptPiece(start: s, end: e, speed: speed))
            }
        }
        return result
    }

    var folder: URL { Self.projectsDirectory.appendingPathComponent(id, isDirectory: true) }
    var screenURL: URL { folder.appendingPathComponent("screen.mp4") }
    var cameraURL: URL { folder.appendingPathComponent("camera.mp4") }
    var inputURL: URL { folder.appendingPathComponent("input.json") }
    var outputURL: URL { URL(fileURLWithPath: outputPath) }
    private var jsonURL: URL { folder.appendingPathComponent("project.json") }

    static var projectsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let url = base.appendingPathComponent("Parker/Projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// New empty project folder. Keeps only the 10 most recent projects on disk.
    static func create(outputURL: URL) -> RecordingProject {
        prune(keeping: 9)
        let project = RecordingProject(
            id: UUID().uuidString,
            outputPath: outputURL.path,
            hasCamera: false,
            layout: CameraLayout()
        )
        try? FileManager.default.createDirectory(at: project.folder, withIntermediateDirectories: true)
        return project
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: jsonURL, options: .atomic)
        }
    }

    /// Same project with its last saved edits.
    static func reload(_ project: RecordingProject) -> RecordingProject {
        guard let data = try? Data(contentsOf: project.jsonURL),
              let saved = try? JSONDecoder().decode(RecordingProject.self, from: data) else { return project }
        return saved
    }

    /// The project that produced this finished video, if it is still on disk.
    static func find(forOutput url: URL) -> RecordingProject? {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: projectsDirectory, includingPropertiesForKeys: nil) else { return nil }
        let target = url.standardizedFileURL.path
        for folder in folders {
            let json = folder.appendingPathComponent("project.json")
            guard let data = try? Data(contentsOf: json),
                  let project = try? JSONDecoder().decode(RecordingProject.self, from: data) else { continue }
            if URL(fileURLWithPath: project.outputPath).standardizedFileURL.path == target,
               fm.fileExists(atPath: project.screenURL.path) {
                return project
            }
        }
        return nil
    }

    private static func prune(keeping count: Int) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(
            at: projectsDirectory, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        let sorted = folders.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a > b
        }
        for folder in sorted.dropFirst(count) {
            try? fm.removeItem(at: folder)
        }
    }
}

// MARK: - Composition (shared by the editor preview and the export)

enum RecordingComposer {
    struct Built {
        let asset: AVAsset
        let videoComposition: AVVideoComposition?
        let duration: CMTime
    }

    /// Screen + sound + camera, drawn by `SceneCompositor`.
    /// `pieces`: what to keep, played one after the other. nil: the whole recording.
    /// `draw`: always give a video composition, even when there is nothing to add to the screen.
    static func build(_ project: RecordingProject, pieces kept: [KeptPiece]? = nil,
                      withCamera: Bool = true, draw: Bool = false) async throws -> Built {
        let drawn = draw || (project.edit?.needsDrawing ?? false)
        let screen = AVURLAsset(url: project.screenURL)
        guard let screenVideo = try await screen.loadTracks(withMediaType: .video).first else {
            throw RecordingProblem.unreadableRecording
        }
        let sourceDuration = try await screen.load(.duration)

        // The camera asset stays alive for the whole build: a track only holds a weak reference
        // to its asset, and once the asset is gone the track cannot be inserted any more.
        var cameraAsset: AVURLAsset?
        var cameraSource: AVAssetTrack?
        if withCamera, project.hasCamera, FileManager.default.fileExists(atPath: project.cameraURL.path) {
            let camera = AVURLAsset(url: project.cameraURL)
            cameraAsset = camera
            cameraSource = try? await camera.loadTracks(withMediaType: .video).first
        }
        defer { withExtendedLifetime(cameraAsset) {} }
        if cameraSource == nil && kept == nil && !drawn {
            return Built(asset: screen, videoComposition: nil, duration: sourceDuration)
        }

        let pieces: [CMTimeRange] = (kept ?? [KeptPiece(start: 0, end: sourceDuration.seconds)]).map {
            CMTimeRange(start: CMTime(seconds: $0.start, preferredTimescale: 600),
                        end: CMTimeMinimum(CMTime(seconds: $0.end, preferredTimescale: 600), sourceDuration))
        }

        let composition = AVMutableComposition()
        guard let screenTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        // Where the file really has images: its time range also counts the empty edit at the start
        let screenFilled = ((try? await screenVideo.load(.segments)) ?? []).filter { !$0.isEmpty }.map { $0.timeMapping.target }
        let screenFull = try await screenVideo.load(.timeRange)
        let screenRange = CMTimeRange(start: screenFilled.map(\.start).min() ?? screenFull.start,
                                      end: screenFilled.map(\.end).max() ?? screenFull.end)
        insert(pieces, from: screenVideo, sourceRange: screenRange, offset: .zero, into: screenTrack, fillStart: true)

        for audio in try await screen.loadTracks(withMediaType: .audio) {
            let range = try await audio.load(.timeRange)
            if let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                insert(pieces, from: audio, sourceRange: range, offset: .zero, into: track)
            }
        }

        var cameraTrackID = kCMPersistentTrackID_Invalid
        if let cameraSource, let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let cameraRange = try await cameraSource.load(.timeRange)
            // Where the camera file really has images (its timeline may start with an empty edit)
            let sourceSegments = (try? await cameraSource.load(.segments)) ?? []
            let filled = sourceSegments.filter { !$0.isEmpty }.map { $0.timeMapping.target }
            let firstImage = filled.map(\.start).min() ?? cameraRange.start
            let lastImage = filled.map(\.end).max() ?? cameraRange.end
            let imageRange = CMTimeRange(start: firstImage, end: lastImage)

            // Normal case: the camera file shares the screen's time line
            insert(pieces, from: cameraSource, sourceRange: imageRange, offset: .zero, into: track)
            if !track.segments.contains(where: { !$0.isEmpty }) {
                // Older recordings: camera images outside the video's time line. Lay them from
                // the start of the video instead of losing them.
                for segment in track.segments {
                    track.removeTimeRange(segment.timeMapping.target)
                }
                insert(pieces, from: cameraSource, sourceRange: imageRange,
                       offset: CMTimeSubtract(.zero, firstImage), into: track)
            }
            if track.segments.contains(where: { !$0.isEmpty }) {
                cameraTrackID = track.trackID
            } else if let empty = Optional(track) {
                composition.removeTrack(empty)
            }
        }

        // Speeds, from the last piece to the first: a change never moves the pieces still to do
        if let kept {
            var starts: [CMTime] = [], cursor = CMTime.zero
            for piece in pieces { starts.append(cursor); cursor = CMTimeAdd(cursor, piece.duration) }
            for i in kept.indices.reversed() where kept[i].speed != 1 {
                composition.scaleTimeRange(CMTimeRange(start: starts[i], duration: pieces[i].duration),
                                           toDuration: CMTimeMultiplyByFloat64(pieces[i].duration, multiplier: 1 / kept[i].speed))
            }
        }

        let duration = composition.duration
        let hasCamera = cameraTrackID != kCMPersistentTrackID_Invalid
        guard hasCamera || drawn else {
            return Built(asset: composition, videoComposition: nil, duration: duration)
        }

        let source = try await screenVideo.load(.naturalSize)
        let scene = RenderScene(project: project, source: source, input: InputTrack.load(from: project.inputURL),
                                hasCamera: hasCamera, map: kept.map { TimeMap(pieces: $0) })
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = SceneCompositor.self
        videoComposition.renderSize = scene.canvasSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = [
            SceneInstruction(timeRange: CMTimeRange(start: .zero, duration: duration),
                             screenTrackID: screenTrack.trackID, cameraTrackID: cameraTrackID, scene: scene),
        ]
        return Built(asset: composition, videoComposition: videoComposition, duration: duration)
    }

    /// Lays each kept piece of `source` one after the other. `offset` moves the source's own
    /// times onto the recording's time line.
    private static func insert(_ pieces: [CMTimeRange], from source: AVAssetTrack, sourceRange: CMTimeRange,
                               offset: CMTime, into track: AVMutableCompositionTrack, fillStart: Bool = false) {
        var cursor = CMTime.zero
        for piece in pieces {
            // Piece in the source's own times
            let wanted = CMTimeRange(start: CMTimeSubtract(piece.start, offset), duration: piece.duration)
            let available = wanted.intersection(sourceRange)
            if available.duration.seconds > 0 {
                let at = CMTimeAdd(cursor, CMTimeSubtract(available.start, wanted.start))
                let gap = CMTimeSubtract(at, cursor)
                do {
                    if fillStart, gap.seconds > 0.0005 {
                        // The sound starts a little before the first image of the screen: that
                        // image covers the beginning (a hole there made every export fail)
                        let frame = CMTimeRange(start: available.start, duration: CMTimeMinimum(CMTime(value: 1, timescale: 30), available.duration))
                        try track.insertTimeRange(frame, of: source, at: cursor)
                        track.scaleTimeRange(CMTimeRange(start: cursor, duration: frame.duration), toDuration: gap)
                    }
                    try track.insertTimeRange(available, of: source, at: at)
                } catch {
                    NSLog("Parker: insertion impossible (\(error))")
                }
            }
            cursor = CMTimeAdd(cursor, piece.duration)
        }
    }

    static func scene(of composition: AVVideoComposition?) -> RenderScene? {
        (composition?.instructions.first as? SceneInstruction)?.scene
    }

    /// Same composition with another scene (used live by the editor), drawn at `size`.
    static func videoComposition(_ base: AVVideoComposition, scene: RenderScene, size: CGSize) -> AVVideoComposition {
        guard let copy = base.mutableCopy() as? AVMutableVideoComposition else { return base }
        copy.renderSize = size
        copy.instructions = base.instructions.compactMap { instruction in
            guard let old = instruction as? SceneInstruction else { return instruction }
            return SceneInstruction(timeRange: old.timeRange, screenTrackID: old.screenTrackID,
                                    cameraTrackID: old.cameraTrackID, scene: scene)
        }
        return copy
    }

    /// Volume of the finished video. nil: as recorded.
    static func audioMix(for asset: AVAsset, style: VideoStyle?) async -> AVAudioMix? {
        guard let style, style.muted || style.volume < 0.999 else { return nil }
        let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { track in
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(style.muted ? 0 : Float(style.volume), at: .zero)
            return p
        }
        return mix
    }
}

// MARK: - Export

final class RecordingRenderer {
    private var session: AVAssetExportSession?
    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?
    private let lock = NSLock()
    private var encodeProgress: Float = 0
    private var cancelled = false

    /// 0 to 1 while exporting.
    var progress: Float {
        if let session { return session.progress }
        lock.lock(); defer { lock.unlock() }
        return encodeProgress
    }

    func cancel() {
        session?.cancelExport()
        session = nil
        lock.lock()
        cancelled = true
        let reader = self.reader, writer = self.writer
        lock.unlock()
        reader?.cancelReading()
        writer?.cancelWriting()
    }

    /// Writes the finished video to `project.outputURL` (replacing it).
    func render(_ project: RecordingProject) async throws {
        cancel()
        let sourceDuration = (try? await AVURLAsset(url: project.screenURL).load(.duration).seconds) ?? 0
        let kept = project.keptPieces(duration: sourceDuration)
        guard !kept.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let isFull = kept.count == 1 && kept[0].start < 0.01 && kept[0].end >= sourceDuration - 0.01 && kept[0].speed == 1
        let style = project.edit?.style
        let changesSound = style.map { $0.muted || $0.volume < 0.999 } ?? false
        let changesSpeed = kept.contains { $0.speed != 1 }

        let output = project.outputURL
        let fm = FileManager.default
        try? fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = output.deletingLastPathComponent().appendingPathComponent(".parker-\(UUID().uuidString).mp4")

        // Camera hidden and never shown by a scene: nothing to draw, the video is copied
        let cameraUsed = project.layout.visible || !(project.edit?.scenes.isEmpty ?? true)
        var built = try await RecordingComposer.build(project, pieces: isFull ? nil : kept, withCamera: cameraUsed)

        // Export quality: a smaller size than the recording means re-encoding
        let limit = project.effectiveExportHeight
        var tooBig = false
        if built.videoComposition == nil,
           let track = try? await AVURLAsset(url: project.screenURL).loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize) {
            tooBig = limit > 0 && min(natural.width, natural.height) > CGFloat(limit) + 1
        }

        // Nothing to draw, nothing cut, same size: the screen file is the result
        if built.videoComposition == nil && isFull && !tooBig && !changesSound {
            try fm.copyItem(at: project.screenURL, to: tmp)
            try replace(output, with: tmp)
            return
        }

        // Something to draw, smaller size, other speed or volume: our own encoder (see encodeFast)
        if built.videoComposition != nil || tooBig || changesSound || changesSpeed {
            if built.videoComposition == nil {
                built = try await RecordingComposer.build(project, pieces: isFull ? nil : kept, withCamera: false, draw: true)
            }
            guard let composition = built.videoComposition, let scene = RecordingComposer.scene(of: composition) else {
                throw RecordingProblem.unreadableRecording
            }
            let size = scene.outputSize(limit: limit)
            let mix = await RecordingComposer.audioMix(for: built.asset, style: style)
            lock.lock(); cancelled = false; encodeProgress = 0; lock.unlock()
            do {
                try await encodeFast(built, composition: RecordingComposer.videoComposition(composition, scene: scene, size: size),
                                     audioMix: mix, styled: project.edit?.needsDrawing ?? false,
                                     outputSize: size, screenURL: project.screenURL, to: tmp)
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
            try replace(output, with: tmp)
            return
        }

        // Only cuts: the pieces are copied, nothing is re-encoded
        guard let session = AVAssetExportSession(asset: built.asset, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileWriteUnknown)
        }
        session.outputURL = tmp
        session.outputFileType = .mp4
        session.videoComposition = built.videoComposition
        session.shouldOptimizeForNetworkUse = true
        self.session = session

        // Watchdog: an export that no longer moves for a minute is stopped and reported
        var stalled = false
        let watchdog = Task.detached {
            var last: Float = -1
            var still = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let now = session.progress
                if now > last { last = now; still = 0 } else { still += 1 }
                if still >= 60 { session.cancelExport(); return true }
            }
            return false
        }
        await session.export()
        watchdog.cancel()
        stalled = await watchdog.value
        self.session = nil
        guard session.status == .completed else {
            try? fm.removeItem(at: tmp)
            if stalled { throw RecordingProblem.stalled }
            if session.status == .cancelled { throw CancellationError() }
            throw session.error ?? CocoaError(.fileWriteUnknown)
        }
        try replace(output, with: tmp)
    }

    /// True when this Mac's H.264 encoder accepts `key` for a video of this size.
    static func encoderSupports(_ key: CFString, width: Int, height: Int) -> Bool {
        var supported: CFDictionary?
        var encoderID: CFString?
        let status = VTCopySupportedPropertyDictionaryForEncoder(
            width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, encoderIDOut: &encoderID, supportedPropertiesOut: &supported)
        guard status == noErr, let dict = supported as? [String: Any] else { return false }
        return dict[key as String] != nil
    }

    /// Reads the composition (drawn by the compositor) and encodes it with the hardware
    /// encoder set to favour speed, at about the bit rate of the original recording.
    /// AVAssetExportSession's "highest quality" preset encoded several times slower.
    private func encodeFast(_ built: RecordingComposer.Built, composition: AVVideoComposition, audioMix: AVAudioMix?,
                            styled: Bool, outputSize: CGSize, screenURL: URL, to url: URL) async throws {
        let asset = built.asset
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let size = outputSize
        let duration = max(0.01, built.duration.seconds)

        // Bit rate of the original screen file, within sensible limits
        var bitRate = Double(size.width * size.height) * 30 * 0.12
        if let track = try? await AVURLAsset(url: screenURL).loadTracks(withMediaType: .video).first,
           let rate = try? await track.load(.estimatedDataRate), rate > 0,
           let natural = try? await track.load(.naturalSize) {
            // Same quality per pixel as the recording, fewer pixels when the size is reduced
            let shrink = Double(size.width * size.height) / Double(max(natural.width * natural.height, 1))
            // Zooms and moving backgrounds change every pixel: never too low for them
            let floor = styled ? Double(size.width * size.height) * 30 * 0.08 : 0
            bitRate = max(Double(rate) * 1.1 * min(1, shrink), floor)
        }
        bitRate = min(max(bitRate, 4_000_000), 60_000_000)

        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        videoOut.videoComposition = composition
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { throw CocoaError(.fileReadUnknown) }
        reader.add(videoOut)

        var audioOut: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty {
            let out = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            out.audioMix = audioMix
            out.audioTimePitchAlgorithm = .spectral   // voices keep their pitch at other speeds
            if reader.canAdd(out) { reader.add(out); audioOut = out }
        }

        let writer = try AVAssetWriter(url: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let width = Int(size.width) & ~1, height = Int(size.height) & ~1
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: Int(bitRate),
            AVVideoExpectedSourceFrameRateKey: 30,
            AVVideoMaxKeyFrameIntervalKey: 60,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        ]
        // Only some encoders (Apple silicon) know this key. Asking another one for it throws an
        // Objective-C exception that ends the app: the export "crashed" on Intel Macs.
        if Self.encoderSupports(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, width: width, height: height) {
            compression[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String] = true
        }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compression,
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RecordingProblem.unreadableRecording
        }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoIn) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 160000,
            ])
            if writer.canAdd(input) { writer.add(input); audioIn = input }
        }

        lock.lock()
        let stop = cancelled
        self.reader = reader
        self.writer = writer
        lock.unlock()
        if stop { throw CancellationError() }

        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        var tracks = [MediaPump.Track(output: videoOut, input: videoIn, onSample: { [weak self] time in
            guard let self else { return }
            self.lock.lock()
            self.encodeProgress = Float(min(1, time.seconds / duration))
            self.lock.unlock()
        })]
        if let audioOut, let audioIn {
            tracks.append(MediaPump.Track(output: audioOut, input: audioIn))
        }
        let outcome = await MediaPump.run(tracks, reader: reader, writer: writer)

        lock.lock()
        let wasCancelled = cancelled
        self.reader = nil
        self.writer = nil
        lock.unlock()
        if wasCancelled { throw CancellationError() }
        if outcome == .stalled {
            reader.cancelReading()
            writer.cancelWriting()
            throw RecordingProblem.stalled
        }
        if writer.status == .failed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        guard reader.status == .completed else {
            writer.cancelWriting()
            throw reader.error ?? CocoaError(.fileReadUnknown)
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private func replace(_ url: URL, with tmp: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
    }
}

// MARK: - Compositor

final class SceneInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let screenTrackID: CMPersistentTrackID
    let cameraTrackID: CMPersistentTrackID
    let scene: RenderScene

    init(timeRange: CMTimeRange, screenTrackID: CMPersistentTrackID, cameraTrackID: CMPersistentTrackID, scene: RenderScene) {
        self.timeRange = timeRange
        self.screenTrackID = screenTrackID
        self.cameraTrackID = cameraTrackID
        self.scene = scene
        var ids = [NSNumber(value: screenTrackID)]
        if cameraTrackID != kCMPersistentTrackID_Invalid { ids.append(NSNumber(value: cameraTrackID)) }
        self.requiredSourceTrackIDs = ids
    }
}

final class SceneCompositor: NSObject, AVVideoCompositing {
    // Frames stay in the video's own format (YUV 4:2:0, what the decoder gives and the encoder
    // takes): no full-frame conversion to RGB and back for every frame. BGRA is still accepted.
    private static let pixelFormats: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA,
        ],
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    private static let outputFormat: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    var sourcePixelBufferAttributes: [String: Any]? { Self.pixelFormats }
    var requiredPixelBufferAttributesForRenderContext: [String: Any] { Self.outputFormat }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    // The screen is only recorded when it changes, so the sound often goes on after the last
    // image. There is no source frame there: the last one stays on screen.
    private var lastScreen: CVPixelBuffer?
    private let lastLock = NSLock()

    private func screenFrame(_ request: AVAsynchronousVideoCompositionRequest, _ instruction: SceneInstruction) -> CIImage {
        lastLock.lock()
        defer { lastLock.unlock() }
        if let buffer = request.sourceFrame(byTrackID: instruction.screenTrackID) { lastScreen = buffer }
        if let lastScreen { return CIImage(cvPixelBuffer: lastScreen, options: SceneRenderer.raw) }
        return CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(origin: .zero, size: instruction.scene.source))
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let instruction = request.videoCompositionInstruction as? SceneInstruction,
                  let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: RecordingProblem.noDrawingMemory)
                return
            }
            let screen = screenFrame(request, instruction)
            let camera = instruction.cameraTrackID == kCMPersistentTrackID_Invalid ? nil
                : request.sourceFrame(byTrackID: instruction.cameraTrackID).map { CIImage(cvPixelBuffer: $0, options: SceneRenderer.raw) }
            let size = CGSize(width: CVPixelBufferGetWidth(output), height: CVPixelBufferGetHeight(output))
            let t = request.compositionTime.seconds
            let time = instruction.scene.map?.source(t) ?? t
            let renderer = SceneRenderer.shared
            let image = renderer.render(instruction.scene, screen: screen, camera: camera, time: time, size: size)
            renderer.context.render(image, to: output, bounds: CGRect(origin: .zero, size: size), colorSpace: nil)
            request.finish(withComposedVideoFrame: output)
        }
    }
}
