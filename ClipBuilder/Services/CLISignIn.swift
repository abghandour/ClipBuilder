import Darwin
import Foundation

/// How one provider's CLI signs in when the app runs it, measured against
/// the CLIs themselves (2026-11-30):
/// - Codex: `codex login` opens its page and exits when the browser is done.
/// - Claude: `claude auth login` does the same, and also takes the code the
///   page shows when the browser cannot hand it back.
/// - Gemini: has no login command. A prompt run with Google sign-in chosen
///   asks "Do you want to continue? [Y/n]", opens the page, then answers.
/// - Kimi: `kimi login` opens a device page that already carries its code.
/// - Qwen: its browser sign-in was discontinued; only its own `/auth`
///   screen is left, so it has no plan and opens in Terminal.
/// - Antigravity has its own runner (`AntigravitySignIn`).
nonisolated struct CLISignInPlan: Sendable, Equatable {
    var arguments: [String]
    var environment: [String: String] = [:]
    /// What to type when the CLI asks: the question's words, and the answer.
    var answers: [Answer] = []
    /// The page may show a code to bring back.
    var takesCode = false
    /// The CLI is given up after this long.
    var wait: TimeInterval = 600

    struct Answer: Sendable, Equatable {
        var question: String
        var reply: String
    }

    static func plan(provider key: String) -> CLISignInPlan? {
        switch key {
        case "codex": CLISignInPlan(arguments: ["login"])
        case "claude": CLISignInPlan(arguments: ["auth", "login"], takesCode: true)
        case "gemini":
            CLISignInPlan(arguments: ["-p", "Reply with the single word ok."],
                          environment: ["GOOGLE_GENAI_USE_GCA": "true"],
                          answers: [Answer(question: "do you want to continue", reply: "y")])
        case "kimi": CLISignInPlan(arguments: ["login"])
        default: nil
        }
    }

    /// The first address in what the CLI printed, once its line is complete.
    static func page(in text: String) -> URL? {
        for line in text.split(whereSeparator: \.isNewline).dropLast() {
            guard let range = line.range(of: #"https://[^\s"'<>]+"#, options: .regularExpression) else { continue }
            if let url = URL(string: String(line[range])) { return url }
        }
        return nil
    }
}

/// What a sign-in run reports, whoever runs it.
nonisolated enum CLISignInEvent: Sendable, Equatable {
    /// The page the CLI opened in the browser.
    case page(URL)
    /// The CLI exited, with everything it printed.
    case exited(Int32, String)
    case timedOut
}

/// A running sign-in: the model talks to this, tests replace it.
nonisolated protocol CLISignInSession: AnyObject, Sendable {
    var events: AsyncStream<CLISignInEvent> { get }
    func submit(code: String)
    func cancel()
}

/// One run of a CLI's sign-in command, driven from the app. Its stdin is a
/// pseudo-terminal: the CLIs give up or skip their questions on a pipe, and
/// answers and codes are typed to it.
nonisolated final class CLISignIn: CLISignInSession, @unchecked Sendable {
    let events: AsyncStream<CLISignInEvent>
    private let continuation: AsyncStream<CLISignInEvent>.Continuation
    private let process = Process()
    private let terminal: FileHandle
    private let plan: CLISignInPlan
    private let lock = NSLock()
    private var text = ""
    private var pageSent = false
    private var answered = Set<String>()
    private var timedOut = false

    init(binary: URL, plan: CLISignInPlan) throws {
        self.plan = plan
        (events, continuation) = AsyncStream<CLISignInEvent>.makeStream()
        // O_NOCTTY on both ends: a GUI app has no controlling terminal, and
        // this one must not become the app's own (the CLI exiting would
        // hang up the app).
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0, grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master) else {
            if master >= 0 { close(master) }
            throw AIError.notConfigured("Could not open a terminal for the sign-in.")
        }
        let slave = open(name, O_RDWR | O_NOCTTY)
        guard slave >= 0 else {
            close(master)
            throw AIError.notConfigured("Could not open a terminal for the sign-in.")
        }
        terminal = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let input = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cb_signin_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        process.executableURL = binary
        process.arguments = plan.arguments
        process.environment = ProcessRunner.subprocessEnvironment(overrides: plan.environment.isEmpty ? nil : plan.environment)
        process.currentDirectoryURL = directory
        process.standardInput = input
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        // The verdict waits for both readers, so it is never formed before
        // the CLI's last words; they stop soon after the CLI exits even
        // when a helper it started keeps the pipes open.
        let exited = Flag()
        let read = DispatchGroup()
        read.enter()
        read.enter()
        process.terminationHandler = { [weak self] process in
            exited.set()
            _ = read.wait(timeout: .now() + 2)
            try? FileManager.default.removeItem(at: directory)
            guard let self else { return }
            let (text, timedOut) = self.lock.withLock { (self.text, self.timedOut) }
            self.continuation.yield(timedOut ? .timedOut : .exited(process.terminationStatus, text))
            self.continuation.finish()
        }
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        // Started only for a CLI that runs: a failed launch leaves nothing reading.
        for handle in [output.fileHandleForReading, errors.fileHandleForReading] {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                Self.drain(handle, until: exited) { self?.received(String(decoding: $0, as: UTF8.self)) }
                read.leave()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + plan.wait) { [weak self] in
            guard let self, self.process.isRunning else { return }
            self.lock.withLock { self.timedOut = true }
            self.process.terminate()
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        var isSet: Bool { lock.withLock { raised } }
        func set() { lock.withLock { raised = true } }
    }

    /// Reads a pipe until it ends, or until nothing more is waiting in it
    /// once `exited` is set. Never blocks for longer than the poll.
    private static func drain(_ handle: FileHandle, until exited: Flag, _ consume: (Data) -> Void) {
        let descriptor = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, 200)
            if ready > 0 {
                let count = read(descriptor, &buffer, buffer.count)
                guard count > 0 else { return }
                consume(Data(buffer[0..<count]))
            } else if ready == 0 {
                if exited.isSet { return }
            } else if errno != EINTR {
                return
            }
        }
    }

    /// Types the code the sign-in page showed.
    func submit(code: String) { type(AntigravitySignIn.codeLine(code)) }

    func cancel() {
        if process.isRunning { process.terminate() }
    }

    /// Off the caller's thread: a terminal nobody reads can block a write.
    private func type(_ line: String) {
        let terminal = terminal
        DispatchQueue.global(qos: .userInitiated).async {
            try? terminal.write(contentsOf: Data((line + "\n").utf8))
        }
    }

    private func received(_ chunk: String) {
        let (page, replies): (URL?, [String]) = lock.withLock {
            text += chunk
            let lowered = text.lowercased()
            let replies = plan.answers.filter { lowered.contains($0.question) && answered.insert($0.question).inserted }
                .map(\.reply)
            // A question ends without a newline: the text is checked as if it had one.
            guard !pageSent, let url = CLISignInPlan.page(in: text) else { return (nil, replies) }
            pageSent = true
            return (url, replies)
        }
        replies.forEach(type)
        if let page { continuation.yield(.page(page)) }
    }
}
