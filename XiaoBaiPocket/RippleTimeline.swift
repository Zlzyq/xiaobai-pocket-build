import SwiftUI
import UIKit

// Measure the latest answer's text position independently of tool/activity
// steps above it, and expose the marker for regression verification.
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
        }
    }
}

// Only publish changes to the anchor and return button. Geometry can
// change on every scroll frame without invalidating the message list.
final class TimelineFollow: ObservableObject {
    fileprivate weak var endMarker: UIView?
    fileprivate weak var replyMarker: TimelineMarker.Marker?
    private(set) var liveID: String?
    private(set) var finishingID: String?

    func track(_ id: String?) {
        guard id != liveID else { return }
        // The last packet may contain both the bulk of the text and "done".
        finishingID = id == nil ? liveID : nil
        if id != nil { explicitFollow = false }
        liveID = id
    }

    private(set) var explicitFollow = false
    private var deferPublishing = false
    private var pendingPublish = false
    private(set) var showReturn = false {
        didSet { if showReturn != oldValue { notifyObservers() } }
    }
    private(set) var pinned = true {
        didSet { if pinned != oldValue { notifyObservers() } }
    }
    private(set) var dragging = false
    private(set) var gap: CGFloat = 0
    private var towardEnd: CGFloat = 0
    private var previous: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0
    private var viewportHeight: CGFloat = 0
    var canScroll: Bool { contentHeight > viewportHeight && viewportHeight > 0 }

    /// Defers `objectWillChange` to the next runloop turn while SwiftUI is mid-update
    /// (`updateUIViewController` / layout / safe-area passes), avoiding
    /// "Publishing changes from within view updates is not allowed" while preserving
    /// immediate synchronous publishing outside view updates.
    func performViewUpdate(_ body: () -> Void) {
        let previous = deferPublishing
        deferPublishing = true
        defer { deferPublishing = previous }
        body()
    }

    private func notifyObservers() {
        if deferPublishing {
            guard !pendingPublish else { return }
            pendingPublish = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingPublish = false
                self.objectWillChange.send()
            }
        } else {
            objectWillChange.send()
        }
    }

    func resetForConversation(liveID: String?) {
        endMarker = nil
        replyMarker = nil
        self.liveID = liveID
        finishingID = nil
        explicitFollow = false
        dragging = false
        gap = 0
        towardEnd = 0
        previous = 0
        if !pinned { pinned = true }
        if showReturn { showReturn = false }
    }

    // Update viewport metrics from the UIKit scroll view without ever auto-resuming.
    func syncViewport(gap distance: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) {
        self.contentHeight = contentHeight
        self.viewportHeight = viewportHeight
        gap = distance
        updateButton()
    }

    func firstPageAdvance(id: String, y: CGFloat, height: CGFloat, measuredEnd: Bool) -> CGFloat? {
        guard pinned, !explicitFollow, id == liveID || id == finishingID, viewportHeight > 0 else { return nil }
        // Leave up to one quarter of the screen for the prompt. The rest
        // is a stable reading area even if the tail hasn't finished measuring yet.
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
        measure(measuredEnd ? distance : max(2, distance), resized: resized)
        return resized && pinned && measuredEnd && abs(gap) > 1
    }

    private func updateButton() {
        let needed = !pinned && gap > 1
        if needed != showReturn { showReturn = needed }
    }

    func pause() {
        if pinned { pinned = false }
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
    case detail(RippleActivityDetailPayload)

    var id: String {
        switch self {
        case let .selection(text): return "selection:\(text.hashValue)"
        case let .usage(report): return "usage:\(report.total):\(report.config)"
        case let .detail(payload): return "detail:\(payload.id):\(payload.text.hashValue)"
        }
    }
}

private enum TimelineItemID: Hashable, Sendable {
    case earlier
    case message(String)
    case footer
}

private struct TimelineFooterState: Equatable {
    let showSkeleton: Bool
    let approval: Bool
    let historyOffline: Bool
    let wait: String
    let retry: Bool
    let retryLabel: String?
    let checkingDelivery: Bool
    let queued: String

    var isVisible: Bool {
        showSkeleton || approval || historyOffline || !wait.isEmpty || !queued.isEmpty
    }
}

private struct TimelineItemSignature: Equatable {
    let id: TimelineItemID
    let line: RippleLine?
    let showToolbar: Bool
    let isReadingReply: Bool
    let activityState: RippleActivityState
    let fileNotice: String
    let mediaSignature: Int
    let documentSignature: Int
    let footer: TimelineFooterState?
}

private struct TimelineEnvironmentSnapshot: Equatable {
    let colorScheme: ColorScheme
    let dynamicTypeSize: DynamicTypeSize
    let reduceMotion: Bool
    let tint: Color
}

// Each cell owns a single reused UIHostingController so CollectionViewChatLayout
// gets synchronous, exact SwiftUI fitting heights during reconfigureItems without
// Auto Layout constraint loops or stale 1-frame measurements.
private final class RippleTimelineCell: UICollectionViewCell {
    static let reuseIdentifier = "RippleTimelineCell"
    private var host: UIHostingController<AnyView>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(view: AnyView, parent: UIViewController) {
        if let host {
            host.rootView = view
        } else {
            let hc = UIHostingController(rootView: view)
            if #available(iOS 16.4, *) { hc.safeAreaRegions = [] }
            hc.view.backgroundColor = .clear
            hc.view.translatesAutoresizingMaskIntoConstraints = false
            parent.addChild(hc)
            contentView.addSubview(hc.view)
            NSLayoutConstraint.activate([
                hc.view.topAnchor.constraint(equalTo: contentView.topAnchor),
                hc.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                hc.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                hc.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
            hc.didMove(toParent: parent)
            host = hc
        }
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        guard let copy = layoutAttributes.copy() as? UICollectionViewLayoutAttributes else {
            return super.preferredLayoutAttributesFitting(layoutAttributes)
        }
        let width = max(1, copy.size.width)
        let height: CGFloat
        if let host {
            let fitted = host.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
            height = fitted.height.isFinite ? max(1, ceil(fitted.height)) : 44
        } else {
            height = max(1, ceil(copy.size.height))
        }
        copy.size = CGSize(width: width, height: height)
        return copy
    }

    deinit {
        guard let hc = host else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                hc.willMove(toParent: nil)
                hc.viewIfLoaded?.removeFromSuperview()
                hc.removeFromParent()
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    hc.willMove(toParent: nil)
                    hc.viewIfLoaded?.removeFromSuperview()
                    hc.removeFromParent()
                }
            }
        }
    }
}

// Native UIKit UICollectionView powered by ekazaev/ChatLayout.
// Replaces SwiftUI ScrollView+LazyVStack and the async KVO offset probe with
// synchronous layout-pass offset compensation and authoritative UIScrollViewDelegate.
@MainActor
private final class TimelineCollectionViewController: UIViewController, UICollectionViewDelegate, ChatLayoutDelegate, UIGestureRecognizerDelegate {
    private let chatLayout = CollectionViewChatLayout()
    private let fadeContainer = UIView()
    private let topFadeMask = CAGradientLayer()
    private(set) var collectionView: UICollectionView!
    private var dataSource: ChatLayoutDiffableDataSource<Int, TimelineItemID>!

