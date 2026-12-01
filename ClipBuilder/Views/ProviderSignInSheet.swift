import AppKit
import SwiftUI

/// One sign-in to an AI provider's CLI, followed by proof that it works.
///
/// A CLI with a sign-in the app can run (`CLISignInPlan`) signs in without
/// a Terminal: its page opens in the browser and the sheet waits for the
/// CLI to finish. One without (Qwen) opens in Terminal and the sheet waits
/// to be told. Either way a one-word prompt then goes to the provider,
/// because a CLI can hold a sign-in that no longer works.
@MainActor @Observable
final class ProviderSignInModel: Identifiable {
    enum Phase: Equatable {
        /// The CLI's sign-in is running; its page is open in the browser.
        case browser
        /// The CLI's own sign-in is open in Terminal.
        case terminal
        /// The one-word prompt is with the provider.
        case testing
        case ready
        case failed(String)
    }

    /// What to run again once the provider answers: the action that failed.
    struct Retry {
        var title: String
        var run: @MainActor () -> Void
    }

    typealias Launch = @MainActor (URL, CLISignInPlan) throws -> any CLISignInSession
    typealias Test = @Sendable () async throws -> Void

    let id = UUID()
    let provider: String
    let label: String
    let retry: Retry?
    private(set) var phase: Phase = .testing
    /// The sign-in page, once the CLI has named it.
    private(set) var page: URL?
    /// The code the page showed, for a CLI that takes one.
    var code = ""

    @ObservationIgnored private let binary: URL?
    @ObservationIgnored private let plan: CLISignInPlan?
    @ObservationIgnored private let launch: Launch
    @ObservationIgnored private let afterLogin: @MainActor () -> Void
    @ObservationIgnored private var session: (any CLISignInSession)?
    @ObservationIgnored private let test: Test
    @ObservationIgnored private let openTerminal: @MainActor () throws -> Void
    @ObservationIgnored private let ready: @MainActor () -> Void
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Counts starts and stops: an answer that comes back for an older one is dropped.
    @ObservationIgnored private var run = 0

    /// `afterLogin` runs once the CLI says it signed in, before the test.
    init(provider: String, label: String, binary: URL?, retry: Retry? = nil,
         launch: @escaping Launch = { try CLISignIn(binary: $0, plan: $1) },
         afterLogin: @escaping @MainActor () -> Void = {},
         test: @escaping Test, openTerminal: @escaping @MainActor () throws -> Void,
         ready: @escaping @MainActor () -> Void) {
        self.provider = provider
        self.label = label
        self.binary = binary
        self.plan = CLISignInPlan.plan(provider: provider)
        self.retry = retry
        self.launch = launch
        self.afterLogin = afterLogin
        self.test = test
        self.openTerminal = openTerminal
        self.ready = ready
    }

    /// The CLI's sign-in can be run here, without a terminal.
    var signsInHere: Bool { plan != nil && binary != nil }
    var takesCode: Bool { plan?.takesCode == true }
    var canSubmitCode: Bool { phase == .browser && takesCode && !AntigravitySignIn.codeLine(code).isEmpty }

    /// Starts the sign-in. The store calls it when it shows the sheet;
    /// Sign In Again does too.
    func start() {
        stop()
        page = nil
        code = ""
        guard let plan, let binary else {
            do {
                try openTerminal()
                phase = .terminal
            } catch {
                fail("The sign-in could not be opened in Terminal (\(error.userMessage)).")
            }
            return
        }
        do {
            let session = try launch(binary, plan)
            self.session = session
            phase = .browser
            let run = run
            work = Task { [weak self] in
                for await event in session.events {
                    guard let self, run == self.run, !Task.isCancelled else { return }
                    self.handle(event)
                }
            }
        } catch {
            fail("The \(label) sign-in could not be run (\(error.userMessage)).")
        }
    }

    /// Types the code from the sign-in page to the CLI.
    func submitCode() {
        guard canSubmitCode else { return }
        session?.submit(code: code)
        code = ""
    }

    private func handle(_ event: CLISignInEvent) {
        switch event {
        case .page(let url):
            page = url
        case .timedOut:
            session = nil
            fail("The sign-in page was open for ten minutes without being finished. Sign in again.")
        case .exited(let status, let output):
            session = nil
            guard status == 0 else {
                fail(Self.loginFailure(label: label, output: output, exitCode: status))
                return
            }
            afterLogin()
            runTest()
        }
    }

