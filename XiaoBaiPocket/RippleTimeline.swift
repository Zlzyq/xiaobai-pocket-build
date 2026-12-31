import ChatLayout
import Combine
import SwiftUI
import UIKit

/// The floating header observes just its button. ChatLayout owns all message positions.
@MainActor final class TimelineNavigation: ObservableObject {
    @Published fileprivate var showReturn = false
    fileprivate var returnToEnd: ((Bool) -> Void)?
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

// Message rows observe RippleRowModel directly so live updates, thinking steps,
// and completion never trigger UICollectionView reconfigureItems or cell teardown.
private struct TimelineItemSignature: Equatable {
    let id: TimelineItemID
    let footer: TimelineFooterState?
}

private struct TimelineEnvironmentSnapshot: Equatable {
    let colorScheme: ColorScheme
    let dynamicTypeSize: DynamicTypeSize
    let reduceMotion: Bool
    let tint: Color
}

// Native UIKit UICollectionView powered by ekazaev/ChatLayout.
@MainActor
private final class TimelineCollectionViewController: UIViewController, UICollectionViewDelegate, ChatLayoutDelegate, UIGestureRecognizerDelegate {
    private let chatLayout = CollectionViewChatLayout()
    private(set) var collectionView: UICollectionView!
    private var dataSource: ChatLayoutDiffableDataSource<Int, TimelineItemID>!

    private var scene: RippleScene
    private var follow: TimelineNavigation
    private var env: TimelineEnvironmentSnapshot
    private var onSheet: (MessageSheet) -> Void
    private var onBlankTap: () -> Void

    private var appliedGeneration: Int = -1
    private var hadLines = false
    private var itemOrder: [TimelineItemID] = []
    private var itemMap: [TimelineItemID: TimelineItemSignature] = [:]
    private var activityStates: [String: RippleActivityState] = [:]
    private var fileNotices: [String: String] = [:]

    private var header: (UIView & UIContentView)?
    private var promptID: String?
    private var needsInitialPosition = false
    private var pendingFocusID: String?
    private var userScrolling: Bool { collectionView.isDragging || collectionView.isDecelerating }
    private var buttonVisibility: AnyCancellable?
    private var dockInset: CGFloat = 0

    private var latestMeta: RippleMeta
    private var latestLines: [RippleLine] = []
    private var latestToolbarID: String?

    init(
        scene: RippleScene,
        meta: RippleMeta,
        follow: TimelineNavigation,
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
        chatLayout.keepContentOffsetAtBottomOnBatchUpdates = false
        chatLayout.keepContentAtBottomOfVisibleArea = false
        chatLayout.processOnlyVisibleItemsOnAnimatedBatchUpdates = false
        chatLayout.delegate = self

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: chatLayout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        // Short conversations only need a vertical pan to dismiss an open keyboard.
        // Otherwise UIKit can drag half an empty screen past the last short message.
        collectionView.alwaysBounceVertical = scene.input.field.hasKeyboardFocus
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.keyboardDismissMode = .interactive
        collectionView.contentInsetAdjustmentBehavior = .always
        collectionView.automaticallyAdjustsScrollIndicatorInsets = true
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.isHidden = false
            collectionView.topEdgeEffect.style = .soft
        }
        #endif
        // Match the ChatLayout example. An offscreen hosting cell may still be
        // waiting for its asynchronous Markdown document when it is recycled.
        collectionView.isPrefetchingEnabled = false
        // Markdown is parsed asynchronously, including history. Allow UIKit's
        // hosting configuration to report size changes even after the last packet.
        chatLayout.supportSelfSizingInvalidation = true
        collectionView.selfSizingInvalidation = .enabled
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "RippleTimelineCell")
        collectionView.delegate = self

        let blankTap = UITapGestureRecognizer(target: self, action: #selector(handleBlankTap(_:)))
        blankTap.cancelsTouchesInView = false
        blankTap.delaysTouchesBegan = false
        blankTap.delaysTouchesEnded = false
        blankTap.delegate = self
        collectionView.addGestureRecognizer(blankTap)

        // UIKit samples the actual cells under the header for its scroll-edge effect.
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        dataSource = ChatLayoutDiffableDataSource<Int, TimelineItemID>(collectionView: collectionView, cellProvider: { [weak self] cv, indexPath, itemID in
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "RippleTimelineCell", for: indexPath)
            guard let self, let sig = self.itemMap[itemID] else {
                cell.contentConfiguration = nil
                return cell
            }
            let row = self.makeCellView(for: sig)
            cell.contentConfiguration = UIHostingConfiguration {
                row.fixedSize(horizontal: false, vertical: true)
            }
            .margins(.all, 0)
            .minSize(width: 0, height: 1)
            // Keep a pending resize from painting over adjacent messages.
            cell.clipsToBounds = true
            return cell
        })

