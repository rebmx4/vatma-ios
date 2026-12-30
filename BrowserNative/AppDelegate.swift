import UIKit
import UserNotifications

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    var window: UIWindow?

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        GoogleAccount.handleCallback(url)
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        let window = UIWindow(frame: UIScreen.main.bounds)
        let browser = BrowserController()
        window.rootViewController = browser
        self.window = window
        window.makeKeyAndVisible()
        browser.refreshNativeBackdrop()
        browser.updateNotice = BrowserAppUpdateNotice(window: window)
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                             withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let identifier = notification.request.identifier
        Task { @MainActor [weak self] in
            guard let browser = self?.window?.rootViewController as? BrowserController,
                  UIApplication.shared.applicationState == .active,
                  !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop,
                  browser.messageNotifications.canPresent(identifier) else {
                completionHandler([])
                return
            }
            completionHandler([.banner])
        }
    }
}