    private var scene: RippleScene
    private var follow: TimelineFollow
    private var env: TimelineEnvironmentSnapshot
    private var onSheet: (MessageSheet) -> Void
    private var onBlankTap: () -> Void

    private var appliedGeneration: Int = -1
    private var hadLines = false
    private var itemOrder: [TimelineItemID] = []
    private var itemMap: [TimelineItemID: TimelineItemSignature] = [:]
    private var activityStates: [String: RippleActivityState] = [:]
    private var fileNotices: [String: String] = [:]

    private var dockInset: CGFloat = 0
    private var lastBoundsWidth: CGFloat = 0
    private var lastBoundsHeight: CGFloat = 0
    private var lastAdjustedInset: UIEdgeInsets = .zero
    private var needsInitialBottomScroll = false
    private var pendingFocusID: String?
    private var pagingAnchorLineID: String?

    private var isUserInteracting = false
    private var dragStartOffsetY: CGFloat = 0
    private var lastDragOffsetY: CGFloat = 0
    private var downwardDragPoints: CGFloat = 0
    private var upwardDragPoints: CGFloat = 0
    private var reachedBottomDuringGesture = false
    private var isProgrammaticScroll = false
    private var pendingReconfigureIDs = Set<TimelineItemID>()
    private var reconfigureScheduled = false
    private var lastStreamCommitAt: CFTimeInterval = 0
    private var pendingStreamFlush: DispatchWorkItem?
    private var latestPendingStreamArgs: (
        scene: RippleScene, meta: RippleMeta, lines: [RippleLine],
        generation: Int, focus: String?, dockInset: CGFloat,
        env: TimelineEnvironmentSnapshot,
        onSheet: (MessageSheet) -> Void, onBlankTap: () -> Void
    )?
    private var keyboardObserver: NSObjectProtocol?

    private var latestMeta: RippleMeta
    private var latestLines: [RippleLine] = []
    private var latestToolbarID: String?
    private var latestReplyID: String?

