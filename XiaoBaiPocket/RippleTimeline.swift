import SwiftUI
import UIKit

// Measure the actual end and the latest answer's text independently. Tool
// steps above the answer can change height even after the text has arrived.
struct TimelineMarker: UIViewRepresentable {
    let follow: TimelineFollow
    var replyID: String? = nil

    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        view.follow = follow
        view.replyID = replyID
        return view
    }

    func updateUIView(_ view: Marker, context: Context) {
        view.follow = follow
        view.replyID = replyID
        if view.window != nil { view.report() }
    }

    final class Marker: UIView {
        weak var follow: TimelineFollow?
        var replyID: String?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { report() }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }
        func report() {
            if replyID != nil { follow?.replyMarker = self }
            else { follow?.endMarker = self }
            follow?.probe?.schedule()
        }
    }
}

private struct TimelineViewport: UIViewRepresentable {
    let follow: TimelineFollow
    let liveID: String?
    let revealEnd: () -> Void
    let onBlankTap: () -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.follow = follow
        follow.track(liveID)
        follow.probe = view
        view.revealEnd = revealEnd
        view.onBlankTap = onBlankTap
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        view.follow = follow
        follow.track(liveID)
        follow.probe = view
        view.revealEnd = revealEnd
        view.onBlankTap = onBlankTap
        view.schedule()
    }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        weak var follow: TimelineFollow?
        var revealEnd: (() -> Void)?
        var onBlankTap: (() -> Void)?
        private weak var scroll: UIScrollView?
        private weak var blankTap: UITapGestureRecognizer?
        private var observations: [NSKeyValueObservation] = []
        private var pending = false
        private var settling = false
        private var seekingEnd = false
        private var hadMarker = false
        private var verifyAlignment = false
        private var reading: (id: String, frame: CGRect, y: CGFloat)?

        func clearReading() { reading = nil }

        // Use the scroll view's own pan so slow drags and cancellations share
        // the same lifecycle as inertia and interactive keyboard dismissal.
        @objc private func panChanged(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                let delta = gesture.translation(in: window)
                if abs(delta.y) > abs(delta.x), let follow, follow.canScroll || follow.liveID != nil {
                    follow.drag(delta.y)
                }
            case .ended, .failed, .cancelled:
                follow?.release()
                schedule()
                settle()
            default: break
            }
        }

        private func settle() {
            guard !settling else { return }
            settling = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                guard let self else { return }
                self.settling = false
                guard let view = self.scroll, self.window != nil else { return }
                self.measure()
                if view.isDecelerating || view.isDragging || view.isTracking { self.settle() }
                else { self.follow?.finishGesture() }
            }
        }

        private func detachScroll() {
            if let tap = blankTap {
                tap.delegate = nil
                scroll?.removeGestureRecognizer(tap)
                blankTap = nil
            }
            scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
            seekingEnd = false
            hadMarker = false
            verifyAlignment = false
            reading = nil
            follow?.finishGesture()
            observations.removeAll()
            scroll = nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detachScroll()
            if window != nil { schedule() }
        }

        deinit {
            if let tap = blankTap { scroll?.removeGestureRecognizer(tap) }
        }

        @objc private func handleBlankTap(_ sender: UITapGestureRecognizer) {
            guard sender.state == .ended else { return }
            onBlankTap?()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if touch.view is UIControl { return false }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            schedule()
        }

        func schedule() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                self.measure()
            }
        }

        private func measure() {
            guard window != nil, let follow else { return }
            if scroll == nil {
                var parent = superview
                while let view = parent, !(view is UIScrollView) { parent = view.superview }
                guard let viewport = parent as? UIScrollView else { return }
                scroll = viewport
                // Tap anywhere on the scroll view (including empty space below short chats)
                // to dismiss the keyboard and attachment tray without blocking buttons or links.
                let tap = UITapGestureRecognizer(target: self, action: #selector(handleBlankTap(_:)))
                tap.cancelsTouchesInView = false
                tap.delaysTouchesBegan = false
                tap.delaysTouchesEnded = false
                tap.delegate = self
                viewport.addGestureRecognizer(tap)
                blankTap = tap
                viewport.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
                observations = [
                    viewport.observe(\.contentSize) { [weak self] _, _ in self?.schedule() },
                    viewport.observe(\.contentInset) { [weak self] _, _ in self?.schedule() },
                    viewport.observe(\.bounds) { [weak self] _, _ in self?.schedule() }
                ]
            }
            guard let scroll else { return }
            let top = scroll.adjustedContentInset.top
            let visible = scroll.bounds.height - top - scroll.adjustedContentInset.bottom
            guard visible > 1, scroll.contentSize.height > 0 else { return }
            let marker = follow.endMarker
            let mounted = marker?.window != nil && marker?.isDescendant(of: scroll) == true &&
                (marker?.bounds.height ?? 0) > 0
            var content = CGRect(origin: CGPoint(x: 0, y: -(scroll.contentOffset.y + top)), size: scroll.contentSize)
            if mounted, let marker {
                content.size.height = marker.convert(marker.bounds, to: scroll).maxY
            }
            let changed = follow.needsAnchor(frame: content, viewport: visible, measuredEnd: mounted)
            let mountedNow = mounted && !hadMarker
            hadMarker = mounted
            if mounted { seekingEnd = false }
            let interacting = scroll.isTracking || scroll.isDragging || scroll.isDecelerating || follow.dragging
            let previous = reading
            reading = nil
            if !interacting, let body = follow.replyMarker, let id = body.replyID,
               body.window != nil, body.isDescendant(of: scroll), body.bounds.height > 0 {
                let frame = body.convert(body.bounds, to: scroll)
                let y = frame.minY + content.minY
                // Once the opening is readable, let the rest grow below it.
                // Never push an already-visible heading up to the navigation bar.
                if let advance = follow.firstPageAdvance(id: id, y: y, height: frame.height, measuredEnd: mounted) {
                    follow.pause()
                    if advance > 1 {
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + advance), animated: false)
                        schedule()
                    }
                } else if !follow.pinned, let previous, previous.id == id, previous.frame != frame {
                    // Preserve the location of the text, not an absolute list
                    // offset. UIKit may have compensated some or all of the shift.
                    let shift = y - previous.y
                    let limit = max(0, scroll.contentSize.height - visible)
                    let target = min(limit, max(0, scroll.contentOffset.y + top + shift)) - top
                    if abs(target - scroll.contentOffset.y) > 1 {
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
                        schedule()
                    }
                }
                let current = frame.minY - scroll.contentOffset.y - top
                if !follow.pinned, current <= visible / 2, current + frame.height > 0 {
                    reading = (id, frame, current)
                }
            }
            guard follow.pinned else {
                verifyAlignment = false
                seekingEnd = false
                return
            }
            if interacting {
                if changed || mountedNow { verifyAlignment = true; settle() }
                return
            }
            guard mounted else {
                // Ask SwiftUI to materialize a distant row by ID. Never use
                // the lazy stack's provisional contentSize as an offset.
                guard !seekingEnd, follow.canScroll else { return }
                seekingEnd = true
                revealEnd?()
                schedule()
                return
            }
            let verifying = verifyAlignment
            verifyAlignment = false
            guard (changed || mountedNow || verifying), abs(follow.gap) > 1 else { return }
            let target = CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + follow.gap)
            scroll.setContentOffset(target, animated: false)
            // Re-read both the committed offset and marker after layout. Allow
            // one retry if UIKit clamped the first correction during an insert.
            verifyAlignment = !verifying
            schedule()
        }
    }
}

