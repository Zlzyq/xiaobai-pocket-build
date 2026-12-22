import Foundation
import UIKit
import UserNotifications

// A receipt contains only "done" or "closed". The server holds the transfer
// until the observed turn ends, so it can finish while WebKit is suspended.
final class RippleReceipts: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = RippleReceipts()
    static let identifier = "com.xiaobai.pocket.completion-receipts"
    private let activeKey = "ripple.receipt.batch"
    private let noticesKey = "ripple.receipt.notices"
    private var pendingFinish: (() -> Void)?
    private let notifications = DispatchGroup()
    private var transfers: [URLSessionDownloadTask] = []

    // Delegate events and lifecycle calls are serialized on the main queue.
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 13 * 60
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    func reconnect(_ handler: @escaping () -> Void) {
        pendingFinish = handler
        _ = session
    }

    // Only an opaque, single-purpose receipt is sent to the transfer daemon.
    // Never attach the device token or the web view's cookie jar.
    func begin(_ items: [RippleWatch], url: URL) -> [RippleWatch] {
        guard let endpoint = URL(string: "/api/ripple/receipt", relativeTo: url)?.absoluteURL,
              RippleOrigin.matches(endpoint, url) else { return items }
        let batch = UUID().uuidString
        transfers.removeAll { $0.state == .completed || $0.state == .canceling }
        var fallback: [RippleWatch] = []
        var newTransfers: [URLSessionDownloadTask] = []
        // The daemon can relaunch us after suspension, and simultaneous
        // downloads can finish in any order. Index by transfer, never by row.
        var notices: [String: Data] = [:]
        for item in items {
            guard let value = item.receipt, value.utf8.count == 48,
                  value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                fallback.append(item)
                continue
            }
            var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("RippleReceipt " + value, forHTTPHeaderField: "Authorization")
            request.httpShouldHandleCookies = false
            let transfer = session.downloadTask(with: request)
            transfer.taskDescription = batch
            notices[String(transfer.taskIdentifier)] = try? JSONEncoder().encode(RippleTaskNotice(item, server: url))
            newTransfers.append(transfer)
        }
        if !newTransfers.isEmpty {
            transfers.append(contentsOf: newTransfers)
            UserDefaults.standard.set(notices, forKey: noticesKey)
            UserDefaults.standard.set(batch, forKey: activeKey)
            for transfer in newTransfers { transfer.resume() }
        }
        return fallback
    }

    func cancel() {
        guard let batch = UserDefaults.standard.string(forKey: activeKey) else { return }
        UserDefaults.standard.removeObject(forKey: activeKey)
        UserDefaults.standard.removeObject(forKey: noticesKey)
        for transfer in transfers { transfer.cancel() }
        transfers.removeAll()
        // Tasks may outlive this process. Never cancel a newer background cycle.
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription == batch { task.cancel() }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let batch = downloadTask.taskDescription,
              batch == UserDefaults.standard.string(forKey: activeKey),
              let response = downloadTask.response as? HTTPURLResponse,
              response.statusCode == 200, response.url == downloadTask.originalRequest?.url,
              response.mimeType == "application/octet-stream",
              downloadTask.countOfBytesReceived <= 4096,
              let data = try? Data(contentsOf: location), data.count <= 4096,
              String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "done"
        else { return }
        let key = String(downloadTask.taskIdentifier)
        guard let noticeData = UserDefaults.standard.dictionary(forKey: noticesKey)?[key] as? Data,
              let notice = try? JSONDecoder().decode(RippleTaskNotice.self, from: noticeData) else { return }
        notifications.enter()
        DispatchQueue.main.async { [self] in
            guard batch == UserDefaults.standard.string(forKey: activeKey),
                  UIApplication.shared.applicationState != .active else { notifications.leave(); return }
            let request = UNNotificationRequest(identifier: "ripple-done-\(batch)-\(downloadTask.taskIdentifier)",
                                                content: notice.content(), trigger: nil)
            UNUserNotificationCenter.current().add(request) { [notifications] _ in notifications.leave() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        transfers.removeAll { $0.taskIdentifier == task.taskIdentifier }
        guard let batch = task.taskDescription, batch == UserDefaults.standard.string(forKey: activeKey) else { return }
        var notices = UserDefaults.standard.dictionary(forKey: noticesKey) ?? [:]
        notices.removeValue(forKey: String(task.taskIdentifier))
        if notices.isEmpty {
            UserDefaults.standard.removeObject(forKey: noticesKey)
        } else {
            UserDefaults.standard.set(notices, forKey: noticesKey)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let finish = pendingFinish
        pendingFinish = nil
        notifications.notify(queue: .main) { finish?() }
    }
}
