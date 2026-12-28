import SwiftUI
import UserNotifications

/// Remote push notifications: broadcasts from the Game Nite admin, and game
/// notifications (lobby open, seekers released, pings, finds, 5 minutes left, game over).
/// Apple hands the app a device token; we store it on the server against the
/// signed-in account so the broadcast function can reach this phone.
@MainActor
enum Push {
    /// Latest token from Apple (hex), once registration succeeds.
    static var token: String?
    /// Called whenever Apple gives us a (new) token.
    static var onToken: ((String) -> Void)?
    /// Called when the player taps a notification, with its `kind` and game.
    static var onOpen: ((String, UUID?) -> Void)?

    /// Debug builds talk to Apple's sandbox; TestFlight/App Store builds to production.
    static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }

    /// Asks once for permission (alerts + sounds), then registers with Apple.
    static func enable() async {
        let center = UNUserNotificationCenter.current()
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            status = await center.notificationSettings().authorizationStatus
        }
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// How a notification shows while the app is open.
    nonisolated static func presentation(kind: String?) -> UNNotificationPresentationOptions {
        kind == "ping" ? [] : [.banner, .list, .sound]
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Older builds scheduled a local "Seekers released" alert; the server sends it now.
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let t = Push.hex(deviceToken)
        Task { @MainActor in
            Push.token = t
            Push.onToken?(t)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("Push registration failed: \(error.localizedDescription)")
    }

    /// Show notifications as a banner even while the app is open, except direction
    /// pings: the open app already shows the ping arrow, so those only come through
    /// when the phone is locked or the app is in the background.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        Push.presentation(kind: notification.request.content.userInfo["kind"] as? String)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let kind = info["kind"] as? String ?? "broadcast"
        let gameId = (info["game_id"] as? String).flatMap(UUID.init(uuidString:))
        await MainActor.run { Push.onOpen?(kind, gameId) }
    }
}