    init(
        scene: RippleScene,
        meta: RippleMeta,
        follow: TimelineFollow,
        env: TimelineEnvironmentSnapshot,
        onSheet: @escaping (MessageSheet) -> Void,
        onBlankTap: @escaping () -> Void
    ) {
        self.scene = scene
        self.latestMeta = meta
        self.follow = follow
        self.env = env
        self.onSheet = onSheet
        self.onBlankTap = onBlankTap
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        chatLayout.settings.interItemSpacing = 12
        chatLayout.settings.interSectionSpacing = 0
        chatLayout.settings.additionalInsets = UIEdgeInsets(top: 18, left: 21, bottom: 28, right: 21)
        chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
        chatLayout.keepContentAtBottomOfVisibleArea = false
        chatLayout.processOnlyVisibleItemsOnAnimatedBatchUpdates = false
        chatLayout.delegate = self

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: chatLayout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.keyboardDismissMode = .interactive
        collectionView.contentInsetAdjustmentBehavior = .always
        collectionView.automaticallyAdjustsScrollIndicatorInsets = true
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Soft variable blur behind the floating top header and status bar.
            collectionView.topEdgeEffect.style = .soft
        }
        #endif
        collectionView.isPrefetchingEnabled = false
        if #available(iOS 16.0, *) {
            // Reconfigurations are explicitly routed through ChatLayoutDiffableDataSource
            // so ChatLayout stays in complete control of offset compensation.
            collectionView.selfSizingInvalidation = .disabled
        }
        collectionView.register(RippleTimelineCell.self, forCellWithReuseIdentifier: RippleTimelineCell.reuseIdentifier)
        collectionView.delegate = self

        let blankTap = UITapGestureRecognizer(target: self, action: #selector(handleBlankTap(_:)))
        blankTap.cancelsTouchesInView = false
        blankTap.delaysTouchesBegan = false
        blankTap.delaysTouchesEnded = false
        blankTap.delegate = self
        collectionView.addGestureRecognizer(blankTap)

        fadeContainer.translatesAutoresizingMaskIntoConstraints = false
        fadeContainer.backgroundColor = .clear
        topFadeMask.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.28).cgColor,
            UIColor.black.cgColor,
            UIColor.black.cgColor
        ]
        fadeContainer.layer.mask = topFadeMask
        view.addSubview(fadeContainer)
        NSLayoutConstraint.activate([
            fadeContainer.topAnchor.constraint(equalTo: view.topAnchor),
            fadeContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            fadeContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fadeContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        fadeContainer.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: fadeContainer.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: fadeContainer.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: fadeContainer.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: fadeContainer.bottomAnchor)
        ])

        dataSource = ChatLayoutDiffableDataSource<Int, TimelineItemID>(collectionView: collectionView, cellProvider: { [weak self] cv, indexPath, itemID in
            guard let self,
                  let cell = cv.dequeueReusableCell(withReuseIdentifier: RippleTimelineCell.reuseIdentifier, for: indexPath) as? RippleTimelineCell,
                  let sig = self.itemMap[itemID] else {
                return UICollectionViewCell()
            }
            cell.configure(view: self.makeCellView(for: sig), parent: self)
            return cell
        })

        // Pre-pin BEFORE UIKit's keyboard spring animation starts whenever the reader
        // is visually at the bottom (including after manually scrolling down without
        // tapping ↓), so messages push up in 120Hz lockstep with the keyboard.
        keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillShowNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isViewLoaded, self.collectionView.bounds.height > 1,
                      !self.follow.pinned, !self.itemOrder.isEmpty else { return }
                if self.distanceToBottom() <= 64 {
                    self.follow.resume(explicit: true)
                    self.chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
                }
            }
        }
    }

    deinit {
        pendingStreamFlush?.cancel()
        if let keyboardObserver {
            NotificationCenter.default.removeObserver(keyboardObserver)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = collectionView.bounds.width
        let height = collectionView.bounds.height
        guard width > 1, height > 1 else { return }
        follow.performViewUpdate {
            layoutTimelineBounds(width: width, height: height)
        }
    }

    private func updateTopFadeMask() {
        let bounds = fadeContainer.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }
        let safeTop = view.safeAreaInsets.top
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topFadeMask.frame = bounds
        if safeTop > 12 {
            // Smoothly dissolve scrolled message text before it passes under the
            // floating top bar & status bar while keeping the wallpaper unmasked.
            let clearStop = max(0, min(0.95, (safeTop - 30) / bounds.height))
            let midStop = max(clearStop, min(0.97, (safeTop - 10) / bounds.height))
            let fullStop = max(midStop, min(0.99, (safeTop + 12) / bounds.height))
            topFadeMask.locations = [
                NSNumber(value: Double(clearStop)),
                NSNumber(value: Double(midStop)),
                NSNumber(value: Double(fullStop)),
                NSNumber(value: 1.0)
            ]
        } else {
            topFadeMask.locations = [0, 0, 0, 1]
        }
        CATransaction.commit()
    }

    private func layoutTimelineBounds(width: CGFloat, height: CGFloat) {
        updateTopFadeMask()
        let horizontalInset = max(21, floor((width - 720) / 2))
        let desiredInsets = UIEdgeInsets(top: 18, left: horizontalInset, bottom: 28, right: horizontalInset)
        if chatLayout.settings.additionalInsets != desiredInsets {
            chatLayout.settings.additionalInsets = desiredInsets
        }

        let prevHeight = lastBoundsHeight
        let prevInset = lastAdjustedInset
        let widthChanged = abs(width - lastBoundsWidth) > 0.5
        let heightChanged = abs(height - prevHeight) > 0.5
        let insetChanged = collectionView.adjustedContentInset != prevInset
        lastBoundsWidth = width
        lastBoundsHeight = height
        lastAdjustedInset = collectionView.adjustedContentInset

        if let focusID = pendingFocusID, let idx = dataSource.indexPath(for: .message(focusID)) {
            pendingFocusID = nil
            needsInitialBottomScroll = false
            follow.pause()
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
            scrollToItem(idx, position: .centeredVertically, animated: false)
            syncMetricsFromScrollView()
            return
        }

        if needsInitialBottomScroll && !itemOrder.isEmpty {
            needsInitialBottomScroll = false
            scrollToBottomImmediately()
            return
        }

        // When the keyboard rises or composer grows while the reader is already
        // visually at the bottom (including after manually scrolling down without
        // tapping the return arrow), re-pin and push the bottom messages above the bar.
        let viewportShrank = (prevHeight > 1 && height < prevHeight - 0.5) ||
            (collectionView.adjustedContentInset.bottom > prevInset.bottom + 0.5)
        let wasVisuallyAtBottom: Bool = {
            guard prevHeight > 1 else { return false }
            let prevMinY = -prevInset.top
            let prevMaxY = max(prevMinY, contentHeight() + prevInset.bottom - prevHeight)
            let prevGap = max(0, prevMaxY - collectionView.contentOffset.y)
            return prevGap <= 64
        }()
        if viewportShrank && !follow.pinned && wasVisuallyAtBottom && !itemOrder.isEmpty {
            follow.resume(explicit: true)
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
        }

        // Keep the latest message pinned cleanly across keyboard transitions,
        // safe-area bar updates, dock height changes, and rotation when follow is active.
        if (heightChanged || widthChanged || insetChanged) && follow.pinned && (!isUserInteracting || reachedBottomDuringGesture) && !itemOrder.isEmpty {
            if widthChanged {
                collectionView.layoutIfNeeded()
            }
            anchorToBottomSynchronously()
        } else {
            syncMetricsFromScrollView()
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        guard isViewLoaded, collectionView.bounds.height > 1 else { return }
        updateTopFadeMask()
        follow.performViewUpdate {
            let prevInset = lastAdjustedInset
            if collectionView.adjustedContentInset != prevInset {
                let insetGrew = collectionView.adjustedContentInset.bottom > prevInset.bottom + 0.5
                if insetGrew && !follow.pinned && !itemOrder.isEmpty {
                    let prevMinY = -prevInset.top
                    let prevMaxY = max(prevMinY, contentHeight() + prevInset.bottom - collectionView.bounds.height)
                    let prevGap = max(0, prevMaxY - collectionView.contentOffset.y)
                    if prevGap <= 64 {
                        follow.resume(explicit: true)
                        chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
                    }
                }
                lastAdjustedInset = collectionView.adjustedContentInset
                if follow.pinned && (!isUserInteracting || reachedBottomDuringGesture) && !itemOrder.isEmpty {
                    anchorToBottomSynchronously()
                } else {
                    syncMetricsFromScrollView()
                }
            }
        }
    }

    // MARK: - Gesture Recognizer

    @objc private func handleBlankTap(_ sender: UITapGestureRecognizer) {
        guard sender.state == .ended else { return }
        onBlankTap()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current = touch.view
        while let v = current, v !== collectionView {
            if v is UIControl || v is UITextView { return false }
            current = v.superview
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: - Public Update Entry

    func update(
        scene: RippleScene,
        meta: RippleMeta,
        lines: [RippleLine],
        generation: Int,
        focus: String?,
        dockInset: CGFloat,
        env: TimelineEnvironmentSnapshot,
        onSheet: @escaping (MessageSheet) -> Void,
        onBlankTap: @escaping () -> Void
    ) {
        self.scene = scene
        self.latestMeta = meta
        self.latestLines = lines
        let envChanged = self.env != env
        self.env = env
        self.onSheet = onSheet
        self.onBlankTap = onBlankTap

        let insetChanged = abs(self.dockInset - dockInset) > 0.5
        if insetChanged {
            self.dockInset = dockInset
            applyDockInset(dockInset)
        }

        let conversationChanged = appliedGeneration != generation
        let becamePopulated = !hadLines && !lines.isEmpty
        let previousFirstLineID = latestFirstLineID()

        let reply = lines.last(where: { !$0.pending && !$0.user })
        let liveID = reply?.live == true ? reply?.id : nil
        latestReplyID = reply?.id
        latestToolbarID = (!meta.streaming && lines.last?.offersToolbar == true) ? lines.last?.id : nil

        if conversationChanged {
            appliedGeneration = generation
            pendingStreamFlush?.cancel()
            pendingStreamFlush = nil
            latestPendingStreamArgs = nil
            lastStreamCommitAt = 0
            activityStates.removeAll()
            fileNotices.removeAll()
            pagingAnchorLineID = nil
            pendingFocusID = nil
            isUserInteracting = false
            downwardDragPoints = 0
            upwardDragPoints = 0
            reachedBottomDuringGesture = false
            follow.resetForConversation(liveID: liveID)
        } else {
            follow.track(liveID)
        }
        hadLines = !lines.isEmpty

        // Auto-expand live thinking while no answer text has arrived yet.
        // The instant answer text starts streaming OR the turn finishes, auto-collapse
        // BOTH the expanded thinking detail and the steps container (unless the user
        // manually toggled it open).
        let autoExpand = UserDefaults.standard.object(forKey: "ripple.progress.expand") as? Bool ?? true
        for line in lines where line.activity != nil {
            guard let activity = line.activity else { continue }
            var st = activityStates[line.id] ?? RippleActivityState()
            let hasAnswer = !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let shouldCollapse = !line.live || hasAnswer

            if shouldCollapse {
                if !st.autoCollapsed && !st.userToggledExpanded && !st.userToggledTool {
                    st.manualExpanded = false
                    st.openTool = ""
                    st.autoCollapsed = true
                }
            } else if autoExpand {
                if st.manualExpanded == nil && !st.userToggledExpanded {
                    st.manualExpanded = true
                }
                if !st.userToggledTool {
                    if let liveThink = activity.tools.last(where: { $0.kind == "thinking" && $0.status == "running" && !($0.input ?? "").isEmpty }) {
                        st.openTool = liveThink.id
                    }
                }
            }
            activityStates[line.id] = st
        }
        // Prune state for removed lines.
        let activeLineIDs = Set(lines.map(\.id))
        if !activityStates.isEmpty {
            activityStates = activityStates.filter { activeLineIDs.contains($0.key) }
        }
        if !fileNotices.isEmpty {
            fileNotices = fileNotices.filter { activeLineIDs.contains($0.key) }
        }

        let (nextOrder, nextMap) = buildItems(meta: meta, lines: lines)
        let focusTarget: String? = {
            if let focus, lines.contains(where: { $0.id == focus }), scene.takeFocus(focus) {
                return focus
            }
            return nil
        }()

        // Detect full reload cases: conversation switch, initial empty->populated, or first render.
        let needsFullReload = conversationChanged || becamePopulated || dataSource.snapshot == nil

        if needsFullReload {
            let snapshot = makeSnapshot(for: nextOrder)
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = focusTarget == nil
            isProgrammaticScroll = true
            UIView.performWithoutAnimation {
                self.dataSource.applySnapshotUsingReloadData(snapshot, commitAlongsideUpdates: {
                    self.itemOrder = nextOrder
                    self.itemMap = nextMap
                })
            }
            isProgrammaticScroll = false
            if let focusTarget {
                pagingAnchorLineID = nil
                follow.pause()
                chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
                if collectionView.window != nil && collectionView.bounds.height > 1,
                   let idx = dataSource.indexPath(for: .message(focusTarget)) {
                    collectionView.layoutIfNeeded()
                    scrollToItem(idx, position: .centeredVertically, animated: false)
                    syncMetricsFromScrollView()
                } else {
                    pendingFocusID = focusTarget
                }
            } else if !nextOrder.isEmpty {
                if collectionView.window != nil && collectionView.bounds.height > 1 {
                    needsInitialBottomScroll = false
                    scrollToBottomImmediately()
                } else {
                    needsInitialBottomScroll = true
                }
            } else {
                needsInitialBottomScroll = false
                syncMetricsFromScrollView()
            }
            return
        }

        // Detect history prepend ("查看更早的消息").
        let prependedAnchorID: String? = {
            let candidate = pagingAnchorLineID ?? previousFirstLineID
            guard let anchor = candidate,
                  let newFirst = lines.first?.id,
                  anchor != newFirst,
                  activeLineIDs.contains(anchor) else {
                return nil
            }
            return anchor
        }()

        // Capture reading position of the reply text body BEFORE applying changes,
        // so removing a progress header or activity row above it never shifts text.
        let replyBodyBefore = measureReplyBody(for: reply?.id)
        let prependOffsetBefore: CGFloat? = {
            guard let anchor = prependedAnchorID,
                  let oldIdx = dataSource.indexPath(for: .message(anchor)),
                  let attrs = chatLayout.layoutAttributesForItem(at: oldIdx) else {
                return nil
            }
            return attrs.frame.minY - (collectionView.contentOffset.y + collectionView.adjustedContentInset.top)
        }()

        let snapshot = makeDiffSnapshot(nextOrder: nextOrder, nextMap: nextMap, forceReconfigureAll: envChanged)
        let hasChanges = nextOrder != itemOrder || envChanged || nextOrder.contains { itemMap[$0] != nextMap[$0] }

        // Coalesce pure streaming-token growth at ~85ms (~12Hz) so UICollectionView never
        // runs 4x synchronous layoutIfNeeded() passes per token while still flushing the
        // very first answer token and every structural transition immediately at 0ms.
        if hasChanges, !envChanged, !insetChanged, focusTarget == nil, prependedAnchorID == nil,
           nextOrder == itemOrder, let liveID,
           let oldSig = itemMap[.message(liveID)], let newSig = nextMap[.message(liveID)],
           !(oldSig.line?.text ?? "").isEmpty, !(newSig.line?.text ?? "").isEmpty,
           oldSig.line?.live == true, newSig.line?.live == true,
           oldSig.activityState == newSig.activityState,
           oldSig.line?.text != newSig.line?.text {
            let now = CACurrentMediaTime()
            let remaining = 0.085 - (now - lastStreamCommitAt)
            if remaining > 0.005 {
                latestPendingStreamArgs = (scene, meta, lines, generation, focus, dockInset, env, onSheet, onBlankTap)
                if pendingStreamFlush == nil {
                    let item = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.pendingStreamFlush = nil
                        guard let args = self.latestPendingStreamArgs else { return }
                        self.latestPendingStreamArgs = nil
                        self.follow.performViewUpdate {
                            self.update(
                                scene: args.scene, meta: args.meta, lines: args.lines,
                                generation: args.generation, focus: args.focus, dockInset: args.dockInset,
                                env: args.env, onSheet: args.onSheet, onBlankTap: args.onBlankTap
                            )
                        }
                    }
                    pendingStreamFlush = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: item)
                }
                return
            }
            lastStreamCommitAt = now
        }
        pendingStreamFlush?.cancel()
        pendingStreamFlush = nil
        latestPendingStreamArgs = nil

        if hasChanges {
            let checkFirstPage = follow.pinned && !follow.explicitFollow && !isUserInteracting &&
                reply != nil && (reply?.id == follow.liveID || reply?.id == follow.finishingID)

            // Only let ChatLayout auto-pull to bottom during batch update when we
            // truly want to stay pinned to bottom (NOT during first-page overflow check,
            // NOT during prepend, and NEVER when the reader has paused follow).
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates =
                follow.pinned && !isUserInteracting && prependedAnchorID == nil && focusTarget == nil && !checkFirstPage

            let guardProgrammatic = !isUserInteracting
            if guardProgrammatic { isProgrammaticScroll = true }
            UIView.performWithoutAnimation {
                self.dataSource.apply(snapshot, animatingDifferences: false, commitAlongsideUpdates: {
                    self.itemOrder = nextOrder
                    self.itemMap = nextMap
                })
                self.collectionView.layoutIfNeeded()
            }
            if guardProgrammatic { isProgrammaticScroll = false }

            if let focusTarget, let idx = dataSource.indexPath(for: .message(focusTarget)) {
                pagingAnchorLineID = nil
                follow.pause()
                chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
                scrollToItem(idx, position: .centeredVertically, animated: false)
                syncMetricsFromScrollView()
                return
            }

            if let anchor = prependedAnchorID {
                pagingAnchorLineID = nil
                follow.pause()
                chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
                if let newIdx = dataSource.indexPath(for: .message(anchor)) {
                    let preserved = prependOffsetBefore ?? 0
                    let snap = ChatLayoutPositionSnapshot(indexPath: newIdx, edge: .top, offset: preserved)
                    isProgrammaticScroll = true
                    UIView.performWithoutAnimation {
                        self.chatLayout.restoreContentOffset(with: snap)
                        self.collectionView.layoutIfNeeded()
                    }
                    isProgrammaticScroll = false
                }
                syncMetricsFromScrollView()
                return
            }

            // Reconcile first-page long-reply pause vs short-reply bottom anchor vs reading stability.
            reconcileAfterUpdate(replyID: reply?.id, replyBodyBefore: replyBodyBefore, checkFirstPage: checkFirstPage)
        } else if let focusTarget, let idx = dataSource.indexPath(for: .message(focusTarget)) {
            pagingAnchorLineID = nil
            follow.pause()
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
            scrollToItem(idx, position: .centeredVertically, animated: false)
            syncMetricsFromScrollView()
        } else if insetChanged && follow.pinned && !isUserInteracting {
            anchorToBottomSynchronously()
        } else {
            syncMetricsFromScrollView()
        }
    }

    func handleLocalSubmission() {
        guard !latestMeta.streaming else { return }
        pagingAnchorLineID = nil
        follow.resume(explicit: false)
        chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
        if !itemOrder.isEmpty {
            anchorToBottomSynchronously()
        }
    }

    func scrollToBottomFromButton(animated: Bool) {
        follow.resume(explicit: true)
        chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
        guard !itemOrder.isEmpty else { return }
        collectionView.layoutIfNeeded()
        let targetY = maxOffsetY()
        if !animated {
            scrollToBottomImmediately()
            return
        }
        isProgrammaticScroll = true
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.collectionView.contentOffset = CGPoint(x: self.collectionView.contentOffset.x, y: targetY)
        } completion: { [weak self] finished in
            guard let self else { return }
            self.isProgrammaticScroll = false
            if finished && self.follow.pinned && !self.isUserInteracting {
                self.scrollToBottomImmediately()
            } else {
                self.syncMetricsFromScrollView()
            }
        }
    }

    // MARK: - Cell Actions & Reconfiguration

    private func updateActivityState(for lineID: String, state: RippleActivityState) {
        guard activityStates[lineID] != state else { return }
        activityStates[lineID] = state
        scheduleCellReconfigure(.message(lineID))
    }

    private func updateFileNotice(for lineID: String, notice: String) {
        guard (fileNotices[lineID] ?? "") != notice else { return }
        if notice.isEmpty { fileNotices.removeValue(forKey: lineID) }
        else { fileNotices[lineID] = notice }
        scheduleCellReconfigure(.message(lineID))
    }

    private func scheduleCellReconfigure(_ id: TimelineItemID) {
        pendingReconfigureIDs.insert(id)
        guard !reconfigureScheduled else { return }
        reconfigureScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reconfigureScheduled = false
            let ids = self.pendingReconfigureIDs
            self.pendingReconfigureIDs.removeAll()
            self.applyLocalReconfigure(ids)
        }
    }

    private func applyLocalReconfigure(_ ids: Set<TimelineItemID>) {
        guard !ids.isEmpty, dataSource.snapshot != nil else { return }
        let (nextOrder, nextMap) = buildItems(meta: latestMeta, lines: latestLines)
        var changed: [TimelineItemID] = []
        for id in ids where nextMap[id] != nil && itemMap[id] != nil {
            if itemMap[id] != nextMap[id] {
                changed.append(id)
            }
        }
        guard !changed.isEmpty else { return }
        // Never yank the user to the bottom when they expand/collapse a thinking step.
        let topSnapshot = !follow.pinned ? chatLayout.getContentOffsetSnapshot(from: .top) : nil
        chatLayout.keepContentOffsetAtBottomOnBatchUpdates = follow.pinned && !isUserInteracting
        var snapshot = makeSnapshot(for: nextOrder)
        snapshot.reconfigureItems(changed)
        isProgrammaticScroll = true
        UIView.performWithoutAnimation {
            self.dataSource.apply(snapshot, animatingDifferences: false, commitAlongsideUpdates: {
                self.itemOrder = nextOrder
                self.itemMap = nextMap
            })
            self.collectionView.layoutIfNeeded()
            if let topSnapshot, !self.follow.pinned, !self.isUserInteracting {
                self.chatLayout.restoreContentOffset(with: topSnapshot)
                self.collectionView.layoutIfNeeded()
            }
        }
        isProgrammaticScroll = false
        syncMetricsFromScrollView()
    }

    // MARK: - Reading Position & Bottom Anchoring

    private func measureReplyBody(for replyID: String?) -> (id: String, y: CGFloat, frame: CGRect)? {
        guard let replyID,
              let marker = follow.replyMarker,
              marker.replyID == replyID,
              marker.window != nil,
              marker.isDescendant(of: collectionView),
              marker.bounds.height > 0 else {
            return nil
        }
        let frame = marker.convert(marker.bounds, to: collectionView)
        let y = frame.minY - collectionView.contentOffset.y - collectionView.adjustedContentInset.top
        return (replyID, y, frame)
    }

    private func reconcileAfterUpdate(
        replyID: String?,
        replyBodyBefore: (id: String, y: CGFloat, frame: CGRect)?,
        checkFirstPage: Bool
    ) {
        syncMetricsFromScrollView()
        guard !isUserInteracting else { return }

        if checkFirstPage, let after = measureReplyBody(for: replyID) {
            if let advance = follow.firstPageAdvance(
                id: after.id,
                y: after.y,
                height: after.frame.height,
                measuredEnd: true
            ) {
                follow.pause()
                chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
                if advance > 1 {
                    let targetY = min(maxOffsetY(), max(minOffsetY(), collectionView.contentOffset.y + advance))
                    setContentOffsetSilently(CGPoint(x: collectionView.contentOffset.x, y: targetY))
                }
                syncMetricsFromScrollView()
                return
            }
        }

        if follow.pinned {
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
            anchorToBottomSynchronously()
            return
        }

        // User is paused reading: if the activity/progress block ABOVE the reply
        // text changed height (e.g. progress label cleared on completion), keep
        // the text body at the exact same vertical coordinate on screen.
        if let before = replyBodyBefore,
           let after = measureReplyBody(for: replyID),
           before.id == after.id {
            let visibleHeight = visibleViewportHeight()
            let wasInReadingArea = before.y <= visibleHeight * 0.65 && before.y + before.frame.height > 0
            let shift = after.y - before.y
            if wasInReadingArea && abs(shift) > 0.5 {
                let targetY = min(maxOffsetY(), max(minOffsetY(), collectionView.contentOffset.y + shift))
                if abs(targetY - collectionView.contentOffset.y) > 0.5 {
                    setContentOffsetSilently(CGPoint(x: collectionView.contentOffset.x, y: targetY))
                }
            }
        }
        syncMetricsFromScrollView()
    }

    private func applyDockInset(_ inset: CGFloat) {
        let grew = inset > collectionView.contentInset.bottom + 0.5
        let wasAtBottom = collectionView.bounds.height > 1 && distanceToBottom() <= 64
        if grew && !follow.pinned && wasAtBottom && !itemOrder.isEmpty {
            follow.resume(explicit: true)
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
        }
        let shouldPin = follow.pinned && (!isUserInteracting || reachedBottomDuringGesture)
        isProgrammaticScroll = true
        collectionView.contentInset.bottom = inset
        collectionView.verticalScrollIndicatorInsets.bottom = inset
        isProgrammaticScroll = false
        if shouldPin && !itemOrder.isEmpty && collectionView.bounds.height > 1 {
            anchorToBottomSynchronously()
        } else {
            syncMetricsFromScrollView()
        }
    }

    private func scrollToBottomImmediately() {
        guard !itemOrder.isEmpty, collectionView.bounds.height > 1 else { return }
        isProgrammaticScroll = true
        UIView.performWithoutAnimation {
            self.collectionView.layoutIfNeeded()
            let lastIdx = IndexPath(item: self.itemOrder.count - 1, section: 0)
            let snap = ChatLayoutPositionSnapshot(indexPath: lastIdx, edge: .bottom)
            self.chatLayout.restoreContentOffset(with: snap)
            self.collectionView.layoutIfNeeded()
            // Perform one second pass if bottom self-sizing cells refined the
            // total content height on first appearance.
            if self.distanceToBottom() > 1 {
                self.chatLayout.restoreContentOffset(with: snap)
                self.collectionView.layoutIfNeeded()
            }
            let targetY = self.maxOffsetY()
            if abs(self.collectionView.contentOffset.y - targetY) > 0.5 {
                self.collectionView.contentOffset = CGPoint(x: self.collectionView.contentOffset.x, y: targetY)
            }
        }
        isProgrammaticScroll = false
        syncMetricsFromScrollView()
    }

    private func anchorToBottomSynchronously() {
        guard !itemOrder.isEmpty, collectionView.bounds.height > 1 else { return }
        let targetY = maxOffsetY()
        if abs(collectionView.contentOffset.y - targetY) > 0.5 {
            setContentOffsetSilently(CGPoint(x: collectionView.contentOffset.x, y: targetY))
            collectionView.layoutIfNeeded()
            let refinedY = maxOffsetY()
            if abs(collectionView.contentOffset.y - refinedY) > 0.5 {
                setContentOffsetSilently(CGPoint(x: collectionView.contentOffset.x, y: refinedY))
            }
        }
        syncMetricsFromScrollView()
    }

    private func scrollToItem(_ indexPath: IndexPath, position: UICollectionView.ScrollPosition, animated: Bool) {
        isProgrammaticScroll = true
        collectionView.scrollToItem(at: indexPath, at: position, animated: animated)
        if !animated { collectionView.layoutIfNeeded() }
        isProgrammaticScroll = false
    }

    private func setContentOffsetSilently(_ offset: CGPoint) {
        isProgrammaticScroll = true
        collectionView.contentOffset = offset
        isProgrammaticScroll = false
    }

    // MARK: - Scroll Metrics

    private func minOffsetY() -> CGFloat {
        -collectionView.adjustedContentInset.top
    }

    private func visibleViewportHeight() -> CGFloat {
        max(0, collectionView.bounds.height - collectionView.adjustedContentInset.top - collectionView.adjustedContentInset.bottom)
    }

    private func contentHeight() -> CGFloat {
        max(chatLayout.collectionViewContentSize.height, collectionView.contentSize.height)
    }

    private func maxOffsetY() -> CGFloat {
        max(minOffsetY(), contentHeight() + collectionView.adjustedContentInset.bottom - collectionView.bounds.height)
    }

    private func distanceToBottom() -> CGFloat {
        max(0, maxOffsetY() - collectionView.contentOffset.y)
    }

    private func syncMetricsFromScrollView() {
        let visible = visibleViewportHeight()
        guard visible > 1 else { return }
        follow.syncViewport(gap: distanceToBottom(), contentHeight: contentHeight(), viewportHeight: visible)
    }

    // MARK: - UIScrollViewDelegate (Authoritative Native Tracking)

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isUserInteracting = true
        dragStartOffsetY = scrollView.contentOffset.y
        lastDragOffsetY = scrollView.contentOffset.y
        downwardDragPoints = 0
        upwardDragPoints = 0
        reachedBottomDuringGesture = false
        // Only pause immediately if pulling upward away from the bottom (not rubber-banding at bottom).
        let pan = scrollView.panGestureRecognizer
        let maxY = maxOffsetY()
        if (pan.translation(in: scrollView).y > 0.5 || pan.velocity(in: scrollView).y > 10) &&
           scrollView.contentOffset.y < maxY - 2 {
            follow.pause()
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
        }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        follow.pause()
        chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
        return true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isProgrammaticScroll else { return }
        let currentY = scrollView.contentOffset.y
        let maxY = maxOffsetY()
        let gap = max(0, maxY - currentY)

        if scrollView.isDragging || scrollView.isTracking {
            let delta = currentY - lastDragOffsetY
            if delta < -0.5 && currentY < maxY - 2 {
                // Genuine upward scroll into history (ignore bottom overscroll rubber-band rebound).
                upwardDragPoints += -delta
                downwardDragPoints = 0
                reachedBottomDuringGesture = false
                if follow.pinned {
                    follow.pause()
                    chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
                }
            } else if delta > 0.5 {
                downwardDragPoints += delta
                if gap <= 24 {
                    reachedBottomDuringGesture = true
                }
            }
            lastDragOffsetY = currentY
        } else if scrollView.isDecelerating {
            if downwardDragPoints >= 4 && gap <= 24 {
                reachedBottomDuringGesture = true
            } else if follow.pinned && gap > 24 && upwardDragPoints > 4 {
                follow.pause()
                chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
            }
        }

        // Re-pin promptly once a manual downward scroll reaches the physical bottom
        // so immediately tapping the composer pushes messages up without waiting for full settle.
        if !follow.pinned && reachedBottomDuringGesture && gap <= 4 && !scrollView.isDragging {
            follow.resume(explicit: true)
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
        }

        syncMetricsFromScrollView()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            handleScrollSettled(scrollView)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        handleScrollSettled(scrollView)
    }

    private func handleScrollSettled(_ scrollView: UIScrollView) {
        isUserInteracting = false
        let gap = distanceToBottom()
        let netDownward = scrollView.contentOffset.y - dragStartOffsetY
        // Re-pin whenever the reader manually scrolled down to the bottom (tolerating rubber-band settle & bottom padding).
        if !follow.pinned && gap <= 44 && (reachedBottomDuringGesture || downwardDragPoints >= 6 || netDownward >= 4 || gap <= 8) && follow.canScroll {
            follow.resume(explicit: true)
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
        }
        downwardDragPoints = 0
        upwardDragPoints = 0
        reachedBottomDuringGesture = false
        syncMetricsFromScrollView()
    }

    // MARK: - ChatLayoutDelegate

    func alignmentForItem(_ chatLayout: CollectionViewChatLayout, at indexPath: IndexPath) -> ChatItemAlignment {
        .fullWidth
    }

    func sizeForItem(_ chatLayout: CollectionViewChatLayout, at indexPath: IndexPath) -> ItemSize {
        let width = max(120, chatLayout.layoutFrame.width)
        guard indexPath.item < itemOrder.count,
              let sig = itemMap[itemOrder[indexPath.item]] else {
            return .estimated(CGSize(width: width, height: 64))
        }
        return .estimated(CGSize(width: width, height: estimatedHeight(for: sig, width: width)))
    }

    func initialLayoutAttributesForInsertedItem(
        _ chatLayout: CollectionViewChatLayout,
        at indexPath: IndexPath,
        modifying originalAttributes: ChatLayoutAttributes,
        on state: InitialAttributesRequestType
    ) {
        // Keep insertions crisp without fade flashes during non-animated streaming updates.
        originalAttributes.alpha = 1
    }

    func finalLayoutAttributesForDeletedItem(
        _ chatLayout: CollectionViewChatLayout,
        at indexPath: IndexPath,
        modifying originalAttributes: ChatLayoutAttributes
    ) {
        originalAttributes.alpha = 1
    }

    private func estimatedHeight(for sig: TimelineItemSignature, width: CGFloat) -> CGFloat {
        switch sig.id {
        case .earlier:
            return 44
        case .footer:
            return 56
        case .message:
            guard let line = sig.line else { return 64 }
            var height: CGFloat = 24
            if let activity = line.activity, !activity.tools.isEmpty {
                height += 44
                let autoExpand = UserDefaults.standard.object(forKey: "ripple.progress.expand") as? Bool ?? true
                let expanded = sig.activityState.manualExpanded ?? (line.live && autoExpand)
                if expanded {
                    height += CGFloat(min(activity.tools.count, 12)) * 44
                    if !sig.activityState.openTool.isEmpty { height += 220 }
                }
            } else if !line.progress.isEmpty {
                height += 44
            }
            if let media = line.media, !media.isEmpty {
                height += media.count == 1 ? 220 : CGFloat((media.count + 1) / 2) * 128
            }
            if !line.text.isEmpty {
                let charsPerLine = max(14, Int(width / 17))
                let linesEstimate = max(1, (line.text.count / charsPerLine) + 1)
                height += min(1600, CGFloat(linesEstimate) * 26)
            }
            if let docs = line.documents, !docs.isEmpty {
                height += CGFloat(docs.count) * 64
            }
            if sig.showToolbar { height += 44 }
            return max(44, height)
        }
    }

    // MARK: - Snapshot & Cell Construction

    private func latestFirstLineID() -> String? {
        for id in itemOrder {
            if case let .message(lineID) = id { return lineID }
        }
        return nil
    }

    private func buildItems(meta: RippleMeta, lines: [RippleLine]) -> ([TimelineItemID], [TimelineItemID: TimelineItemSignature]) {
        var order: [TimelineItemID] = []
        var map: [TimelineItemID: TimelineItemSignature] = [:]
        order.reserveCapacity(lines.count + 2)

        if meta.earlier {
            let id = TimelineItemID.earlier
            order.append(id)
            map[id] = TimelineItemSignature(
                id: id, line: nil, showToolbar: false, isReadingReply: false,
                activityState: RippleActivityState(), fileNotice: "",
                mediaSignature: 0, documentSignature: 0, footer: nil
            )
        }

        for line in lines {
            let id = TimelineItemID.message(line.id)
            order.append(id)
            let mediaSig = computeMediaSignature(for: line)
            let docSig = computeDocumentSignature(for: line)
            map[id] = TimelineItemSignature(
                id: id,
                line: line,
                showToolbar: line.id == latestToolbarID,
                isReadingReply: line.id == latestReplyID,
                activityState: activityStates[line.id] ?? RippleActivityState(),
                fileNotice: fileNotices[line.id] ?? "",
                mediaSignature: mediaSig,
                documentSignature: docSig,
                footer: nil
            )
        }

        let footerState = TimelineFooterState(
            showSkeleton: meta.streaming && lines.last?.user == true && !lines.contains(where: { $0.live }),
            approval: meta.approval,
            historyOffline: scene.historyOffline,
            wait: meta.wait,
            retry: meta.retry,
            retryLabel: meta.retryLabel,
            checkingDelivery: meta.checkingDelivery == true,
            queued: meta.queued
        )
        if footerState.isVisible {
            let id = TimelineItemID.footer
            order.append(id)
            map[id] = TimelineItemSignature(
                id: id, line: nil, showToolbar: false, isReadingReply: false,
                activityState: RippleActivityState(), fileNotice: "",
                mediaSignature: 0, documentSignature: 0, footer: footerState
            )
        }

        return (order, map)
    }

    private func computeMediaSignature(for line: RippleLine) -> Int {
        guard let media = line.media, !media.isEmpty else { return 0 }
        var hasher = Hasher()
        for item in media {
            hasher.combine(item.id)
            hasher.combine(scene.messageImages[item.id] != nil)
            hasher.combine(scene.missingImages.contains(item.id))
        }
        return hasher.finalize()
    }

    private func computeDocumentSignature(for line: RippleLine) -> Int {
        guard let docs = line.documents, !docs.isEmpty else { return 0 }
        var hasher = Hasher()
        for doc in docs {
            hasher.combine(doc.id)
            hasher.combine(scene.document.active == doc.id)
            hasher.combine(scene.document.failure?.id == doc.id ? scene.document.failure?.message : nil)
        }
        return hasher.finalize()
    }

    private func makeSnapshot(for order: [TimelineItemID]) -> NSDiffableDataSourceSnapshot<Int, TimelineItemID> {
        var snapshot = NSDiffableDataSourceSnapshot<Int, TimelineItemID>()
        snapshot.appendSections([0])
        if !order.isEmpty {
            snapshot.appendItems(order, toSection: 0)
        }
        return snapshot
    }

    private func makeDiffSnapshot(
        nextOrder: [TimelineItemID],
        nextMap: [TimelineItemID: TimelineItemSignature],
        forceReconfigureAll: Bool
    ) -> NSDiffableDataSourceSnapshot<Int, TimelineItemID> {
        var snapshot = makeSnapshot(for: nextOrder)
        var reconfigured: [TimelineItemID] = []
        for id in nextOrder {
            guard let old = itemMap[id], let next = nextMap[id] else { continue }
            if forceReconfigureAll || old != next {
                reconfigured.append(id)
            }
        }
        if !reconfigured.isEmpty {
            snapshot.reconfigureItems(reconfigured)
        }
        return snapshot
    }

    private func makeCellView(for sig: TimelineItemSignature) -> AnyView {
        let content: AnyView
        switch sig.id {
        case .earlier:
            content = AnyView(
                Button("查看更早的消息") { [weak self] in
                    guard let self else { return }
                    self.follow.pause()
                    self.chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
                    self.pagingAnchorLineID = self.latestFirstLineID()
                    self.scene.send("earlier")
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 44)
                .buttonStyle(RipplePress())
            )
        case let .message(lineID):
            if let line = sig.line {
                content = AnyView(
                    RippleMessage(
                        line: line,
                        showToolbar: sig.showToolbar,
                        scene: scene,
                        reading: sig.isReadingReply ? follow : nil,
                        activityState: sig.activityState,
                        fileNotice: sig.fileNotice,
                        onActivityChange: { [weak self] nextState in
                            self?.updateActivityState(for: lineID, state: nextState)
                        },
                        onFileNoticeChange: { [weak self] nextNotice in
                            self?.updateFileNotice(for: lineID, notice: nextNotice)
                        },
                        onSheet: onSheet
                    )
                    .equatable()
                    .id(lineID)
                )
            } else {
                content = AnyView(EmptyView())
            }
        case .footer:
            if let footer = sig.footer {
                content = AnyView(
                    TimelineFooterView(scene: scene, state: footer)
                )
            } else {
                content = AnyView(EmptyView())
            }
        }
        return AnyView(
            content
                .environment(\.colorScheme, env.colorScheme)
                .environment(\.dynamicTypeSize, env.dynamicTypeSize)
                .tint(env.tint)
        )
    }
}

