import Foundation
import UserNotifications

/// Tells the user about posts that went out while they were elsewhere, and
/// about ones that need them.
@MainActor
final class PublishNotifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: (ScheduledPost.Platform) -> Void = { _ in }
    private nonisolated static let platformKey = "platform"

    func activate() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asked when the first post is scheduled, when the reason is plain.
    func requestPermission() {
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    func post(_ post: ScheduledPost, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = [Self.platformKey: post.platform.rawValue]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: post.id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let saved = response.notification.request.content.userInfo[Self.platformKey] as? String
        await onOpen(saved.flatMap(ScheduledPost.Platform.init) ?? .instagram)
    }
}
