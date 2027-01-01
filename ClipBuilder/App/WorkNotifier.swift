import AppKit
import UserNotifications

/// Times long work and tells the user when it ends while they are in
/// another app. Settings › General turns it off.
@MainActor
final class WorkNotifier {
    nonisolated static let enabledKey = "notices.workDone"
    private var started: [String: Date] = [:]

    func begin(_ id: String) { started[id] = Date() }

    func end(_ id: String, name: String, outcome: WorkNotices.Outcome) {
        guard let start = started.removeValue(forKey: id),
              let notice = WorkNotices.notice(name, outcome: outcome, seconds: Date().timeIntervalSince(start),
                                              appIsActive: NSApp?.isActive ?? true,
                                              isOn: UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true) else { return }
        send(notice, id: id)
    }

    private func send(_ notice: WorkNotices.Notice, id: String) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "work." + id, content: content, trigger: nil)
        Task {
            // macOS asks the first time; later this answers at once.
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }
}

extension AppStore {
    /// Long work that is not an `AppJobs` job: timed from its running flag.
    /// The pipeline's analysis and reels end with one notice, its own.
    func noteWork(_ id: String, _ name: String, running: Bool, was: Bool, task: Task<Void, Never>?) {
        guard running != was else { return }
        if running {
            workNotifier.begin(id)
            workBegan[id] = Date()
            return
        }
        let began = workBegan.removeValue(forKey: id) ?? Date()
        if id != "pipeline", isPipelineRunning { return }
        let error = lastError.flatMap { $0.at >= began ? $0.text : nil } ?? (id == "wizard" ? wizardFailureMessage : id == "analysis" ? analysisCompletion?.failure : nil)
        workNotifier.end(id, name: name, outcome: task?.isCancelled == true ? .stopped : error.map { .failed($0) } ?? .done)
    }
}
