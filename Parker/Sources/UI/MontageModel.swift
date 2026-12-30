import Cocoa
import AVFoundation
import SwiftUI

/// Position of the playhead, apart from the model: it moves 30 times per second while playing
/// and only the time label and the timeline need to know.
final class Playhead: ObservableObject {
    @Published var time = 0.0
    @Published var playing = false
}

enum MontageSelection: Equatable {
    case none, clip(Int), zoom(String), scene(String), shape(String), caption(String)
}

enum MontageTab: String, CaseIterable { case style, transcription, clips }
enum StyleTab: String, CaseIterable { case background, camera, sound, cursor, keyboard, captions }

struct MontagePreset: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var style: VideoStyle

    static var all: [MontagePreset] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "montagePresets") else { return [] }
            return (try? JSONDecoder().decode([MontagePreset].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "montagePresets") }
    }
}

/// Everything the editing window shows and changes.
final class MontageModel: ObservableObject {
    @Published private(set) var project: RecordingProject
    @Published var selection: MontageSelection = .none
    @Published var tab: MontageTab = .style
    @Published var styleTab: StyleTab = .background
    @Published var cropping = false
    @Published var previewQuality = 2          // 1: full, 2: half, 4: quarter
    @Published var playbackRate = 1.0
    @Published var timelineZoom = 1.0
    @Published var presets = MontagePreset.all
    @Published private(set) var duration = 0.0
    @Published private(set) var source = CGSize(width: 16, height: 9)
    @Published private(set) var thumbnails: [CGImage] = []
    @Published private(set) var loaded = false
    @Published private(set) var loadError: String?
    @Published private(set) var cameraMissing = false
    @Published private(set) var hasSound = false
    @Published private(set) var input: InputTrack?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var exportProgress: Double?
    @Published private(set) var transcription: Double?
    @Published var snapshotFrame: CGImage?     // design review only (--render-editor)

    let playhead = Playhead()
    let player = AVPlayer()
    var onRendered: ((URL, URL?) -> Void)?
    var onFailure: ((Error, [() -> Void]) -> Void)?
    var onIdle: (() -> Void)?

    private var base: AVVideoComposition?
    private(set) var focus = FocusPath(nil)
    private var timeObserver: Any?
    private var refreshWork: DispatchWorkItem?
    private var saveWork: DispatchWorkItem?

    init(project: RecordingProject) { self.project = project }

    var edit: EditSettings { project.edit ?? EditSettings() }
    var style: VideoStyle { edit.style }
    var hasCamera: Bool { project.hasCamera && !cameraMissing }
    var segments: [Segment] { project.allSegments(duration: duration) }
    var trimEnd: Double { project.trimEnd ?? duration }

    // MARK: - Loading

