import UIKit

// Hardware Shift-Return remains a deliberate way to compose multiple lines.
private final class MessageTextView: UITextView {
    private(set) var insertingBreak = false

    override var keyCommands: [UIKeyCommand]? {
        let line = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(newLine))
        line.wantsPriorityOverSystemBehavior = true
        line.discoverabilityTitle = "插入换行"
        return (super.keyCommands ?? []) + [line]
    }

    @objc private func newLine() {
        guard markedTextRange == nil else { return }
        insertingBreak = true
        defer { insertingBreak = false }
        insertText("\n")
    }
}

private final class SendButton: UIButton {
    // Draw foreground and background together. A hosting view's inherited tint
    // cannot turn a template arrow into an invisible white-on-white symbol.
    private static var artworkCache: [String: UIImage] = [:]

    static func sendArtwork(fill: UIColor, stroke: UIColor, traits: UITraitCollection) -> UIImage {
        let resolvedFill = fill.resolvedColor(with: traits)
        let resolvedStroke = stroke.resolvedColor(with: traits)
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var sr: CGFloat = 0, sg: CGFloat = 0, sb: CGFloat = 0, sa: CGFloat = 0
        resolvedFill.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)
        resolvedStroke.getRed(&sr, green: &sg, blue: &sb, alpha: &sa)
        let key = String(format: "%.3f,%.3f,%.3f,%.3f|%.3f,%.3f,%.3f,%.3f", fr, fg, fb, fa, sr, sg, sb, sa)
        if let cached = artworkCache[key] { return cached }
        let size = CGSize(width: 34, height: 34)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let g = context.cgContext
            g.setFillColor(resolvedFill.cgColor)
            g.fillEllipse(in: CGRect(origin: .zero, size: size))
            g.setStrokeColor(resolvedStroke.cgColor)
            g.setLineWidth(2.4)
            g.setLineCap(.round)
            g.setLineJoin(.round)
            g.move(to: CGPoint(x: 17, y: 24.5))
            g.addLine(to: CGPoint(x: 17, y: 9.5))
            g.move(to: CGPoint(x: 10.5, y: 16))
            g.addLine(to: CGPoint(x: 17, y: 9.5))
            g.addLine(to: CGPoint(x: 23.5, y: 16))
            g.strokePath()
        }.withRenderingMode(.alwaysOriginal)
        if artworkCache.count > 24 { artworkCache.removeAll() }
        artworkCache[key] = image
        return image
    }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            let scale: CGFloat = isHighlighted && !UIAccessibility.isReduceMotionEnabled ? 0.94 : 1
            UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.72,
                           initialSpringVelocity: 0.4, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -5, dy: -5).contains(point)
    }
}

// Ask ProMotion for the screen's native cadence only during the keyboard
// transition. UIKit still owns the animation. No per-frame SwiftUI or JS writes.
@MainActor private final class KeyboardFrames: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var deadline: CFTimeInterval = 0
    private var samples = 0
    private var total = 0.0
    private var longest = 0.0
    private(set) var summary = ""

    func begin(on screen: UIScreen) {
        guard link == nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let proxy = RippleDisplayLinkProxy(target: self) { [weak self] clock in
            self?.sample(clock)
        }
        let clock = CADisplayLink(target: proxy, selector: #selector(RippleDisplayLinkProxy.tick(_:)))
        let maximum = Float(screen.maximumFramesPerSecond)
        if maximum > 60 && !ProcessInfo.processInfo.isLowPowerModeEnabled {
            clock.preferredFrameRateRange = CAFrameRateRange(minimum: min(80, maximum),
                                                            maximum: maximum, preferred: maximum)
        }
        deadline = CACurrentMediaTime() + 0.9
        last = 0
        samples = 0
        total = 0
        longest = 0
        link = clock
        clock.add(to: .main, forMode: .common)
    }

    @objc private func sample(_ clock: CADisplayLink) {
        if clock.timestamp >= deadline { finish(); return }
        if last > 0 {
            let gap = clock.timestamp - last
            total += gap
            longest = max(longest, gap)
            samples += 1
        }
        last = clock.timestamp
    }

    @objc func endTransition(_ notification: Notification) { finish() }

    func finish() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        guard samples >= 5, total > 0 else { return }
        let rate = Int((Double(samples) / total).rounded())
        summary = "上次弹出键盘时，应用平均每秒收到 \(rate) 次刷新回调，最长间隔 \(Int((longest * 1000).rounded())) 毫秒。"
    }
}