private struct TimelineCollectionBridge: UIViewControllerRepresentable {
    let scene: RippleScene
    let meta: RippleMeta
    let lines: [RippleLine]
    let generation: Int
    let revision: Int
    let mediaCount: Int
    let missingCount: Int
    let focus: String?
    let dockInset: CGFloat
    let follow: TimelineFollow
    let env: TimelineEnvironmentSnapshot
    let onSheet: (MessageSheet) -> Void
    let onBlankTap: () -> Void
    let onControllerReady: (TimelineCollectionViewController) -> Void

    func makeUIViewController(context: Context) -> TimelineCollectionViewController {
        let controller = TimelineCollectionViewController(
            scene: scene,
            meta: meta,
            follow: follow,
            env: env,
            onSheet: onSheet,
            onBlankTap: onBlankTap
        )
        onControllerReady(controller)
        return controller
    }

    func updateUIViewController(_ controller: TimelineCollectionViewController, context: Context) {
        onControllerReady(controller)
        follow.performViewUpdate {
            controller.update(
                scene: scene,
                meta: meta,
                lines: lines,
                generation: generation,
                focus: focus,
                dockInset: dockInset,
                env: env,
                onSheet: onSheet,
                onBlankTap: onBlankTap
            )
        }
    }
}

private final class TimelineControllerRef {
    weak var controller: TimelineCollectionViewController?
}