    func load() async {
        do {
            let built = try await RecordingComposer.build(project, draw: true)
            let scene = RecordingComposer.scene(of: built.videoComposition)
            let sound = !((try? await built.asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty
            let mix = await RecordingComposer.audioMix(for: built.asset, style: project.edit?.style)
            await MainActor.run {
                self.base = built.videoComposition
                self.source = scene?.source ?? CGSize(width: 16, height: 9)
                self.input = scene?.input
                self.focus = scene?.focus ?? FocusPath(nil)
                self.cameraMissing = self.project.hasCamera && !(scene?.hasCamera ?? false)
                self.hasSound = sound
                self.duration = max(0.1, built.duration.seconds)
                let item = AVPlayerItem(asset: built.asset)
                item.audioTimePitchAlgorithm = .spectral
                item.audioMix = mix
                self.player.replaceCurrentItem(with: item)
                self.loaded = true
                self.refreshNow()
                self.observeTime()
                // A first version is written behind the editor, so the video is in the history
                // even if Parker quits before the export
                if !self.isRendered, !FileManager.default.fileExists(atPath: self.project.outputPath) { self.startRender() }
            }
            let frames = await Self.thumbnails(of: project.screenURL, count: 24)
            await MainActor.run { self.thumbnails = frames }
        } catch {
            await MainActor.run { self.loadError = RecordingProblem.explain(error) }
        }
    }

    /// The scene as it is being edited. While cropping: the whole recording, without anything else.
    var scene: RenderScene {
        var p = project
        if cropping { p.edit = EditSettings(); p.layout.visible = false }
        var s = RenderScene(project: p, source: source, input: nil, hasCamera: hasCamera, map: nil)
        s.input = input
        s.focus = focus
        return s
    }

    /// Redraws the preview, 20 times per second at most while a slider moves.
    private func refresh() {
        guard refreshWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.refreshWork = nil
            self?.refreshNow()
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    func refreshNow() {
        guard let base, let item = player.currentItem else { return }
        let scene = self.scene, full = scene.canvasSize
        let k = 1 / CGFloat(previewQuality)
        // Never smaller than what the window shows sharply enough to read
        let fit = max(k, min(1, 480 / max(1, min(full.width, full.height))))
        item.videoComposition = RecordingComposer.videoComposition(
            base, scene: scene, size: RenderScene.even(CGSize(width: full.width * fit, height: full.height * fit)))
        if player.rate == 0 {
            player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    private static func thumbnails(of url: URL, count: Int) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.seconds > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 200, height: 200)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        var images: [CGImage] = []
        for i in 0..<count {
            let t = CMTime(seconds: duration.seconds * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: t).image { images.append(image) }
        }
        return images
    }

    // MARK: - Changes, undo and redo

    private struct State: Equatable {
        var trimStart: Double, trimEnd: Double?, segments: [Segment]?, layout: CameraLayout, quality: Int?, edit: EditSettings?
    }
    private var undoStack: [State] = []
    private var redoStack: [State] = []
    private var lastChange: (key: String, date: Date) = ("", .distantPast)

    private var state: State {
        State(trimStart: project.trimStart, trimEnd: project.trimEnd, segments: project.segments,
              layout: project.layout, quality: project.exportMaxHeight, edit: project.edit)
    }

    /// Every edit goes through here. Changes with the same `key` in a row (dragging a slider)
    /// count as one for Annuler.
    func change(_ key: String = "", _ body: (inout RecordingProject) -> Void) {
        let before = state
        var next = project
        body(&next)
        project = next
        guard state != before else { return }
        let now = Date()
        if key.isEmpty || key != lastChange.key || now.timeIntervalSince(lastChange.date) > 0.8 {
            undoStack.append(before)
            if undoStack.count > 80 { undoStack.removeFirst() }
            redoStack = []
        }
        lastChange = (key, now)
        changed()
    }

    func changeEdit(_ key: String = "", _ body: (inout EditSettings) -> Void) {
        change(key) { p in
            var e = p.edit ?? EditSettings()
            body(&e)
            p.edit = e
        }
    }

    func bind<T>(_ path: WritableKeyPath<VideoStyle, T>) -> Binding<T> {
        Binding(get: { self.style[keyPath: path] },
                set: { value in self.changeEdit("style \(path.hashValue)") { $0.style[keyPath: path] = value } })
    }

    private func changed() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        isRendered = false
        refresh()
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.project.save() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func restore(_ s: State) {
        project.trimStart = s.trimStart
        project.trimEnd = s.trimEnd
        project.segments = s.segments
        project.layout = s.layout
        project.exportMaxHeight = s.quality
        project.edit = s.edit
        lastChange = ("", .distantPast)
        if !selectionExists { selection = .none }
        updateSound()
        changed()
    }

    private var selectionExists: Bool {
        switch selection {
        case .none: return true
        case .clip(let i): return segments.indices.contains(i)
        case .zoom(let id): return edit.zooms.contains { $0.id == id }
        case .scene(let id): return edit.scenes.contains { $0.id == id }
        case .shape(let id): return edit.shapes.contains { $0.id == id }
        case .caption(let id): return edit.captions.contains { $0.id == id }
        }
    }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(state)
        restore(s)
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(state)
        restore(s)
    }

    func updateSound() {
        guard let item = player.currentItem else { return }
        let style = self.style
        Task { @MainActor in item.audioMix = await RecordingComposer.audioMix(for: item.asset, style: style) }
    }

    // MARK: - Playback

    private func observeTime() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        let t = player.currentTime().seconds
        guard t.isFinite else { return }
        if player.rate > 0 {
            if t >= trimEnd - 0.02 { return stopAtStart() }
            if let piece = segments.first(where: { t >= $0.start && t < $0.end }) {
                if piece.removed {
                    // Jump over a removed piece, like in the final video
                    if piece.end >= trimEnd - 0.02 { return stopAtStart() }
                    player.seek(to: CMTime(seconds: piece.end, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                } else {
                    let rate = Float((piece.speed ?? 1) * playbackRate)
                    if abs(player.rate - rate) > 0.01 { player.rate = rate }
                }
            }
        }
        playhead.time = t
        playhead.playing = player.rate > 0
    }

    private func stopAtStart() {
        player.pause()
        seek(project.trimStart)
    }

    func togglePlay() {
        guard loaded, !cropping else { return }
        if player.rate > 0 {
            player.pause()
        } else {
            if playhead.time >= trimEnd - 0.05 || playhead.time < project.trimStart { seek(project.trimStart) }
            let piece = segments.first { playhead.time >= $0.start && playhead.time < $0.end }
            player.rate = Float((piece?.speed ?? 1) * playbackRate)
        }
        playhead.playing = player.rate > 0
    }

    func setPlaybackRate(_ rate: Double) {
        playbackRate = rate
        if player.rate > 0 { tick() }
    }

    func seek(_ t: Double) {
        let t = min(max(t, 0), max(0, duration - 0.01))
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        playhead.time = t
        playhead.playing = player.rate > 0
    }

    /// Previous or next stop: start, end, cuts and markers.
    func jump(_ direction: Int) {
        let stops = ([project.trimStart, trimEnd] + segments.map(\.start) + edit.markers)
            .filter { $0 >= project.trimStart && $0 <= trimEnd }.sorted()
        let t = playhead.time
        seek(direction > 0 ? stops.first { $0 > t + 0.05 } ?? trimEnd : stops.last { $0 < t - 0.05 } ?? project.trimStart)
    }

    func step(_ frames: Int) {
        player.pause()
        seek(playhead.time + Double(frames) / 30)
    }

    /// Time in the finished video (cuts and speeds counted).
    func finalTime(_ t: Double) -> Double {
        project.keptPieces(duration: duration).reduce(0) { $0 + max(0, min(t, $1.end) - $1.start) / $1.speed }
    }

    var finalDuration: Double { project.keptPieces(duration: duration).reduce(0) { $0 + $1.length } }

    // MARK: - Clips

    var canSplit: Bool { segments.contains { playhead.time > $0.start + 0.1 && playhead.time < $0.end - 0.1 } }

    func split() {
        let t = playhead.time
        var list = segments
        guard let i = list.firstIndex(where: { t > $0.start + 0.1 && t < $0.end - 0.1 }) else { return }
        player.pause()
        var right = list[i]
        right.start = t
        list[i].end = t
        list.insert(right, at: i + 1)
        change { $0.segments = list }
        selection = .clip(i + 1)
    }

    func toggleRemoved(_ i: Int) {
        var list = segments
        guard list.indices.contains(i) else { return }
        list[i].removed.toggle()
        setSegments(list)
    }

    private func setSegments(_ list: [Segment]) {
        var check = project
        check.segments = list
        guard !check.keptPieces(duration: duration).isEmpty else {
            Toast.show(message: "Il faut garder au moins un passage", style: .error)
            return
        }
        change { $0.segments = list }
    }

    func setSpeed(_ i: Int, _ speed: Double) {
        var list = segments
        guard list.indices.contains(i) else { return }
        list[i].speed = speed == 1 ? nil : speed
        change { $0.segments = list }
    }

    func mergeWithNext(_ i: Int) {
        var list = segments
        guard i + 1 < list.count else { return }
        list[i].end = list[i + 1].end
        list.remove(at: i + 1)
        change { $0.segments = list }
        selection = .clip(i)
    }

    func moveCut(_ i: Int, to t: Double) {
        var list = segments
        guard i + 1 < list.count else { return }
        let v = min(max(t, list[i].start + 0.1), list[i + 1].end - 0.1)
        list[i].end = v
        list[i + 1].start = v
        change("cut \(i)") { $0.segments = list }
        seek(v)
    }

    func setTrim(start: Double? = nil, end: Double? = nil) {
        player.pause()
        let least = min(0.3, duration / 2)
        change(start != nil ? "trimStart" : "trimEnd") { p in
            if let start { p.trimStart = min(max(0, start), (p.trimEnd ?? duration) - least) }
            if let end {
                let v = max(min(duration, end), p.trimStart + least)
                p.trimEnd = v >= duration - 0.01 ? nil : v
            }
        }
        seek(start != nil ? project.trimStart : trimEnd - 0.02)
    }

    /// Cuts a passage out of the video (a sentence of the transcription).
    func remove(from a: Double, to b: Double, removed: Bool) {
        var list: [Segment] = []
        for s in segments {
            if s.end <= a + 0.01 || s.start >= b - 0.01 { list.append(s); continue }
            func piece(_ x: Double, _ y: Double, _ cut: Bool) { if y - x > 0.02 { list.append(Segment(start: x, end: y, removed: cut, speed: s.speed)) } }
            piece(s.start, max(a, s.start), s.removed)
            piece(max(a, s.start), min(b, s.end), removed)
            piece(min(b, s.end), s.end, s.removed)
        }
        // Neighbours that are the same again become one piece
        var merged: [Segment] = []
        for s in list {
            if let last = merged.last, last.removed == s.removed, last.speed == s.speed, abs(last.end - s.start) < 0.03 {
                merged[merged.count - 1].end = s.end
            } else { merged.append(s) }
        }
        setSegments(merged)
        selection = .none
    }

    func isRemoved(_ a: Double, _ b: Double) -> Bool {
        let mid = (a + b) / 2
        return segments.first { mid >= $0.start && mid < $0.end }?.removed ?? false
    }

    // MARK: - Zoom, scene, shape and caption segments

    /// Free room around `t` in a track where segments cannot overlap.
    private func room<S: TimedSegment>(_ list: [S], at t: Double, length: Double) -> (Double, Double)? {
        guard !list.contains(where: { t >= $0.start && t < $0.end }) else { return nil }
        let lo = list.filter { $0.end <= t }.map(\.end).max() ?? 0
        let hi = list.filter { $0.start > t }.map(\.start).min() ?? duration
        let end = min(hi, t + length), start = max(lo, min(t, end - length))
        return end - start >= 0.3 ? (start, end) : nil
    }

    private func full() { Toast.show(message: "Il y a déjà un segment à cet endroit", style: .info) }

    func addZoom(at t: Double? = nil) {
        guard let (a, b) = room(edit.zooms, at: t ?? playhead.time, length: 2.5) else { return full() }
        let zoom = ZoomSegment(start: a, end: b, auto: !focus.isEmpty)
        changeEdit { $0.zooms.append(zoom) }
        selection = .zoom(zoom.id)
    }

    func addScene(at t: Double? = nil) {
        guard hasCamera else {
            Toast.show(message: "Les scènes demandent une vidéo enregistrée avec la caméra", style: .info)
            return
        }
        guard let (a, b) = room(edit.scenes, at: t ?? playhead.time, length: 3) else { return full() }
        let scene = SceneSegment(start: a, end: b)
        changeEdit { $0.scenes.append(scene) }
        selection = .scene(scene.id)
    }

    /// Bubble in a corner, with the same margin on both sides. 0 to 3: top left, top right, bottom left, bottom right.
    func placeCamera(corner: Int) {
        let canvas = scene.canvasSize, short = min(canvas.width, canvas.height)
        let from = CGFloat(project.layout.size) * short / 2 + short * 0.05
        let x = Double(from / canvas.width), y = Double(from / canvas.height)
        change {
            $0.layout.centerX = corner % 2 == 0 ? x : 1 - x
            $0.layout.centerY = corner < 2 ? y : 1 - y
        }
    }

    func addShape(_ kind: ShapeKind) {
        let a = min(playhead.time, max(0, duration - 0.5))
        var shape = ShapeSegment(start: a, end: min(duration, a + 3), kind: kind)
        if kind == .arrow { shape.y1 = 0.6; shape.y2 = 0.4 }
        if kind == .text { shape.y1 = 0.44; shape.y2 = 0.56 }
        changeEdit { $0.shapes.append(shape) }
        selection = .shape(shape.id)
        player.pause()
        seek(a + min(0.2, (shape.end - a) / 2))
    }

    /// One zoom per group of clicks.
    func zoomOnClicks() {
        guard let clicks = input?.clicks, !clicks.isEmpty else {
            Toast.show(message: "Aucun clic enregistré dans cette vidéo", style: .info)
            return
        }
        var groups: [(Double, Double)] = []
        for click in clicks.sorted(by: { $0.t < $1.t }) {
            if let last = groups.last, click.t - last.1 < 2.5 { groups[groups.count - 1].1 = click.t } else { groups.append((click.t, click.t)) }
        }
        let zooms = groups.map { ZoomSegment(start: max(0, $0.0 - 0.7), end: min(duration, $0.1 + 1.5)) }.filter { $0.end - $0.start > 0.5 }
        changeEdit { $0.zooms = zooms }
        Toast.show(message: "\(zooms.count) zoom\(zooms.count > 1 ? "s" : "") ajouté\(zooms.count > 1 ? "s" : "")")
    }

    func updateZoom(_ id: String, _ key: String = "zoom", _ body: (inout ZoomSegment) -> Void) {
        changeEdit(key + id) { e in if let i = e.zooms.firstIndex(where: { $0.id == id }) { body(&e.zooms[i]) } }
    }
    func updateScene(_ id: String, _ key: String = "scene", _ body: (inout SceneSegment) -> Void) {
        changeEdit(key + id) { e in if let i = e.scenes.firstIndex(where: { $0.id == id }) { body(&e.scenes[i]) } }
    }
    func updateShape(_ id: String, _ key: String = "shape", _ body: (inout ShapeSegment) -> Void) {
        changeEdit(key + id) { e in if let i = e.shapes.firstIndex(where: { $0.id == id }) { body(&e.shapes[i]) } }
    }
    func updateCaption(_ id: String, _ key: String = "caption", _ body: (inout Caption) -> Void) {
        changeEdit(key + id) { e in if let i = e.captions.firstIndex(where: { $0.id == id }) { body(&e.captions[i]) } }
    }

    /// Moves or resizes the selected kind of segment. `overlap`: segments may cover each other.
    func place(_ target: MontageSelection, start: Double, end: Double) {
        func bounded<S: TimedSegment>(_ list: [S], _ id: String, overlap: Bool) -> (Double, Double)? {
            guard let me = list.first(where: { $0.id == id }) else { return nil }
            let lo = overlap ? 0 : list.filter { $0.id != id && $0.end <= me.start + 0.001 }.map(\.end).max() ?? 0
            let hi = overlap ? duration : list.filter { $0.id != id && $0.start >= me.end - 0.001 }.map(\.start).min() ?? duration
            var a = start, b = end
            let moving = abs((b - a) - (me.end - me.start)) < 0.0001
            if moving {
                let length = b - a
                a = min(max(a, lo), hi - length)
                b = a + length
            } else {
                a = min(max(a, lo), me.end - 0.3)
                b = max(min(b, hi), me.start + 0.3)
            }
            return (a, b)
        }
        switch target {
        case .zoom(let id):
            if let r = bounded(edit.zooms, id, overlap: false) { updateZoom(id, "move") { $0.start = r.0; $0.end = r.1 } }
        case .scene(let id):
            if let r = bounded(edit.scenes, id, overlap: false) { updateScene(id, "move") { $0.start = r.0; $0.end = r.1 } }
        case .shape(let id):
            if let r = bounded(edit.shapes, id, overlap: true) { updateShape(id, "move") { $0.start = r.0; $0.end = r.1 } }
        case .caption(let id):
            if let r = bounded(edit.captions, id, overlap: false) { updateCaption(id, "move") { $0.start = r.0; $0.end = r.1 } }
        case .clip, .none: break
        }
    }

    func deleteSelection() {
        switch selection {
        case .none: return
        case .clip(let i):
            guard segments.count > 1 else {
                Toast.show(message: "Coupe d'abord la vidéo (⌘B) pour retirer un passage", style: .info)
                return
            }
            return toggleRemoved(i)
        case .zoom(let id): changeEdit { $0.zooms.removeAll { $0.id == id } }
        case .scene(let id): changeEdit { $0.scenes.removeAll { $0.id == id } }
        case .shape(let id): changeEdit { $0.shapes.removeAll { $0.id == id } }
        case .caption(let id): changeEdit { $0.captions.removeAll { $0.id == id } }
        }
        selection = .none
    }

    func toggleMarker() {
        let t = playhead.time
        changeEdit { e in
            if let i = e.markers.firstIndex(where: { abs($0 - t) < 0.1 }) { e.markers.remove(at: i) } else {
                e.markers = (e.markers + [t]).sorted()
            }
        }
    }

    // MARK: - Transcription

    private var transcriber: Transcriber?
    private var transcriptionTask: Task<Void, Never>?

    func transcribe(language: String) {
        guard transcription == nil else { return }
        transcription = 0
        let transcriber = Transcriber()
        self.transcriber = transcriber
        let url = project.screenURL
        transcriptionTask = Task { [weak self] in
            do {
                let captions = try await transcriber.run(url: url, language: language) { p in
                    DispatchQueue.main.async { if self?.transcription != nil { self?.transcription = p } }
                }
                await MainActor.run {
                    self?.transcription = nil
                    self?.changeEdit { $0.captions = captions; $0.style.showCaptions = true }
                }
            } catch {
                await MainActor.run {
                    self?.transcription = nil
                    if !(error is CancellationError) {
                        Toast.show(message: error.localizedDescription, style: .error, duration: 7)
                    }
                }
            }
        }
    }

    func cancelTranscription() {
        transcriptionTask?.cancel()
        transcription = nil
    }

    // MARK: - Presets and backgrounds

    func savePreset(named name: String) {
        presets.append(MontagePreset(name: name, style: style))
        MontagePreset.all = presets
    }

    func deletePreset(_ id: String) {
        presets.removeAll { $0.id == id }
        MontagePreset.all = presets
    }

    func apply(_ preset: VideoStyle) {
        changeEdit { $0.style = preset }
        updateSound()
    }

    /// Copies a picture into Parker's folder, so it is still there if the original moves.
    private func keep(_ url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let folder = RecordingProject.projectsDirectory.deletingLastPathComponent().appendingPathComponent("Backgrounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
        do { try FileManager.default.copyItem(at: url, to: copy) } catch { return nil }
        return copy.path
    }

    func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let path = keep(url) else {
            Toast.show(message: "Cette image ne peut pas être lue", style: .error)
            return
        }
        changeEdit { $0.style.imagePath = path; $0.style.background = .image; Self.addMargin(&$0.style) }
    }

    func setBackground(_ kind: BackgroundKind) {
        if kind == .image, style.imagePath == nil { return chooseBackgroundImage() }
        var desktop = style.desktopPath
        if kind == .desktop {
            guard let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen), let path = keep(url) else {
                Toast.show(message: "Le fond de ton bureau n'est pas une image lisible", style: .error)
                return
            }
            desktop = path
        }
        changeEdit {
            $0.style.background = kind
            $0.style.desktopPath = desktop
            if kind != .none { Self.addMargin(&$0.style) }
        }
    }

    /// A background is only visible around the screen: the first one brings a margin with it.
    private static func addMargin(_ style: inout VideoStyle) {
        if style.padding == 0, style.aspect == .auto {
            style.padding = 0.3
            if style.rounding == 0 { style.rounding = 0.25 }
        }
    }

    // MARK: - Export

    private var renderer: RecordingRenderer?
    private(set) var isRendered = false
    private var waiting: [() -> Void] = []
    private var progressTimer: Timer?
    private var renamedFrom: URL?
    var isRendering: Bool { renderer != nil }

    func setAlreadyRendered(_ value: Bool) { isRendered = value }

    /// Runs `action` once the finished video matches the edits.
    func whenReady(_ action: @escaping () -> Void) {
        if isRendered && renderer == nil { return action() }
        waiting.append(action)
        // An edit during the export: start again with the last version
        if renderer == nil || !renderIsCurrent { startRender() }
    }

    private var renderedState: State?
    var renderIsCurrent: Bool { renderedState == state }

    func cancelExport() {
        waiting = []
        renderer?.cancel()
        endRender()
    }

    private func endRender() {
        renderer = nil
        progressTimer?.invalidate()
        progressTimer = nil
        exportProgress = nil
    }

    func startRender() {
        renderer?.cancel()
        if !waiting.isEmpty { player.pause() }
        let renderer = RecordingRenderer()
        self.renderer = renderer
        renderedState = state
        exportProgress = waiting.isEmpty ? nil : 0
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, let r = self.renderer else { return }
            // Shown only when someone asked for the video
            self.exportProgress = self.waiting.isEmpty ? nil : Double(r.progress)
        }
        let snapshot = project
        snapshot.save()
        Task { [self] in
            do {
                try await renderer.render(snapshot)
                await MainActor.run {
                    guard self.renderer === renderer else { return }
                    self.endRender()
                    self.onRendered?(snapshot.outputURL, self.renamedFrom)
                    self.renamedFrom = nil
                    if self.renderIsCurrent {
                        self.isRendered = true
                        let actions = self.waiting
                        self.waiting = []
                        actions.forEach { $0() }
                    } else if !self.waiting.isEmpty {
                        self.startRender()
                    }
                    self.onIdle?()
                }
            } catch is CancellationError {
            } catch {
                await MainActor.run {
                    guard self.renderer === renderer else { return }
                    self.endRender()
                    let actions = self.waiting
                    self.waiting = []
                    self.onFailure?(error, actions)
                    self.onIdle?()
                }
            }
        }
    }

    func retry(_ actions: [() -> Void]) {
        waiting = actions
        startRender()
    }

    func useOriginal(_ actions: [() -> Void]) {
        let fm = FileManager.default, output = project.outputURL
        do {
            if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
            try fm.copyItem(at: project.screenURL, to: output)
            onRendered?(output, renamedFrom)
            renamedFrom = nil
            isRendered = true
            actions.forEach { $0() }
            Toast.show(message: "Vidéo d'origine utilisée")
        } catch {
            Toast.show(message: "Impossible d'utiliser la vidéo d'origine : \(RecordingProblem.explain(error))", style: .error, duration: 6)
        }
    }

    /// New file name, without the extension. Returns the name really used.
    func rename(_ raw: String) -> String {
        let old = project.outputURL, current = old.deletingPathExtension().lastPathComponent
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty, clean != current else { return current }
        let folder = old.deletingLastPathComponent()
        var dest = folder.appendingPathComponent(clean).appendingPathExtension("mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent("\(clean) \(n)").appendingPathExtension("mp4")
            n += 1
        }
        let exporting = renderer != nil
        if exporting { renderer?.cancel(); endRender() }
        if FileManager.default.fileExists(atPath: old.path) {
            do { try FileManager.default.moveItem(at: old, to: dest) } catch {
                Toast.show(message: "Impossible de renommer la vidéo", style: .error)
                return current
            }
            project.outputPath = dest.path
            onRendered?(dest, old)
        } else {
            project.outputPath = dest.path
            renamedFrom = renamedFrom ?? old
        }
        project.save()
        if exporting { startRender() }
        return dest.deletingPathExtension().lastPathComponent
    }

    func close() {
        cancelTranscription()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver); self.timeObserver = nil }
        player.replaceCurrentItem(with: nil)
        saveWork?.cancel()
        project.save()
    }

    /// The video was put in the trash: nothing must be written any more.
    func discard() {
        cancelTranscription()
        saveWork?.cancel()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver); self.timeObserver = nil }
        player.replaceCurrentItem(with: nil)
    }
}
