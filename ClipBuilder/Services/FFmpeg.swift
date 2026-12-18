import Foundation
import CryptoKit

nonisolated enum FFmpegError: Error, CustomStringConvertible {
    case toolNotFound(String)
    case commandFailed(tool: String, exitCode: Int32, stderr: String)

    var description: String {
        switch self {
        case .toolNotFound(let tool):
            return "\(tool) is not installed. Clip Builder installs it automatically at launch — "
                + "wait for that to finish, or install it manually with: brew install ffmpeg"
        case .commandFailed(let tool, let code, let stderr):
            let tail = stderr.split(separator: "\n").suffix(4).joined(separator: "\n")
            return "\(tool) failed (exit \(code)): \(tail)"
        }
    }
}

/// Thin async wrapper over the ffmpeg/ffprobe binaries — same filter graphs
/// as the Python app's pipeline, with hardware (VideoToolbox) encoding and
/// cached probes for speed.
nonisolated enum FFmpeg {
    /// Each render owns its purpose/experiment log, including concurrent segments.
    @TaskLocal static var renderLog: (@Sendable (String) -> Void)?
    /// Tests observe only their own successful ffmpeg invocations.
    @TaskLocal static var commandCompleted: (@Sendable ([String]) -> Void)?

    static func ffmpegURL() throws -> URL {
        guard let url = ProcessRunner.locate("ffmpeg") else { throw FFmpegError.toolNotFound("ffmpeg") }
        return url
    }

    // MARK: - Encoder selection

    /// Whether this ffmpeg build carries the VideoToolbox H.264 encoder —
    /// hardware encoding is 5-10x faster than libx264 on Apple hardware.
    static let hasVideoToolbox: Bool = {
        guard let url = ProcessRunner.locate("ffmpeg") else { return false }
        let process = Process()
        process.executableURL = url
        process.arguments = ["-hide_banner", "-encoders"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)?.contains("h264_videotoolbox") ?? false
    }()

    /// Video encode arguments for the current render settings. The three
    /// quality presets use hardware VideoToolbox when the build has it, at a
    /// bitrate scaled to the canvas so 4K is not starved (`-allow_sw 1` lets
    /// VT fall back to its software path). A custom CRF has no VideoToolbox
    /// equivalent, so it encodes with libx264; the same applies when the
    /// encoder is missing.
    static var videoEncodeArgs: [String] {
        let settings = RenderContext.settings
        if hasVideoToolbox, let perMegapixel = settings.quality.videoToolboxMegabitsPerMegapixel {
            let megapixels = Double(settings.width * settings.height) / 1_000_000
            let megabits = max(2, (perMegapixel * megapixels).rounded())
            return ["-c:v", "h264_videotoolbox", "-b:v", "\(Int(megabits))M", "-allow_sw", "1"]
        }
        return ["-c:v", "libx264", "-preset", "veryfast", "-crf", "\(settings.crf)"]
    }

    static let audioEncodeArgs = ["-c:a", "aac", "-ar", "44100", "-ac", "2", "-b:a", "128k"]

    /// Standard full encode argument set shared by every render stage.
    static var encodeArgs: [String] {
        videoEncodeArgs + audioEncodeArgs + ["-pix_fmt", "yuv420p", "-movflags", "+faststart"]
    }

    // Launch-time experiment only. Do not enable by default until measured.
    private static let intermediateEnvironment = ProcessInfo.processInfo.environment
    static var hardwareDecodeIntermediates: Bool {
        ExpressRenderTesting.hardwareDecodeIntermediates
            ?? (intermediateEnvironment["CLIPBUILDER_HW_DECODE_INTERMEDIATES"] == "1")
    }

    /// Distinguish experiment variants even when a warm segment cache exists.
    static var intermediateCacheIdentity: [String] {
        hardwareDecodeIntermediates ? ["hw-decode=true"] : []
    }

    static func intermediateDecodeArguments(for source: URL, eligible: Bool = true) async -> [String] {
        guard eligible, hardwareDecodeIntermediates else { return [] }
        let probe = await info(of: source)
        guard probe.isPortraitH264Intermediate else { return [] }
        let arguments = decodeArguments(hardware: true)
        if !arguments.isEmpty { renderLog?("Decode: hardware (intermediate)") }
        return arguments
    }

    /// How many ffmpeg jobs to run concurrently during segment/clip renders;
    /// also the scheduler's encoding budget. `CLIPBUILDER_FFMPEG_JOBS` in the
    /// environment overrides it (1–16) for measurements.
    static let jobLimit: Int = {
        if let override = ProcessInfo.processInfo.environment["CLIPBUILDER_FFMPEG_JOBS"].flatMap(Int.init),
           (1...16).contains(override) {
            return override
        }
        return max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
    }()

    static func ffprobeURL() throws -> URL {
        guard let url = ProcessRunner.locate("ffprobe") else { throw FFmpegError.toolNotFound("ffprobe") }
        return url
    }

    static var isAvailable: Bool { ProcessRunner.locate("ffmpeg") != nil }

    /// Run ffmpeg with the given arguments; throws with stderr tail on failure.
    @discardableResult
    static func run(_ arguments: [String], timeout: TimeInterval? = nil,
                    capture: ProcessRunner.Capture = .full,
                    mediaResource: MediaWorkScheduler.Resource = .encoding,
                    purpose: String? = nil) async throws -> String {
        try await withSoftwareDecodeFallback(arguments) { attempt in
            let label = purpose ?? URL(fileURLWithPath: attempt.last ?? "media").lastPathComponent
            renderLog?("\(mediaResource == .decoding ? "Decode" : "Encode/decode"): \(label)")
            let result = try await ProcessRunner.run(executable: ffmpegURL(),
                                                     arguments: attempt, timeout: timeout, capture: capture,
                                                     mediaResource: mediaResource)
            guard result.exitCode == 0 else {
                throw FFmpegError.commandFailed(tool: "ffmpeg", exitCode: result.exitCode,
                                                stderr: result.stderrText)
            }
            commandCompleted?(attempt)
            return result.stdoutText
        }
    }

    /// Remove every input's VideoToolbox request, preserving input ordering,
    /// filter graphs and encoder options for the software retry.
    static func softwareDecodeArguments(_ arguments: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < arguments.count {
            if arguments[index] == "-hwaccel", arguments[safe: index + 1] == "videotoolbox" {
                index += 2
            } else {
                result.append(arguments[index])
                index += 1
            }
        }
        return result
    }

    /// All render calls share this retry, including multi-input compositors.
    /// Cancellation, launch failures and ordinary software failures propagate.
    static func withSoftwareDecodeFallback(_ arguments: [String],
        run: @Sendable ([String]) async throws -> String) async throws -> String {
        do {
            return try await run(arguments)
        } catch {
            try Task.checkCancellation()
            guard case FFmpegError.commandFailed = error else { throw error }
            let software = softwareDecodeArguments(arguments)
            guard software != arguments else { throw error }
            renderLog?("Decode: hardware failed; retrying in software")
            return try await run(software)
        }
    }

    static func probe(_ arguments: [String]) async throws -> String {
        let result = try await ProcessRunner.run(executable: ffprobeURL(),
                                                 arguments: arguments, timeout: 30)
        guard result.exitCode == 0 else {
            throw FFmpegError.commandFailed(tool: "ffprobe", exitCode: result.exitCode,
                                            stderr: result.stderrText)
        }
        return result.stdoutText
    }

    /// Cache key tied to the file's identity so overwritten paths re-probe.
    private static func probeKey(_ url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
        let mtime = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
        return "\(url.path)|\(size)|\(mtime)"
    }

    /// Duration, dimensions, and audio presence from a single cached ffprobe.
    static func info(of url: URL) async -> MediaProbe {
        await ProbeCache.shared.info(for: probeKey(url)) { await probeInfo(url) }
    }

    private static func probeInfo(_ url: URL) async -> MediaProbe {
        let output = (try? await probe(["-v", "quiet",
                                        "-show_entries",
                                        "stream=codec_type,codec_name,width,height:stream_side_data=rotation:format=duration",
                                        "-of", "json", url.path])) ?? ""
        var info = MediaProbe()
        guard let data = output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return info }
        if let format = root["format"] as? [String: Any],
           let durationString = format["duration"] as? String {
            info.duration = Double(durationString) ?? 0
        }
        for stream in root["streams"] as? [[String: Any]] ?? [] {
            switch stream["codec_type"] as? String {
            case "video" where info.width == 0:
                var width = stream["width"] as? Int ?? 0
                var height = stream["height"] as? Int ?? 0
                // A display-matrix rotation (phone footage, screen
                // recordings) turns the stored frame sideways; every decoder
                // in the pipeline auto-rotates, so the probe must report
                // DISPLAY dimensions — a landscape video stored sideways in
                // a portrait container is a wide video.
                for sideData in stream["side_data_list"] as? [[String: Any]] ?? [] {
                    if let rotation = (sideData["rotation"] as? NSNumber)?.intValue,
                       abs(rotation) % 180 == 90 {
                        swap(&width, &height)
                        break
                    }
                }
                info.width = width
                info.height = height
                info.videoCodec = stream["codec_name"] as? String
            case "audio":
                info.hasAudio = true
            default:
                break
            }
        }
        return info
    }

    static func duration(of url: URL) async -> Double {
        await info(of: url).duration
    }

    struct VideoClock: Sendable, Equatable {
        var startTime: Double
        var frameRate: String
    }

    /// The first video stream's start offset and nominal frame rate, as the
    /// filter clock sees them. Not cached: callers probe scratch intermediates.
    static func videoClock(of url: URL) async -> VideoClock? {
        guard let output = try? await probe(["-v", "quiet", "-select_streams", "v:0", "-show_entries",
                                             "stream=r_frame_rate,start_time", "-of", "json", url.path]),
              let data = output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stream = (root["streams"] as? [[String: Any]])?.first,
              let rate = stream["r_frame_rate"] as? String else { return nil }
        let start = (stream["start_time"] as? String).flatMap(Double.init) ?? 0
        return VideoClock(startTime: start.isFinite ? start : 0, frameRate: rate)
    }

    static func dimensions(of url: URL) async -> (width: Int, height: Int) {
        let info = await info(of: url)
        return (info.width, info.height)
    }

    /// One JPEG frame piped to stdout — fallback for containers AVFoundation
    /// cannot read (MKV/WebM). `maxDimension` fits the frame in a square box
    /// without upscaling, matching AVAssetImageGenerator.maximumSize.
    static func jpegFrame(of url: URL, at time: Double, maxDimension: CGFloat = 0) async -> Data? {
        var arguments = ["-v", "error",
                         "-ss", String(format: "%.3f", time),
                         "-i", url.path,
                         "-frames:v", "1", "-q:v", "4"]
        if maxDimension > 0 {
            let box = Int(maxDimension)
            arguments += ["-vf", "scale='min(\(box),iw)':'min(\(box),ih)':force_original_aspect_ratio=decrease"]
        }
        arguments += ["-f", "image2", "-"]
        guard let executable = try? ffmpegURL(),
              let result = try? await ProcessRunner.run(executable: executable,
                                                        arguments: arguments, timeout: 30, mediaResource: .decoding),
              result.exitCode == 0, !result.stdout.isEmpty else { return nil }
        return result.stdout
    }

    static func hasAudioStream(_ url: URL) async -> Bool {
        await info(of: url).hasAudio
    }

    static let sceneChangeThreshold = 0.3

    /// Whether this ffmpeg build can decode through VideoToolbox. Decoding is
    /// normative, so hardware and software passes yield the same frames.
    static let hasVideoToolboxDecode: Bool = {
        guard let url = ProcessRunner.locate("ffmpeg") else { return false }
        let process = Process()
        process.executableURL = url
        process.arguments = ["-hide_banner", "-hwaccels"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)?
            .split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "videotoolbox" } ?? false
    }()

    /// Input options placed before `-i` for analysis passes whose filters,
    /// not decoding, bound their wall time.
    static var hardwareDecodeArguments: [String] {
        hasVideoToolboxDecode ? ["-hwaccel", "videotoolbox"] : []
    }

    static func decodeArguments(hardware: Bool) -> [String] {
        hardware ? hardwareDecodeArguments : []
    }

    /// Timestamps (seconds) where the scene-change detector fires — objective
    /// cut positions used as ground truth for reel template analysis. A
    /// hardware-decode failure retries in software. `width` scales frames
    /// down before the detector compares them: a long 4K source is decoded
    /// either way, but the comparison then costs a fraction.
    static func sceneChangeTimestamps(of url: URL, threshold: Double = sceneChangeThreshold,
                                      timeout: TimeInterval = 300, hardware: Bool = true,
                                      width: Int? = nil) async throws -> [Double] {
        let hardware = hardware && !hardwareDecodeArguments.isEmpty
        let scale = width.map { "scale=\($0):-2," } ?? ""
        let result = try await ProcessRunner.run(
            executable: ffmpegURL(),
            arguments: decodeArguments(hardware: hardware) + ["-hide_banner", "-i", url.path,
                        "-vf", "\(scale)select='gt(scene,\(threshold))',showinfo",
                        "-an", "-f", "null", "-"],
            timeout: timeout, mediaResource: .decoding)
        guard result.exitCode == 0 else {
            if hardware {
                try Task.checkCancellation()
                return try await sceneChangeTimestamps(of: url, threshold: threshold, timeout: timeout, hardware: false, width: width)
            }
            throw FFmpegError.commandFailed(tool: "ffmpeg scene detection",
                                            exitCode: result.exitCode, stderr: result.stderrText)
        }
        return sceneChangeTimestamps(parsing: result.stderrText)
    }

    /// showinfo logs matched frames to stderr as "... pts_time:12.345 ...".
    /// blackdetect and freezedetect lines never carry `pts_time`, so the same
    /// stderr can feed both parsers.
    nonisolated static func sceneChangeTimestamps(parsing stderr: String) -> [Double] {
        var timestamps: [Double] = []
        for line in stderr.split(separator: "\n") {
            guard let range = line.range(of: "pts_time:") else { continue }
            let digits = line[range.upperBound...].drop { $0 == " " }.prefix { "0123456789.".contains($0) }
            if let time = Double(digits) {
                timestamps.append(time.rounded(toPlaces: 2))
            }
        }
        return timestamps
    }
}

