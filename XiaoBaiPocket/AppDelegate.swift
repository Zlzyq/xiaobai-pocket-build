import AVFoundation
import BackgroundTasks
import UIKit
import UserNotifications

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    // Both scene launch and the notification delegate can report a cold tap.
    // Hold just one destination until the authenticated chat has mounted.
    private static var lastTap: String?
    static var pendingTask: (date: Date, info: [AnyHashable: Any])?

    static func openTask(_ response: UNNotificationResponse) {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              request.identifier.hasPrefix("ripple-done-"), request.identifier != lastTap else { return }
        lastTap = request.identifier
        pendingTask = (Date(), request.content.userInfo)
        NotificationCenter.default.post(name: Notification.Name("ripple.openTasks"), object: nil)
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == RippleReceipts.identifier else { completionHandler(); return }
        RippleReceipts.shared.reconnect(completionHandler)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async {
            AppDelegate.openTask(response)
            completionHandler()
        }
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Configure passive ambient mixing so Ripple & WKWebView NEVER interrupt user's background music!
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        } catch {
            #if DEBUG
            print("[Ripple] AVAudioSession ambient setup failed: \(error.localizedDescription)")
            #endif
        }
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: "com.xiaobai.pocket.refresh", using: nil) { task in
            task.expirationHandler = { task.setTaskCompleted(success: false) }
            task.setTaskCompleted(success: true)
        }
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // NEVER pop up system notification banners when the user is already actively inside the app!
        if UIApplication.shared.applicationState == .active {
            completionHandler([])
        } else {
            completionHandler([.banner, .sound, .list])
        }
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }
}