struct RippleTimeline: View {
    let scene: RippleScene
    let meta: RippleMeta
    let lines: [RippleLine]
    let revision: Int
    let focus: String?
    @StateObject private var follow = TimelineFollow()
    @State private var sheet: MessageSheet?
    @State private var controllerRef = TimelineControllerRef()

    var toolbarID: String? {
        guard !meta.streaming, let last = lines.last, last.offersToolbar else { return nil }
        return last.id
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.rippleDockInset) private var dockInset

    var body: some View {
        let tint = meta.accent == "deepseek" ? RippleInk.accent : meta.tint
        let env = TimelineEnvironmentSnapshot(
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize,
            reduceMotion: reduceMotion,
            tint: tint
        )
        TimelineCollectionBridge(
            scene: scene,
            meta: meta,
            lines: lines,
            generation: scene.generation,
            revision: revision,
            mediaCount: scene.messageImages.count,
            missingCount: scene.missingImages.count,
            focus: focus,
            dockInset: dockInset,
            follow: follow,
            env: env,
            onSheet: { sheet = $0 },
            onBlankTap: {
                scene.input.field.closeTray()
                scene.input.field.endEditing(true)
            },
            onControllerReady: { controllerRef.controller = $0 }
        )
        .onReceive(scene.input.submitted) { _ in
            controllerRef.controller?.handleLocalSubmission()
        }
        .overlay(alignment: .bottomTrailing) {
            TimelineReturnButton(follow: follow, clear: meta.photo == true, dockInset: dockInset) {
                controllerRef.controller?.scrollToBottomFromButton(animated: !reduceMotion)
            }
        }
        // Hold sheets above the recycled cells so streaming updates or cache
        // reconciliation never dismiss selection, usage, or thinking detail sheets.
        .sheet(item: $sheet) { item in
            switch item {
            case let .selection(text): MessageSelectionSheet(text: text)
            case let .usage(report): RippleUsageSheet(report: report)
            case let .detail(payload): ActivityDetailSheet(payload: payload)
            }
        }
    }
}

