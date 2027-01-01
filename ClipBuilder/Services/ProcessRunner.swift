import Darwin
import Foundation
import Synchronization

nonisolated struct ProcessResult: Sendable {
    var stdout: Data
    var stderr: Data
    var exitCode: Int32

    var stdoutText: String { String(data: stdout, encoding: .utf8) ?? "" }
    var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

nonisolated enum ProcessRunnerError: Error, CustomStringConvertible {
    case launchFailed(String, underlying: String)
    case timedOut(String)

    var description: String {
        switch self {
        case .launchFailed(let tool, let underlying): return "Could not launch \(tool): \(underlying)"
        case .timedOut(let tool): return "\(tool) timed out"
        }
    }
}

nonisolated private final class DataBox: @unchecked Sendable {
    var data = Data()
}

/// Cross-thread state for one process run, shared between the worker thread,
/// the timeout work item, and the Task cancellation handler. Everything goes
/// through the lock — `timedOut`/`cancelled` are written from other queues
/// while the worker reads them after waitUntilExit.
nonisolated private final class ProcessRunState: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var timedOut = false
    private var cancelled = false

    /// Record the process about to launch; returns false (don't launch) if
    /// the task was cancelled while queued.
    func claimLaunch(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        self.process = process
        return true
    }

    /// Mark cancelled; returns the process to signal if it already launched.
    func markCancelled() -> Process? {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        return process
    }

    func markTimedOut() {
        lock.lock()
        defer { lock.unlock() }
        timedOut = true
    }

    var flags: (timedOut: Bool, cancelled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (timedOut, cancelled)
    }
}

