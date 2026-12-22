import SwiftUI
import UIKit
import Combine
import ImageIO

struct RippleOption: Decodable, Identifiable, Equatable {
    let id, title: String
    var detail, note, group, remove: String?
    var selected, disabled, active, follow, unavailable: Bool?
    var family, source: String?
}

struct RippleLine: Decodable, Identifiable, Equatable {
    let id, text, files, progress: String
    let user, live, pending, detail: Bool
    let buttons: [RippleOption]
    // Display links contain only row-local IDs. Keep the original Markdown for copying.
    var displayText: String?
    var museKind, museStatus, museProgress, museTitle: String?
    var activity: RippleActivity?
    var media, documents: [RippleOption]?
    var usage: RippleUsage?
}

struct RippleMeta: Decodable {
    let mode, title, greeting, subtitle, context, accent: String
    let ready, busy, streaming, earlier, approval: Bool
    let panel, panelTitle, toast, banner, queued, wait: String
    let undo, retry, recording, cancel: Bool
    let editing, saving, following, voiceReady, voiceSend, finishing, photo: Bool?
    let preset, current, future, model, level, picker, info: String?
    let ideas: [String]
    var preview, loadingHistory, historyOffline: Bool?
    var running, completed: Int?
    var recentAccess: String?
    var albumBatch: Bool?
    var albumCrop: Bool?
    var watches: [RippleWatch]?
    var taskLinks: Bool?
    // Older servers omit enabledModes and continue to offer all three modes.
    static let allModes = ["dsh", "life", "muse"]
    static let displayKey = "RippleCachedAppearance"
    static let modesKey = "RippleEnabledModes"
    var enabledModes: [String]?
    var modes: [String] { enabledModes ?? Self.allModes }
    var desktop: Bool { mode == "dsh" }
    var tint: Color {
        switch accent {
        case "mist": return Color(red: 0.37, green: 0.53, blue: 0.92)
        case "daiqing": return .cyan
        case "dusk": return .purple
        case "turquoise": return .teal
        case "amber": return .orange
        default: return .primary
        }
    }
}

struct RippleWatch: Decodable, Equatable {
    let mode, id, run: String
    var receipt, title: String?
}

struct RippleArchiveResult: Decodable {
    let ticket, error: String
    let restored: Bool
    let items: [RippleOption]
}

private struct RipplePatch: Decodable {
    let archive: RippleArchiveResult?
    let token: String
    let generation: Int
    let meta: RippleMeta?
    let order: [String]?
    let lines: [RippleLine]?
    let sessions, options, models, presets, attachments: [RippleOption]?
    let services, album, memory, recent: [RippleOption]?
    let thumbnail, profile, attachmentThumb, attachmentPreview: [String]?
    let messageThumb, messagePreview, wallpaperFull: [String]?
    let prefs: [String: String]?
    let focus: String?
}

// Keep input, selection and undo history outside the SwiftUI update cycle.
@MainActor final class RippleEditorFocus: ObservableObject {
    @Published var active = false
}

@MainActor final class RippleInput: ObservableObject {
    let field = RippleComposer()
    @Published var height: CGFloat = 44
    @Published var hasText = false
    let focus = RippleEditorFocus()

    init() {
        field.focusChanged = { [weak self] value in self?.focus.active = value }
    }
    private var pending: [String: Any]?

    func receive(_ packet: [String: Any]) {
        pending = field.window == nil ? packet : nil
        apply(packet)
    }

    private func apply(_ packet: [String: Any]) {
        field.apply(packet, in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        let filled = field.hasContent
        if filled != hasText { hasText = filled }
    }

    func attach() {
        guard let packet = pending else { return }
        pending = nil
        apply(packet)
    }

    func reset() {
        field.reset()
        pending = nil
        height = 44
        hasText = false
    }
}

// Meter updates redraw only the waveform, never the transcript or the editor.
@MainActor final class RippleMeter: ObservableObject {
    @Published var level: Double = 0
    @Published var transcript = ""
    var captureID = ""
}

// One tap owns the entire operation, including the WebKit and cookie lookups.
// A late completion cannot present a file after cancellation or a chat change.
@MainActor final class RippleDocumentLoad: ObservableObject {
    @Published private(set) var active: String?
    @Published private(set) var failure: (id: String, message: String, share: Bool)?
    private(set) var ticket: String?
    private(set) var shareOnly = false
    private var task: URLSessionDownloadTask?
    private var deadline: Task<Void, Never>?

    func begin(_ id: String, share: Bool = false) -> String? {
        guard active != id else { return nil }
        cancel()
        let request = UUID().uuidString
        shareOnly = share
        ticket = request
        active = id
        // Only bound the wait for the bridge. URLSession handles the download.
        deadline = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled { self?.finish(request, error: "响应超时，点按重试") }
        }
        return request
    }

