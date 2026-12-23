import UIKit
import UserNotifications

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        let display = UserDefaults.standard.dictionary(forKey: RippleMeta.displayKey) as? [String: String]
        let mode = display?["mode"] ?? "dark"
        window.overrideUserInterfaceStyle = mode == "light" ? .light : (mode == "auto" ? .unspecified : .dark)
        window.backgroundColor = WebViewController.themeBackground(mode: mode, accent: display?["accent"] ?? "deepseek")
        window.rootViewController = WebViewController()
        self.window = window
        window.makeKeyAndVisible()
        if let response = connectionOptions.notificationResponse { AppDelegate.openTask(response) }
    }
}
