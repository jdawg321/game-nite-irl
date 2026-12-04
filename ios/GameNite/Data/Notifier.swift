import Foundation
import UserNotifications

/// Local (on-device) notifications only. Used so a phone in a pocket still
/// buzzes when seekers are released.
enum Notifier {
    static func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// Schedules (or reschedules) the "Seekers released" alert for a game.
    static func scheduleRelease(gameId: UUID, at date: Date, hiding: Bool) async {
        let center = UNUserNotificationCenter.current()
        let id = "release-\(gameId.uuidString)"
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let wait = date.timeIntervalSinceNow
        guard wait > 1 else { return }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Seekers released!"
        content.body = hiding ? "Seekers are on their way. Stay hidden and quiet." : "Go find the hiding group."
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false))
        try? await center.add(request)
    }

    static func cancelRelease(gameId: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["release-\(gameId.uuidString)"])
    }
}