    /// Sends the one-word prompt. Also the button for a Terminal sign-in
    /// once the user says it is done, and Test Again.
    func runTest() {
        stop()
        phase = .testing
        let run = run, test = test
        work = Task { [weak self] in
            let message: String?
            do {
                try await test()
                message = nil
            } catch is CancellationError {
                return
            } catch {
                message = error.userMessage
            }
            guard let self, run == self.run, !Task.isCancelled else { return }
            if let message {
                self.fail(message)
            } else {
                self.phase = .ready
                self.ready()
            }
        }
    }

    /// Ends a sign-in that is still waiting on the browser, and drops any
    /// answer still on its way. The store calls it when the sheet goes.
    func stop() {
        run += 1
        work?.cancel()
        work = nil
        session?.cancel()
        session = nil
    }

    /// Why the CLI's sign-in gave up, in its own last words.
    nonisolated static func loginFailure(label: String, output: String, exitCode: Int32) -> String {
        let said = AIService.cliErrorSummary(output)
        return said.isEmpty ? "The \(label) sign-in stopped (status \(exitCode)). Sign in again."
            : "The \(label) sign-in did not finish: \(said)"
    }

    private func fail(_ message: String) {
        ErrorLog.record("\(label) sign-in", message)
        phase = .failed(message)
    }
}

/// Sign in to a provider's CLI, see it answer, and run the failed action again.
struct ProviderSignInSheet: View {
    @Bindable var model: ProviderSignInModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text("Sign in to \(model.label)").font(.headline)
            Text(explanation).fixedSize(horizontal: false, vertical: true)
            if model.phase == .browser && model.takesCode {
                HStack(spacing: Theme.spaceS) {
                    TextField("Code, if the page shows one", text: $model.code)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .onSubmit { model.submitCode() }
                    Button("Paste") {
                        if let text = NSPasteboard.general.string(forType: .string) {
                            model.code = AntigravitySignIn.codeLine(text)
                        }
                    }
                    .help("Paste the code you copied on the sign-in page")
                    Button("Send") { model.submitCode() }
                        .disabled(!model.canSubmitCode)
                        .help("Gives the code to \(model.label)")
                }
            }
            status
            HStack(spacing: Theme.spaceS) {
                if model.phase == .browser, let page = model.page {
                    Button("Open the Page Again") { NSWorkspace.shared.open(page) }
                        .help("Opens the same sign-in page in your browser")
                }
                if model.phase != .browser && model.phase != .testing {
                    Button("Sign In Again") { model.start() }
                        .help(model.signsInHere ? "Opens the sign-in page in your browser again"
                              : "Opens this CLI's sign-in in Terminal again")
                }
                Spacer()
                Button(model.phase == .ready ? "Done" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                primaryButton
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 460)
        // The store starts and stops the sign-in, not this view: a second
        // window showing the same sheet must not restart or end it.
    }

    private var explanation: String {
        switch model.phase {
        case .browser:
            model.takesCode
                ? "The \(model.label) sign-in page has opened in your browser. Finish signing in there; this window carries on by itself. If the page ends with a code instead, paste it here."
                : "The \(model.label) sign-in page has opened in your browser. Finish signing in there; this window carries on by itself."
        case .terminal:
            "The \(model.label) sign-in has opened in Terminal. Follow it there, then come back and test it."
        case .testing:
            "Asking \(model.label) for a one-word answer, to be sure the sign-in works."
        case .ready:
            model.retry == nil ? "\(model.label) is signed in and answering. Run again whatever failed."
                : "\(model.label) is signed in and answering."
        case .failed:
            "\(model.label) is still not answering."
        }
    }

    @ViewBuilder private var primaryButton: some View {
        switch model.phase {
        case .browser, .testing:
            EmptyView()
        case .terminal:
            Button("Test Sign-In") { model.runTest() }
                .keyboardShortcut(.defaultAction)
                .help("Sends a one-word prompt to check the sign-in works")
        case .failed:
            Button("Test Again") { model.runTest() }
                .keyboardShortcut(.defaultAction)
                .help("Sends the one-word prompt again")
        case .ready:
            if let retry = model.retry {
                Button(retry.title) {
                    dismiss()
                    retry.run()
                }
                .keyboardShortcut(.defaultAction)
                .help("Runs again what failed before the sign-in")
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .browser:
            line { ProgressView().controlSize(.small) } text: { Text("Waiting for the browser…") }
        case .terminal:
            EmptyView()
        case .testing:
            line { ProgressView().controlSize(.small) } text: { Text("Waiting for \(model.label) to answer…") }
        case .ready:
            line { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) } text: { Text("Signed in and answering.") }
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func line(@ViewBuilder icon: () -> some View, @ViewBuilder text: () -> some View) -> some View {
        HStack(spacing: Theme.spaceS) {
            icon()
            text().font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}
