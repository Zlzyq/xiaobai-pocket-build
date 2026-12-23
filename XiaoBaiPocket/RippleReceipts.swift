import Foundation
import UIKit
import UserNotifications

// A receipt contains only "done" or "closed". The server holds the transfer
// until the observed turn ends, so it can finish while WebKit is suspended.
final class RippleReceipts: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = RippleReceipts()
    static let identifier = "com.xiaobai.pocket.completion-receipts"
    private let activeKey = "ripple.receipt.batch"
    private let retryKey = "ripple.receipt.retryIDs"
    private let noticesKey = "ripple.receipt.notices"
    private let stateLock = NSLock()
    private var pendingFinishes: [() -> Void] = []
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
        stateLock.lock()
        pendingFinishes.append(handler)
        stateLock.unlock()
        _ = session
    }

    // Only an opaque, single-purpose receipt is sent to the transfer daemon.
    // Never attach the device token or the web view's cookie jar.
    func begin(_ items: [RippleWatch], url: URL) -> [RippleWatch] {
        guard let endpoint = URL(string: "/api/ripple/receipt", relativeTo: url)?.absoluteURL,
              url.scheme?.lowercased() == "https", RippleOrigin.matches(endpoint, url) else { return items }
        let batch = UUID().uuidString
        stateLock.lock()
        transfers.removeAll { $0.state == .completed || $0.state == .canceling }
        stateLock.unlock()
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
            stateLock.lock()
            transfers.append(contentsOf: newTransfers)
            stateLock.unlock()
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
        UserDefaults.standard.removeObject(forKey: retryKey)
        stateLock.lock()
        let active = transfers
        transfers.removeAll()
        stateLock.unlock()
        for transfer in active { transfer.cancel() }
        // Tasks may outlive this process. Never cancel a newer background cycle.
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription == batch { task.cancel() }
        }
    }

    // Refuse redirects so the Authorization: RippleReceipt header can never leak to another endpoint.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let batch = downloadTask.taskDescription,
              batch == UserDefaults.standard.string(forKey: activeKey),
              let response = downloadTask.response as? HTTPURLResponse,
              let originalURL = downloadTask.originalRequest?.url,
              let responseURL = response.url,
              response.statusCode == 200,
              responseURL == originalURL,
              RippleOrigin.matches(responseURL, originalURL),
              response.mimeType == "application/octet-stream",
              downloadTask.countOfBytesReceived <= 4096,
              let data = try? Data(contentsOf: location), data.count <= 4096,
              String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "done"
        else { return }
        let key = String(downloadTask.taskIdentifier)
        guard let noticeData = UserDefaults.standard.dictionary(forKey: noticesKey)?[key] as? Data,
              let notice = try? JSONDecoder().decode(RippleTaskNotice.self, from: noticeData),
              UIApplication.shared.applicationState != .active else { return }
        // Consume the notice before scheduling so a late failure cannot notify twice.
        var remaining = UserDefaults.standard.dictionary(forKey: noticesKey) ?? [:]
        remaining.removeValue(forKey: key)
        UserDefaults.standard.set(remaining, forKey: noticesKey)
        notifications.enter()
        let request = UNNotificationRequest(identifier: "ripple-done-\(batch)-\(downloadTask.taskIdentifier)",
                                            content: notice.content(), trigger: nil)
        UNUserNotificationCenter.current().add(request) { [notifications] _ in notifications.leave() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        stateLock.lock()
        transfers.removeAll { $0.taskIdentifier == task.taskIdentifier }
        stateLock.unlock()
        guard let batch = task.taskDescription, batch == UserDefaults.standard.string(forKey: activeKey) else { return }
        var notices = UserDefaults.standard.dictionary(forKey: noticesKey) ?? [:]
        let key = String(task.taskIdentifier)
        let prior = notices.removeValue(forKey: key)
        var retries = Set(UserDefaults.standard.stringArray(forKey: retryKey) ?? [])
        let retried = retries.remove(key) != nil
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let networkFailure = (error as? URLError).map {
            [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost].contains($0.code)
        } ?? false
        if !retried, let prior, let original = task.originalRequest,
           original.url?.scheme?.lowercased() == "https",
           original.value(forHTTPHeaderField: "Authorization")?.hasPrefix("RippleReceipt ") == true,
           networkFailure || status == 429 || (500...599).contains(status) {
            let replacement = session.downloadTask(with: original)
            replacement.taskDescription = batch
            let next = String(replacement.taskIdentifier)
            notices[next] = prior
            retries.insert(next)
            stateLock.lock()
            transfers.append(replacement)
            stateLock.unlock()
            UserDefaults.standard.set(notices, forKey: noticesKey)
            UserDefaults.standard.set(Array(retries), forKey: retryKey)
            replacement.resume()
            return
        }
        UserDefaults.standard.set(Array(retries), forKey: retryKey)
        if notices.isEmpty {
            UserDefaults.standard.removeObject(forKey: noticesKey)
        } else {
            UserDefaults.standard.set(notices, forKey: noticesKey)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        stateLock.lock()
        let finishes = pendingFinishes
        pendingFinishes.removeAll()
        stateLock.unlock()
        notifications.notify(queue: .main) {
            for finish in finishes { finish() }
        }
    }
}