/// Everything the pipeline asks ffprobe about a file, gathered in one spawn.
nonisolated struct MediaProbe: Sendable {
    var duration: Double = 0
    var width: Int = 0
    var height: Int = 0
    var hasAudio: Bool = false

    var videoCodec: String?

    var isPortraitH264Intermediate: Bool {
        width == 1080 && height == 1920 && videoCodec == "h264"
    }

    var isEmpty: Bool { duration == 0 && width == 0 && !hasAudio }
}

/// Memoizes ffprobe results — source files get probed once per identity
/// instead of once per segment they appear in (each probe is a process spawn).
/// Stores the in-flight Task so concurrent callers racing past an empty cache
/// (e.g. parallel segment renders sharing a source) await one probe.
private actor ProbeCache {
    static let shared = ProbeCache()
    private var probes: [String: Task<MediaProbe, Never>] = [:]

    func info(for key: String, probe: @escaping @Sendable () async -> MediaProbe) async -> MediaProbe {
        if let existing = probes[key] { return await existing.value }
        let task = Task { await probe() }
        probes[key] = task
        let value = await task.value
        // Don't cache a failed probe (unreadable or still-copying file).
        if value.isEmpty { probes[key] = nil }
        return value
    }
}

/// Order-preserving concurrent map with a bounded number of in-flight tasks —
/// used to run independent ffmpeg jobs in parallel without oversubscribing.
nonisolated enum BoundedConcurrency {
    static func map<T: Sendable, R: Sendable>(
        _ items: [T], limit: Int,
        _ transform: @escaping @Sendable (Int, T) async throws -> R
    ) async throws -> [R] {
        guard !items.isEmpty else { return [] }
        var results = [R?](repeating: nil, count: items.count)
        try await withThrowingTaskGroup(of: (Int, R).self) { group in
            var next = 0
            func addNextTask(_ group: inout ThrowingTaskGroup<(Int, R), Error>) {
                guard next < items.count else { return }
                let index = next
                let item = items[index]
                next += 1
                group.addTask { (index, try await transform(index, item)) }
            }
            for _ in 0..<min(max(1, limit), items.count) { addNextTask(&group) }
            while let (index, value) = try await group.next() {
                results[index] = value
                addNextTask(&group)
            }
        }
        return results.compactMap { $0 }
    }
}

/// Content fingerprint matching the Python apps' hash_file(): SHA-256 over
/// the first 1 MB + last 1 MB + the file size as 8 bytes big-endian.
nonisolated enum ContentHash {
    static func fingerprint(of url: URL) throws -> String {
        let chunk = 1024 * 1024
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? Int) ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        if let head = try handle.read(upToCount: chunk) {
            hasher.update(data: head)
        }
        if size > chunk {
            try handle.seek(toOffset: UInt64(size - chunk))
            if let tail = try handle.read(upToCount: chunk) {
                hasher.update(data: tail)
            }
        }
        var sizeBE = UInt64(size).bigEndian
        withUnsafeBytes(of: &sizeBE) { hasher.update(bufferPointer: $0) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
