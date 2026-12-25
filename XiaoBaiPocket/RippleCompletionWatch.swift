import UIKit
import WebKit

// The web reader is suspended in the background. Ask only for confirmed
// completions, within the short execution window granted by UIKit.
@MainActor final class RippleCompletionWatch {
    private var token: UIBackgroundTaskIdentifier = .invalid
    private var job: Task<Void, Never>?
    private var request: URLRequest?
    private var watches: [RippleWatch] = []
    private var store: WKHTTPCookieStore?

    func prepare(_ items: [RippleWatch], url: URL, webView: WKWebView, deviceToken: String?) {
        stop()
        guard !items.isEmpty,
              let endpoint = URL(string: "/api/ripple/completions", relativeTo: url)?.absoluteURL,
              RippleOrigin.allowsBackgroundEndpoint(url), RippleOrigin.matches(endpoint, url) else { return }
        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.0"
        req.setValue("Ripple-iOS/\(version)", forHTTPHeaderField: "X-Pocket-Client")
        if let deviceToken { req.setValue(deviceToken, forHTTPHeaderField: "X-Pocket-Device-Token") }
        request = req
        watches = Array(items.prefix(12))
        store = webView.configuration.websiteDataStore.httpCookieStore
        token = UIApplication.shared.beginBackgroundTask(withName: "Ripple completion") { [weak self] in
            self?.stop()
        }
    }

    func start(_ notify: @escaping (RippleTaskNotice) -> Void) {
        guard job == nil, var req = request, let url = req.url, let store, !watches.isEmpty else { return }
        guard token != .invalid else { stop(); return }
        var pending = watches
        job = Task { [weak self] in
            defer { if !Task.isCancelled { self?.stop() } }
            let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                store.getAllCookies { continuation.resume(returning: $0) }
            }
            let allowed = cookies.filter {
                ["pa_session", "pa_device"].contains($0.name) && $0.path == "/" &&
                $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == url.host?.lowercased() &&
                (!$0.isSecure || url.scheme?.lowercased() == "https")
            }
            for (key, value) in HTTPCookie.requestHeaderFields(with: allowed) {
                req.setValue(value, forHTTPHeaderField: key)
            }
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            let client = URLSession(configuration: config, delegate: DirectDownload(), delegateQueue: nil)
            defer { client.invalidateAndCancel() }
            // Only the fallback path polls. Respect the OS budget even when the
            // system reports unlimited time during the transition to background.
            let deadline = ProcessInfo.processInfo.systemUptime + 90
            var attempt = 0
            while ProcessInfo.processInfo.systemUptime < deadline {
                guard !Task.isCancelled, !pending.isEmpty,
                      UIApplication.shared.backgroundTimeRemaining > 8 else { return }
                if attempt > 0 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                attempt += 1
                guard !Task.isCancelled, UIApplication.shared.applicationState == .background,
                      UIApplication.shared.backgroundTimeRemaining > 5 else { return }
                do {
                    req.httpBody = try JSONSerialization.data(withJSONObject: ["items":pending.map {
                        ["mode":$0.mode, "id":$0.id, "run":$0.run]
                    }])
                    let (data, response) = try await client.data(for: req)
                    guard !Task.isCancelled else { return }
                    guard let code = (response as? HTTPURLResponse)?.statusCode else { continue }
                    if code == 429 || code == 408 || (500...599).contains(code) { continue }
                    guard code == 200 else { return }
                    guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let done = reply["done"] as? [String], let ended = reply["ended"] as? [String] else { continue }
                    let completed = pending.filter { done.contains($0.mode + ":" + $0.id) }
                    pending.removeAll { ended.contains($0.mode + ":" + $0.id) || done.contains($0.mode + ":" + $0.id) }
                    guard UIApplication.shared.applicationState == .background else { return }
                    for item in completed { notify(RippleTaskNotice(item, server: url)) }
                } catch { if Task.isCancelled { return } }
            }
        }
    }

    func stop() {
        job?.cancel()
        job = nil
        request = nil
        watches = []
        store = nil
        if token != .invalid {
            UIApplication.shared.endBackgroundTask(token)
            token = .invalid
        }
    }
}
