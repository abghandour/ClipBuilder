import AVFoundation
import Foundation
import SoundAnalysis

/// How clean a video's sound is for cloning a voice: speech against the
/// pauses' noise floor, and music or crowd under the speech. Measured once
/// per video during analysis (or from the clone sheet's Measure Audio job)
/// and kept in the source cache; the clone sheet only reads it.
///
/// Clipping is not judged: ffmpeg's peak count counts occasions, not flat
/// runs, and decoded AAC never repeats a clipped sample exactly, so no cheap
/// measure tells a clipped recording from a loud limiter.
nonisolated enum VoiceAudioQuality {
    /// A video's measurements over time.
    struct Profile: Codable, Sendable, Equatable {
        /// Seconds per level frame.
        var step: Double
        /// RMS level per frame, dBFS (-90 for silence).
        var rms: [Float]
        /// Sound classification windows with confidences 0...1.
        var windows: [Window]

        struct Window: Codable, Sendable, Equatable {
            var start: Float
            var end: Float
            var music: Float
            /// Crowd, cheering, applause or chatter, whichever is highest.
            var crowd: Float
        }
    }

    /// One stretch's quality.
    struct Clip: Sendable, Equatable {
        /// Speech level over the noise floor of its pauses, dB.
        var snr: Double
        /// Confidence over the stretch, weighted by overlap, 0...1.
        var music: Double
        var crowd: Double

        var problems: [String] {
            var found: [String] = []
            if music >= 0.5 { found.append("Music under speech") }
            if crowd >= 0.4 { found.append("Crowd noise") }
            if snr < 12 { found.append("Noisy, \(Int(snr.rounded())) dB") }
            return found
        }

        /// Worth sending only when little else is there.
        var isPoor: Bool { !problems.isEmpty }
    }

    /// Posted on the main actor after new measurements are cached.
    static let measuredNotification = Notification.Name("VoiceAudioQualityMeasured")
    static let cacheVersion = "voice-quality-v4"
    static let frameSeconds = 0.1

    // MARK: Pure rules

    /// A stretch's quality; nil when the profile does not reach it.
    static func clip(_ profile: Profile, start: Double, end: Double) -> Clip? {
        guard start.isFinite, end.isFinite, profile.step.isFinite, profile.step > 0, end > start,
              end / profile.step < Double(Int.max / 2) else { return nil }
        let first = Int((max(0, start) / profile.step).rounded(.down))
        let last = min(profile.rms.count, Int((end / profile.step).rounded(.up)))
        guard last - first >= 3 else { return nil }
        let levels = profile.rms[first..<last].sorted()
        func percentile(_ fraction: Double) -> Double {
            Double(levels[min(levels.count - 1, Int(Double(levels.count - 1) * fraction))])
        }
        // Speech is the louder frames, the floor the pauses between words.
        let snr = percentile(0.75) - percentile(0.1)
        // Each window counts by how much of the stretch it covers, so a
        // jingle that ends 50 ms into a clip does not label it.
        var covered = 0.0, music = 0.0, crowd = 0.0
        for window in profile.windows {
            let overlap = min(Double(window.end), end) - max(Double(window.start), start)
            guard overlap > 0 else { continue }
            covered += overlap
            music += Double(window.music) * overlap
            crowd += Double(window.crowd) * overlap
        }
        return Clip(snr: snr, music: covered > 0 ? music / covered : 0, crowd: covered > 0 ? crowd / covered : 0)
    }

    /// What the measured sound says about noise removal for these stretches,
    /// weighted by length; nil when none was measured.
    static func noiseSuggestion(_ clips: [(quality: Clip, seconds: Double)]) -> (on: Bool, why: String)? {
        let total = clips.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return nil }
        func share(_ test: (Clip) -> Bool) -> Double {
            clips.filter { test($0.quality) }.reduce(0) { $0 + $1.seconds } / total
        }
        // Noisy in any way for most of it: on, named after the main cause.
        guard share(\.isPoor) >= 0.5 else { return (false, "Off suggested: clean audio measured") }
        let causes = [("music", share { $0.music >= 0.5 }), ("crowd noise", share { $0.crowd >= 0.4 }),
                      ("background noise", share { $0.snr < 12 })]
        let main = causes.max { $0.1 < $1.1 }?.0 ?? "background noise"
        return (true, "On suggested: \(main) measured")
    }

    // MARK: Cache

    static func cached(source: URL) -> Profile? {
        let cache = SourceIdentityCache.shared
        guard let fingerprint = try? cache.fingerprint(of: source) else { return nil }
        return cache.read(Profile.self, fingerprint: fingerprint, version: cacheVersion)
    }

    /// The cached profile, measuring it first when there is none. Two
    /// callers for one file share a single measurement.
    @concurrent
    static func measured(source: URL) async throws -> Profile {
        let fingerprint = try SourceIdentityCache.shared.fingerprint(of: source)
        return try await InFlight.shared.profile(fingerprint: fingerprint) {
            try await measure(source: source, fingerprint: fingerprint)
        }
    }

    @concurrent
    private static func measure(source: URL, fingerprint: String) async throws -> Profile {
        let cache = SourceIdentityCache.shared
        if let profile = cache.read(Profile.self, fingerprint: fingerprint, version: cacheVersion) { return profile }
        let audio = try await NormalizedAudioCache.shared.audio(source: source)
        try Task.checkCancellation()
        let rms = try await levels(audio: audio)
        try Task.checkCancellation()
        let windows = try await classify(audio: audio)
        try Task.checkCancellation()
        let profile = Profile(step: frameSeconds, rms: rms, windows: windows)
        cache.write(profile, fingerprint: fingerprint, version: cacheVersion)
        return profile
    }

    /// One measurement per file however many ask. A caller that is
    /// cancelled leaves at once; the measurement stops only when nobody is
    /// left waiting, and a later caller then starts a fresh one.
    private actor InFlight {
        static let shared = InFlight()

        private final class Entry {
            var task: Task<Void, Never>?
            var waiters: [UUID: CheckedContinuation<Profile, Error>] = [:]
        }

        private var entries: [String: Entry] = [:]
        /// Callers cancelled before they joined.
        private var cancelledEarly: Set<UUID> = []

        func profile(fingerprint: String, _ work: @escaping @Sendable () async throws -> Profile) async throws -> Profile {
            let id = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    join(fingerprint: fingerprint, id: id, continuation: continuation, work: work)
                }
            } onCancel: {
                Task { await self.leave(fingerprint: fingerprint, id: id) }
            }
        }

        private func join(fingerprint: String, id: UUID, continuation: CheckedContinuation<Profile, Error>,
                          work: @escaping @Sendable () async throws -> Profile) {
            if cancelledEarly.remove(id) != nil { continuation.resume(throwing: CancellationError()); return }
            if let entry = entries[fingerprint] { entry.waiters[id] = continuation; return }
            let entry = Entry()
            entry.waiters[id] = continuation
            entries[fingerprint] = entry
            entry.task = Task {
                let result: Result<Profile, Error>
                do { result = .success(try await work()) } catch { result = .failure(error) }
                self.finish(fingerprint: fingerprint, entry: entry, result: result)
            }
        }

        private func finish(fingerprint: String, entry: Entry, result: Result<Profile, Error>) {
            if entries[fingerprint] === entry { entries[fingerprint] = nil }
            let waiters = entry.waiters
            entry.waiters = [:]
            for continuation in waiters.values { continuation.resume(with: result) }
        }

        private func leave(fingerprint: String, id: UUID) {
            guard let entry = entries[fingerprint], let continuation = entry.waiters.removeValue(forKey: id) else {
                // Not joined yet: join turns it away. (After its answer the
                // caller no longer waits, so the id is only a stray entry.)
                cancelledEarly.insert(id)
                return
            }
            continuation.resume(throwing: CancellationError())
            if entry.waiters.isEmpty {
                entries[fingerprint] = nil
                entry.task?.cancel()
            }
        }
    }

    // MARK: Measuring

    /// RMS level per 100 ms of the 16 kHz transcription audio. One metadata
    /// printer: two writing to the same output interleave mid-line.
    @concurrent
    private static func levels(audio: URL) async throws -> [Float] {
        let samples = Int(16000 * frameSeconds)
        let output = try await FFmpeg.run([
            "-i", audio.path, "-map", "a:0", "-vn",
            "-af", "asetnsamples=\(samples),astats=metadata=1:reset=1:measure_perchannel=none:"
                + "measure_overall=RMS_level,ametadata=mode=print:file=-",
            "-f", "null", "-",
        ], timeout: 600, mediaResource: .decoding, purpose: "Voice audio quality")
        return parseLevels(output)
    }

    /// One RMS level per "frame:" block; a missing value reads as silence.
    static func parseLevels(_ output: String) -> [Float] {
        var rms: [Float] = []
        var value: Float?
        var open = false
        for line in output.split(separator: "\n") {
            if line.hasPrefix("frame:") {
                if open { rms.append(value ?? -90) }
                open = true
                value = nil
                continue
            }
            guard let range = line.range(of: "lavfi.astats.Overall.RMS_level=") else { continue }
            let parsed = Float(line[range.upperBound...].trimmingCharacters(in: .whitespaces))
            value = parsed.map { $0.isFinite ? max(-90, $0) : -90 } ?? -90
        }
        if open { rms.append(value ?? -90) }
        return rms
    }

    /// Music and crowd confidence over time, from Apple's sound classifier.
    /// Runs on the analyzer's own queue; Stop cancels it.
    private static func classify(audio: URL) async throws -> [Profile.Window] {
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.overlapFactor = 0
        let analyzer = try SNAudioFileAnalyzer(url: audio)
        let observer = ClassificationObserver()
        try analyzer.add(request, withObserver: observer)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Profile.Window], Error>) in
                // The analyzer holds its observer weakly: the handler keeps it alive.
                analyzer.analyze { finished in
                    if let error = observer.failure { continuation.resume(throwing: error) }
                    else if !finished { continuation.resume(throwing: CancellationError()) }
                    else { continuation.resume(returning: observer.windows) }
                }
            }
        } onCancel: {
            analyzer.cancelAnalysis()
        }
    }

    private final class ClassificationObserver: NSObject, SNResultsObserving, @unchecked Sendable {
        private let lock = NSLock()
        private var collected: [Profile.Window] = []
        private var error: Error?

        var windows: [Profile.Window] { lock.withLock { collected } }
        var failure: Error? { lock.withLock { error } }

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            func confidence(_ identifier: String) -> Float {
                Float(result.classification(forIdentifier: identifier)?.confidence ?? 0)
            }
            let crowd = ["crowd", "cheering", "applause", "chatter"].map(confidence).max() ?? 0
            let window = Profile.Window(start: Float(result.timeRange.start.seconds),
                                        end: Float(result.timeRange.end.seconds),
                                        music: confidence("music"), crowd: crowd)
            lock.withLock { collected.append(window) }
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            lock.withLock { self.error = error }
        }
    }
}
