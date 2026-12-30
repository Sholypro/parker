import AVFoundation

/// Copies the samples of a reader into a writer, track by track, and always comes back.
///
/// Before, each track waited for "ready for more data" callbacks. When the writer failed or was
/// cancelled in the middle, those callbacks never came again, and the export (or the end of a
/// recording) waited forever: "Préparation…" stuck, then nothing. Now the copy also ends as
/// soon as the reader or the writer fails, and when nothing has moved for `stallTimeout`.
enum MediaPump {
    enum Outcome {
        /// Every track was copied (check the reader and writer status for errors).
        case finished
        /// The reader or the writer failed or was cancelled.
        case failed
        /// Nothing moved for too long: the caller should cancel and report it.
        case stalled
    }

    struct Track {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        var onSample: ((CMTime) -> Void)?
    }

    private final class State {
        let lock = NSLock()
        var remaining: Int
        var ended = false
        var lastActivity = Date()
        var timer: DispatchSourceTimer?
        init(remaining: Int) { self.remaining = remaining }
    }

    static func run(_ tracks: [Track], reader: AVAssetReader, writer: AVAssetWriter,
                    stallTimeout: TimeInterval = 45) async -> Outcome {
        guard !tracks.isEmpty else { return .finished }
        let state = State(remaining: tracks.count)

        return await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
            func end(_ outcome: Outcome) {
                state.lock.lock()
                guard !state.ended else { state.lock.unlock(); return }
                state.ended = true
                let timer = state.timer
                state.timer = nil
                state.lock.unlock()
                timer?.cancel()
                continuation.resume(returning: outcome)
            }

            for (index, track) in tracks.enumerated() {
                var done = false
                let queue = DispatchQueue(label: "parker.pump.\(index)")
                track.input.requestMediaDataWhenReady(on: queue) {
                    guard !done else { return }
                    while track.input.isReadyForMoreMediaData {
                        guard let buffer = track.output.copyNextSampleBuffer(), track.input.append(buffer) else {
                            done = true
                            track.input.markAsFinished()
                            state.lock.lock()
                            state.remaining -= 1
                            let last = state.remaining == 0
                            state.lock.unlock()
                            if last { end(.finished) }
                            return
                        }
                        state.lock.lock()
                        state.lastActivity = Date()
                        state.lock.unlock()
                        track.onSample?(CMSampleBufferGetPresentationTimeStamp(buffer))
                    }
                }
            }

            // Watchdog: a failed or cancelled reader/writer, or no progress at all
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler {
                if writer.status == .failed || writer.status == .cancelled
                    || reader.status == .failed || reader.status == .cancelled {
                    end(.failed)
                    return
                }
                state.lock.lock()
                let idle = Date().timeIntervalSince(state.lastActivity)
                state.lock.unlock()
                if idle > stallTimeout { end(.stalled) }
            }
            state.lock.lock()
            state.timer = timer
            state.lock.unlock()
            timer.resume()
        }
    }
}

/// Plain-language reasons shown to the user when a recording cannot be finished or exported.
enum RecordingProblem: LocalizedError {
    case stalled
    case unreadableRecording
    case noFrames
    case noDrawingMemory

    var errorDescription: String? {
        switch self {
        case .stalled: return "la préparation s'est bloquée (plus rien n'avançait)"
        case .unreadableRecording: return "le fichier enregistré est illisible"
        case .noDrawingMemory: return "pas assez de mémoire pour dessiner la vidéo"
        case .noFrames: return "aucune image n'a été enregistrée"
        }
    }

    /// One short sentence for any error, in French, without technical noise.
    static func explain(_ error: Error?) -> String {
        guard let error else { return "erreur inconnue" }
        if let problem = error as? RecordingProblem { return problem.errorDescription ?? "erreur inconnue" }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return "plus assez d'espace disque" }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return "plus assez d'espace disque" }
        if ns.domain == AVFoundationErrorDomain && ns.code == AVError.diskFull.rawValue { return "plus assez d'espace disque" }
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError) {
            return "Parker n'a pas le droit d'écrire dans ce dossier"
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain, underlying.code == Int(ENOSPC) {
            return "plus assez d'espace disque"
        }
        let text = ns.localizedFailureReason ?? ns.localizedDescription
        return "erreur technique (\(text))"
    }
}
