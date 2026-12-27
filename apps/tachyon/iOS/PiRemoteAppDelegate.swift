import UIKit
import UserNotifications

/// Receives what the system reports about notifications.
final class PiRemoteAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, PiRemotePush {
    private weak var library: PiRemoteLibrary?
    /// Tapped before the app's state existed.
    private var tapped: PiRemoteNotice?

    func attach(_ library: PiRemoteLibrary) {
        guard self.library == nil else { return }
        self.library = library
        library.use(self)
        if let tapped { library.open(tapped) }
        tapped = nil
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    // MARK: - PiRemotePush

    func authorize() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func register() { UIApplication.shared.registerForRemoteNotifications() }
    func unregister() { UIApplication.shared.unregisterForRemoteNotifications() }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        library?.receivedPushToken(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        library?.pushFailed()
    }

    // MARK: - Notifications

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let notice = PiRemoteNotice(notification.request.content.userInfo)
        return notice.map { library?.shows($0) == true } == true ? [] : [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let notice = PiRemoteNotice(response.notification.request.content.userInfo) else { return }
        if let library { library.open(notice) } else { tapped = notice }
    }
}
