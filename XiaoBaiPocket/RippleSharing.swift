import Foundation
import UIKit
import WebKit
import QuickLook

/// Page, script bridge and downloads all use the same server boundary.
enum RippleOrigin {
    private static func port(_ scheme: String, _ value: Int?) -> Int {
        value ?? (scheme == "https" ? 443 : 80)
    }

    static func matches(_ candidate: URL?, _ configured: URL?) -> Bool {
        guard let page = candidate, let server = configured,
              let scheme = page.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = page.host?.lowercased(), !host.isEmpty,
              page.user == nil, page.password == nil,
              server.user == nil, server.password == nil else { return false }
        return scheme == server.scheme?.lowercased() && host == server.host?.lowercased() &&
            port(scheme, page.port) == port(scheme, server.port)
    }

    @MainActor static func matches(_ origin: WKSecurityOrigin, _ configured: URL?) -> Bool {
        guard let server = configured, let scheme = server.scheme?.lowercased() else { return false }
        let originPort = origin.port == 0 ? nil : origin.port
        return origin.protocol.lowercased() == scheme &&
            origin.host.lowercased() == server.host?.lowercased() &&
            port(scheme, originPort) == port(scheme, server.port)
    }

    // Allow HTTPS everywhere and private/LAN HTTP matching NSAllowsLocalNetworking.
    static func allowsBackgroundEndpoint(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        guard scheme == "http" else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        if parts[0] == 100 && (64...127).contains(parts[1]) { return true } // Tailscale / CGNAT
        return false
    }
}

// Own only a single downloaded file for the lifetime of Quick Look.
final class RippleDocument: NSObject, QLPreviewControllerDataSource {
    let file: URL
    init(file: URL) { self.file = file }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        file as NSURL
    }
    deinit { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
}

private final class DocumentPreview: QLPreviewController {
    var document: RippleDocument?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.isOpaque = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.backgroundColor = .systemBackground
        view.isOpaque = true
    }
}

extension WebViewController {
    func shareLocalFile(_ url: URL, filename: String, deviceToken: String?,
                        load: RippleDocumentLoad? = nil, ticket: String? = nil) {
        guard url.scheme?.lowercased() == "https", RippleOrigin.matches(url, webView.url) else {
            if let ticket { load?.finish(ticket, error: "连接已切换，点按重试") }
            return
        }
        let clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0"
        let leaf = (filename as NSString).lastPathComponent
        let name = ["", ".", "..", "/"].contains(leaf) ? "file" : leaf
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, load?.ticket == ticket, RippleOrigin.matches(url, self.webView.url) else { return }
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("Ripple-iOS/\(clientVersion)", forHTTPHeaderField: "X-Pocket-Client")
            if let token = deviceToken {
                request.setValue(token, forHTTPHeaderField: "X-Pocket-Device-Token")
            }
            let allowed = cookies.filter {
                let host = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                return ["pa_session", "pa_device"].contains($0.name) &&
                    host == url.host?.lowercased() && $0.path == "/" &&
                    (!$0.isSecure || url.scheme?.lowercased() == "https")
            }
            for (key, value) in HTTPCookie.requestHeaderFields(with: allowed) {
                request.setValue(value, forHTTPHeaderField: key)
            }
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            let session = URLSession(configuration: config, delegate: DirectDownload(), delegateQueue: nil)
            let download = session.downloadTask(with: request) { [weak self] temp, response, error in
                let files = FileManager.default
                // Per-share directory prevents overlapping downloads from replacing each other.
                let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let file = folder.appendingPathComponent(name)
                do {
                    guard error == nil, let temp, let reply = response as? HTTPURLResponse,
                          (200..<300).contains(reply.statusCode), RippleOrigin.matches(reply.url, url)
                    else { throw URLError(.badServerResponse) }
                    let actualSize = Int64((try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    let needed = max(actualSize, reply.expectedContentLength > 0 ? reply.expectedContentLength : 0)
                    let margin: Int64 = 16 * 1024 * 1024
                    if let available = try? files.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
                       available < margin || available - margin < needed {
                        throw URLError(.cannotCreateFile)
                    }
                    try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
                    try files.moveItem(at: temp, to: file)
                    try? files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
                } catch {
                    try? files.removeItem(at: folder)
                    DispatchQueue.main.async {
                        if let ticket {
                            let reason: String
                            switch (response as? HTTPURLResponse)?.statusCode {
                            case 401: reason = "登录已过期，请重新登录"
                            case 403: reason = "文件授权失效，请重新打开会话"
                            case 404: reason = "电脑上找不到原文件"
                            case 413: reason = "文件超过 60 MB"
                            default: reason = "打开失败，点按重试"
                            }
                            load?.finish(ticket, error: reason)
                        } else if let self, RippleOrigin.matches(url, self.webView.url) {
                            self.webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('pocket-share-error'));")
                        }
                    }
                    return
                }
                DispatchQueue.main.async {
                    guard let self, load?.ticket == ticket, RippleOrigin.matches(url, self.webView.url),
                          let presenter = self.topPresenter,
                          UIApplication.shared.applicationState == .active else {
                        try? files.removeItem(at: folder)
                        if let ticket { load?.finish(ticket, error: "预览已中断，点按重试") }
                        return
                    }
                    let shareOnly = load?.shareOnly == true
                    if let ticket { load?.finish(ticket) }
                    if ticket != nil && !shareOnly && QLPreviewController.canPreview(file as NSURL) {
                        self.view.endEditing(true)
                        presenter.view.endEditing(true)
                        let sheet = DocumentPreview()
                        sheet.document = RippleDocument(file: file)
                        sheet.dataSource = sheet.document
                        sheet.modalPresentationStyle = .fullScreen
                        sheet.overrideUserInterfaceStyle = self.overrideUserInterfaceStyle
                        sheet.view.backgroundColor = .systemBackground
                        presenter.present(sheet, animated: true)
                        return
                    }
                    let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                    sheet.completionWithItemsHandler = { _, _, _, _ in try? files.removeItem(at: folder) }
                    sheet.popoverPresentationController?.sourceView = presenter.view
                    let safe = presenter.view.safeAreaLayoutGuide.layoutFrame
                    sheet.popoverPresentationController?.sourceRect = CGRect(
                        x: safe.midX, y: max(safe.minY + 1, safe.maxY - 24), width: 1, height: 1)
                    sheet.popoverPresentationController?.permittedArrowDirections = [.down]
                    presenter.present(sheet, animated: true)
                }
            }
            if let ticket, load?.start(download, for: ticket) != true {
                session.invalidateAndCancel()
                return
            }
            download.resume()
            session.finishTasksAndInvalidate()
        }
    }
}