        follow.returnToEnd = { [weak self] animated in
            guard let self, !self.itemOrder.isEmpty else { return }
            let y = self.chatLayout.collectionViewContentSize.height - self.collectionView.bounds.height
                + self.collectionView.adjustedContentInset.bottom
            self.collectionView.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
        }
        // Read-only observation. No size or scroll notification writes a content offset.
        buttonVisibility = collectionView.publisher(for: \.contentSize)
            .combineLatest(collectionView.publisher(for: \.contentOffset), collectionView.publisher(for: \.bounds))
            .map { [weak self] _, _, _ in
                guard let self else { return false }
                return self.chatLayout.collectionViewContentSize.height > self.chatLayout.visibleBounds.maxY + 8
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in self?.follow.showReturn = visible }
        for name in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardDidHideNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: name, object: nil)
        }
    }

    @objc private func keyboardChanged(_ note: Notification) {
        collectionView.alwaysBounceVertical = note.name == UIResponder.keyboardWillShowNotification
    }

    func setHeader(_ content: AnyView, height: CGFloat) {
        if abs(additionalSafeAreaInsets.top - height) > 0.5 { additionalSafeAreaInsets.top = height }
        let configuration = UIHostingConfiguration { content }.margins(.all, 0)
        if let header {
            header.configuration = configuration
            return
        }
        let bar = configuration.makeContentView()
        header = bar
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
        ])
        if #available(iOS 26.0, *) {
            let effect = UIScrollEdgeElementContainerInteraction()
            effect.scrollView = collectionView
            effect.edge = .top
            bar.addInteraction(effect)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let side = max(21, floor((collectionView.bounds.width - 720) / 2))
        chatLayout.settings.additionalInsets = UIEdgeInsets(top: 18, left: side, bottom: 28, right: side)
        positionIfNeeded()
    }

    // Only position on entry, a new turn, or an explicit history selection.
    // Short prompts use ChatLayout's agent-mode top anchor; long prompts that
    // fill over half the viewport anchor cleanly at the bottom so sending a
    // long message never hides the tail or jerks back and forth.
    private func positionIfNeeded() {
        guard needsInitialPosition, collectionView.window != nil, collectionView.bounds.height > 1,
              !itemOrder.isEmpty else { return }
        needsInitialPosition = false
        UIView.performWithoutAnimation {
            collectionView.layoutIfNeeded()
            if let id = pendingFocusID, let path = dataSource.indexPath(for: .message(id)) {
                collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
            } else if let prompt = chatLayout.settings.indexPathForExtendedLayout {
                let visibleHeight = max(1, collectionView.bounds.height - collectionView.adjustedContentInset.top - collectionView.adjustedContentInset.bottom)
                let promptHeight = chatLayout.layoutAttributesForItem(at: prompt)?.frame.height ?? 0
                if promptHeight > visibleHeight * 0.55 {
                    let last = IndexPath(item: itemOrder.count - 1, section: 0)
                    chatLayout.restoreContentOffset(with: .init(indexPath: last, edge: .bottom))
                } else {
                    chatLayout.restoreContentOffset(with: .init(indexPath: prompt, edge: .top))
                }
            } else {
                let last = IndexPath(item: itemOrder.count - 1, section: 0)
                chatLayout.restoreContentOffset(with: .init(indexPath: last, edge: .bottom))
            }
        }
        pendingFocusID = nil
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

        let conversationChanged = appliedGeneration != generation
        let becamePopulated = !hadLines && !lines.isEmpty
        let previousFirstLineID = latestFirstLineID()
        latestToolbarID = (!meta.streaming && lines.last?.offersToolbar == true) ? lines.last?.id : nil
        if conversationChanged {
            appliedGeneration = generation
            activityStates.removeAll()
            fileNotices.removeAll()
            promptID = nil
            pendingFocusID = nil
        }
        hadLines = !lines.isEmpty

        // Auto-expand live thinking while no answer text has arrived yet.
        // The instant answer text starts streaming OR the turn finishes, auto-collapse
        // BOTH the expanded thinking detail and the steps container (unless the user
        // manually toggled it open).
        let autoExpand = UserDefaults.standard.bool(forKey: "ripple.progress.expand")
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

        // Push row changes into each persistent RippleRowModel in place so active cells
        // never get torn down or recreated by diffable reconfigureItems.
        for line in lines {
            syncRowModel(for: line)
        }

        let (nextOrder, nextMap) = buildItems(meta: meta, lines: lines)
        let focusTarget: String? = {
            if let focus, lines.contains(where: { $0.id == focus }), scene.takeFocus(focus) {
                return focus
            }
            return nil
        }()

        let reload = conversationChanged || becamePopulated || dataSource.snapshot == nil
        let oldPrompt = promptID
        let userID = lines.last(where: { $0.user && !$0.pending })?.id
        if meta.streaming || lines.last(where: { !$0.pending })?.live == true {
            promptID = userID
        } else if promptID != userID {
            promptID = nil
        }
        // Same API as ChatLayout's agent example. The library supplies the
        // remaining space and consumes it as cells self-size; no spacer row.
        chatLayout.settings.indexPathForExtendedLayout = promptID.flatMap { id in
            nextOrder.firstIndex(of: .message(id)).map { IndexPath(item: $0, section: 0) }
        }
        let newTurn = promptID != nil && oldPrompt != promptID
        let willReposition = reload || newTurn || focusTarget != nil

        if abs(self.dockInset - dockInset) > 0.5 {
            self.dockInset = dockInset
            UIView.performWithoutAnimation {
                let activelyStreaming = meta.streaming || lines.last?.live == true
                let edge: ChatLayoutPositionSnapshot.Edge = (!activelyStreaming && !follow.showReturn) ? .bottom : .top
                let position = (userScrolling || willReposition) ? nil : chatLayout.getContentOffsetSnapshot(from: edge)
                collectionView.contentInset.bottom = dockInset
                collectionView.verticalScrollIndicatorInsets.bottom = dockInset
                if let position { chatLayout.restoreContentOffset(with: position) }
            }
        }

        let prepend = !reload && !newTurn && previousFirstLineID != lines.first?.id
            && previousFirstLineID.map { activeLineIDs.contains($0) } == true
        let first = prepend ? chatLayout.getContentOffsetSnapshot(from: .top) : nil
        let firstID = first.flatMap { itemOrder.indices.contains($0.indexPath.item) ? itemOrder[$0.indexPath.item] : nil }
        let commit = { [self] in
            self.itemOrder = nextOrder
            self.itemMap = nextMap
        }
        UIView.performWithoutAnimation {
            if reload {
                self.dataSource.applySnapshotUsingReloadData(self.makeSnapshot(for: nextOrder), commitAlongsideUpdates: commit)
            } else if envChanged || self.itemOrder != nextOrder || self.itemMap != nextMap {
                let snapshot = self.makeDiffSnapshot(nextOrder: nextOrder, nextMap: nextMap, forceReconfigureAll: envChanged)
                self.dataSource.apply(snapshot, animatingDifferences: false, commitAlongsideUpdates: commit)
            }
        }
        if let focusTarget { pendingFocusID = focusTarget }
        if willReposition {
            needsInitialPosition = !nextOrder.isEmpty
            positionIfNeeded()
        } else if let first, let firstID, let path = dataSource.indexPath(for: firstID), !userScrolling {
            chatLayout.restoreContentOffset(with: .init(indexPath: path, edge: .top, offset: first.offset))
        }
    }

    // MARK: - Cell Actions & In-Place Row Updates

    private func syncRowModel(for line: RippleLine) {
        let model = scene.rowModel(for: line)
        let toolbar = line.id == latestToolbarID
        let actState = activityStates[line.id] ?? RippleActivityState()
        let notice = fileNotices[line.id] ?? ""
        let mediaSig = computeMediaSignature(for: line)
        let docSig = computeDocumentSignature(for: line)
        if model.line != line { model.line = line }
        if model.showToolbar != toolbar { model.showToolbar = toolbar }
        if model.activityState != actState { model.activityState = actState }
        if model.fileNotice != notice { model.fileNotice = notice }
        if model.mediaSignature != mediaSig { model.mediaSignature = mediaSig }
        if model.documentSignature != docSig { model.documentSignature = docSig }
    }

    private func updateActivityState(for lineID: String, state: RippleActivityState) {
        guard activityStates[lineID] != state else { return }
        activityStates[lineID] = state
        if let line = latestLines.first(where: { $0.id == lineID }) {
            let model = scene.rowModel(for: line)
            if model.activityState != state { model.activityState = state }
        }
    }

    private func updateFileNotice(for lineID: String, notice: String) {
        guard (fileNotices[lineID] ?? "") != notice else { return }
        if notice.isEmpty { fileNotices.removeValue(forKey: lineID) }
        else { fileNotices[lineID] = notice }
        if let line = latestLines.first(where: { $0.id == lineID }) {
            let model = scene.rowModel(for: line)
            if model.fileNotice != notice { model.fileNotice = notice }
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
            map[id] = TimelineItemSignature(id: id, footer: nil)
        }

        for line in lines {
            let id = TimelineItemID.message(line.id)
            order.append(id)
            map[id] = TimelineItemSignature(id: id, footer: nil)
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
            map[id] = TimelineItemSignature(id: id, footer: footerState)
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
                    self.scene.send("earlier")
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 44)
                .buttonStyle(RipplePress())
            )
        case let .message(lineID):
            if let line = latestLines.first(where: { $0.id == lineID }) {
                let rowModel = scene.rowModel(for: line)
                content = AnyView(
                    RippleMessage(
                        model: rowModel,
                        scene: scene,
                        onActivityChange: { [weak self] nextState in
                            self?.updateActivityState(for: lineID, state: nextState)
                        },
                        onFileNoticeChange: { [weak self] nextNotice in
                            self?.updateFileNotice(for: lineID, notice: nextNotice)
                        },
                        onSheet: onSheet
                    )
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
    let headerHeight: CGFloat
    let header: AnyView
    let follow: TimelineNavigation
    let env: TimelineEnvironmentSnapshot
    let onSheet: (MessageSheet) -> Void
    let onBlankTap: () -> Void

    func makeUIViewController(context: Context) -> TimelineCollectionViewController {
        TimelineCollectionViewController(
            scene: scene,
            meta: meta,
            follow: follow,
            env: env,
            onSheet: onSheet,
            onBlankTap: onBlankTap
        )
    }

    func updateUIViewController(_ controller: TimelineCollectionViewController, context: Context) {
        controller.setHeader(header, height: headerHeight)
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

struct RippleTimeline: View {
    let scene: RippleScene
    let meta: RippleMeta
    let lines: [RippleLine]
    let revision: Int
    let focus: String?
    var headerHeight: CGFloat = 0
    let follow: TimelineNavigation
    var header = AnyView(EmptyView())
    @State private var sheet: MessageSheet?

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
            headerHeight: headerHeight,
            header: header,
            follow: follow,
            env: env,
            onSheet: { sheet = $0 },
            onBlankTap: {
                scene.input.field.closeTray()
                scene.input.field.endEditing(true)
            }
        )
        .overlay(alignment: .bottomTrailing) {
            if meta.mode == "muse" {
                TimelineReturnButton(follow: follow, clear: meta.photo == true)
                    .padding(.trailing, 20).padding(.bottom, dockInset + 8)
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

private struct RippleMessage: View {
    @ObservedObject var model: RippleRowModel
    private var line: RippleLine { model.line }
    private var showToolbar: Bool { model.showToolbar }
    private var activityState: RippleActivityState { model.activityState }
    private var fileNotice: String { model.fileNotice }
    let scene: RippleScene
    let onActivityChange: (RippleActivityState) -> Void
    let onFileNoticeChange: (String) -> Void
    let onSheet: (MessageSheet) -> Void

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
            } else if line.text.isEmpty && !line.progress.isEmpty {
                HStack(spacing: 8) {
                    if line.live { ProgressView().controlSize(.small) }
                    Text(line.progress).lineLimit(1)
                }.font(.subheadline).foregroundStyle(RippleInk.subdued).frame(minHeight: 44)
            }
            if let media = line.media, !media.isEmpty {
                MessagePhotos(scene: scene, photos: media)
            }
            if !line.text.isEmpty {
                if line.user {
                    Text(verbatim: line.text).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 15).padding(.vertical, 11)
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

struct TimelineReturnButton: View {
    @ObservedObject var follow: TimelineNavigation
    let clear: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if follow.showReturn {
            Button { follow.returnToEnd?(!reduceMotion) } label: {
                RippleIcon(.down).target
                    .rippleHeaderGlassCapsule(interactive: true, clear: clear)
            }
            .buttonStyle(RipplePress())
            .accessibilityLabel("回到底部")
            .accessibilityIdentifier("ripple.timeline.return")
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
