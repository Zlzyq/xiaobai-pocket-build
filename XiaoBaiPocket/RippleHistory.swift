import SwiftUI
import CryptoKit
import LocalAuthentication

// A read-only mirror. The authoritative message IDs, tools and signed URLs
// stay in the authenticated web scene. Only plain display lines reach disk.
final class RippleHistory: Sendable {
    static let shared = RippleHistory()
    private let io = DispatchQueue(label: "ripple.history", qos: .utility)
    private var files: FileManager { .default }
    private let limit = 300 * 1024 * 1024
    private let maxSingleSaveBytes = 16 * 1024 * 1024
    struct Line: Codable {
        let user: Bool
        let text: String
    }
    struct Book: Codable, Identifiable {
        let id: String
        let title: String
        let mode: String
        let pages: [String]
        let bytes: Int
        let updated: Date
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func root(_ server: URL) throws -> URL {
        let base = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base.appendingPathComponent("RippleHistory-v1").appendingPathComponent(digest(Data(server.absoluteString.utf8)))
    }

    private func index(_ folder: URL) -> Book? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("index.json")),
              let book = try? JSONDecoder().decode(Book.self, from: data),
              book.id == folder.lastPathComponent else { return nil }
        return book
    }

    private func books(_ root: URL) -> [Book] {
        let dirs = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { index($0) }.sorted { $0.updated > $1.updated }
    }

    private func save(_ folder: URL, mode: String, title: String, lines: [Line]) throws {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var pages: [String] = []
        var bytes = 0
        // Split from the start. Appending a turn rewrites only the last page.
        for start in stride(from: 0, to: lines.count, by: 50) {
            // JSONEncoder needs an Encodable array, not the ArraySlice returned by a range.
            let end = min(lines.count, start + 50)
            let page = Array(lines[start..<end])
            let data = try encoder.encode(page)
            let name = digest(data)
            let file = folder.appendingPathComponent(name)
            if !files.fileExists(atPath: file.path) {
                try data.write(to: file, options: [.atomic, .completeFileProtection])
            }
            pages.append(name)
            bytes += data.count
        }
        let book = Book(id: folder.lastPathComponent, title: title, mode: mode, pages: pages,
                        bytes: bytes, updated: Date())
        let manifest = try encoder.encode(book)
        try manifest.write(to: folder.appendingPathComponent("index.json"), options: [.atomic, .completeFileProtection])
        // Publish the manifest before reclaiming old pages, including after an interrupted save.
        let live = Set(pages + ["index.json"])
        for file in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where !live.contains(file.lastPathComponent) {
            try? files.removeItem(at: file)
        }
        let parent = folder.deletingLastPathComponent()
        var used = 0
        for row in books(parent) {
            // An evicted book must not consume the budget for smaller books.
            if (0...(limit - used)).contains(row.bytes) {
                used += row.bytes
            } else {
                try? files.removeItem(at: parent.appendingPathComponent(row.id))
            }
        }
    }

    private func read(_ folder: URL, book: Book, page: Int) -> [Line] {
        guard book.pages.indices.contains(page),
              let data = try? Data(contentsOf: folder.appendingPathComponent(book.pages[page])) else { return [] }
        return (try? JSONDecoder().decode([Line].self, from: data)) ?? []
    }

    // The caller already verifies the main frame and the exact server origin.
    func handle(_ packet: [String: Any], server: URL, reply: @escaping ([String: Any]) -> Void) {
        io.async { [self] in
            func replyEmpty() {
                let tag = packet["tag"] as? String ?? ""
                DispatchQueue.main.async { reply(["tag": tag, "lines": []]) }
            }
            guard let root = try? self.root(server), let op = packet["op"] as? String else { return replyEmpty() }
            if op == "clear" {
                if files.fileExists(atPath: root.path) { try? files.removeItem(at: root) }
                return
            }
            guard let mode = packet["mode"] as? String, ["life", "dsh"].contains(mode),
                  let id = packet["id"] as? String, !id.isEmpty else { return replyEmpty() }
            let folder = root.appendingPathComponent(digest(Data((mode + ":" + id).utf8)))
            switch op {
            case "save":
                guard let raw = packet["lines"] as? String, raw.utf8.count <= maxSingleSaveBytes,
                      let lines = try? JSONDecoder().decode([Line].self, from: Data(raw.utf8)), !lines.isEmpty else { return replyEmpty() }
                let title = String((packet["title"] as? String ?? "新对话").prefix(90))
                do { try save(folder, mode: mode, title: title, lines: lines) }
                catch { replyEmpty() }
            case "rename":
                // Reuse the existing pages, including those not currently loaded by WebKit.
                guard let book = index(folder), let title = packet["title"] as? String, !title.isEmpty else { return }
                let renamed = Book(id: book.id, title: String(title.prefix(90)), mode: book.mode,
                                   pages: book.pages, bytes: book.bytes, updated: book.updated)
                if let data = try? JSONEncoder().encode(renamed) {
                    try? data.write(to: folder.appendingPathComponent("index.json"), options: [.atomic, .completeFileProtection])
                }
            case "remove":
                try? files.removeItem(at: folder)
            case "open":
                guard let tag = packet["tag"] as? String, let book = index(folder) else { return replyEmpty() }
                var result = read(folder, book: book, page: book.pages.count - 1)
                if result.count < 50 {
                    result = read(folder, book: book, page: book.pages.count - 2) + result
                }
                let rows: [[String: Any]] = result.suffix(50).map { ["user": $0.user, "text": $0.text] }
                DispatchQueue.main.async { reply(["tag": tag, "lines": rows]) }
            default: replyEmpty()
            }
        }
    }

    func list(_ server: URL) async -> [Book] {
        await withCheckedContinuation { continuation in
            io.async { [self] in
                let result = (try? books(root(server))) ?? []
                continuation.resume(returning: result)
            }
        }
    }

    func lines(_ server: URL, _ book: Book, page: Int) async -> [Line] {
        await withCheckedContinuation { continuation in
            io.async { [self] in
                let result = (try? read(root(server).appendingPathComponent(book.id), book: book, page: page)) ?? []
                continuation.resume(returning: result)
            }
        }
    }
}