// Only publish changes to the anchor and return button. Geometry can
// change on every scroll frame without invalidating the message list.
final class TimelineFollow: ObservableObject {
    fileprivate weak var endMarker: UIView?
    fileprivate weak var replyMarker: TimelineMarker.Marker?
    fileprivate weak var probe: TimelineViewport.Probe?
    private(set) var liveID: String?
    private var finishingID: String?

    func track(_ id: String?) {
        guard id != liveID else { return }
        // The last packet may contain both the bulk of the text and "done".
        finishingID = id == nil ? liveID : nil
        if id != nil { explicitFollow = false }
        liveID = id
    }
    private var explicitFollow = false
    @Published private(set) var showReturn = false
    @Published private(set) var pinned = true
    private(set) var dragging = false
    private(set) var gap: CGFloat = 0
    private var towardEnd: CGFloat = 0
    private var previous: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0
    private var viewportHeight: CGFloat = 0
    var canScroll: Bool { contentHeight > viewportHeight && viewportHeight > 0 }

    func firstPageAdvance(id: String, y: CGFloat, height: CGFloat, measuredEnd: Bool) -> CGFloat? {
        guard pinned, !explicitFollow, id == liveID || id == finishingID, viewportHeight > 0 else { return nil }
        // Leave up to one quarter of the screen for the prompt. The rest
        // is a stable reading area even if the lazy end isn't mounted yet.
        let advance = max(0, y - viewportHeight / 4)
        let overflow = y + height - viewportHeight
        guard overflow > advance + 1, !measuredEnd || gap > advance + 1 else { return nil }
        return advance
    }

