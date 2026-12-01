import Foundation
import Testing
@testable import Clip_Builder

/// A sign-in that reports what the test tells it to.
private nonisolated final class FakeSession: CLISignInSession, @unchecked Sendable {
    let events: AsyncStream<CLISignInEvent>
    private let continuation: AsyncStream<CLISignInEvent>.Continuation
    private let lock = NSLock()
    private var typed: [String] = []
    var codes: [String] { lock.withLock { typed } }

    init(_ sent: [CLISignInEvent] = []) {
        (events, continuation) = AsyncStream<CLISignInEvent>.makeStream()
        sent.forEach(send)
    }

    func send(_ event: CLISignInEvent) {
        continuation.yield(event)
        if case .page = event { return }
        continuation.finish()
    }

    /// As the real session types it: the code alone on its line.
    func submit(code: String) { lock.withLock { typed.append(AntigravitySignIn.codeLine(code)) } }
    func cancel() { continuation.finish() }
}

private nonisolated func exited(_ exitCode: Int32, stderr: String = "") -> FakeSession {
    FakeSession([.exited(exitCode, stderr)])
}

@Suite("Provider sign-in sheet")
@MainActor
struct ProviderSignInModelTests {
    private struct Refused: Error, LocalizedError {
        var errorDescription: String? { "Codex failed: 401 Unauthorized" }
    }