// A cold offline launch cannot authenticate with the PC. Require device
// authentication before disclosing even the titles. There is no send action.
struct RippleOfflineHistory: View {
    let server: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var books: [RippleHistory.Book]?
    @State private var hint = "正在验证身份…"
    @State private var authFailed = false
    @State private var authAttempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let books {
                    if books.isEmpty {
                        RippleEmptyState("暂无缓存对话", systemImage: "books.vertical", description: "离线打开时可在这里只读查看已缓存的记录。")
                    } else {
                        List(books) { book in
                            NavigationLink {
                                OfflinePages(server: server, book: book)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: book.title).lineLimit(2)
                                    Text(book.mode == "dsh" ? "电脑" : "生活").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else if authFailed {
                    VStack(spacing: 12) {
                        RippleEmptyState("未能验证身份", systemImage: "lock.fill", description: hint)
                        Button("重试") {
                            authFailed = false
                            hint = "正在验证身份…"
                            authAttempt += 1
                        }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                    }
                } else {
                    ProgressView(hint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("本机记录 · 只读")
            .toolbar { Button("关闭") { dismiss() } }
        }.privacySensitive()
        .onValueChange(of: phase) { if $0 == .background { books = nil; dismiss() } }
        .task(id: authAttempt) {
            let context = LAContext()
            var policyError: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
                hint = "当前设备未设置锁屏密码或生物识别，无法解锁本机记录。"
                authFailed = true
                return
            }
            do {
                if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "查看此手机缓存的聊天记录") {
                    guard !Task.isCancelled else { return }
                    books = await RippleHistory.shared.list(server)
                } else {
                    hint = "验证未通过，请重试。"
                    authFailed = true
                }
            } catch {
                guard !Task.isCancelled else { return }
                hint = "未能验证身份，请解锁设备后重试。"
                authFailed = true
            }
        }
    }
}

private struct OfflinePages: View {
    let server: URL
    let book: RippleHistory.Book
    @State private var page: Int?
    @State private var lines: [RippleHistory.Line] = []
    @State private var loadedPage: Int?
    private struct Selection: Identifiable {
        let id = UUID()
        let text: String
    }
    @State private var selection: Selection?
    private var current: Int {
        guard !book.pages.isEmpty else { return 0 }
        return max(0, min(book.pages.count - 1, page ?? (book.pages.count - 1)))
    }

    var body: some View {
        VStack {
            HStack {
                Button("更早") { page = max(0, current - 1) }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(current <= 0)
                Spacer()
                Text(book.pages.isEmpty ? "0 / 0" : "\(current + 1) / \(book.pages.count)").monospacedDigit()
                    .accessibilityLabel(book.pages.isEmpty ? "暂无页面" : "第 \(current + 1) 页，共 \(book.pages.count) 页")
                Spacer()
                Button("较新") { page = min(max(0, book.pages.count - 1), current + 1) }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(book.pages.isEmpty || current + 1 >= book.pages.count)
            }.padding(.horizontal)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if loadedPage != current { ProgressView("正在读取…").frame(maxWidth: .infinity) }
                    // Lazy cells can outlive the page that created them.
                    ForEach(Array((loadedPage == current ? lines : []).enumerated()), id: \.offset) { _, line in
                        let text = line.text
                        Text(verbatim: text)
                            .padding(10).background(line.user ? Color.accentColor.opacity(0.12) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .frame(maxWidth: .infinity, alignment: line.user ? .trailing : .leading)
                            .accessibilityLabel((line.user ? "我：" : "助手：") + text)
                            .contextMenu {
                                MessageTextCommands(text: text) { selection = Selection(text: text) }
                            }
                    }
                }.padding()
            }
            .rippleScrollEdge()
            .id(current)
        }.navigationTitle(book.title).navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selection) { MessageSelectionSheet(text: $0.text) }
        .task(id: current) {
            let requested = current
            let batch = await RippleHistory.shared.lines(server, book, page: requested)
            if !Task.isCancelled && requested == current { lines = batch; loadedPage = requested }
        }
    }
}