    // Read content and viewport in the same layout pass. A keyboard/IME
    // resize can already have been compensated by the system scroll view.
    func needsAnchor(frame: CGRect, viewport: CGFloat, measuredEnd: Bool = true) -> Bool {
        guard viewport > 0, frame.height > 0 else { return false }
        let resized = frame.height != contentHeight || viewport != viewportHeight
        contentHeight = frame.height
        viewportHeight = viewport
        let distance = frame.minY + max(0, frame.height - viewport)
        // A missing lazy row cannot confirm a return to the bottom.
        measure(measuredEnd ? distance : max(2, distance), resized: resized)
        return resized && pinned && measuredEnd && abs(gap) > 1
    }

    private func updateButton() {
        let needed = !pinned && gap > 1
        if needed != showReturn { showReturn = needed }
    }

    func pause() {
        if pinned { pinned = false }
        probe?.clearReading()
        towardEnd = 0
        updateButton()
    }

    func drag(_ translation: CGFloat) {
        dragging = true
        let delta = translation - previous
        // Keep sub-point movement until the cumulative distance is meaningful.
        guard abs(delta) > 0.5 else { return }
        previous = translation
        if delta > 0 { pause() }
        else { towardEnd -= delta }
    }

    func release() {
        dragging = false
        previous = 0
    }

    func finishGesture() {
        release()
        towardEnd = 0
    }

    func measure(_ distance: CGFloat, resized: Bool = false) {
        gap = distance
        // A tiny reversal at lift-off, a disappearing status row or a
        // keyboard resize must never turn reading back into auto-follow.
        if resized && gap <= 1 { towardEnd = 0 }
        if !dragging && towardEnd >= 5 && abs(gap) <= 1 { resume() }
        updateButton()
    }

    func resume(explicit: Bool = true) {
        explicitFollow = explicit
        finishingID = nil
        if !pinned { pinned = true }
        towardEnd = 0
        probe?.clearReading()
        updateButton()
    }
}

extension RippleLine {
    var offersToolbar: Bool {
        !user && !live && !pending && !text.isEmpty && (museKind ?? "text") == "text" &&
            !buttons.contains { $0.title == "恢复到输入框" }
    }

    var menuCommands: [RippleOption] {
        buttons.filter { !["编辑重发", "生成详情", "分享图片"].contains($0.title) }
    }
}

private enum MessageSheet: Identifiable {
    case selection(String)
    case usage(RippleUsage)

    var id: String {
        switch self {
        case let .selection(text): return "selection:\(text.hashValue)"
        case let .usage(report): return "usage:\(report.total):\(report.config)"
        }
    }
}

struct RippleTimeline: View {
    // The outgoing timeline retains its own rows while the next one fades in.
    let scene: RippleScene
    let meta: RippleMeta
    let lines: [RippleLine]
    let revision: Int
    let focus: String?
    @StateObject private var follow = TimelineFollow()
    @State private var paging: String?
    @State private var sheet: MessageSheet?

