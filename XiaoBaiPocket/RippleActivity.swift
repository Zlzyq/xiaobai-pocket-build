import SwiftUI
import UIKit

// Resolve the reference colors independently for light mode. These are
// opaque to keep the selection legible over bright and colorful photos.
enum RippleInk {
    private static func pair(_ dark: Int, _ light: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    static let accent = pair(0x7297f7, 0x395bae)
    static let running = pair(0xffbc6b, 0x995308)
    static let warning = pair(0xffbc6b, 0x9a4a00)
    static let done = pair(0x62d9b2, 0x087556)
    static let chip = pair(0x293041, 0xeaf0ff)
    static let edge = pair(0x364268, 0xd3dffb)
    static let canvas = pair(0x0f0f0f, 0xffffff)
    static let text = pair(0xeaeaec, 0x1d1d1f)
    static let thought = pair(0x939599, 0x71747b)
    static let subdued = pair(0xa3a4a8, 0x64646b)
    static let surface = pair(0x2f2f2f, 0xeeeeef)
    // Fallback when Reduce Transparency is enabled.
    static let summaryFill = pair(0x1c1c1e, 0xf6f6f7)
    static let rail = pair(0x91a7bf, 0x607c96)
    static let voiceBlue = Color(red: 0.13, green: 0.42, blue: 0.89)
    static let voiceRed = Color(red: 0.62, green: 0.23, blue: 0.24)
    static let voiceCancelWave = Color(red: 1.0, green: 0.6, blue: 0.61)
}

struct RippleActivity: Decodable, Equatable {
    struct Tool: Decodable, Identifiable, Equatable {
        let id, title, status, elapsed: String
        // Older services provide only tools. B55 keeps all display steps in order.
        var kind, preview, caption, input, output: String?
    }
    let tools: [Tool]
}

struct RippleActivityState: Equatable {
    var manualExpanded: Bool?
    var openTool: String = ""
    var userToggledTool: Bool = false
    var userToggledExpanded: Bool = false
    var autoCollapsed: Bool = false
}

struct RippleActivityDetailPayload: Identifiable, Equatable {
    let id: String
    let title: String
    let text: String
    let monospaced: Bool
}

// Native TextKit 2 UITextView lays out only the visible viewport slice instead
// of measuring tens of thousands of thinking characters synchronously on tap.
private struct ActivityDetailTextView: UIViewRepresentable {
    let text: String
    let monospaced: Bool
    let maxHeight: CGFloat?
    var autoFollowBottom: Bool = false

    final class TextBox: UITextView {
        var renderedText = ""
        var renderedMonospaced = false
        var renderedTextStyle: UIContentSizeCategory?
        var userScrolledUp = false
        var isProgrammaticScroll = false
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let box = scrollView as? TextBox, !box.isProgrammaticScroll else { return }
            let maxY = max(-box.adjustedContentInset.top,
                           box.contentSize.height + box.adjustedContentInset.bottom - box.bounds.height)
            let gap = max(0, maxY - box.contentOffset.y)
            box.userScrolledUp = gap > 24
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func font(monospaced: Bool) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: .footnote)
        guard monospaced else { return base }
        if let descriptor = base.fontDescriptor.withDesign(.monospaced) {
            return UIFont(descriptor: descriptor, size: base.pointSize)
        }
        return UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
    }

    static func isLikelyOverflowing(_ text: String) -> Bool {
        if text.utf8.count > 750 { return true }
        var newlines = 0
        for byte in text.utf8 where byte == 10 {
            newlines += 1
            if newlines >= 9 { return true }
        }
        return false
    }