/// Runs external tools (ffmpeg, ffprobe, claude, gemini, codex, qwen, kimi) off the main
/// actor, with full stdout/stderr capture and an optional timeout.
nonisolated enum ProcessRunner {
    /// Small read-only capability probe for synchronous catalog consumers.
    /// Drain stdout before waiting (the filter list can exceed pipe capacity).
    static func filterList() -> String {
        guard let executable = locate("ffmpeg") else { return "" }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-hide_banner", "-filters"]
        process.environment = subprocessEnvironment(overrides: nil)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
    }

    enum Capture: Sendable {
        case full
        /// Stdout remains complete; only diagnostics are truncated.
        case boundedStderrTail(maxBytes: Int = 64 * 1024)
        /// Called synchronously on the pipe reader queue, in byte order.
        case streamingStdout(@Sendable (Data) -> Void)
    }

    /// Keep unknown ffmpeg graphs on the encode budget. Decode-only leaves
    /// opt in explicitly, avoiding guesses about filters or multiple outputs.
    static func mediaResource(for executable: URL) -> MediaWorkScheduler.Resource? {
        switch executable.lastPathComponent {
        case "ffprobe": .probing
        case "ffmpeg": .encoding
        default: nil
        }
    }

    static func run(executable: URL,
                    arguments: [String],
                    stdin: Data? = nil,
                    timeout: TimeInterval? = nil,
                    environment: [String: String]? = nil,
                    currentDirectory: URL? = nil,
                    capture: Capture = .full,
                    mediaResource: MediaWorkScheduler.Resource? = nil) async throws -> ProcessResult {
        let toolName = executable.lastPathComponent
        let mediaLeases = (toolName == "ffmpeg" || toolName == "ffprobe")
            ? try await DriveMediaResolver.shared.prepareInputs(arguments, probe: toolName == "ffprobe") : []
        defer { withExtendedLifetime(mediaLeases) {} }
        let resource = mediaResource ?? Self.mediaResource(for: executable)
        let permit: MediaWorkScheduler.Permit?
        if let resource {
            permit = try await MediaWorkScheduler.current.acquire(resource)
        } else {
            permit = nil
        }
        defer { withExtendedLifetime(permit) {} }
        try Task.checkCancellation()
        let timing = resource == nil ? nil : PerfSignpost.begin("MediaExecution", metadata: "\(toolName) \(String(describing: resource))")
        defer { PerfSignpost.end(timing) }
        let state = ProcessRunState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = arguments
                    process.environment = subprocessEnvironment(overrides: environment)
                    if let currentDirectory { process.currentDirectoryURL = currentDirectory }

                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe
                    let stdinPipe: Pipe? = stdin != nil ? Pipe() : nil
                    if let stdinPipe { process.standardInput = stdinPipe }

                    guard state.claimLaunch(process) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    live.withLock { $0[ObjectIdentifier(process)] = process }
                    defer { _ = live.withLock { $0.removeValue(forKey: ObjectIdentifier(process)) } }
                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: ProcessRunnerError.launchFailed(
                            toolName, underlying: error.localizedDescription))
                        return
                    }
                    // Cancellation can slip in between claimLaunch and run(),
                    // when there was no live process to signal yet.
                    if state.flags.cancelled { terminate(process) }

                    if let stdin, let stdinPipe {
                        DispatchQueue.global(qos: .userInitiated).async {
                            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdin)
                            try? stdinPipe.fileHandleForWriting.close()
                        }
                    }

                    let outBox = DataBox()
                    let errBox = DataBox()
                    let readGroup = DispatchGroup()
                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        if case .streamingStdout(let consume) = capture {
                            while true {
                                let chunk = stdoutPipe.fileHandleForReading.readData(ofLength: 64 * 1024)
                                guard !chunk.isEmpty else { break }
                                consume(chunk)
                            }
                        } else {
                            outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        }
                        readGroup.leave()
                    }
                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        if case .boundedStderrTail(let maxBytes) = capture {
                            let limit = max(0, maxBytes)
                            var tail = Data()
                            while true {
                                let chunk = stderrPipe.fileHandleForReading.readData(ofLength: 64 * 1024)
                                guard !chunk.isEmpty else { break }
                                tail.append(chunk)
                                if tail.count > limit { tail = Data(tail.suffix(limit)) }
                            }
                            errBox.data = tail
                        } else {
                            errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        }
                        readGroup.leave()
                    }

                    var timeoutWork: DispatchWorkItem?
                    if let timeout {
                        let work = DispatchWorkItem {
                            if process.isRunning {
                                state.markTimedOut()
                                terminate(process)
                            }
                        }
                        timeoutWork = work
                        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: work)
                    }

                    process.waitUntilExit()
                    timeoutWork?.cancel()
                    readGroup.wait()

                    let flags = state.flags
                    if flags.cancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if flags.timedOut {
                        continuation.resume(throwing: ProcessRunnerError.timedOut(toolName))
                    } else {
                        continuation.resume(returning: ProcessResult(
                            stdout: outBox.data, stderr: errBox.data,
                            exitCode: process.terminationStatus))
                    }
                }
            }
        } onCancel: {
            if let process = state.markCancelled() {
                terminate(process)
            }
        }
    }

    /// The app's own environment with the login shell's PATH in front. A
    /// GUI app inherits launchd's minimal PATH, so a Node-based CLI found
    /// through the login shell (nvm, npm prefix) would launch and then die
    /// with "env: node: No such file or directory" because its shebang
    /// can't find node. Overrides win over both.
    static func subprocessEnvironment(overrides: [String: String]?) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if let loginPATH = loginShellPATH {
            environment["PATH"] = mergedPATH(login: loginPATH, current: environment["PATH"])
        }
        // Last, so the login shell's own choice of node still wins.
        let nodeDirectories = nodeToolDirectories().joined(separator: ":")
        if !nodeDirectories.isEmpty {
            environment["PATH"] = mergedPATH(login: environment["PATH"] ?? "", current: nodeDirectories)
        }
        if let overrides {
            environment.merge(overrides) { _, new in new }
        }
        return environment
    }

    /// Login PATH first, then whatever the app already had that the login
    /// shell doesn't list — nothing the app relied on disappears.
    static func mergedPATH(login: String, current: String?) -> String {
        var seen = Set<String>()
        var parts: [String] = []
        for part in (login + ":" + (current ?? "")).split(separator: ":").map(String.init)
            where !part.isEmpty && seen.insert(part).inserted {
            parts.append(part)
        }
        return parts.joined(separator: ":")
    }

    /// Where Node version managers put `node` and the CLIs npm installs.
    /// Most of them (nvm above all) are set up in `.zshrc`, which only an
    /// interactive shell reads, so the login-shell lookups never see them.
    /// nvm's default version leads, then its others, newest first.
    static func nodeToolDirectories(home: String = NSHomeDirectory()) -> [String] {
        let files = FileManager.default
        let versions = home + "/.nvm/versions/node"
        var installed = ((try? files.contentsOfDirectory(atPath: versions)) ?? [])
            .filter { $0.hasPrefix("v") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        let alias = (try? String(contentsOfFile: home + "/.nvm/alias/default", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !alias.isEmpty {
            let wanted = alias.hasPrefix("v") ? alias : "v" + alias
            if let index = installed.firstIndex(where: { $0 == wanted || $0.hasPrefix(wanted + ".") }) {
                installed.insert(installed.remove(at: index), at: 0)
            }
        }
        let candidates = installed.map { "\(versions)/\($0)/bin" } + [
            home + "/.local/share/fnm/aliases/default/bin",
            home + "/.volta/bin", home + "/.asdf/shims", home + "/.npm-global/bin",
            home + "/Library/pnpm", home + "/.bun/bin", home + "/.yarn/bin",
        ]
        return candidates.filter { path in
            var isDirectory: ObjCBool = false
            return files.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    /// PATH as the user's Terminal sees it, read once from a login shell
    /// (sourcing dotfiles is slow, so never per call). nil when the shell
    /// can't answer, in which case subprocesses keep the app's PATH.
    static let loginShellPATH: String? = {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "printf %s \"$PATH\""]
        let pipe = Pipe()
        process.standardOutput = pipe
        // Never a Pipe nobody drains: chatty dotfiles would fill it and block.
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // A dotfile that waits on something (a prompt, a network mount)
        // must not hang the caller: give up after 10 seconds.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { ProcessRunner.terminate(process) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let path = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else { return nil }
        return path
    }()

    /// SIGTERM with a SIGKILL escalation if it's ignored (ffmpeg mid-encode).
    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        // An AI tool starts helpers of its own, which outlive it: they are
        // told first, while it still says which are its.
        let helpers = descendants(of: process.processIdentifier)
        process.terminate()
        helpers.forEach { kill($0.pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            for helper in helpers where startTime(helper.pid) == helper.started { kill(helper.pid, SIGKILL) }
        }
    }

    /// A process by its number and start: numbers are used again.
    struct Helper: Equatable, Sendable {
        var pid: pid_t
        var started: UInt64
    }

    static func startTime(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    static func descendants(of pid: pid_t) -> [Helper] {
        var found: [Helper] = [], waiting = [pid]
        while let parent = waiting.popLast(), found.count < 500 {
            var children = [pid_t](repeating: 0, count: 256)
            let count = Int(proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.size)))
            for child in children.prefix(max(0, min(count, children.count))) where child > 0 && !found.contains(where: { $0.pid == child }) {
                guard let started = startTime(child) else { continue }
                found.append(.init(pid: child, started: started))
                waiting.append(child)
            }
        }
        return found
    }

    private static let live = Mutex<[ObjectIdentifier: Process]>([:])

    /// The app is closing: every tool it started ends now, its helpers too.
    static func endAll(wait: TimeInterval = 1.5) {
        let processes = live.withLock { Array($0.values) }.filter(\.isRunning)
        guard !processes.isEmpty else { return }
        // Asked for first: once a tool is gone nothing says which were its helpers.
        let helpers = processes.flatMap { descendants(of: $0.processIdentifier) }
        func alive() -> [Helper] { helpers.filter { startTime($0.pid) == $0.started } }
        processes.forEach(terminate)
        let deadline = Date() + wait
        while Date() < deadline, processes.contains(where: \.isRunning) || !alive().isEmpty { usleep(50_000) }
        for process in processes where process.isRunning { kill(process.processIdentifier, SIGKILL) }
        for helper in alive() { kill(helper.pid, SIGKILL) }
    }

    /// Where the app puts tools it installs itself (the static ffmpeg
    /// fallback when Homebrew is absent); searched before system prefixes.
    static var managedBinDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipBuilder/bin", isDirectory: true)
    }

    private static let locateLock = NSLock()
    nonisolated(unsafe) private static var locateCache: [String: URL] = [:]
    nonisolated(unsafe) private static var locateMisses: [String: Date] = [:]
    /// The login-shell fallback in locateUncached is expensive (sources the
    /// user's dotfiles), so misses are cached too — briefly, so a tool
    /// installed mid-session is still picked up within a minute.
    private static let missTTL: TimeInterval = 60

    /// Locate a command-line tool: absolute path as-is, then Homebrew and
    /// standard prefixes, then a `which` lookup through the login shell PATH.
    static func locate(_ tool: String) -> URL? {
        locateLock.lock()
        let cached = locateCache[tool]
        let missedAt = locateMisses[tool]
        locateLock.unlock()
        if let cached { return cached }
        if let missedAt, Date().timeIntervalSince(missedAt) < missTTL { return nil }
        let located = locateUncached(tool)
        locateLock.lock()
        if let located {
            locateCache[tool] = located
            locateMisses[tool] = nil
        } else {
            locateMisses[tool] = Date()
        }
        locateLock.unlock()
        return located
    }

    /// Forget cached hits and misses — call after installing a tool so the
    /// next locate sees it immediately instead of waiting out the miss TTL.
    static func resetLocateCache() {
        locateLock.lock()
        locateCache = [:]
        locateMisses = [:]
        locateLock.unlock()
        // A newly installed ffmpeg may offer different filters.
        EffectCatalog.resetAvailability()
    }

    private static func locateUncached(_ tool: String) -> URL? {
        if tool.hasPrefix("/") || tool.hasPrefix("~") {
            let expanded = (tool as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: expanded)
                ? URL(fileURLWithPath: expanded) : nil
        }
        let prefixes = [managedBinDirectory.path,
                        NSHomeDirectory() + "/.local/bin",
                        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/opt/local/bin"]
        for prefix in prefixes {
            let candidate = "\(prefix)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        // Node-based CLIs (claude, gemini, codex, qwen, kimi) often live in nvm/npm dirs
        // that only the login shell knows about.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "command -v \(tool)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        // Never a Pipe nobody drains: chatty dotfiles would fill it and block.
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // A dotfile that waits on something (a prompt, a network mount)
        // must not hang the caller: give up after 10 seconds.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { ProcessRunner.terminate(process) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0,
           let path = String(data: data, encoding: .utf8)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return nodeToolDirectories().lazy.map { "\($0)/\(tool)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}