    var toolbarID: String? {
        guard !meta.streaming, let last = lines.last, last.offersToolbar else { return nil }
        return last.id
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.rippleDockInset) private var dockInset

    var body: some View {
        // Gesture checks use the committed viewport. No GeometryReader
        // rebuild of the message tree on intermediate keyboard heights.
        // Pending outbox rows may sit below the reply while it is streaming.
        let reply = lines.last(where: { !$0.pending && !$0.user })
        let liveID = reply?.live == true ? reply?.id : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if meta.earlier {
                        Button("查看更早的消息") {
                            follow.pause()
                            paging = lines.first?.id
                            scene.send("earlier")
                        }.font(.subheadline).frame(minHeight: 44).buttonStyle(RipplePress())
                    }
                    ForEach(lines) { line in
                        RippleMessage(line: line, showToolbar: line.id == toolbarID, scene: scene,
                                      reading: line.id == reply?.id ? follow : nil,
                                      sheet: $sheet).equatable().id(line.id)
                    }
                    footer
                    Color.clear.frame(height: 28)
                        .background(TimelineMarker(follow: follow).allowsHitTesting(false)).id("end")
                }
                .frame(maxWidth: 720).padding(.horizontal, 21).padding(.top, 14)
                .frame(maxWidth: .infinity).contentShape(Rectangle())
                .background(TimelineViewport(follow: follow, liveID: liveID, revealEnd: {
                    proxy.scrollTo("end", anchor: .bottom)
                }) {
                    scene.input.field.closeTray()
                    scene.input.field.endEditing(true)
                }.allowsHitTesting(false))
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: dockInset).allowsHitTesting(false)
            }
            .onReceive(scene.input.submitted) { _ in
                // A local send starts a new turn. Background refreshes and
                // queued messages must not take the reader back to the end.
                guard !meta.streaming else { return }
                paging = nil
                follow.resume(explicit: false)
            }
            .onAppear {
                if let focus, lines.contains(where: { $0.id == focus }), scene.takeFocus(focus) {
                    paging = nil
                    follow.pause()
                    proxy.scrollTo(focus, anchor: .center)
                }
            }
            .onValueChange(of: revision) { _ in
                if let target = focus, lines.contains(where: { $0.id == target }), scene.takeFocus(target) {
                    paging = nil
                    follow.pause()
                    proxy.scrollTo(target, anchor: .center)
                } else if let anchor = paging, lines.first?.id != anchor {
                    // Tail deltas must not consume a history request's anchor.
                    paging = nil
                    guard lines.contains(where: { $0.id == anchor }) else { return }
                    proxy.scrollTo(anchor, anchor: .top)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                TimelineReturnButton(follow: follow, clear: meta.photo == true, dockInset: dockInset) {
                    follow.resume()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88)) {
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
            }
        }
        // Hold a snapshot above the lazy rows. A stream update or a cache
        // reconciliation must not reset the current selection or usage sheet.
        .sheet(item: $sheet) { item in
            switch item {
            case let .selection(text): MessageSelectionSheet(text: text)
            case let .usage(report): RippleUsageSheet(report: report)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if meta.streaming && lines.last?.user == true && !lines.contains(where: { $0.live }) {
            RippleSkeleton(rows: 2).frame(maxWidth: 300, alignment: .leading)
        }
        if meta.approval {
            Button { scene.send("detail", "approval") } label: {
                RippleLabel("查看待确认的请求", .approval)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(RipplePress())
        }
        if scene.historyOffline {
            Label("电脑暂时离线", systemImage: "wifi.slash")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if !meta.wait.isEmpty {
            HStack {
                if !meta.retry && meta.checkingDelivery != true { RippleSkeleton.small }
                Text(meta.wait).foregroundStyle(.secondary)
                if meta.retry {
                    Spacer(minLength: 12)
                    Button { scene.send("retry") } label: {
                        Text(meta.retryLabel ?? "重试")
                                .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(RipplePress())
                }
            }.font(.subheadline)
        }
        if !meta.queued.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(meta.queued).lineLimit(4)
                HStack {
                    Text("排队中").foregroundStyle(.secondary)
                    Spacer()
                    Button { scene.send("tap", "queue-cancel") } label: {
                        RippleLabel("撤回", .undo)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.foregroundStyle(.secondary).buttonStyle(RipplePress())
                    Button("立即发送") { scene.send("tap", "queue-send-now") }
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        .buttonStyle(RipplePress())
                }.font(.footnote)
            }.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

private struct RippleMessage: View, Equatable {
    let line: RippleLine
    let showToolbar: Bool
    let scene: RippleScene
    let reading: TimelineFollow?
    @Binding var sheet: MessageSheet?
    @State private var fileNotice = ""
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.showToolbar == rhs.showToolbar && lhs.scene === rhs.scene && lhs.reading === rhs.reading
    }

    var body: some View {
        VStack(alignment: line.user ? .trailing : .leading, spacing: 7) {
            if let activity = line.activity {
                RippleActivityView(scene: scene, line: line, activity: activity)
            } else if !line.progress.isEmpty {
                HStack(spacing: 8) {
                    if line.live { RippleSkeleton.small }
                    Text(line.progress).lineLimit(1)
                }.font(.footnote).foregroundStyle(RippleInk.thought).frame(minHeight: 44)
            }
            if let media = line.media, !media.isEmpty {
                MessagePhotos(scene: scene, photos: media)
            }
            if !line.text.isEmpty {
                if line.user {
                    Text(verbatim: line.text).lineSpacing(3).padding(.horizontal, 15).padding(.vertical, 11)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .padding(.leading, 44)
                } else if line.museKind == "card" {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: line.museTitle ?? "").font(.headline)
                        Text(verbatim: line.text).font(.subheadline).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                            ForEach(line.menuCommands) { item in
                                Button { scene.send("message", line.id, item.id) } label: {
                                    Text(verbatim: item.title).font(.subheadline.weight(.medium))
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 44)
                                        .foregroundStyle(RippleInk.accent)
                                        .background(RippleInk.chip, in: Capsule())
                                }.buttonStyle(RipplePress())
                            }
                        }.padding(.top, 4)
                    }.padding(16).rippleSurface(18)
                } else if line.museKind == "progress" || line.museKind == "error" {
                    Text(verbatim: line.text).font(.footnote)
                        .foregroundStyle(line.museKind == "error" ? Color.red : Color.secondary)
                } else {
                    RippleMarkdown(source: line.displayText ?? line.text, streaming: line.live).equatable()
                        .environment(\.openURL, OpenURLAction { openLink($0) })
                        .background {
                            if let reading {
                                TimelineMarker(follow: reading, replyID: line.id).allowsHitTesting(false)
                            }
                        }
                }
            } else if line.live && line.progress.isEmpty && line.activity == nil {
                RippleSkeleton(rows: 2).frame(maxWidth: 300)
            }
            if !fileNotice.isEmpty && !line.live {
                Text(fileNotice).font(.footnote).foregroundStyle(.secondary)
            }
            if let docs = line.documents, !docs.isEmpty {
                ForEach(docs) { doc in
                    DocumentCard(doc: doc, load: scene.document) { share in
                        scene.openDocument(line: line.id, item: doc, share: share)
                    }
                }
            } else if !line.files.isEmpty {
                RippleLabel(line.files, .document).font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(line.menuCommands.filter { line.museKind != "card" && ($0.title == "恢复到输入框" || line.pending || ($0.title.hasPrefix("图片 ") && line.media == nil)) }) { item in
                Button { scene.send("message", line.id, item.id) } label: {
                    RippleLabel(item.title == "恢复到输入框" ? "重试前恢复到输入框" : item.title, item.title.contains("重试") ? .refresh : .undo)
                        .font(.caption).foregroundStyle(RippleInk.subdued).padding(.horizontal, 8)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(RipplePress())
            }
            if showToolbar { actions }
        }
        .foregroundStyle(RippleInk.text)
        .frame(maxWidth: .infinity, alignment: line.user ? .trailing : .leading)
        .contextMenu {
            if !line.text.isEmpty {
                MessageTextCommands(text: line.text) { sheet = .selection(line.text) }
            }
            if hasUsage {
                Button(action: showUsage) { RippleLabel("本轮用量", .usage) }
            }
            commands
        }
    }

    private var legacyUsage: RippleOption? { line.buttons.first { $0.title == "生成详情" } }
    private var hasUsage: Bool { !line.live && (line.usage != nil || legacyUsage != nil) }

    private func showUsage() {
        if let report = line.usage { sheet = .usage(report) }
        else if let item = legacyUsage { scene.send("message", line.id, item.id) }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            RippleCopyButton(text: line.text, compact: true)
                .accessibilityIdentifier("ripple.copy")
            ShareLink(item: line.text) { RippleIcon(.share, 22).target }
                .accessibilityLabel("分享").accessibilityIdentifier("ripple.share")
            if hasUsage {
                Button(action: showUsage) { RippleIcon(.usage, 22).target }
                    .accessibilityLabel("本轮用量").accessibilityIdentifier("ripple.usage")
            }
        }
        .font(.body)
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
        .padding(.leading, -11)
    }

    private func openLink(_ url: URL) -> OpenURLAction.Result {
        let scheme = url.scheme?.lowercased() ?? ""
        if ["https", "http", "mailto"].contains(scheme) { return .systemAction }
        guard ["file", "sandbox", "ripple-file", ""].contains(scheme) || scheme.count == 1 else { return .discarded }
        // Never treat a model-supplied path as a download URL. Older servers
        // lack displayText, so only accept a unique filename on this message.
        let name = url.path.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init)
        let matches = (line.documents ?? []).filter { item in
            guard item.disabled != true else { return false }
            if scheme == "ripple-file" { return item.id == name }
            return name.map { item.title.caseInsensitiveCompare($0) == .orderedSame } ?? false
        }
        guard matches.count == 1, let doc = matches.first else {
            fileNotice = matches.isEmpty ? "没有找到可用附件，请确认电脑上的原文件仍在。" : "有多个同名文件，请点下方对应的文件卡片。"
            return .handled
        }
        fileNotice = ""
        scene.openDocument(line: line.id, item: doc)
        return .handled
    }

    @ViewBuilder private var commands: some View {
        if line.detail { Button("查看内容卡片") { scene.send("detail", line.id) } }
        ForEach(line.menuCommands) { item in
            Button(item.title) { scene.send("message", line.id, item.id) }
        }
    }
}

