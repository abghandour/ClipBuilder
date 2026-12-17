import Foundation
import Testing
@testable import Clip_Builder

/// The app's Claude calls run without the user's Claude Code hooks, MCP
/// servers, CLAUDE.md files and memory (a memory hook once made a title
/// translation refuse).
@Suite("Claude CLI isolation")
struct ClaudeCLIIsolationTests {
    @Test func hooksMCPAndMemoryAreOff() throws {
        let arguments = ClaudeCLIIsolation.arguments
        let settings = try #require(arguments.firstIndex(of: "--settings").map { arguments[$0 + 1] })
        let object = try #require(try JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: Any])
        #expect(object["disableAllHooks"] as? Bool == true)
        #expect(arguments.contains("--strict-mcp-config"))
        #expect(!arguments.contains("--bare"), "--bare drops the OAuth sign-in the app relies on")
        #expect(ClaudeCLIIsolation.environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == "1")
        #expect(ClaudeCLIIsolation.environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1")
    }
}

@Suite("Other CLI isolation")
struct CLIIsolationTests {
    @Test func codexSkipsTheUserConfigButKeepsItsModel() {
        #expect(CLIIsolation.codex.contains("--ignore-user-config") && CLIIsolation.codex.contains("--ephemeral"))
        #expect(CLIIsolation.codex.contains("features.hooks=false"))
        let toml = """
        # comment
        model = "gpt-6-astra"
        model_reasoning_effort = "high"
        notify = ["x"]

        [mcp_servers.pmb-shared]
        model = "not-this"
        """
        let defaults = CLIIsolation.codexDefaults(toml)
        #expect(defaults.model == "gpt-6-astra" && defaults.effort == "high")
        #expect(CLIIsolation.codexDefaults("model = \"a\\\"; rm\"").model == nil)
        #expect(CLIIsolation.codexDefaults("").model == nil)
    }

    @Test func geminiTextCallsLoadNoExtensions() {
        #expect(CLIIsolation.gemini == ["--extensions", "none"])
    }
}