/// A real iOS editor. WebKit owns the session and attachment state only.
/// The revision check keeps late layout replies away from the insertion point.
final class RippleComposer: UIView, UITextViewDelegate {
    private let editor = MessageTextView()
    var hasKeyboardFocus: Bool { editor.isFirstResponder || isFirstResponder }
    private let keyboardFrames = KeyboardFrames()
    var keyboardTiming: String { keyboardFrames.summary }
    private var textSize: (width: CGFloat, lineHeight: CGFloat, height: CGFloat)?
    private enum Action { case hidden, send, stop }
    private var displayed: Action = .hidden
    private let action = SendButton(type: .custom)
    private var delayedStop: DispatchWorkItem?
    private let emptyInput = UIView()
    private var voiceStart: CGFloat?
    private var voiceCancelled = false
    var voice: ((String, String) -> Void)? {
        didSet {
            if voice == nil { endHold(cancel: true) }
            refresh()
        }
    }
    var onHeightChange: ((CGFloat) -> Void)?
    private var owner = ""
    private var lastSentText = ""
    private var queuedEdit: DispatchWorkItem?
    func flushEdit() {
        guard queuedEdit != nil else { return }
        queuedEdit?.cancel()
        queuedEdit = nil
        emit("edit")
    }
    private var revision = 0
    private var lastHeight: CGFloat = 0
    private var stopping = false
    private var attached = false
    private var streaming = false
    private var submitting = false
    private var awaitingRevision = -1
    private var submitID: String?
    private var accentName = "deepseek"
    var focusChanged: ((Bool) -> Void)?
    var trayChanged: ((Bool) -> Void)?

    // The composer and its text view are separate responders. UIKit exchanges
    // input views in one transition and keeps the editor's draft and selection.
    private var tray: UIInputView?
    private var trayDismissed: (() -> Void)?
    var isTrayOpen: Bool { tray != nil }
    override var canBecomeFirstResponder: Bool { tray != nil }
    override var inputView: UIView? { tray }

    func setAccent(_ accent: String) {
        let normalized = accent.isEmpty ? "deepseek" : accent
        guard normalized != accentName else { return }
        accentName = normalized
        applyThemeColors()
    }