    static func boundedHeight(for text: String, width: CGFloat, monospaced: Bool, cap: CGFloat) -> CGFloat {
        if isLikelyOverflowing(text) { return cap }
        let innerWidth = max(120, width - 24)
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: innerWidth, height: cap),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font(monospaced: monospaced)],
            context: nil
        )
        return min(cap, max(44, ceil(rect.height) + 24))
    }

    func makeUIView(context: Context) -> TextBox {
        let view = TextBox()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = true
        view.alwaysBounceVertical = false
        view.showsHorizontalScrollIndicator = false
        view.showsVerticalScrollIndicator = true
        view.backgroundColor = .clear
        view.contentInsetAdjustmentBehavior = .never
        view.dataDetectorTypes = []
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 16, right: 12)
        view.textContainer.lineFragmentPadding = 0
        view.textColor = UIColor(RippleInk.text)
        view.font = Self.font(monospaced: monospaced)
        view.text = text
        view.renderedText = text
        view.renderedMonospaced = monospaced
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: TextBox, context: Context) {
        let category = view.traitCollection.preferredContentSizeCategory
        if view.renderedMonospaced != monospaced || view.renderedTextStyle != category {
            view.font = Self.font(monospaced: monospaced)
            view.renderedMonospaced = monospaced
            view.renderedTextStyle = category
        }
        if view.renderedText != text {
            let previous = view.renderedText
            let isAppend = !previous.isEmpty && text.utf8.starts(with: previous.utf8)
            let savedOffset = view.contentOffset
            if isAppend {
                let tail = (text as NSString).substring(from: previous.utf16.count)
                view.textStorage.replaceCharacters(in: NSRange(location: view.textStorage.length, length: 0), with: tail)
            } else {
                view.text = text
            }
            view.renderedText = text
            if autoFollowBottom && !view.userScrolledUp {
                view.layoutIfNeeded()
                let maxY = max(-view.adjustedContentInset.top,
                               view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
                view.isProgrammaticScroll = true
                view.contentOffset = CGPoint(x: 0, y: maxY)
                view.isProgrammaticScroll = false
            } else if isAppend {
                view.isProgrammaticScroll = true
                view.contentOffset = savedOffset
                view.isProgrammaticScroll = false
            } else {
                view.userScrolledUp = false
                view.isProgrammaticScroll = true
                view.contentOffset = .zero
                view.isProgrammaticScroll = false
            }
        }
        if let maxHeight {
            let overflow = Self.isLikelyOverflowing(text)
            if overflow {
                view.isScrollEnabled = true
            } else {
                let width = view.bounds.width > 1 ? view.bounds.width : 300
                let needed = Self.boundedHeight(for: text, width: width, monospaced: monospaced, cap: maxHeight)
                view.isScrollEnabled = needed >= maxHeight - 1
            }
        } else {
            view.isScrollEnabled = true
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TextBox, context: Context) -> CGSize? {
        guard let maxHeight else { return nil }
        let width = max(120, proposal.width ?? 320)
        let height = Self.boundedHeight(for: text, width: width, monospaced: monospaced, cap: maxHeight)
        return CGSize(width: width, height: height)
    }
}

struct ActivityDetailSheet: View {
    let payload: RippleActivityDetailPayload
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ActivityDetailTextView(text: payload.text, monospaced: payload.monospaced, maxHeight: nil)
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle(payload.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        RippleCopyButton(text: payload.text, compact: true)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct RippleActivityView: View {
    let scene: RippleScene
    let line: RippleLine
    let activity: RippleActivity
    var externalState: RippleActivityState? = nil
    var onStateChange: ((RippleActivityState) -> Void)? = nil
    var onOpenDetail: ((RippleActivityDetailPayload) -> Void)? = nil

    @AppStorage("ripple.progress.expand") private var autoExpand = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localState = RippleActivityState()
    @State private var localDetailSheet: RippleActivityDetailPayload?

    private var state: RippleActivityState { externalState ?? localState }
    private var isSingleThinking: Bool {
        steps.count == 1 && steps[0].kind == "thinking"
    }

    // Auto-expand live thinking while no answer text exists yet, then automatically
    // collapse once the answer starts arriving or the turn finishes (unless the user
    // explicitly tapped to re-open it).
    private var expanded: Bool {
        if let manual = state.manualExpanded { return manual }
        return line.live && line.text.isEmpty && autoExpand
    }
    private var openTool: String { state.openTool }
    private var steps: [RippleActivity.Tool] { activity.tools }

    private var heading: String {
        let count = steps.filter { $0.kind == nil || $0.kind == "tool" }.count
        let thinkStep = steps.last(where: { $0.kind == "thinking" })
        let stillThinking = line.live && line.text.isEmpty && thinkStep?.status == "running"
        if stillThinking {
            return "思考中…"
        }
        let suffix = count > 0 ? " · \(count) 次工具调用" : ""
        if thinkStep != nil && (!line.text.isEmpty || !line.live) {
            let elapsed = thinkStep?.elapsed ?? ""
            let base = elapsed.isEmpty ? "已思考" : "已思考 \(elapsed)"
            if isSingleThinking { return base }
            return count > 0 ? "\(base)\(suffix)" : "\(base) · \(steps.count) 个步骤"
        }
        return "\(steps.count) 个步骤" + suffix
    }

    private func commit(_ next: RippleActivityState) {
        if let onStateChange {
            onStateChange(next)
        } else {
            localState = next
        }
    }

    private func toggle() {
        let opening = !expanded
        var next = state
        next.manualExpanded = opening
        next.userToggledExpanded = true
        if !opening && !next.openTool.isEmpty {
            next.openTool = ""
            scene.send("toolInfo", line.id, "")
        }
        commit(next)
        if opening {
            scene.send("expandSteps", line.id)
        }
    }

    private func selectTool(_ key: String) {
        var next = state
        if !key.isEmpty {
            next.manualExpanded = true
            next.userToggledExpanded = true
        }
        next.openTool = key
        next.userToggledTool = true
        commit(next)
        if !key.isEmpty {
            scene.send("expandSteps", line.id)
        }
        scene.send("toolInfo", line.id, key)
    }

    var body: some View {
        Group {
            if steps.isEmpty {
                if line.live { RippleSkeleton.small }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: toggle) {
                        HStack(spacing: 7) {
                            if line.live && line.text.isEmpty {
                                ProgressView().controlSize(.small)
                            } else {
                                RippleIcon(isSingleThinking ? .sparkle : .list, 16)
                            }
                            Text(heading)
                            RippleIcon(.down, 13).rotationEffect(.degrees(expanded ? 180 : 0))
                            Spacer(minLength: 0)
                        }.font(.footnote).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(RipplePress()).accessibilityIdentifier("ripple.activity")
                        .accessibilityValue(expanded ? "已展开" : "已收起")
                    if expanded {
                        if isSingleThinking, let step = steps.first {
                            singleThinkingBody(step)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        } else {
                            ForEach(steps) { step in
                                stepRow(step)
                            }
                        }
                    }
                }
                .foregroundStyle(RippleInk.thought)
                // An automatic collapse and the first paragraph can arrive together.
                // Only animate a deliberate tap, never a background size change.
                .animation(reduceMotion || !state.userToggledExpanded ? nil : .easeInOut(duration: 0.24), value: expanded)
                .onAppear {
                    if onStateChange == nil && state.manualExpanded == nil {
                        var next = state
                        if line.live && line.text.isEmpty && autoExpand {
                            next.manualExpanded = true
                        } else if (!line.text.isEmpty || !line.live) && !next.userToggledExpanded {
                            next.manualExpanded = false
                            next.openTool = ""
                            next.autoCollapsed = true
                        }
                        commit(next)
                    }
                }
                .onValueChange(of: line.live) { live in
                    if onStateChange == nil && !live && !state.userToggledExpanded {
                        var next = state
                        next.manualExpanded = false
                        next.openTool = ""
                        next.autoCollapsed = true
                        commit(next)
                    }
                }
                .onValueChange(of: line.text.isEmpty) { isEmpty in
                    if onStateChange == nil && !isEmpty && !state.userToggledExpanded {
                        var next = state
                        next.manualExpanded = false
                        next.openTool = ""
                        next.autoCollapsed = true
                        commit(next)
                    }
                }
            }
        }
        .sheet(item: $localDetailSheet) { payload in
            ActivityDetailSheet(payload: payload)
        }
    }

    private func icon(_ step: RippleActivity.Tool) -> RippleGlyph {
        if step.status == "error" { return .warning }
        if step.kind == "thinking" { return .sparkle }
        if step.kind == "note" { return .text }
        return .terminal
    }

    private func detailHeading(_ step: RippleActivity.Tool) -> String {
        if step.kind == "thinking" { return "思考详情" }
        if step.kind == "note" { return "步骤说明" }
        return "参数与结果"
    }

    // Single-header DeepSeek-style thinking viewport: auto-scrolls to the newest line,
    // softly fades top/bottom edges, and avoids triple-nested headers.
    @ViewBuilder private func singleThinkingBody(_ step: RippleActivity.Tool) -> some View {
        let raw = [step.input ?? "", step.output ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let display = raw.isEmpty ? (step.preview ?? "") : raw
        let text = display.isEmpty ? "正在整理思路…" : display
        let payload = RippleActivityDetailPayload(
            id: "\(line.id):\(step.id)",
            title: "思考详情",
            text: text,
            monospaced: false
        )

        HStack(alignment: .top, spacing: 10) {
            Capsule(style: .continuous)
                .fill(RippleInk.thought.opacity(0.32))
                .frame(width: 2)
                .padding(.vertical, 6)

            let overflowing = ActivityDetailTextView.isLikelyOverflowing(text)
            ActivityDetailTextView(
                text: text,
                monospaced: false,
                maxHeight: 152,
                autoFollowBottom: step.status == "running"
            )
            .opacity(0.84)
            .mask(
                LinearGradient(
                    stops: overflowing ? [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.12),
                        .init(color: .black, location: 0.88),
                        .init(color: .clear, location: 1)
                    ] : [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .contentShape(Rectangle())
            .onTapGesture {
                guard !raw.isEmpty else { return }
                if let onOpenDetail { onOpenDetail(payload) }
                else { localDetailSheet = payload }
            }
        }
        .padding(.leading, 6)
        .padding(.bottom, 6)
        .overlay(alignment: .topTrailing) {
            if !raw.isEmpty {
                RippleCopyButton(text: raw, compact: true)
                    .scaleEffect(0.82)
                    .opacity(0.75)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("思考内容")
    }

    @ViewBuilder private func stepDetailBox(_ step: RippleActivity.Tool, text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let monospaced = step.kind == "tool"
        let overflowing = ActivityDetailTextView.isLikelyOverflowing(text)
        let payload = RippleActivityDetailPayload(
            id: "\(line.id):\(step.id)",
            title: detailHeading(step),
            text: text,
            monospaced: monospaced
        )

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text(detailHeading(step))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RippleInk.subdued)
                Spacer(minLength: 0)
                if overflowing {
                    Button {
                        if let onOpenDetail {
                            onOpenDetail(payload)
                        } else {
                            localDetailSheet = payload
                        }
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(RippleInk.subdued)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RipplePress())
                    .accessibilityLabel("全屏查看" + detailHeading(step))
                }
                if !text.isEmpty {
                    RippleCopyButton(text: text, compact: true)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 2)
            .frame(minHeight: 36)
            Divider().opacity(0.6)
            ActivityDetailTextView(
                text: text,
                monospaced: monospaced,
                maxHeight: 220,
                autoFollowBottom: step.status == "running"
            )
        }
        .background(.primary.opacity(0.055), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.7).allowsHitTesting(false))
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(detailHeading(step))
    }

    @ViewBuilder private func stepRow(_ step: RippleActivity.Tool) -> some View {
        let open = openTool == step.id
        let preview = step.preview ?? ""
        let caption = step.caption ?? ""
        Button {
            selectTool(open ? "" : step.id)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                RippleIcon(icon(step), 16).padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(verbatim: step.title).lineLimit(1)
                        if !preview.isEmpty {
                            Text(verbatim: "· " + preview).lineLimit(1)
                                .truncationMode(step.status == "running" ? .head : .tail)
                                .layoutPriority(-1)
                        }
                        Spacer(minLength: 0)
                        if step.status == "running" { RippleSkeleton.small }
                        else if step.status == "error" { Text("失败").foregroundStyle(RippleInk.warning) }
                        else if step.status == "stopped" { Text("已中断") }
                        else if !step.elapsed.isEmpty { Text(step.elapsed).font(.caption).monospacedDigit() }
                        RippleIcon(open ? .up : .down, 12)
                    }
                    if !caption.isEmpty {
                        Text(verbatim: caption).foregroundStyle(RippleInk.subdued)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.footnote).multilineTextAlignment(.leading)
            .padding(.vertical, 6).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(RipplePress()).accessibilityValue(open ? "已展开" : "已收起")
        if open {
            if let input = step.input, let output = step.output {
                let detail = [input, output].filter { !$0.isEmpty }.joined(separator: "\n\n")
                let fallback = step.status == "running" ? "正在执行…" : "没有可显示的内容"
                stepDetailBox(step, text: detail.isEmpty ? fallback : detail)
            } else {
                RippleSkeleton.small.padding(.vertical, 6)
            }
        }
    }
}
