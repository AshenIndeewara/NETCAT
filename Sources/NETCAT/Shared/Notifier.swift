import Foundation
import os
import UserNotifications

enum Notifier {
    private static let log = Logger(subsystem: "com.ashen.netcat", category: "notifications")

    static func requestPermission() {
        let center = UNUserNotificationCenter.current()
        center.delegate = ForegroundPresenter.shared
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            log.notice("authorization granted=\(granted, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        }
    }

    /// `id` dedupes: a repeat with the same id replaces the earlier banner instead of stacking.
    static func send(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
            log.notice("send \(id, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        }
    }
}

/// Without a delegate macOS drops banners while the app is active, i.e. whenever the panel is open.
private final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ForegroundPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