struct MessageTextCommands: View {
    let text: String
    let select: () -> Void

    var body: some View {
        Group {
            Button {
                UIPasteboard.general.string = text
                RippleHaptic.light()
            } label: {
                RippleLabel("复制", .copy)
            }
            Button(action: select) { Label("选择文本", systemImage: "textformat") }
            ShareLink(item: text) { RippleLabel("分享", .share) }
        }
    }
}

// A single noneditable text view lets the system selection handles cross
// Markdown block boundaries. The live composer keeps its own draft and undo.
struct MessageSelectionSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableMessage(text: text)
                .navigationTitle("选择文本")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct SelectableMessage: UIViewControllerRepresentable {
    let text: String

    final class Controller: UIViewController {
        let message = UITextView()
        private var initialSelection = true

        override func loadView() {
            message.isEditable = false
            message.isSelectable = true
            message.font = .preferredFont(forTextStyle: .body)
            message.adjustsFontForContentSizeCategory = true
            message.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
            message.accessibilityIdentifier = "ripple.selection"
            view = message
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard initialSelection else { return }
            initialSelection = false
            message.becomeFirstResponder()
            message.selectAll(nil)
            message.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.message.text = text
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        if controller.message.text != text {
            controller.message.text = text
        }
    }
}

// Keep the name, status line and trailing control in the same slots while
// downloading, so the cancel and retry targets stay under the same finger.
private struct DocumentCard: View {
    let doc: RippleOption
    @ObservedObject var load: RippleDocumentLoad
    let open: (Bool) -> Void

    var body: some View {
        let busy = load.active == doc.id
        let failure = load.failure?.id == doc.id ? load.failure?.message : nil
        let detail = doc.disabled == true ? "原文件不可用" : (doc.detail ?? "")
        let subtitle = busy ? (load.shareOnly ? "正在准备分享…" : "正在打开…") : (failure ?? (detail.isEmpty ? "点按预览" : detail))
        HStack(spacing: 0) {
            Button { open(load.failure?.id == doc.id && load.failure?.share == true) } label: {
                HStack(spacing: 11) {
                    RippleIcon(.document, 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(doc.title).font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                        if busy {
                            RippleSkeleton().frame(maxWidth: 116).accessibilityLabel(subtitle)
                        } else {
                            Text(subtitle).font(.caption).foregroundStyle(failure == nil ? Color.secondary : RippleInk.warning)
                                .lineLimit(failure == nil ? 1 : 2).minimumScaleFactor(0.85)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.leading, 13).padding(.vertical, 12).contentShape(Rectangle())
            }.disabled(doc.disabled == true || busy)
            if busy {
                Button { load.cancel() } label: {
                    RippleIcon(.stop, 18).target
                }.accessibilityLabel("取消打开")
            } else if failure != nil {
                Button { open(load.failure?.share == true) } label: {
                    RippleIcon(.refresh, 20).target
                }.accessibilityLabel("重试" + doc.title)
            } else if doc.disabled != true {
                Button { open(true) } label: {
                    RippleIcon(.share, 20).target
                }.accessibilityLabel("保存或分享" + doc.title)
            }
        }.frame(maxWidth: 310).buttonStyle(RipplePress())
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct TimelineReturnButton: View {
    @ObservedObject var follow: TimelineFollow
    let clear: Bool
    let dockInset: CGFloat
    let action: () -> Void

    var body: some View {
        if follow.showReturn {
            Button(action: action) {
                RippleIcon(.down).target
                    .rippleGlassCircle(interactive: true, clear: clear)
            }
            .buttonStyle(RipplePress())
            .accessibilityLabel("回到底部")
            .padding(.trailing, 20)
            .padding(.bottom, dockInset + 8)
        }
    }
}

// Media arrives separately so streaming a text delta never re-encodes a photo.
private struct MessagePhotos: View {
    @ObservedObject var scene: RippleScene
    let photos: [RippleOption]
    @State private var preview: RippleOption?

    var body: some View {
        Group {
            if photos.count == 1, let item = photos.first {
                photo(item, single: true)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 2), spacing: 5) {
                    ForEach(photos) { item in photo(item, single: false) }
                }.frame(maxWidth: 270)
            }
        }
        .fullScreenCover(item: $preview, onDismiss: { scene.closePhoto() }) { item in
            RipplePhotoPreview(scene: scene, item: item)
        }
    }

    private func photo(_ item: RippleOption, single: Bool) -> some View {
        let image = scene.messageImages[item.id]
        let failed = scene.missingImages.contains(item.id)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return Button {
            if image != nil || failed { preview = item }
            else { scene.send("messageThumb", item.id) }
        } label: {
            if let image, single {
                // Clip the actual pixels, not a fixed-height material tile.
                let ratio = max(0.32, min(3.0, image.size.width / max(1, image.size.height)))
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(shape).contentShape(shape)
                    .frame(maxWidth: max(96, min(246, 300 * ratio)), maxHeight: 360)
            } else {
                Color.clear.frame(maxWidth: single ? 246 : .infinity).frame(height: 122)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else if failed {
                            RippleLabel("点击查看原图", .refresh).font(.caption)
                        } else { RippleSkeleton(rows: 2).padding(12) }
                    }.clipShape(shape).contentShape(shape)
            }
        }.buttonStyle(RipplePress()).accessibilityLabel(failed ? "点击查看原图" : "预览" + item.title)
            .onAppear {
                if !scene.local && image == nil && !failed { scene.send("messageThumb", item.id) }
            }
    }
}
