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
        let savedMode = (UserDefaults.standard.dictionary(forKey: RippleMeta.displayKey) as? [String: String])?["mode"] ?? "dark"
        switch savedMode {
        case "light":
            window.overrideUserInterfaceStyle = .light
            window.backgroundColor = .white
        case "auto":
            window.overrideUserInterfaceStyle = .unspecified
            window.backgroundColor = .systemBackground
        default:
            window.overrideUserInterfaceStyle = .dark
            window.backgroundColor = UIColor(pocketHex: "#09090B")
        }
        window.rootViewController = WebViewController()
        self.window = window
        window.makeKeyAndVisible()
        if let response = connectionOptions.notificationResponse { AppDelegate.openTask(response) }
    }
}