    func start(_ download: URLSessionDownloadTask, for request: String) -> Bool {
        guard ticket == request, task == nil else { return false }
        deadline?.cancel()
        deadline = nil
        task = download
        return true
    }

    func finish(_ request: String, error: String? = nil) {
        guard ticket == request, let id = active else { return }
        task = nil
        let share = shareOnly
        cancel()
        if let error { failure = (id, error, share) }
    }

    func cancel() {
        ticket = nil
        shareOnly = false
        deadline?.cancel()
        deadline = nil
        task?.cancel()
        task = nil
        if active != nil { active = nil }
        if failure != nil { failure = nil }
    }
}

struct RippleCropPayload: Identifiable {
    let id: String
    let image: UIImage
}

@MainActor final class RippleScene: ObservableObject {
    var local = false
    var launchTiming = ""
    func setLocalPhoto(_ image: UIImage, id: String) {
        attachmentImages[id] = image
        if local { messageImages[id] = image }
    }
    private var imageOrder: [String] = []
    private(set) var messageImages: [String: UIImage] = [:]
    private(set) var missingImages = Set<String>()
    private var mediaIDs = Set<String>()
    private var previewID: String?
    func enlarge(_ item: RippleOption) {
        previewID = item.id
        if !local { send("previewAttachment", item.id) }
    }
    let input = RippleInput()
    let meter = RippleMeter()
    let document = RippleDocumentLoad()

    func openDocument(line: String, item: RippleOption, share: Bool = false) {
        guard !token.isEmpty, item.disabled != true,
              let request = document.begin(item.id, share: share) else { return }
        output?(["token":token, "generation":generation, "action":"document",
                 "value":line, "extra":item.id, "requestID":request])
    }
    init() {
        input.field.voice = { [weak self] phase, delta in
            self?.send("voice", phase, delta)
        }
    }
    private static let decoder = JSONDecoder()
    private var token = ""
    private var lookup: [String: RippleLine] = [:]
    private var positions: [String: Int] = [:]
    private(set) var generation = 0
    @Published private(set) var meta: RippleMeta?
    private(set) var lines: [RippleLine] = []

    // Older servers appended a status label to the cache as a fake reply.
    // Never strip matching text from a real message in the current protocol.
    private var legacyHistoryHint: String? {
        guard meta?.preview == true, meta?.historyOffline == nil,
              let tail = lines.last, !tail.user else { return nil }
        return tail.text
    }

    var transcriptLines: [RippleLine] {
        guard let hint = legacyHistoryHint,
              hint == "本机预览 · 正在同步" || hint == "本机记录 · 电脑暂时离线" else { return lines }
        return Array(lines.dropLast())
    }

    var historyOffline: Bool {
        meta?.historyOffline ?? (legacyHistoryHint == "本机记录 · 电脑暂时离线")
    }

    private(set) var sessions: [RippleOption] = []
    private(set) var archive: RippleArchiveResult?
    private(set) var options: [RippleOption] = []
    private(set) var models: [RippleOption] = []
    private(set) var presets: [RippleOption] = []
    private(set) var attachments: [RippleOption] = []
    private(set) var attachmentImages: [String: UIImage] = [:]
    private(set) var attachmentPreview: (id: String, image: UIImage)?
    private(set) var prefs: [String: String] = [:]
    private(set) var services: [RippleOption] = []
    private(set) var memory: [RippleOption] = []
    private(set) var recent: [RippleOption] = []
    private(set) var recentImages: [String: UIImage] = [:]
    private(set) var album: [RippleOption] = []
    private(set) var profile: [String] = []
    private(set) var thumbs: [String: UIImage] = [:]
    private var thumbOrder: [String] = []
    @Published private(set) var cropPhoto: RippleCropPayload?
    func clearCropPhoto() { cropPhoto = nil }
    var transfer: (([String: Any]) async -> Bool)?

    // Bind imports to the chat that opened the picker. Do not silently
    // deliver late attachment reads to another conversation.
    func asset(_ value: String, data: Data, owner: Int) async -> Bool {
        guard generation == owner, !token.isEmpty, let transfer else { return false }
        let source = token
        let encoded = await Task.detached(priority: .userInitiated) { data.base64EncodedString() }.value
        guard generation == owner, token == source else { return false }
        return await transfer(["token":source, "generation":owner, "action":"asset",
                              "value":value, "extra":encoded])
    }
    private(set) var focus: String?
    @Published private(set) var revision = 0
    var output: (([String: Any]) -> Void)?

    func send(_ action: String, _ value: String = "", _ extra: String = "") {
        guard !token.isEmpty else { return }
        output?(["token":token, "generation":generation, "action":action, "value":value, "extra":extra])
    }

    func closePhoto() {
        previewID = nil
        attachmentPreview = nil
    }

