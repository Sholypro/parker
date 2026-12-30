import AVFoundation
import Speech

/// Turns the sound of a recording into timed captions, entirely on the Mac (Apple's on-device
/// recognition: the sound is never sent anywhere).
final class Transcriber {
    enum Problem: LocalizedError {
        case denied, noLanguage, noSound, nothingHeard
        var errorDescription: String? {
            switch self {
            case .denied: return "Autorise Parker dans Réglages Système > Confidentialité et sécurité > Reconnaissance vocale."
            case .noLanguage: return "Cette langue n'est pas installée sur ton Mac. Active la Dictée dans Réglages Système > Clavier et ajoute la langue, puis réessaie."
            case .noSound: return "Cette vidéo n'a pas de son."
            case .nothingHeard: return "Aucune parole reconnue dans cette vidéo."
            }
        }
    }

    static let languages: [(String, String)] = [("Français", "fr-FR"), ("English", "en-US"), ("Español", "es-ES")]

    private static let rate = 16_000.0
    private var task: SFSpeechRecognitionTask?

    func run(url: URL, language: String, progress: @escaping (Double) -> Void) async throws -> [Caption] {
        let status = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard status == .authorized else { throw Problem.denied }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.supportsOnDeviceRecognition else { throw Problem.noLanguage }

        let samples = try await Self.sound(of: url)
        // One request per sentence or so: long requests lose what was said before a silence
        let parts = Self.speechParts(samples)
        guard !parts.isEmpty else { throw Problem.nothingHeard }
        var words: [(String, Double, Double)] = []
        for (i, part) in parts.enumerated() {
            try Task.checkCancellation()
            words += await recognize(samples[part], offset: Double(part.lowerBound) / Self.rate, with: recognizer)
            progress(Double(i + 1) / Double(parts.count))
        }
        let captions = Self.captions(from: words)
        guard !captions.isEmpty else { throw Problem.nothingHeard }
        return captions
    }

    private static func sound(of url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw Problem.noSound }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { throw Problem.noSound }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Problem.noSound }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            // Keep the recording's own time, even if the sound starts late
            let at = Int(CMSampleBufferGetPresentationTimeStamp(buffer).seconds * rate)
            if at > samples.count, at - samples.count < Int(rate) * 3600 {
                samples += [Float](repeating: 0, count: at - samples.count)
            }
            var chunk = [Float](repeating: 0, count: count)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: &chunk)
            samples += chunk
        }
        return samples
    }

    /// Parts where someone speaks, cut on silences, 25 seconds at most.
    static func speechParts(_ samples: [Float]) -> [Range<Int>] {
        let step = Int(rate * 0.05)
        guard samples.count > step * 4 else { return [] }
        var levels: [Float] = []
        var i = 0
        while i + step <= samples.count {
            var sum: Float = 0
            for j in i..<(i + step) { sum += samples[j] * samples[j] }
            levels.append((sum / Float(step)).squareRoot())
            i += step
        }
        let sorted = levels.sorted()
        let quiet = sorted[sorted.count / 10], loud = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        let threshold = max(0.002, min(quiet + (loud - quiet) * 0.12, 0.05))
        var parts: [Range<Int>] = []
        var start: Int?, silence = 0
        func close(_ end: Int) {
            guard let s = start else { return }
            if end - s >= 4 { parts.append(max(0, s - 4) * step..<min(samples.count, (end + 5) * step)) }
            start = nil
            silence = 0
        }
        for (n, level) in levels.enumerated() {
            if level > threshold {
                if start == nil { start = n }
                silence = 0
            } else if start != nil {
                silence += 1
                if silence >= 12 { close(n - silence + 1) }
            }
            if let s = start, n - s >= 500 { close(n) }
        }
        close(levels.count)
        return parts
    }

    private func recognize(_ samples: ArraySlice<Float>, offset: Double, with recognizer: SFSpeechRecognizer) async -> [(String, Double, Double)] {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buffer.floatChannelData else { return [] }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, v) in samples.enumerated() { data[0][i] = v }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.append(buffer)
        request.endAudio()
        let length = Double(samples.count) / Self.rate

        return await withCheckedContinuation { (c: CheckedContinuation<[(String, Double, Double)], Never>) in
            let lock = NSLock()
            var done = false
            func finish(_ words: [(String, Double, Double)]) {
                lock.lock()
                let first = !done
                done = true
                lock.unlock()
                if first { c.resume(returning: words) }
            }
            task = recognizer.recognitionTask(with: request) { result, error in
                guard let result, result.isFinal else {
                    if error != nil { finish([]) }
                    return
                }
                let segments = result.bestTranscription.segments
                let timed = segments.contains { $0.timestamp > 0 }
                finish(segments.enumerated().map { i, s in
                    // Without times from the recognizer, words are spread over the sentence
                    let a = timed ? s.timestamp : length * Double(i) / Double(segments.count)
                    let b = timed ? s.timestamp + max(s.duration, 0.1) : length * Double(i + 1) / Double(segments.count)
                    return (s.substring, offset + a, offset + min(b, length))
                })
            }
            // Never wait forever on one sentence
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [weak self] in
                lock.lock()
                let pending = !done
                lock.unlock()
                if pending { self?.task?.cancel(); finish([]) }
            }
        }
    }

    /// Lines of about 45 characters, cut at the end of sentences and on silences.
    static func captions(from words: [(String, Double, Double)]) -> [Caption] {
        var result: [Caption] = []
        var current: Caption?
        for (text, start, end) in words where !text.isEmpty {
            if var c = current {
                let ended = c.text.hasSuffix(".") || c.text.hasSuffix("?") || c.text.hasSuffix("!")
                if ended || start - c.end > 0.7 || c.text.count + text.count > 45 {
                    result.append(c)
                    current = Caption(start: start, end: end, text: text)
                } else {
                    c.text += " " + text
                    c.end = max(end, c.end)
                    current = c
                }
            } else {
                current = Caption(start: start, end: end, text: text)
            }
        }
        if let current { result.append(current) }
        // Stay on screen a little, without covering the next line
        for i in result.indices {
            let next = i + 1 < result.count ? result[i + 1].start : .infinity
            result[i].end = max(result[i].start + 0.3, min(result[i].end + 0.5, next))
        }
        return result
    }
}
