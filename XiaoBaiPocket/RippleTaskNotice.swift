import Foundation
import CryptoKit
import UserNotifications

// Keep names on the phone. Neither a completion check nor its download URL
// needs the conversation title, prompt, answer or workspace path.
struct RippleTaskNotice: Codable {
    let completionID: String?
    let mode: String
    let sessionID: String
    let origin: String
    let title: String
    static let titlePreference = "ripple.notifications.showTitle"

    init(_ watch: RippleWatch, server: URL, showTitle: Bool = UserDefaults.standard.object(forKey: RippleTaskNotice.titlePreference) as? Bool ?? true) {
        mode = watch.mode
        sessionID = watch.id
        origin = Self.serverKey(server)
        let identity = [Self.serverKey(server), watch.mode, watch.id, watch.run].joined(separator: "\u{0}")
        completionID = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let name = (watch.title ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if !showTitle || name.isEmpty || name == "新对话" || name == "新会话" {
            title = ""
        } else {
            title = name.count > 36 ? String(name.prefix(35)) + "…" : name
        }
    }

    private static func serverKey(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        guard !scheme.isEmpty, !host.isEmpty else { return "" }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    func content() -> UNMutableNotificationContent {
        let note = UNMutableNotificationContent()
        // Show the completion state exactly once. Mode is routing data only.
        note.title = title.isEmpty ? "任务已完成" : title
        if !title.isEmpty { note.body = "任务已完成" }
        note.userInfo = ["mode": mode, "session": sessionID, "origin": origin]
        note.threadIdentifier = "ripple.tasks"
        note.sound = .default
        return note
    }

    // A tap may arrive after a cold launch, a server switch or an upgrade.
    // Only a matching server can interpret these local conversation IDs.
    static func destination(_ info: [AnyHashable: Any], server: URL) -> (mode: String, id: String)? {
        guard info["origin"] as? String == serverKey(server),
              let mode = info["mode"] as? String, mode == "dsh" || mode == "life",
              let id = info["session"] as? String, !id.isEmpty, id.count <= 200 else { return nil }
        return (mode, id)
    }
}