    private func settle(_ model: ProviderSignInModel) async {
        for _ in 0..<200 where model.phase == .browser || model.phase == .testing {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("Codex signs in without Terminal, then a test prompt proves it answers")
    func codexSignsInHere() async {
        var terminalOpened = false, announced = false
        let model = ProviderSignInModel(
            provider: "codex", label: "Codex CLI", binary: URL(fileURLWithPath: "/usr/bin/true"),
            launch: { _, _ in exited(0) }, test: {},
            openTerminal: { terminalOpened = true }, ready: { announced = true })
        model.start()
        #expect(model.phase == .browser)
        await settle(model)
        #expect(model.phase == .ready && announced && !terminalOpened)
    }

    @Test("A sign-in that the provider still refuses says why and can be tested again")
    func failedTest() async {
        let model = ProviderSignInModel(
            provider: "codex", label: "Codex CLI", binary: URL(fileURLWithPath: "/usr/bin/true"),
            launch: { _, _ in exited(0) }, test: { throw Refused() },
            openTerminal: {}, ready: { Issue.record("not ready") })
        model.start()
        await settle(model)
        #expect(model.phase == .failed("Codex failed: 401 Unauthorized"))
    }

    @Test("A Codex login that gives up is quoted, and no test is sent")
    func loginGaveUp() async {
        let model = ProviderSignInModel(
            provider: "codex", label: "Codex CLI", binary: URL(fileURLWithPath: "/usr/bin/true"),
            launch: { _, _ in exited(1, stderr: "Error: login server port 1455 is in use") },
            test: { Issue.record("no test after a failed login") }, openTerminal: {}, ready: {})
        model.start()
        await settle(model)
        #expect(model.phase == .failed("The Codex CLI sign-in did not finish: Error: login server port 1455 is in use"))
    }

    @Test("Claude, Gemini and Kimi sign in here too; Claude takes the page's code")
    func plans() async {
        #expect(CLISignInPlan.plan(provider: "claude") == CLISignInPlan(arguments: ["auth", "login"], takesCode: true))
        #expect(CLISignInPlan.plan(provider: "kimi")?.arguments == ["login"])
        #expect(CLISignInPlan.plan(provider: "gemini")?.answers.map(\.reply) == ["y"])
        #expect(CLISignInPlan.plan(provider: "qwen") == nil)
        let claude = "Opening browser to sign in…\nIf the browser didn't open, visit:\nhttps://claude.ai/oauth/authorize?x=1\nPaste code here if prompted > "
        #expect(CLISignInPlan.page(in: claude)?.absoluteString == "https://claude.ai/oauth/authorize?x=1")
        let kimi = "Opening browser for Kimi device login: https://www.kimi.com/code/authorize_device?user_code=AB12-CD34\nIf the"
        #expect(CLISignInPlan.page(in: kimi)?.query == "user_code=AB12-CD34")
        // A line still being written is not read yet.
        #expect(CLISignInPlan.page(in: "visit: https://claude.ai/oau") == nil)

        let session = FakeSession()
        var prepared = false
        let model = ProviderSignInModel(
            provider: "claude", label: "Claude Code", binary: URL(fileURLWithPath: "/usr/bin/true"),
            launch: { _, _ in session }, afterLogin: { prepared = true }, test: {}, openTerminal: {}, ready: {})
        model.start()
        #expect(model.phase == .browser && model.takesCode && !model.canSubmitCode)
        model.code = " abc#123 \n"
        model.submitCode()
        #expect(session.codes == ["abc#123"] && model.code.isEmpty)
        session.send(.exited(0, ""))
        for _ in 0..<200 where model.phase != .ready { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.phase == .ready && prepared)
    }

    @Test("A Google sign-in is chosen in Gemini's settings only when nothing is")
    func geminiSettings() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("cb_gemini_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".gemini/settings.json")
        func chosen() throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        }
        ProviderAuth.selectGeminiGoogleSignIn(home: home.path)
        #expect(((try chosen()["security"] as? [String: Any])?["auth"] as? [String: Any])?["selectedType"] as? String == "oauth-personal")
        try Data(#"{"ui":{"theme":"Dark"},"security":{"auth":{"selectedType":"gemini-api-key"}}}"#.utf8).write(to: file)
        ProviderAuth.selectGeminiGoogleSignIn(home: home.path)
        let kept = try chosen()
        #expect(((kept["security"] as? [String: Any])?["auth"] as? [String: Any])?["selectedType"] as? String == "gemini-api-key")
        #expect((kept["ui"] as? [String: Any])?["theme"] as? String == "Dark")
    }

    @Test("Signing out removes a saved sign-in file, and is offered only where the app can do it")
    func signOut() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("cb_signout_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".gemini/oauth_creds.json")
        #expect(!ProviderAuth.canSignOut(provider: "gemini", home: home.path))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: file)
        #expect(ProviderAuth.canSignOut(provider: "gemini", home: home.path))
        try await ProviderAuth.signOut(provider: "gemini", binary: nil, home: home.path)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(ProviderAuth.signOutArguments(provider: "claude") == ["auth", "logout"])
        #expect(ProviderAuth.signOutArguments(provider: "codex") == ["logout"])
        #expect(ProviderAuth.canSignOut(provider: "codex", home: home.path))
        for key in ["antigravity", "kimi"] {
            #expect(!ProviderAuth.canSignOut(provider: key, home: home.path))
        }
    }

    @Test("Every provider has an Install; only Gemini and Qwen need Node or Homebrew")
    func installCommands() {
        func command(_ key: String, npm: Bool = false, brew: Bool = false) -> String? {
            ProviderCLIInstaller.command(for: key, hasNPM: npm, hasBrew: brew, managedBin: "/Users/x/App Support/bin").command
        }
        for key in ["claude", "codex", "gemini", "antigravity", "qwen", "kimi"] {
            #expect(ProviderCLIInstaller.canInstall(key))
            #expect(command(key, npm: true, brew: true) != nil)
        }
        for key in ["claude", "codex", "antigravity", "kimi"] { #expect(command(key) != nil) }
        #expect(command("codex")?.contains("d='/Users/x/App Support/bin'") == true)
        #expect(command("codex", brew: true) == "brew install codex")
        #expect(command("gemini") == nil && command("qwen") == nil)
        #expect(ProviderCLIInstaller.command(for: "gemini", hasNPM: false, hasBrew: false, managedBin: "").missing.contains("nodejs.org"))
        #expect(command("gemini", brew: true) == "brew install gemini-cli")
        #expect(!ProviderCLIInstaller.canInstall("nope"))
    }

    @Test("A CLI without a sign-in of its own opens in Terminal and waits to be tested")
    func terminalProviders() async {
        var terminalOpened = false
        let model = ProviderSignInModel(
            provider: "qwen", label: "Qwen Code", binary: URL(fileURLWithPath: "/usr/bin/true"),
            launch: { _, _ in Issue.record("Qwen has no sign-in to run"); throw CancellationError() },
            test: {}, openTerminal: { terminalOpened = true }, ready: {})
        model.start()
        #expect(model.phase == .terminal && terminalOpened && !model.signsInHere)
        model.runTest()
        await settle(model)
        #expect(model.phase == .ready)
    }
}
