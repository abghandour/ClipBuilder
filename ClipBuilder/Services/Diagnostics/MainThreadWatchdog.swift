import Foundation
import OSLog

/// Catches main-thread stalls in the field and records what the process was
/// doing while stuck.
///
/// A dedicated thread posts a ping to the main queue and waits for it to come
/// back. While a ping is late its call stack is read every `pingInterval`, and
/// kept when the stall is long enough to log: short stalls are over before
/// `sample` starts. When a ping is outstanding for longer than `sampleThreshold` the
/// watchdog runs the system `sample` tool against this process (still stuck
/// at that moment) and keeps the report under the diagnostics folder that bug
/// reports pick up. When the ping finally returns, one log line records how
/// long the main thread was gone and which sample file holds the stacks.
///
/// Event tracking (menus, window drags, live resizes) runs the main run loop
/// in a mode that does not drain the main queue, so pings sent during it are
/// discounted rather than reported as stalls.
nonisolated final class MainThreadWatchdog: @unchecked Sendable {
    struct Configuration: Sendable {
        /// How often a ping goes out.
        var pingInterval: TimeInterval = 0.1
        /// Stalls at least this long are logged.
        var logThreshold: TimeInterval = 0.5
        /// A ping this late has the main thread's stack read at every look.
        var stackThreshold: TimeInterval = 0.2
        /// Stacks kept of one stall.
        var mostStacks = 20
        /// Stalls at least this long are sampled while still in progress.
        var sampleThreshold: TimeInterval = 0.6
        /// Seconds `sample` observes the process.
        var sampleSeconds: Int = 1
        /// Rate limit: a run of stalls yields one sample per this many seconds.
        var minimumSecondsBetweenSamples: TimeInterval = 20
        /// Oldest sample files beyond this count are deleted.
        var keepFiles = 8
        /// The same for the stack files, which are small.
        var keepStackFiles = 30
        var samplePath = "/usr/bin/sample"
    }

    /// One stall the main thread came back from.
    struct Stall: Sendable {
        var duration: TimeInterval
        var sampleFile: URL?
        /// What the main thread was doing at each look.
        var stacksFile: URL?
    }

    static let shared = MainThreadWatchdog()

    /// One ping's life: sent, maybe discounted (event tracking), maybe
    /// sampled while outstanding, eventually returned. A returned ping whose
    /// sample is still being written is reported when the sample lands.
    private struct Ping {
        var sent: TimeInterval
        var discounted = false
        var sampling = false
        var sampleFile: URL?
        var returned: TimeInterval?
        var stacks: [(after: TimeInterval, addresses: [UInt])] = []
    }

    private let log = Logger(subsystem: "com.mokotti-solutions.clipbuilder", category: "watchdog")
    private let lock = NSLock()
    private var configuration = Configuration()
    private var directory: URL?
    private var thread: Thread?
    private var running = false
    private var ping: Ping?
    private var lastSampleAt: TimeInterval = -.infinity
    /// Known at once when started on the main thread, else from the first
    /// ping that came back.
    private var mainThread: thread_t?
    /// Used on the watchdog's own thread only.
    private let stack = MainThreadStack()
    /// Called off the main thread once per stall that ended.
    private var onStall: (@Sendable (Stall) -> Void)?
    private var _sampleFiles: [URL] = []

    /// Every sample file written since launch, newest last (tests and the log).
    var sampleFiles: [URL] { lock.withLock { _sampleFiles } }

    /// Starts pinging. Samples land in `directory` (created on demand).
    func start(directory: URL, configuration: Configuration = Configuration(),
               onStall: @escaping @Sendable (Stall) -> Void) {
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "MainThreadWatchdog"
        thread.qualityOfService = .userInitiated
        let main = pthread_main_np() != 0 ? pthread_mach_thread_np(pthread_self()) : nil
        let shouldStart: Bool = lock.withLock {
            guard !running else { return false }
            running = true
            if let main { mainThread = main }
            self.directory = directory
            self.configuration = configuration
            self.onStall = onStall
            ping = nil
            self.thread = thread
            return true
        }
        if shouldStart { thread.start() }
    }

    func stop() {
        lock.withLock {
            running = false
            thread = nil
        }
    }

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static let trackingMode = "NSEventTrackingRunLoopMode"

    /// The mode the main run loop is currently in, readable from any thread.
    private static var mainRunLoopMode: String? {
        CFRunLoopCopyCurrentMode(CFRunLoopGetMain()).map { $0.rawValue as String }
    }

    private func loop() {
        while true {
            let (alive, interval) = lock.withLock { (running, configuration.pingInterval) }
            guard alive else { return }
            tick()
            Thread.sleep(forTimeInterval: interval)
        }
    }

    private enum Action { case send, sample, wait }

    /// Reads the stuck main thread's stack, before anything slower.
    private func lookAtStack(now: TimeInterval) {
        let late: (sent: TimeInterval, thread: thread_t)? = lock.withLock {
            guard let current = ping, current.returned == nil, !current.discounted, let mainThread,
                  now - current.sent >= configuration.stackThreshold, current.stacks.count < configuration.mostStacks,
                  Self.mainRunLoopMode != Self.trackingMode else { return nil }
            return (current.sent, mainThread)
        }
        guard let late else { return }
        let addresses = stack.capture(late.thread)
        guard !addresses.isEmpty else { return }
        lock.withLock {
            // One that came back meanwhile was read idle.
            guard ping?.sent == late.sent, ping?.returned == nil else { return }
            ping?.stacks.append((now - late.sent, addresses))
        }
    }

    private func tick() {
        let now = Self.uptime
        lookAtStack(now: now)
        let action: Action = lock.withLock {
            guard let current = ping, current.returned == nil || current.sampling else {
                ping = Ping(sent: now)
                return .send
            }
            guard current.returned == nil else { return .wait }
            if Self.mainRunLoopMode == Self.trackingMode {
                ping?.discounted = true
                return .wait
            }
            let stalled = now - current.sent
            guard stalled >= configuration.sampleThreshold, !current.discounted, !current.sampling,
                  now - lastSampleAt >= configuration.minimumSecondsBetweenSamples else { return .wait }
            lastSampleAt = now
            ping?.sampling = true
            return .sample
        }
        switch action {
        case .send:
            DispatchQueue.main.async { [weak self] in self?.pong(sent: now) }
        case .sample:
            let file = takeSample()
            let report: (Stall, [(after: TimeInterval, addresses: [UInt])])? = lock.withLock {
                if let file { _sampleFiles.append(file) }
                guard var current = ping else { return nil }
                current.sampling = false
                current.sampleFile = file
                // The main thread already came back: report now, with the sample.
                if let returned = current.returned {
                    ping = nil
                    return (Stall(duration: returned - current.sent, sampleFile: file), current.stacks)
                }
                ping = current
                return nil
            }
            if let report { deliver(report.0, stacks: report.1) }
        case .wait:
            break
        }
    }

    private func pong(sent: TimeInterval) {
        let now = Self.uptime
        let thread = pthread_mach_thread_np(pthread_self())
        let report: (Stall, [(after: TimeInterval, addresses: [UInt])])? = lock.withLock {
            mainThread = thread
            guard running, var current = ping, current.sent == sent else { return nil }
            current.returned = now
            if current.sampling {
                // The sample finishes on the watchdog thread and reports then.
                ping = current
                return nil
            }
            ping = nil
            let duration = now - sent
            guard !current.discounted, duration >= configuration.logThreshold else { return nil }
            return (Stall(duration: duration, sampleFile: current.sampleFile), current.stacks)
        }
        if let report { deliver(report.0, stacks: report.1) }
    }

    private func deliver(_ stall: Stall, stacks: [(after: TimeInterval, addresses: [UInt])]) {
        let handler = lock.withLock { onStall }
        DispatchQueue.global(qos: .utility).async { [self] in
            var stall = stall
            stall.stacksFile = write(stacks, of: stall)
            handler?(stall)
        }
    }

    private func write(_ stacks: [(after: TimeInterval, addresses: [UInt])], of stall: Stall) -> URL? {
        let (directory, keep) = lock.withLock { (self.directory, configuration.keepStackFiles) }
        guard let directory, !stacks.isEmpty else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = stacks.map { String(format: "After %.2f s\n", $0.after) + MainThreadStack.describe($0.addresses) }
        let file = directory.appendingPathComponent("stall-\(Self.stamp(Date()))-\(Int(stall.duration * 1000))ms.txt")
        do {
            try (String(format: "Main thread stalled %.2f s\n\n", stall.duration) + text.joined(separator: "\n\n"))
                .write(to: file, atomically: true, encoding: .utf8)
        } catch { return nil }
        prune(directory: directory, prefix: "stall-", keep: keep)
        return file
    }

    /// Runs `sample` against this process and returns the report's URL, or nil
    /// when the tool is missing, refused, or wrote nothing.
    private func takeSample() -> URL? {
        let (directory, configuration) = lock.withLock { (self.directory, self.configuration) }
        guard let directory else { return nil }
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.stamp(Date())
        let file = directory.appendingPathComponent("hang-\(stamp).txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: configuration.samplePath)
        process.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "\(configuration.sampleSeconds)",
                             "-mayDie", "-file", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            log.error("sample could not start: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let size = try? manager.attributesOfItem(atPath: file.path)[.size] as? Int, size > 0 else {
            log.error("sample failed with status \(process.terminationStatus)")
            try? manager.removeItem(at: file)
            return nil
        }
        prune(directory: directory, prefix: "hang-", keep: configuration.keepFiles)
        return file
    }

    /// Delete the oldest `<prefix>*.txt` beyond `keep`.
    private func prune(directory: URL, prefix: String, keep: Int) {
        let manager = FileManager.default
        guard let urls = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        else { return }
        let samples = urls.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "txt" }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return l > r
            }
        for stale in samples.dropFirst(keep) { try? manager.removeItem(at: stale) }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}
