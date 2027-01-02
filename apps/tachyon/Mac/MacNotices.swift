import AppKit
import UserNotifications

/// Receives what the system reports about notifications, like `PiRemoteAppDelegate` on the iPhone.
@MainActor
final class MacNotices: NSObject, UNUserNotificationCenterDelegate, PiRemotePush {
    private let workspace: MacWorkspace
    private let showWindow: () -> Void

    /// Nil in builds that Apple's push service does not know.
    init?(workspace: MacWorkspace, showWindow: @escaping () -> Void) {
        #if SWIFT_PACKAGE
        return nil
        #else
        guard !workspace.scripted else { return nil }
        self.workspace = workspace
        self.showWindow = showWindow
        super.init()
        // Before the app finished launching, or the click that launched it is lost.
        UNUserNotificationCenter.current().delegate = self
        workspace.library.use(self)
        #endif
    }

    func received(_ token: Data) { workspace.library.receivedPushToken(token) }
    func failed() { workspace.library.pushFailed() }

    // MARK: - PiRemotePush

    func authorize() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func register() { NSApp.registerForRemoteNotifications() }
    func unregister() { NSApp.unregisterForRemoteNotifications() }

    // MARK: - Notifications

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // An open window may be behind those of another app.
        guard NSApp.isActive, workspace.shown, workspace.phase == .active,
              let notice = PiRemoteNotice(notification.request.content.userInfo),
              workspace.library.shows(notice) else { return [.banner, .list, .sound] }
        return []
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let notice = PiRemoteNotice(response.notification.request.content.userInfo) else { return }
        showWindow()
        workspace.shown = true
        workspace.library.open(notice)
    }
}