    // Compressed byte counts alone don't bound the decoded bitmap size.
    // ImageIO applies orientation while decoding only the needed resolution.
    nonisolated static func displayImage(_ data: Data, maxPixel: Int) -> UIImage? {
        let settings = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, settings) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: bitmap)
    }

    func trimPreviews() {
        // Preserve the current photo and the most recently displayed thumbnails.
        // Older history rows request a fresh thumbnail on their next appearance.
        let keep = Set(imageOrder.suffix(6)).union([previewID].compactMap { $0 })
        imageOrder.removeAll { !keep.contains($0) }
        messageImages = messageImages.filter { keep.contains($0.key) }
        thumbs.removeAll()
        thumbOrder.removeAll()
    }

    func consume(_ payload: String) -> Bool {
        guard let patch = try? Self.decoder.decode(RipplePatch.self, from: Data(payload.utf8)) else {
            return false
        }
        let changed = token != patch.token || generation != patch.generation
        // A delayed thumbnail or archive response can outlive its conversation.
        // It must not tear down the newer scene or trigger the fallback UI.
        if token == patch.token && patch.generation < generation { return true }
        if changed && (patch.meta == nil || patch.order == nil) {
            return patch.meta == nil && patch.order == nil && patch.lines == nil
        }

        // Validate the entire order before changing any published state. A failed
        // compactMap used to leave old positions indexing a shorter array.
        if let order = patch.order {
            var next = changed ? [:] : lookup
            for line in patch.lines ?? [] { next[line.id] = line }
            var indexes: [String: Int] = [:]
            var rows: [RippleLine] = []
            rows.reserveCapacity(order.count)
            for id in order {
                guard !id.isEmpty, indexes[id] == nil, let line = next[id] else { return false }
                indexes[id] = rows.count
                rows.append(line)
            }
            lookup = next.count == rows.count ? next : next.filter { indexes[$0.key] != nil }
            positions = indexes
            lines = rows
        } else if let updates = patch.lines {
            for line in updates {
                guard let index = positions[line.id], lines.indices.contains(index),
                      lines[index].id == line.id else { return false }
            }
        }
        if changed {
            document.cancel()
            mediaIDs.removeAll()
            imageOrder.removeAll()
            messageImages.removeAll()
            missingImages.removeAll()
            closePhoto()
        }
        // Publishing the metadata or revision already invalidates observers.
        if patch.meta == nil && patch.order == nil && patch.lines == nil && patch.focus == nil { objectWillChange.send() }
        generation = patch.generation
        token = patch.token
        if let next = patch.meta { meta = next }
        var mediaChanged = patch.order != nil
        if patch.order == nil, let updates = patch.lines {
            for line in updates {
                guard let i = positions[line.id] else { continue }
                if lines[i].media != line.media { mediaChanged = true }
                lines[i] = line
                lookup[line.id] = line
            }
        }
        if mediaChanged {
            let nextIDs = Set(lines.flatMap { ($0.media ?? []).map(\.id) })
            if mediaIDs != nextIDs {
                imageOrder.removeAll { !nextIDs.contains($0) }
                messageImages = messageImages.filter { nextIDs.contains($0.key) }
                missingImages.formIntersection(nextIDs)
                mediaIDs = nextIDs
            }
        }
        focus = patch.focus
        if patch.order != nil || patch.lines != nil || focus != nil { revision += 1 }
        if changed { archive = nil }
        if let result = patch.archive { archive = result }
        if let rows = patch.sessions { sessions = rows }
        if let rows = patch.options { options = rows }
        if let rows = patch.models { models = rows }
        if let rows = patch.presets { presets = rows }
        if let rows = patch.attachments {
            attachments = rows
            let kept = Set(rows.map(\.id))
            attachmentImages = attachmentImages.filter { kept.contains($0.key) }
            if let preview = attachmentPreview, !kept.contains(preview.id), !mediaIDs.contains(preview.id) { closePhoto() }
        }
        if let pair = patch.messageThumb ?? patch.messagePreview, pair.count == 2, mediaIDs.contains(pair[0]) {
            let large = patch.messagePreview != nil
            if !large {
                if pair[1].utf8.count <= 200_000,
                   let data = Data(base64Encoded: pair[1]), let image = Self.displayImage(data, maxPixel: 560) {
                    messageImages[pair[0]] = image
                    missingImages.remove(pair[0])
                    // A long photo history should not pin every decoded bitmap.
                    imageOrder.removeAll { $0 == pair[0] }
                    imageOrder.append(pair[0])
                    if imageOrder.count > 32 { messageImages.removeValue(forKey: imageOrder.removeFirst()) }
                } else {
                    missingImages.insert(pair[0])
                }
            } else if previewID == pair[0], pair[1].utf8.count <= 6_000_000 {
                // Decode full-size previews off the main thread to avoid tap hitches.
                let encoded = pair[1]
                let targetID = pair[0]
                let ownerToken = token
                let ownerGen = generation
                Task.detached(priority: .userInitiated) { [weak self] in
                    guard let data = Data(base64Encoded: encoded),
                          let image = Self.displayImage(data, maxPixel: 1800) else { return }
                    await MainActor.run {
                        guard let self, self.token == ownerToken, self.generation == ownerGen,
                              self.previewID == targetID else { return }
                        self.attachmentPreview = (targetID, image)
                        self.objectWillChange.send()
                    }
                }
            }
        }
        if let pair = patch.attachmentThumb ?? patch.attachmentPreview, pair.count == 2,
           attachments.contains(where: { $0.id == pair[0] && $0.source == "image" }),
           patch.attachmentThumb != nil || previewID == pair[0],
           pair[1].utf8.count <= (patch.attachmentThumb == nil ? 6_000_000 : 160_000) {
            if patch.attachmentThumb != nil {
                if let data = Data(base64Encoded: pair[1]), let image = Self.displayImage(data, maxPixel: 224) {
                    attachmentImages[pair[0]] = image
                }
            } else {
                let encoded = pair[1]
                let targetID = pair[0]
                let ownerToken = token
                let ownerGen = generation
                Task.detached(priority: .userInitiated) { [weak self] in
                    guard let data = Data(base64Encoded: encoded),
                          let image = Self.displayImage(data, maxPixel: 1800) else { return }
                    await MainActor.run {
                        guard let self, self.token == ownerToken, self.generation == ownerGen,
                              self.previewID == targetID else { return }
                        self.attachmentPreview = (targetID, image)
                        self.objectWillChange.send()
                    }
                }
            }
        }
        if let values = patch.prefs {
            prefs = values
            // Keep only display choices for the bundled pre-login screen.
            if !local {
                let display = values.filter { ["mode", "accent", "notify", "launch", "skin"].contains($0.key) }
                let defaults = UserDefaults.standard
                if defaults.dictionary(forKey: RippleMeta.displayKey) as? [String: String] != display {
                    defaults.set(display, forKey: RippleMeta.displayKey)
                }
            }
        }
        if let rows = patch.services { services = rows }
        if let rows = patch.album {
            album = rows
            let kept = Set(rows.map(\.id))
            thumbs = thumbs.filter { kept.contains($0.key) }
            thumbOrder.removeAll { !kept.contains($0) }
        }
        if let pair = patch.thumbnail, pair.count == 2, pair[1].utf8.count <= 200_000,
           album.contains(where: { $0.id == pair[0] }), let data = Data(base64Encoded: pair[1]),
           data.count <= 150_000, let image = Self.displayImage(data, maxPixel: 320) {
            thumbs[pair[0]] = image
            thumbOrder.removeAll { $0 == pair[0] }
            thumbOrder.append(pair[0])
            if thumbOrder.count > 40 {
                thumbs.removeValue(forKey: thumbOrder.removeFirst())
            }
        }
        if let pair = patch.wallpaperFull, pair.count == 2, pair[1].utf8.count <= 10_000_000,
           album.contains(where: { $0.id == pair[0] }) {
            let id = pair[0]
            let encoded = pair[1]
            let ownerToken = token
            let ownerGen = generation
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let data = Data(base64Encoded: encoded),
                      let image = Self.displayImage(data, maxPixel: 2400) else { return }
                await MainActor.run {
                    guard let self, self.token == ownerToken, self.generation == ownerGen else { return }
                    self.cropPhoto = RippleCropPayload(id: id, image: image)
                }
            }
        }
        if let rows = patch.recent {
            recent = rows
            recentImages = [:]
            for row in rows.prefix(3) {
                if let value = row.detail, value.utf8.count <= 160_000,
                   let data = Data(base64Encoded: value), let photo = Self.displayImage(data, maxPixel: 240) {
                    recentImages[row.id] = photo
                }
            }
        }
        if let rows = patch.memory { memory = rows }
        if let values = patch.profile { profile = values }
        return true
    }

    func reset() {
        token = ""
        document.cancel()
        meta = nil
        lookup.removeAll()
        positions.removeAll()
        lines.removeAll()
        sessions = []
        archive = nil
        options = []
        models = []
        presets = []
        attachments = []
        attachmentImages = [:]
        missingImages.removeAll()
        mediaIDs.removeAll()
        imageOrder.removeAll()
        messageImages.removeAll()
        closePhoto()
        prefs = [:]
        services = []
        memory = []
        recent = []
        recentImages = [:]
        profile = []
        album = []
        thumbs = [:]
        thumbOrder.removeAll()
        cropPhoto = nil
        focus = nil
        input.reset()
    }
}