private struct TimelineFooterView: View {
    let scene: RippleScene
    let state: TimelineFooterState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.showSkeleton {
                RippleSkeleton(rows: 2).frame(maxWidth: 300, alignment: .leading)
            }
            if state.approval {
                Button { scene.send("detail", "approval") } label: {
                    RippleLabel("查看待确认的请求", .approval)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(RipplePress())
            }
            if state.historyOffline {
                Label("电脑暂时离线", systemImage: "wifi.slash")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !state.wait.isEmpty {
                HStack {
                    if !state.retry && !state.checkingDelivery { RippleSkeleton.small }
                    Text(state.wait).foregroundStyle(.secondary)
                    if state.retry {
                        Spacer(minLength: 12)
                        Button { scene.send("retry") } label: {
                            Text(state.retryLabel ?? "重试")
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(RipplePress())
                    }
                }.font(.subheadline)
            }
            if !state.queued.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(state.queued).lineLimit(4)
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RippleMessage: View, Equatable {
    let line: RippleLine
    let showToolbar: Bool
    let scene: RippleScene
    let reading: TimelineFollow?
    let activityState: RippleActivityState
    let fileNotice: String
    let onActivityChange: (RippleActivityState) -> Void
    let onFileNoticeChange: (String) -> Void
    let onSheet: (MessageSheet) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line &&
            lhs.showToolbar == rhs.showToolbar &&
            lhs.scene === rhs.scene &&
            lhs.reading === rhs.reading &&
            lhs.activityState == rhs.activityState &&
            lhs.fileNotice == rhs.fileNotice
    }

    var body: some View {
        VStack(alignment: line.user ? .trailing : .leading, spacing: 7) {
            if let activity = line.activity {
                RippleActivityView(
                    scene: scene,
                    line: line,
                    activity: activity,
                    externalState: activityState,
                    onStateChange: onActivityChange,
                    onOpenDetail: { onSheet(.detail($0)) }
                )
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
                MessageTextCommands(text: line.text) { onSheet(.selection(line.text)) }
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
        if let report = line.usage { onSheet(.usage(report)) }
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
            let notice = matches.isEmpty ? "没有找到可用附件，请确认电脑上的原文件仍在。" : "有多个同名文件，请点下方对应的文件卡片。"
            onFileNoticeChange(notice)
            return .handled
        }
        onFileNoticeChange("")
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
