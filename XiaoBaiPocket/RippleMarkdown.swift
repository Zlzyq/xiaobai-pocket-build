import MarkdownDisplayView
import SwiftUI
import UIKit

/// Thin SwiftUI adapter over `zjc19891106/MarkdownDisplayView` (2.2.3, Apache-2.0):
/// - Live streaming uses `beginRealStreaming` / `appendStreamData` / `endRealStreaming`
///   backed by `MarkdownStreamBuffer` + `TypewriterEngine` (CADisplayLink 60/120Hz with
///   natural CJK/English punctuation pauses). Even when the server bursts or finishes
///   early, text keeps revealing progressively until the queue drains cleanly.
/// - Completed messages use synchronous `MarkdownRenderer.prepare(_:)` + `setPreparedContent(_:)`
///   with width/style/content caching so `ChatLayout` measures exact heights on frame 0.
struct RippleMarkdown: View, Equatable {
    let source: String
    let streaming: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Keep B85 compact Dynamic Type heading metrics so headings stay balanced on iPhone.
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 24
    @ScaledMetric(relativeTo: .title3) private var sectionSize: CGFloat = 21
    @ScaledMetric(relativeTo: .headline) private var subheadingSize: CGFloat = 18
    @ScaledMetric(relativeTo: .subheadline) private var tableSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var codeSize: CGFloat = 14

    @State private var streamHeight: CGFloat = 0
    @State private var isDraining = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.streaming == rhs.streaming && lhs.source == rhs.source
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let styleKey = "\(isDark ? 1 : 0)-\(Int((bodySize * 10).rounded()))-\(Int((titleSize * 10).rounded()))-\(Int((codeSize * 10).rounded()))"
        let config = makeConfiguration(isDark: isDark)

