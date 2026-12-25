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
        // Show the completion state cleanly per mode; mode is routing data only.
        switch mode {
        case "research":
            note.title = title.isEmpty ? "深度研究已完成" : title
            note.body = "深度研究决策报告已生成，点击查看"
        case "rpg":
            note.title = title.isEmpty ? "互动跑团已就绪" : title
            note.body = "新回合剧情与状态面板已更新"
        case "tavern":
            note.title = title.isEmpty ? "酒馆角色已回复" : title
            note.body = "收到新回复，点击继续故事"
        default:
            note.title = title.isEmpty ? "任务已完成" : title
            if !title.isEmpty { note.body = "任务已完成" }
        }
        note.userInfo = ["mode": mode, "session": sessionID, "origin": origin]
        note.threadIdentifier = "ripple.tasks"
        note.sound = .default
        return note
    }

    // A tap may arrive after a cold launch, a server switch or an upgrade.
    // Only a matching server can interpret these local conversation IDs.
    static func destination(_ info: [AnyHashable: Any], server: URL) -> (mode: String, id: String)? {
        guard info["origin"] as? String == serverKey(server),
              let mode = info["mode"] as? String,
              ["dsh", "life", "research", "rpg", "tavern"].contains(mode),
              let id = info["session"] as? String, !id.isEmpty, id.count <= 200 else { return nil }
        return (mode, id)
    }
}
