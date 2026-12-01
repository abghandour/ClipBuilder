import AppKit
import Foundation

/// Sign-in state of the AI provider CLIs, and the way back in.
///
/// Every provider signs in through its own CLI (a browser OAuth flow the
/// CLI starts and waits on), so the app can neither hold the credentials
/// nor open the consent page itself. What it can do is ask the CLI whether
/// it is signed in, tell an auth failure apart from any other error, and
/// launch the CLI's login command in a visible Terminal window.
nonisolated enum ProviderAuth {
    enum State: Sendable, Equatable {
        case signedIn
        case signedOut
        /// The CLI has no status command and no credential file we know.
        case unknown
    }

    // MARK: - Classifying failures

    /// Phrases the CLIs actually print when credentials are missing or
    /// stale. Kept narrow on purpose: a bare "auth" once matched "OAuth"
    /// inside unrelated messages and "author" in model replies.
    private static let authFailureMarkers = [
        "not logged in", "not authenticated", "not signed in",
        "please run /login", "run /login", "please log in", "please login", "please sign in",
        "invalid api key", "invalid_api_key", "api key not found", "missing api key",
        "authentication_error", "authentication failed", "authentication required",
        "unauthorized",
        "failed to authenticate", "session expired", "error authenticating", "could not be refreshed",
        "oauth token", "token has expired", "token expired", "invalid_grant",
        "token_expired", "token is expired", "session has expired", "refresh token", "refresh_token",
        "sign in again", "log in again", "login again", "reauthenticate", "re-authenticate",
        "credentials not found", "no credentials", "login required",
    ]

    /// True when a CLI's error text says its sign-in is missing or stale.
    static func isAuthFailure(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return authFailureMarkers.contains { lowered.contains($0) }
    }

    /// Phrases that say the saved sign-in itself is no longer good. The
    /// CLIs' status checks cannot see this: they only find the saved file.
    private static let staleSignInMarkers = [
        "token has expired", "token expired", "token_expired", "token is expired",
        "session expired", "session has expired", "could not be refreshed", "invalid_grant",
        "refresh token", "refresh_token", "sign in again", "log in again", "login again",
        "401 unauthorized", "status 401", "reauthenticate", "re-authenticate",
    ]

    /// True when a CLI's error text says its saved sign-in has expired.
    static func isStaleSignIn(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return staleSignInMarkers.contains { lowered.contains($0) }
    }

    // MARK: - Status

    /// Ask the CLI itself. Claude and Codex have status commands; Gemini
    /// and Qwen keep an OAuth credential file we can look for; Antigravity
    /// answers `models` with its list or with a request to sign in (and,
    /// unlike a prompt, never opens the browser for it); Kimi offers
    /// nothing. An unreadable answer is `.unknown`.
    static func status(provider key: String, binary: URL?, timeout: TimeInterval = 20) async -> State {
        switch key {
        case "claude":
            guard let binary else { return .unknown }
            guard let result = try? await ProcessRunner.run(
                executable: binary, arguments: ["auth", "status"], timeout: timeout) else { return .unknown }
            return parseClaudeStatus(stdout: result.stdoutText, stderr: result.stderrText,
                                     exitCode: result.exitCode)
        case "codex":
            guard let binary else { return .unknown }
            guard let result = try? await ProcessRunner.run(
                executable: binary, arguments: ["login", "status"], timeout: timeout) else { return .unknown }
            return parseCodexStatus(stdout: result.stdoutText, stderr: result.stderrText,
                                    exitCode: result.exitCode)
        case "gemini":
            if ProcessInfo.processInfo.environment["GEMINI_API_KEY"]?.isEmpty == false { return .signedIn }
            return credentialFileState(".gemini/oauth_creds.json")
        case "qwen":
            return credentialFileState(".qwen/oauth_creds.json")
        case "antigravity":
            guard let binary else { return .unknown }
            // A pipe for stdin: with the app's own (the null device) the CLI
            // takes itself for interactive.
            guard let result = try? await ProcessRunner.run(
                executable: binary, arguments: ["models"], stdin: Data(), timeout: timeout) else { return .unknown }
            return parseAntigravityModels(stdout: result.stdoutText, stderr: result.stderrText,
                                          exitCode: result.exitCode)
        default:
            return .unknown
        }
    }

    /// `claude auth status` prints JSON with a `loggedIn` flag (older
    /// builds print prose, which falls back to the phrase check).
    static func parseClaudeStatus(stdout: String, stderr: String, exitCode: Int32) -> State {
        if let data = stdout.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let loggedIn = object["loggedIn"] as? Bool {
            return loggedIn ? .signedIn : .signedOut
        }
        let text = (stdout + "\n" + stderr).lowercased()
        if text.contains("not logged in") || text.contains("logged out") { return .signedOut }
        if text.contains("logged in") { return .signedIn }
        return exitCode == 0 ? .unknown : .signedOut
    }

    /// `codex login status` prints "Logged in using …" or "Not logged in".
    static func parseCodexStatus(stdout: String, stderr: String, exitCode: Int32) -> State {
        let text = (stdout + "\n" + stderr).lowercased()
        if text.contains("not logged in") { return .signedOut }
        if text.contains("logged in") { return .signedIn }
        return exitCode == 0 ? .unknown : .signedOut
    }

    /// `agy models` prints "Please sign in to view available models." and
    /// fails when signed out, and the model list when signed in.
    static func parseAntigravityModels(stdout: String, stderr: String, exitCode: Int32) -> State {
        let text = (stdout + "\n" + stderr).lowercased()
        if text.contains("please sign in") || text.contains("not logged in") || text.contains("authentication required") {
            return .signedOut
        }
        // Signed in only on the evidence of a list: tab-separated ids and names.
        return exitCode == 0 && stdout.contains("\t") ? .signedIn : .unknown
    }

    private static func credentialFileState(_ relativePath: String) -> State {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(relativePath)
        return FileManager.default.fileExists(atPath: path) ? .signedIn : .signedOut
    }

    // MARK: - Signing out

    /// The CLI's own command that forgets its sign-in.
    static func signOutArguments(provider key: String) -> [String]? {
        switch key {
        case "claude": ["auth", "logout"]
        case "codex": ["logout"]
        default: nil
        }
    }

    /// The saved sign-in of a CLI that has no sign-out command: the same
    /// file `status` looks for. Antigravity and Kimi keep theirs where
    /// only their own screens can remove it.
    static func signOutFile(provider key: String, home: String = NSHomeDirectory()) -> URL? {
        switch key {
        case "gemini": URL(fileURLWithPath: home).appendingPathComponent(".gemini/oauth_creds.json")
        case "qwen": URL(fileURLWithPath: home).appendingPathComponent(".qwen/oauth_creds.json")
        default: nil
        }
    }

    /// Whether the app can sign this CLI out. A key in the environment
    /// (Gemini) is not a sign-in the app can take back.
    static func canSignOut(provider key: String, home: String = NSHomeDirectory()) -> Bool {
        if signOutArguments(provider: key) != nil { return true }
        guard let file = signOutFile(provider: key, home: home) else { return false }
        return FileManager.default.fileExists(atPath: file.path)
    }

    /// Sign the CLI out on this Mac: in the app and in Terminal alike.
    static func signOut(provider key: String, binary: URL?, home: String = NSHomeDirectory(),
                        timeout: TimeInterval = 30) async throws {
        let label = AICatalog.provider(key)?.label ?? key
        if let arguments = signOutArguments(provider: key) {
            guard let binary else { throw AIError.notConfigured("\(label) is not installed.") }
            let result = try await ProcessRunner.run(executable: binary, arguments: arguments,
                                                     stdin: Data(), timeout: timeout)
            guard result.exitCode == 0 else {
                throw AIError.providerFailed(
                    provider: label,
                    detail: AIService.cliErrorSummary(result.stderrText + "\n" + result.stdoutText))
            }
        } else if let file = signOutFile(provider: key, home: home) {
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            try FileManager.default.removeItem(at: file)
        } else {
            throw AIError.notConfigured("\(label) can only be signed out from its own screen in Terminal.")
        }
    }

    // MARK: - Signing in

    /// After a Google sign-in run from the app: the Gemini CLI only uses
    /// it when its settings name an auth method, which its own first-run
    /// screen would have written. A method already chosen is left alone.
    static func selectGeminiGoogleSignIn(home: String = NSHomeDirectory()) {
        let file = URL(fileURLWithPath: home).appendingPathComponent(".gemini/settings.json")
        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: file) {
            // Settings that cannot be read are the user's to fix, not to overwrite.
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            settings = object
        }
        var security = settings["security"] as? [String: Any] ?? [:]
        var auth = security["auth"] as? [String: Any] ?? [:]
        if let chosen = auth["selectedType"] as? String, !chosen.isEmpty { return }
        auth["selectedType"] = "oauth-personal"
        security["auth"] = auth
        settings["security"] = security
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// The command that starts each CLI's sign-in flow.
    static func loginCommand(provider key: String) -> String? {
        switch key {
        case "claude": "claude auth login"
        case "codex": "codex login"
        // These prompt for sign-in on first launch.
        case "gemini": "gemini"
        case "antigravity": "agy"
        case "qwen": "qwen"
        case "kimi": "kimi"
        default: nil
        }
    }

    /// The Terminal script that runs the sign-in. A login shell so the
    /// CLI resolves the way it does in the user's own Terminal (nvm, npm,
    /// Homebrew paths), then waits so the result stays readable.
    static func signInScript(provider key: String, label: String, binary: URL?) -> String? {
        guard let command = loginCommand(provider: key) else { return nil }
        // Prefer the exact binary the app found so the same install signs in.
        let resolved: String
        // A Node CLI's own folder holds its `node`; Terminal's login shell may not list it.
        let path = binary.map { "export PATH=\"$PATH\":" + shellQuoted($0.deletingLastPathComponent().path) + "\n" } ?? ""
        if let binary {
            let rest = command.split(separator: " ").dropFirst().joined(separator: " ")
            resolved = shellQuoted(binary.path) + (rest.isEmpty ? "" : " " + rest)
        } else {
            resolved = command
        }
        return """
        #!/bin/zsh -l
        clear
        echo "Signing in to \(label) for Clip Builder…"
        echo "Follow the prompts below (a browser window may open)."
        echo
        \(path)\(resolved)
        result=$?
        echo
        if [ $result -eq 0 ]; then
            echo "Done. You can close this window and go back to Clip Builder."
        else
            echo "The sign-in command exited with status $result. Check the messages above, then try again."
        fi
        echo
        read -k1 "?Press any key to close this window."
        exit $result

        """
    }

    /// Write the script and hand it to Terminal. Terminal opens the
    /// `.command` file in a new window; the app only waits for the user to
    /// come back.
    @MainActor
    static func openSignInTerminal(provider key: String, binary: URL?) throws {
        let label = AICatalog.provider(key)?.label ?? key
        guard let script = signInScript(provider: key, label: label, binary: binary) else {
            throw AIError.notConfigured("\(label) has no sign-in command Clip Builder knows how to run.")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipbuilder-signin", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Sign in to \(label).command")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)

        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        if FileManager.default.fileExists(atPath: terminal.path) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: configuration) { _, error in
                // Fall back to whatever handles .command files.
                if error != nil { DispatchQueue.main.async { NSWorkspace.shared.open(file) } }
            }
        } else {
            NSWorkspace.shared.open(file)
        }
    }

    private static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