        VStack(alignment: .leading, spacing: 4) {
            MarkdownDisplayBridge(
                source: source,
                streaming: streaming,
                reduceMotion: reduceMotion,
                config: config,
                styleKey: styleKey,
                openURL: openURL,
                streamHeight: $streamHeight,
                isDraining: $isDraining
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            if (streaming || isDraining) && !UIAccessibility.isVoiceOverRunning {
                StreamingCaretView(reduceMotion: reduceMotion)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func makeConfiguration(isDark: Bool) -> MarkdownConfiguration {
        var config = isDark ? MarkdownConfiguration.dark : MarkdownConfiguration.default
        let textColor = isDark ? UIColor(rippleHex: 0xeaeaec) : UIColor(rippleHex: 0x1d1d1f)
        let accentColor = isDark ? UIColor(rippleHex: 0x7297f7) : UIColor(rippleHex: 0x395bae)
        let fillColor = isDark ? UIColor(rippleHex: 0x1c1c1e) : UIColor(rippleHex: 0xf6f6f7)
        let subduedColor = isDark ? UIColor(rippleHex: 0x939599) : UIColor(rippleHex: 0x71747b)
        let borderColor = isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.12)

        config.bodyFont = .systemFont(ofSize: bodySize)
        config.h1Font = .systemFont(ofSize: titleSize, weight: .bold)
        config.h2Font = .systemFont(ofSize: sectionSize, weight: .bold)
        config.h3Font = .systemFont(ofSize: subheadingSize, weight: .semibold)
        config.h4Font = .preferredFont(forTextStyle: .headline)
        config.h5Font = .systemFont(ofSize: tableSize, weight: .semibold)
        config.h6Font = .systemFont(ofSize: tableSize, weight: .medium)
        config.codeFont = .monospacedSystemFont(ofSize: codeSize, weight: .regular)
        config.blockquoteFont = .italicSystemFont(ofSize: bodySize)

        config.textColor = textColor
        config.headingColor = textColor
        config.linkColor = accentColor
        config.linkUnderlineEnabled = false
        config.codeTextColor = textColor
        config.codeBackgroundColor = fillColor
        config.blockquoteTextColor = subduedColor
        config.blockquoteBarColor = subduedColor.withAlphaComponent(0.65)
        config.blockquoteBackgroundColor = fillColor.withAlphaComponent(0.55)
        config.tableBorderColor = borderColor
        config.tableHeaderBackgroundColor = fillColor
        config.tableRowBackgroundColor = .clear
        config.tableAlternateRowBackgroundColor = fillColor.withAlphaComponent(0.35)
        config.horizontalRuleColor = borderColor
        config.latexFontSize = max(16, bodySize + 1)
        config.latexTextColor = textColor
        config.latexBackgroundColor = .clear
        config.syntaxColors = .xcode
        config.syntaxColorsDark = .xcodeDark

        config.paragraphTopSpacing = 0
        config.paragraphBottomSpacing = 8
        config.headingTopSpacing = 12
        config.headingBottomSpacing = 6
        config.codeBlockAppearance = MarkdownBlockAppearance(cornerRadius: 16)
        config.softBreakStyle = .lineBreak

        // Start progressive streaming right away instead of waiting for 50 chars.
        // MarkdownStreamBuffer still holds open fences/LaTeX/tables until safe.
        config.streamMinModuleLength = 1
        config.typewriterTextMode = .reveal
        config.typewriterHeightUpdateInterval = 8
        config.streamingHapticFeedbackStyle = .none
        return config
    }
}

private struct MarkdownDisplayBridge: UIViewRepresentable {
    let source: String
    let streaming: Bool
    let reduceMotion: Bool
    let config: MarkdownConfiguration
    let styleKey: String
    let openURL: OpenURLAction
    @Binding var streamHeight: CGFloat
    @Binding var isDraining: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MarkdownViewTextKit {
        let view = MarkdownViewTextKit(frame: .zero)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.clipsToBounds = false
        view.configuration = config
        view.enableTypewriterEffect = !reduceMotion
        view.updateTypewriterSpeed(charsPerStep: 2, baseDuration: 0.022, elementGapDuration: 0.035)
        view.onLinkTap = { url in
            _ = openURL(url)
        }
        view.onHeightChange = { [weak coordinator = context.coordinator, weak view] height in
            guard let coordinator, let view else { return }
            coordinator.handleHeightChange(height, view: view)
        }
        context.coordinator.bind(
            view: view,
            onStreamHeight: { next in
                if abs(streamHeight - next) >= 1.5 {
                    streamHeight = next
                }
            },
            onDrainingChange: { next in
                if isDraining != next {
                    isDraining = next
                }
            }
        )
        return view
    }

    func updateUIView(_ view: MarkdownViewTextKit, context: Context) {
        let coordinator = context.coordinator
        coordinator.onStreamHeight = { next in
            if abs(streamHeight - next) >= 1.5 {
                streamHeight = next
            }
        }
        coordinator.onDrainingChange = { next in
            if isDraining != next {
                isDraining = next
            }
        }
        view.onLinkTap = { url in
            _ = openURL(url)
        }

        if coordinator.lastStyleKey != styleKey {
            view.configuration = config
            coordinator.lastStyleKey = styleKey
            coordinator.invalidateStaticCache()
        }

        view.enableTypewriterEffect = !reduceMotion
        let targetWidth = coordinator.resolvedWidth(for: view)
        view.preferredMeasurementWidth = targetWidth

        if streaming {
            if !coordinator.isStreamingActive {
                coordinator.isStreamingActive = true
                coordinator.setDraining(false)
                coordinator.fedSource = ""
                coordinator.latestStreamingHeight = 0
                coordinator.invalidateStaticCache()
                view.updateTypewriterSpeed(charsPerStep: 2, baseDuration: 0.022, elementGapDuration: 0.035)
                view.beginRealStreaming(autoScrollBottom: false)
            }
            if source.hasPrefix(coordinator.fedSource) {
                if source.count > coordinator.fedSource.count {
                    let delta = String(source.dropFirst(coordinator.fedSource.count))
                    coordinator.fedSource = source
                    view.appendStreamData(delta)
                }
            } else {
                // Server rewrote prefix (e.g. content_reset or reconnect snapshot).
                coordinator.fedSource = source
                view.beginRealStreaming(autoScrollBottom: false)
                if !source.isEmpty {
                    view.appendStreamData(source)
                }
            }
            return
        }

        if coordinator.isStreamingActive {
            if source.hasPrefix(coordinator.fedSource), source.count > coordinator.fedSource.count {
                let delta = String(source.dropFirst(coordinator.fedSource.count))
                coordinator.fedSource = source
                view.appendStreamData(delta)
            } else if source != coordinator.fedSource {
                coordinator.isStreamingActive = false
                coordinator.setDraining(false)
                let prepared = coordinator.prepareStatic(source: source, config: config, width: targetWidth, styleKey: styleKey)
                view.setPreparedContent(prepared)
                return
            }

            if reduceMotion {
                coordinator.isStreamingActive = false
                coordinator.setDraining(false)
                let prepared = coordinator.prepareStatic(source: source, config: config, width: targetWidth, styleKey: styleKey)
                view.setPreparedContent(prepared)
            } else {
                // Let TypewriterEngine finish revealing remaining buffered text gracefully.
                coordinator.isStreamingActive = false
                coordinator.setDraining(true)
                let finishedSource = source
                let finishedStyleKey = styleKey
                let finishedConfig = config
                view.endRealStreaming { [weak coordinator, weak view] in
                    DispatchQueue.main.async {
                        guard let coordinator, let view else { return }
                        coordinator.setDraining(false)
                        guard !coordinator.isStreamingActive else { return }
                        let width = coordinator.resolvedWidth(for: view)
                        let prepared = coordinator.prepareStatic(
                            source: finishedSource,
                            config: finishedConfig,
                            width: width,
                            styleKey: finishedStyleKey
                        )
                        coordinator.lastAppliedStaticKey = coordinator.staticCacheKey
                        coordinator.latestStreamingHeight = max(coordinator.latestStreamingHeight, prepared.estimatedTotalHeight)
                        view.invalidateIntrinsicContentSize()
                        coordinator.onStreamHeight?(prepared.estimatedTotalHeight)
                    }
                }
            }
            return
        }

        if coordinator.isDraining {
            // Keep revealing the buffered tail without overwriting the active typewriter view.
            return
        }

        let prepared = coordinator.prepareStatic(source: source, config: config, width: targetWidth, styleKey: styleKey)
        if coordinator.lastAppliedStaticKey != coordinator.staticCacheKey {
            coordinator.lastAppliedStaticKey = coordinator.staticCacheKey
            view.setPreparedContent(prepared)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MarkdownViewTextKit, context: Context) -> CGSize? {
        guard let proposedWidth = proposal.width, proposedWidth > 0, proposedWidth.isFinite else {
            return nil
        }
        let coordinator = context.coordinator
        coordinator.lastMeasuredWidth = proposedWidth

        if streaming || coordinator.isStreamingActive || coordinator.isDraining {
            let liveHeight = max(coordinator.latestStreamingHeight, uiView.intrinsicContentSize.height)
            let fallback: CGFloat = source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : max(24, config.bodyFont.lineHeight + 8)
            return CGSize(width: proposedWidth, height: max(fallback, ceil(liveHeight > 1 ? liveHeight : fallback)))
        }

        let prepared = coordinator.prepareStatic(source: source, config: config, width: proposedWidth, styleKey: styleKey)
        return CGSize(width: proposedWidth, height: max(1, ceil(prepared.estimatedTotalHeight)))
    }

    static func dismantleUIView(_ uiView: MarkdownViewTextKit, coordinator: Coordinator) {
        uiView.onHeightChange = nil
        uiView.onLinkTap = nil
        uiView.onStreamingStep = nil
        uiView.resetForReuse()
        coordinator.isStreamingActive = false
        coordinator.isDraining = false
        coordinator.onStreamHeight = nil
        coordinator.onDrainingChange = nil
    }

    final class Coordinator {
        var lastStyleKey = ""
        var lastMeasuredWidth: CGFloat = 0
        var isStreamingActive = false
        var isDraining = false
        var fedSource = ""
        var latestStreamingHeight: CGFloat = 0
        var onStreamHeight: ((CGFloat) -> Void)?
        var onDrainingChange: ((Bool) -> Void)?

        var staticCacheKey = ""
        var lastAppliedStaticKey = ""
        private var cachedSource = ""
        private var cachedPrepared: MarkdownPreparedContent?

        func bind(
            view: MarkdownViewTextKit,
            onStreamHeight: @escaping (CGFloat) -> Void,
            onDrainingChange: @escaping (Bool) -> Void
        ) {
            self.onStreamHeight = onStreamHeight
            self.onDrainingChange = onDrainingChange
        }

        func setDraining(_ value: Bool) {
            guard isDraining != value else { return }
            isDraining = value
            DispatchQueue.main.async { [weak self] in
                self?.onDrainingChange?(value)
            }
        }

        func resolvedWidth(for view: MarkdownViewTextKit) -> CGFloat {
            if lastMeasuredWidth > 1 { return lastMeasuredWidth }
            if view.bounds.width > 1 { return view.bounds.width }
            return max(240, UIScreen.main.bounds.width - 42)
        }

        func handleHeightChange(_ height: CGFloat, view: MarkdownViewTextKit) {
            guard isStreamingActive || isDraining, height > 1, height.isFinite else { return }
            guard abs(height - latestStreamingHeight) > 0.5 else { return }
            latestStreamingHeight = height
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                view.invalidateIntrinsicContentSize()
                self.onStreamHeight?(height)
            }
        }

        func invalidateStaticCache() {
            staticCacheKey = ""
            lastAppliedStaticKey = ""
            cachedSource = ""
            cachedPrepared = nil
        }

        func prepareStatic(
            source: String,
            config: MarkdownConfiguration,
            width: CGFloat,
            styleKey: String
        ) -> MarkdownPreparedContent {
            let quantizedWidth = max(1, (width * 10).rounded() / 10)
            let key = "\(styleKey)|\(Int(quantizedWidth * 10))|\(source.utf8.count)"
            if key == staticCacheKey, cachedSource == source, let cachedPrepared {
                return cachedPrepared
            }
            let prepared = MarkdownRenderer(configuration: config, containerWidth: quantizedWidth).prepare(source)
            staticCacheKey = key
            cachedSource = source
            cachedPrepared = prepared
            return prepared
        }
    }
}

private struct StreamingCaretView: View {
    let reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            Text(verbatim: "▏")
                .font(.body)
                .foregroundColor(.secondary)
        } else {
            TimelineView(.periodic(from: .now, by: 0.55)) { tick in
                let visible = Int(tick.date.timeIntervalSinceReferenceDate / 0.55).isMultiple(of: 2)
                Text(verbatim: "▏")
                    .font(.body)
                    .foregroundColor(visible ? .secondary : .clear)
            }
        }
    }
}

private extension UIColor {
    convenience init(rippleHex hex: Int) {
        self.init(
            red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: 1
        )
    }
}