    private func applyThemeColors() {
        let palette = RippleMeta.sendPalette(for: accentName)
        editor.tintColor = palette.cursor
        if displayed == .send {
            UIView.performWithoutAnimation {
                action.setImage(SendButton.sendArtwork(fill: palette.fill, stroke: palette.foreground, traits: traitCollection), for: .normal)
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyThemeColors()
        }
    }

    func openTray(content: UIView, onDismiss: @escaping () -> Void) -> Bool {
        guard tray == nil, window != nil, !isHidden, !owner.isEmpty else { return false }
        let panel = UIInputView(frame: .zero, inputViewStyle: .keyboard)
        panel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        panel.accessibilityIdentifier = "ripple.tray"
        content.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(content)
        let area = panel.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: area.topAnchor),
            content.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: area.trailingAnchor)
        ])
        tray = panel
        guard becomeFirstResponder(), isFirstResponder else {
            tray = nil
            return false
        }
        trayDismissed = onDismiss
        trayChanged?(true)
        return true
    }

    func closeTray() {
        if isFirstResponder { _ = resignFirstResponder() }
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        let notify = trayDismissed
        trayDismissed = nil
        tray = nil
        trayChanged?(false)
        notify?()
        return true
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { closeTray(); keyboardFrames.finish() }
        super.willMove(toWindow: newWindow)
    }

    var recoverableText: String { submitting ? "" : (editor.text ?? "") }
    var hasContent: Bool { attached || !editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var output: (([String: Any]) -> Void)?

    init() {
        super.init(frame: .zero)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardOpening(_:)),
                           name: UIResponder.keyboardWillShowNotification, object: nil)
        for event in [UIResponder.keyboardDidShowNotification, UIResponder.keyboardWillHideNotification,
                      UIApplication.willResignActiveNotification] {
            center.addObserver(keyboardFrames, selector: #selector(KeyboardFrames.endTransition(_:)), name: event, object: nil)
        }
        isHidden = true
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.backgroundColor = .clear
        editor.textColor = .label
        editor.tintColor = RippleMeta.sendPalette(for: accentName).cursor
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainer.lineFragmentPadding = 0
        editor.textContainerInset = UIEdgeInsets(top: 11, left: 5, bottom: 11, right: 5)
        editor.accessibilityLabel = "消息内容"
        editor.accessibilityIdentifier = "ripple.message"
        editor.returnKeyType = .send
        editor.smartDashesType = .no
        editor.smartQuotesType = .no
        editor.autocapitalizationType = .none
        editor.keyboardDismissMode = .none
        editor.alwaysBounceVertical = false
        editor.isScrollEnabled = false
        editor.contentInsetAdjustmentBehavior = .never
        editor.delegate = self
        addSubview(editor)
        // Only cover empty text. A draft keeps the normal iOS selection,
        // copy, paste and marked-text gestures.
        let press = UILongPressGestureRecognizer(target: self, action: #selector(hold(_:)))
        press.minimumPressDuration = 0.22
        press.allowableMovement = 13
        let tap = UITapGestureRecognizer(target: self, action: #selector(typeMessage))
        emptyInput.addGestureRecognizer(press)
        emptyInput.addGestureRecognizer(tap)
        emptyInput.isAccessibilityElement = false
        addSubview(emptyInput)
        action.isHidden = true
        action.layer.cornerRadius = 17
        action.addTarget(self, action: #selector(submit), for: .touchUpInside)
        addSubview(action)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.removeObserver(keyboardFrames)
    }

    @objc private func voiceFromAccessibility() -> Bool {
        guard voice != nil, !owner.isEmpty, editor.text.isEmpty, editor.markedTextRange == nil else { return false }
        voice?("start", "")
        return true
    }

    @objc private func keyboardOpening(_ notification: Notification) {
        guard editor.isFirstResponder, let screen = window?.windowScene?.screen else { return }
        keyboardFrames.begin(on: screen)
    }

    @objc private func typeMessage() { editor.becomeFirstResponder() }

    @objc private func hold(_ sender: UILongPressGestureRecognizer) {
        // Window coordinates do not shift when the transcript appears.
        let y = sender.location(in: window).y
        switch sender.state {
        case .began:
            guard !editor.isFirstResponder, editor.text.isEmpty, editor.markedTextRange == nil, !owner.isEmpty else { return }
            voiceStart = y
            voiceCancelled = false
            voice?("start", "")
        case .changed:
            guard let origin = voiceStart else { return }
            let cancelled = y < origin - 56
            if cancelled != voiceCancelled {
                voiceCancelled = cancelled
                voice?("move", cancelled ? "-80" : "0")
            }
        case .ended:
            endHold(cancel: voiceStart.map { y < $0 - 56 } ?? true)
        case .cancelled, .failed:
            endHold(cancel: true)
        default: break
        }
    }

    func endHold(cancel: Bool) {
        guard voiceStart != nil else { return }
        voiceStart = nil
        voice?(cancel ? "cancel" : "end", "")
    }

    private func display(_ next: Action) {
        guard next != displayed else { return }
        displayed = next
        UIView.performWithoutAnimation {
            action.layer.removeAnimation(forKey: "revealStop")
            action.isHidden = next == .hidden
            guard next != .hidden else { return }
            let stop = next == .stop
            if stop {
                action.setImage(RippleGlyph.stop.template(size: 22), for: .normal)
                action.accessibilityIdentifier = "ripple.stop"
                action.backgroundColor = .tertiarySystemFill
                action.tintColor = .label
            } else {
                let palette = RippleMeta.sendPalette(for: accentName)
                action.setImage(SendButton.sendArtwork(fill: palette.fill, stroke: palette.foreground, traits: traitCollection), for: .normal)
                action.accessibilityIdentifier = "ripple.send"
                action.backgroundColor = .clear
                action.tintColor = .label
            }
        }
        setNeedsLayout()
    }

    private func refresh() {
        // Yield the empty field once focused so iOS long-press Paste works normally.
        emptyInput.isHidden = voice == nil || !editor.text.isEmpty || editor.markedTextRange != nil || editor.isFirstResponder
        let hasDraft = hasContent
        stopping = streaming && !hasDraft
        action.isEnabled = !submitting
        action.accessibilityLabel = stopping ? "停止生成" : (streaming ? "发送插话" : "发送")
        if stopping {
            // The backend ignores an accidental second submit during the
            // first 320ms. Skip the stop icon entirely for short replies.
            if displayed != .stop && delayedStop == nil {
                display(.hidden)
                let show = DispatchWorkItem { [weak self] in
                    guard let self, self.stopping, !self.isHidden else { return }
                    self.delayedStop = nil
                    self.display(.stop)
                    if !UIAccessibility.isReduceMotionEnabled {
                        let fade = CABasicAnimation(keyPath: "opacity")
                        fade.fromValue = 0
                        fade.toValue = 1
                        fade.duration = 0.16
                        self.action.layer.add(fade, forKey: "revealStop")
                    }
                }
                delayedStop = show
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: show)
            }
        } else {
            delayedStop?.cancel()
            delayedStop = nil
            display(hasDraft ? .send : .hidden)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isHidden, bounds.width > 80 else { return }
        let w = bounds.width - (voice != nil || !action.isHidden ? 44 : 0)
        let editorFrame = CGRect(x: 0, y: 0, width: w, height: bounds.height)
        if editor.frame != editorFrame { editor.frame = editorFrame }
        let lineHeight = ceil(editor.font?.lineHeight ?? 22)
        let inset = max(8, floor((44-lineHeight)/2))
        if editor.textContainerInset.top != inset {
            editor.textContainerInset = UIEdgeInsets(top: inset, left: 5, bottom: inset, right: 5)
        }
        emptyInput.frame = CGRect(x: 0, y: 0, width: action.isHidden ? bounds.width : w, height: bounds.height)
        action.frame = CGRect(x: bounds.width-39, y: bounds.height-39, width: 34, height: 34)
        // Measure only when text, font, or width actually changed. Once a long draft
        // already fills the 148pt cap, skip expensive TextKit layout completely (O(1)).
        let needed: CGFloat
        if editor.text.isEmpty {
            needed = 0
        } else if let cached = textSize, cached.width == w, cached.lineHeight == lineHeight {
            needed = cached.height
        } else if editor.textStorage.length > 1200 && lastHeight >= 148 {
            needed = 148
            textSize = (w, lineHeight, needed)
        } else {
            needed = editor.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
            textSize = (w, lineHeight, needed)
        }
        let overflow = ceil(needed) > 148
        let overflowChanged = editor.isScrollEnabled != overflow
        if overflowChanged {
            editor.isScrollEnabled = overflow
        }
        if !overflow && editor.contentOffset != .zero {
            editor.setContentOffset(.zero, animated: false)
        } else if overflowChanged && overflow && editor.isFirstResponder {
            editor.scrollRangeToVisible(editor.selectedRange)
        }
        // Chinese fallback fonts and marked text can fluctuate by a point
        // within one line. Reserve the same single-line height while empty.
        let firstLine = max(44, lineHeight + inset * 2)
        let height = min(148, editor.text.isEmpty || needed <= firstLine + 2 ? firstLine : ceil(needed))
        if lastHeight != height {
            lastHeight = height
            let scheduledOwner = owner
            DispatchQueue.main.async { [weak self] in
                guard let self, self.owner == scheduledOwner, self.lastHeight == height else { return }
                self.onHeightChange?(height)
                self.emit("height", height: height)
            }
        }
    }

    func matches(_ packet: [String: Any]) -> Bool {
        packet["owner"] as? String == owner && packet["height"] as? CGFloat == lastHeight
    }

    private func emit(_ event: String, height: CGFloat = 0) {
        guard !owner.isEmpty else { return }
        var packet: [String: Any] = ["event":event, "owner":owner, "revision":revision]
        if event == "edit" || event == "submit" {
            lastSentText = editor.text ?? ""
            packet["text"] = lastSentText
        }
        if event == "edit" { submitID = nil }
        if event == "submit" {
            packet["stop"] = stopping
            if !stopping {
                if submitID == nil { submitID = UUID().uuidString }
                packet["turnID"] = submitID
            }
        }
        if event == "height" { packet["height"] = height }
        output?(packet)
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                  replacementText text: String) -> Bool {
        // Preserve IME candidate selection and pasted paragraphs. A bare Return
        // submits a draft, but cannot act as the Stop button on an empty editor.
        guard text == "\n", !editor.insertingBreak else { return true }
        guard textView.markedTextRange == nil else { return true }
        if !stopping && (attached || !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            submit()
        }
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        textSize = nil
        revision += 1
        let wasEmpty = lastSentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let nowEmpty = (textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        refresh()
        queuedEdit?.cancel()
        queuedEdit = nil
        // Only send immediately on empty <-> non-empty transitions or very short drafts;
        // debounce longer drafts so typing doesn't spam WebKit IPC on every keystroke.
        if wasEmpty != nowEmpty || textView.text.utf8.count < 160 {
            emit("edit")
            return
        }
        let currentOwner = owner, currentRevision = revision
        let edit = DispatchWorkItem { [weak self] in
            guard let self, self.owner == currentOwner, self.revision == currentRevision else { return }
            self.flushEdit()
        }
        queuedEdit = edit
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: edit)
    }
    func textViewDidBeginEditing(_ textView: UITextView) { refresh(); focusChanged?(true); emit("focus") }
    func textViewDidEndEditing(_ textView: UITextView) {
        flushEdit()
        // Commit the final IME candidate before WebKit echoes the draft.
        if !submitting && !owner.isEmpty && editor.text != lastSentText {
            textSize = nil
            revision += 1
            emit("edit")
        }
        refresh()
        focusChanged?(false)
        emit("blur")
    }

    @objc private func submit() {
        guard !submitting, !action.isHidden else { return }
        if editor.markedTextRange != nil { editor.unmarkText() }
        flushEdit()
        RippleHaptic.light()
        submitting = true
        action.isEnabled = false
        // A submit is a distinct event even when the last keystroke already reached WebKit.
        revision += 1
        let sentOwner = owner
        let sentRevision = revision
        awaitingRevision = sentRevision
        emit("submit")
        // Recover the control after a lost acknowledgement. Never resend on a timer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.owner == sentOwner, self.submitting,
                  self.awaitingRevision == sentRevision else { return }
            // Request the current editor snapshot before making manual retry available.
            self.emit("sync")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.owner == sentOwner, self.awaitingRevision == sentRevision,
                      self.submitting else { return }
                self.submitting = false
                self.refresh()
            }
        }
    }

    func reset() {
        queuedEdit?.cancel()
        queuedEdit = nil
        closeTray()
        keyboardFrames.finish()
        textSize = nil
        endHold(cancel: true)
        delayedStop?.cancel()
        delayedStop = nil
        stopping = false
        display(.hidden)
        owner = ""
        submitID = nil
        isHidden = true
        editor.resignFirstResponder()
        editor.text = ""
        editor.undoManager?.removeAllActions()
        lastHeight = 0
        submitting = false
    }

    func apply(_ state: [String: Any], in viewport: CGRect) {
        guard let newOwner = state["owner"] as? String, !newOwner.isEmpty,
              let rect = state["rect"] as? [Double], rect.count == 4,
              rect.allSatisfy({ $0.isFinite }), rect[2] > 80, rect[3] >= 40 else {
            reset()
            return
        }
        let box = CGRect(x: CGFloat(rect[0]), y: CGFloat(rect[1]), width: CGFloat(rect[2]), height: CGFloat(rect[3]))
        guard viewport.intersects(box), box.height <= 160 else { reset(); return }
        let changed = owner != newOwner
        if changed {
            queuedEdit?.cancel()
            queuedEdit = nil
            closeTray()
            endHold(cancel: true)
            delayedStop?.cancel()
            delayedStop = nil
            display(.hidden)
            lastHeight = 0
            submitID = nil
            owner = newOwner
            revision = state["revision"] as? Int ?? 0
            submitting = false
            editor.undoManager?.removeAllActions()
        }
        // The native host follows the keyboard. Ignore the hidden HTML field geometry.
        if state["scene"] as? Bool != true { frame = box }
        isHidden = false
        if state["ack"] as? Bool == true, (state["revision"] as? Int ?? -1) >= awaitingRevision {
            submitting = false
            submitID = nil
            action.isEnabled = true
        }
        guard changed || (state["revision"] as? Int ?? 0) >= revision else { return }
        let value = state["text"] as? String ?? ""
        editor.accessibilityHint = voice == nil ? nil : "轻点输入，长按也可语音输入"
        editor.accessibilityCustomActions = voice == nil ? nil : [
            UIAccessibilityCustomAction(name: "语音输入", target: self, selector: #selector(voiceFromAccessibility))
        ]
        let isAck = state["ack"] as? Bool == true
        if editor.markedTextRange == nil { revision = state["revision"] as? Int ?? revision }
        // While the user is actively typing in UIKit, ignore late non-ack echoes from WebKit
        // unless switching conversations or clearing the field after submit/undo.
        let allowTextReplace = changed || isAck || !editor.isFirstResponder || (value.isEmpty && !lastSentText.isEmpty)
        if allowTextReplace && (changed || (editor.text != value && editor.markedTextRange == nil)) {
            submitID = nil
            lastSentText = value
            textSize = nil
            editor.text = value
            editor.selectedRange = NSRange(location: value.utf16.count, length: 0)
            if value.isEmpty {
                editor.setContentOffset(.zero, animated: false)
                if isAck {
                    editor.undoManager?.removeAllActions()
                    editor.resignFirstResponder()
                }
            }
        }
        attached = state["attached"] as? Bool == true
        streaming = state["streaming"] as? Bool == true
        refresh()
        if state["blur"] as? Bool == true {
            closeTray()
            editor.resignFirstResponder()
        } else if state["focus"] as? Bool == true && !editor.isFirstResponder {
            editor.becomeFirstResponder()
        }
    }
}
