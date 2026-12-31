import ChatLayout
import SwiftUI
import Combine
import CryptoKit
import UIKit
import UserNotifications

// Standalone simulator app. No actual web host, login, credentials or user data.
@main
final class PreviewApp: UIResponder, UIApplicationDelegate {}

// Use the same window lifecycle as the installed app when linked against iOS 27.
final class PreviewSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let scene = RippleScene()
    private var directory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let run = ProcessInfo.processInfo.environment["RIPPLE_PREVIEW_RUN"] else { return documents }
        return documents.appendingPathComponent(run, isDirectory: true)
    }

    func scene(_ incoming: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = incoming as? UIWindowScene else { return }
        if ProcessInfo.processInfo.arguments.contains("-markdownOnly") {
            let window = UIWindow(windowScene: windowScene)
            self.window = window
            window.rootViewController = UIViewController()
            window.makeKeyAndVisible()
            Task { @MainActor in await previewMarkdown() }
            return
        }
        // Exercise the bundled catalog and call state without requesting microphone access.
        guard let catalog = RippleVoiceCatalog.bundled else { fatalError("Missing voice catalog") }
        precondition(catalog.voice(id: catalog.defaultVoice) != nil)
        precondition(RippleCallCoordinator.canStartLiveCall(mode: "dsh", local: false))
        precondition(!RippleCallCoordinator.canStartLiveCall(mode: "dsh", local: true))
        precondition(!RippleCallCoordinator.canStartLiveCall(mode: "muse", local: false))
        let call = RippleVoiceCallStateMachine()
        for event in ["start", "ready", "final", "play", "interrupt", "mute", "resume", "end"] {
            precondition(call.transition(event), "Unexpected voice transition: \(event)")
        }
        precondition(call.turn == 3 && call.state == .ended && !call.transition("ready"))
        precondition(catalog.voices.map(\.name) == ["少萝", "少女", "少御", "御姐", "清冷", "温柔"])
        let speech = RippleSentenceChunker()
        precondition(speech.push("Hello ").isEmpty)
        precondition(speech.push("**world**!").first?.text == "Hello world!")
        precondition(speech.push("*微笑*你好。").first?.text == "你好。")
        precondition(speech.finish().isEmpty)
        let fence = String(repeating: "\u{60}", count: 3)
        precondition(speech.push("先播完这句。" + fence + "swift\n").first?.text == "先播完这句。")
        precondition(speech.push("let hidden = 1\n").isEmpty)
        precondition(speech.push(fence + "第二句。").first?.text == "第二句。")
        precondition(speech.finish().isEmpty)
        let window = UIWindow(windowScene: windowScene)
        self.window = window
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = UIColor(white: 0.055, alpha: 1)
        let host = UIHostingController(rootView: RippleChat(scene: scene))
        host.view.backgroundColor = .clear
        let chatParent = UIViewController()
        chatParent.view.backgroundColor = UIColor(RippleInk.canvas)
        window.rootViewController = chatParent
        chatParent.addChild(host)
        chatParent.view.addSubview(host.view)
        host.pinChat(to: chatParent.view)
        host.didMove(toParent: chatParent)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        precondition(host.view.frame.maxY == chatParent.view.bounds.maxY, "Background must cover the home indicator")
        for glyph in RippleGlyph.allCases {
            precondition(glyph.template(size: 22).size.width > 0, "Missing icon: " + glyph.rawValue)
        }
        verifyB67Invariants()
        if ProcessInfo.processInfo.arguments.contains("-disableRemote") {
            Task { @MainActor in await previewRemoteSetting() }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-dshOnly") {
            Task { @MainActor in
                if ProcessInfo.processInfo.arguments.contains("-expectRemoteOff") {
                    load(true, nativePhone: true)
                    precondition(!scene.remoteEnabled && scene.meta?.phoneModes == RippleMeta.allModes)
                    scene.send("switch", "remote")
                    precondition(scene.phone == nil && scene.meta?.mode == "dsh")
                    await capture("b80-after-relaunch")
                    scene.setRemoteEnabled(true)
                    precondition(scene.meta?.phoneModes == RippleMeta.allModes + ["remote"])
                }
                await previewPhoneModes()
                await previewDesktop()
            }
            return
        }
        var launchClock = RippleLaunchClock()
        launchClock.start(at: 0)
        precondition(launchClock.retryDelay == 0.6)
        launchClock.commit(at: 1)
        launchClock.start(at: 2)
        precondition(launchClock.committed == nil && launchClock.retryDelay == 1.2)
        launchClock.commit(at: 3)
        precondition(launchClock.report(at: 5).contains("前 1 次尝试及等待"))
        for _ in 0..<10 { launchClock.start(at: 10) }
        precondition(launchClock.retryDelay == 8)
        let follow = TimelineFollow()
        follow.drag(8)
        follow.measure(9)
        follow.release()
        follow.measure(0)
        follow.measure(150)
        precondition(!follow.pinned && follow.showReturn)
        var changes = 0
        let listener = follow.objectWillChange.sink { changes += 1 }
        for i in 1...500 { follow.measure(CGFloat(150 + i)) }
        precondition(changes == 0)
        follow.drag(-32)
        follow.release()
        follow.measure(0)
        // Reattaching updates both the keyboard anchor and the return button.
        precondition(follow.pinned && !follow.showReturn && changes == 2)
        listener.cancel()
        let bottom = TimelineFollow()
        let content = CGRect(x: 0, y: -420, width: 375, height: 1000)
        precondition(!bottom.needsAnchor(frame: content, viewport: 580))
        precondition(bottom.needsAnchor(frame: content, viewport: 330))
        precondition(!bottom.needsAnchor(frame: content, viewport: 330))
        let adjusted = content.offsetBy(dx: 0, dy: -250)
        for _ in 0..<80 { precondition(!bottom.needsAnchor(frame: adjusted, viewport: 330)) }
        precondition(!bottom.needsAnchor(frame: adjusted.offsetBy(dx: 0, dy: -22), viewport: 308))
        bottom.drag(40)
        precondition(!bottom.needsAnchor(frame: adjusted, viewport: 286))
        bottom.release()
        precondition(!bottom.needsAnchor(frame: adjusted, viewport: 264) && !bottom.pinned)
        let slow = TimelineFollow()
        for step in 1...60 { slow.drag(CGFloat(step) / 10) }
        slow.release()
        precondition(!slow.pinned)
        precondition(!slow.needsAnchor(frame: content, viewport: 650) && slow.gap < 0)
        precondition(!slow.needsAnchor(frame: content, viewport: 490) && slow.showReturn)
        slow.drag(-5)
        slow.release()
        _ = slow.needsAnchor(frame: content, viewport: 580, measuredEnd: false)
        precondition(!slow.pinned)
        slow.finishGesture()
        slow.measure(0)
        precondition(!slow.pinned)
        // A small reversal at lift-off or an inset change can put the
        // physical end under a reader who has not asked to follow it.
        slow.drag(14)
        slow.drag(12)
        slow.release()
        slow.measure(0)
        slow.finishGesture()
        precondition(!slow.pinned)
        slow.drag(-18)
        slow.release()
        slow.measure(0, resized: true)
        slow.measure(0)
        slow.finishGesture()
        precondition(!slow.pinned)
        slow.track("first")
        slow.drag(-22)
        slow.release()
        slow.measure(0)
        precondition(slow.pinned)
        slow.measure(200)
        precondition(slow.firstPageAdvance(id: "first", y: 40, height: 800, measuredEnd: true) == nil)
        slow.track("second")
        precondition(slow.firstPageAdvance(id: "second", y: 40, height: 800, measuredEnd: true) == 0)
        precondition(slow.firstPageAdvance(id: "second", y: 40, height: 800, measuredEnd: false) == 0)
        precondition(slow.firstPageAdvance(id: "second", y: 360, height: 800, measuredEnd: false) == 215)
        slow.track(nil)
        precondition(slow.firstPageAdvance(id: "second", y: 40, height: 800, measuredEnd: true) == 0)
        precondition(slow.firstPageAdvance(id: "other", y: 40, height: 800, measuredEnd: true) == nil)
        let insert = TimelineFollow()
        _ = insert.needsAnchor(frame: content, viewport: 580)
        var grown = content
        grown.size.height += 84
        precondition(!insert.needsAnchor(frame: grown, viewport: 580, measuredEnd: false))
        precondition(insert.gap == 84)
        _ = insert.needsAnchor(frame: grown.offsetBy(dx: 0, dy: -82), viewport: 580)
        precondition(insert.gap == 2)
        scene.input.field.output = { [weak self] event in
            guard let height = event["height"] as? CGFloat else { return }
            DispatchQueue.main.async {
                if let input = self?.scene.input, input.field.matches(event) { input.height = height }
            }
        }
        load()
        scene.input.receive(["scene":true, "owner":"example", "text":"", "rect":[0.0,0.0,280.0,44.0],
                             "placeholder":"发消息", "revision":0])
        Task { @MainActor in
            // Exercise the same title, status and tap routing for both
            // hosts, even with identical session IDs and out-of-order receipts.
            let server = URL(string: "https://example.invalid/")!
            let other = URL(string: "https://example.invalid:9443/")!
            await checkHistoryPages(server)
            let life = RippleWatch(mode: "life", id: "same", run: "1", receipt: "opaque", title: "  周末\n散步计划 ")
            let pc = RippleWatch(mode: "dsh", id: "same", run: "2", title: "整理相册")
            for watch in [pc, life] {
                let notice = RippleTaskNotice(watch, server: server, showTitle: true)
                let data = try! JSONEncoder().encode(notice)
                let content = (try! JSONDecoder().decode(RippleTaskNotice.self, from: data)).content()
                precondition(content.title == (watch.mode == "life" ? "周末 散步计划" : "整理相册"))
                precondition(content.body == "任务已完成" && content.subtitle.isEmpty)
                precondition(content.userInfo.count == 3 && content.userInfo["receipt"] == nil)
                let target = RippleTaskNotice.destination(content.userInfo, server: server)
                precondition(target?.mode == watch.mode && target?.id == "same")
                precondition(RippleTaskNotice.destination(content.userInfo, server: other) == nil)
            }
            let hidden = RippleTaskNotice(life, server: server, showTitle: false).content()
            precondition(hidden.title == "任务已完成" && hidden.body.isEmpty && hidden.userInfo["title"] == nil)
            var longWatch = pc
            longWatch.title = "新对话"
            let unnamed = RippleTaskNotice(longWatch, server: server, showTitle: true).content()
            precondition(unnamed.title == "任务已完成" && unnamed.body.isEmpty)
            longWatch.title = String(repeating: "🌤️", count: 50)
            let clipped = RippleTaskNotice(longWatch, server: server, showTitle: true).content()
            precondition(clipped.title.count == 36 && clipped.title.last == "…")
            precondition(UIImage(systemName: "clock.arrow.circlepath") != nil)
            await capture("home")
            load(active: 3)
            await capture("home-running")
            load(unread: 105)
            await capture("home-unread")
            load()
            // Match the production UIKit parent/child hierarchy, including safe areas.
            let parent = UIViewController()
            parent.view.backgroundColor = UIColor(RippleInk.canvas)
            window.rootViewController = parent
            let launch = RippleLaunchEntry()
            launch.frame = parent.view.bounds
            launch.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            parent.view.addSubview(launch)
            launch.install(in: parent)
            launch.backgroundColor = UIColor(RippleInk.canvas)
            UserDefaults.standard.set(RippleMeta.allModes, forKey: RippleMeta.modesKey)
            launch.display(defaultMode: "life")
            launch.connection(ready: false, failed: true)
            precondition(launch.scene.meta?.mode == "life")
            precondition(launch.scene.meta?.retry == true)
            await capture("offline")
            guard let local = launch.scene.input.field.subviews.compactMap({ $0 as? UITextView }).first else { fatalError("Missing offline editor") }
            local.text = "先在这里写点东西"
            launch.scene.input.field.textViewDidChange(local)
            launch.scene.send("tap","new-chat-btn")
            precondition(launch.scene.sessions.count == 2 && local.text.isEmpty)
            let old = launch.scene.sessions[1].id
            launch.scene.send("select", old)
            precondition(local.text == "先在这里写点东西")
            _ = launch.scene.input.field.textView(local, shouldChangeTextIn: NSRange(location:0,length:0), replacementText:"\n")
            precondition(launch.ticket != nil && launch.scene.lines.first?.text == "先在这里写点东西")
            let originalTicket = launch.ticket
            launch.display(defaultMode: "dsh")
            precondition(launch.ticket == originalTicket && launch.scene.meta?.mode == "life")
            launch.connection(ready: false, failed: true)
            await capture("offline-pending")
            // Simulate WebKit never replying to the first-turn request.
            precondition(launch.beginHandoff(timeout: 0.05) != nil && !launch.isUserInteractionEnabled)
            try? await Task.sleep(nanoseconds: 200_000_000)
            precondition(!launch.handoff && launch.ticket == nil && launch.isUserInteractionEnabled)
            precondition(local.text == "先在这里写点东西" && launch.scene.input.field.isUserInteractionEnabled)
            _ = launch.scene.input.field.textView(local, shouldChangeTextIn: NSRange(location:0,length:0), replacementText:"\n")
            precondition(launch.ticket != nil && launch.ticket != originalTicket)
            launch.scene.send("message", old, "undo")
            precondition(launch.ticket == nil && local.text == "先在这里写点东西")
            launch.scene.send("switch", "dsh")
            // Fresh entry retains only the selected mode and never sends old drafts.
            launch.startFresh()
            precondition(launch.scene.meta?.mode == "dsh" && local.text.isEmpty)
            guard let packet = launch.beginHandoff() else { fatalError("No launch handoff") }
            precondition(packet["draftOnly"] as? Bool == true && (packet["drafts"] as? [[String:Any]])?.count == 1)
            launch.reset()
            window.rootViewController = chatParent
            launch.removeFromSuperview()
            guard scene.meta?.mode == "life", scene.lines.isEmpty, !scene.input.field.isHidden else { fatalError("Unexpected chat state") }
            load(true)
            await capture("work")
            load()
            let message = "## 周末去海边\n\n沿着海滨步道走到**灯塔**，傍晚刚好能看到日落。\n\n- 轻便的鞋\n- 水和一件薄外套"
            let question = line("1", "周末想去海边散步，有什么建议？", true)
            let answer = line("2", message, false)
            update(["order":["1","2"], "lines":[question,answer]])
            await capture("chat")
            scene.input.receive(["scene":true, "owner":"example", "text":"再帮我规划一下路线吧", "revision":1,
                                 "focus":true, "rect":[0.0,0.0,280.0,44.0], "placeholder":"发消息"])
            await capture("typing")
            // Let simctl capture the separate system keyboard window too.
            try? Data("yes".utf8).write(to: directory.appendingPathComponent("typing"))
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard scene.input.field.window != nil, scene.input.field.bounds.width > 120 else { fatalError("Input is offscreen") }
            guard let editor = scene.input.field.subviews.compactMap({ $0 as? UITextView }).first else { fatalError("Missing chat editor") }
            let draft = "再帮我规划一下路线吧"
            precondition(editor.text == draft)
            await checkTray(editor)
            precondition(editor.text == draft)
            let history = (0..<14).map { line("history-\($0)", "沿海步道的第 \($0 + 1) 个观景点", $0.isMultiple(of: 2)) }
            update(["order":history.map { $0["id"] as! String }, "lines":history])
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let list = timeline(in: host.view) else { fatalError("Missing timeline") }
            @MainActor func distanceToEnd() -> CGFloat {
                list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.maxY
            }
            @MainActor func recordViewport(_ stage: String) {
                let line = "\(stage) height=\(list.bounds.height) offset=\(list.contentOffset.y) gap=\(distanceToEnd()) input=\(scene.input.height)\n"
                let file = self.directory.appendingPathComponent("viewport.txt")
                let previous = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                try? (previous + line).write(to: file, atomically: true, encoding: .utf8)
            }
            // The input tray and lazy rows can finish layout on separate frames.
            // Wait for a stationary viewport before checking the effect of keystrokes.
            var previousOffset = list.contentOffset.y
            var stableFrames = 0
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                let current = list.contentOffset.y
                stableFrames = abs(previousOffset - current) < 0.5 && abs(distanceToEnd()) <= 1 ? stableFrames + 1 : 0
                previousOffset = current
                if stableFrames >= 6 { break }
            }
            recordViewport("initial")
            // Reopen the keyboard at the end of a long list. Capture the actual
            // viewport after the list has scrolled away and returned.
            editor.resignFirstResponder()
            try? await Task.sleep(nanoseconds: 650_000_000)
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
            try? await Task.sleep(nanoseconds: 200_000_000)
            list.setContentOffset(CGPoint(x: 0, y: max(-list.adjustedContentInset.top,
                list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)), animated: false)
            try? await Task.sleep(nanoseconds: 350_000_000)
            await capture("bottom-before-keyboard")
            await traceFocus(editor, "reopen-at-bottom")
            recordViewport("reopened")
            await capture("bottom-keyboard-reopened")
            recordViewport("reopened-settled")
            precondition(editor.isFirstResponder && list.window != nil && list.bounds.height > 100)
            precondition(scene.lines.count == history.count && abs(distanceToEnd()) <= 1)
            let resting = list.bounds.maxY - list.adjustedContentInset.bottom
            let bottomVisible = abs(distanceToEnd()) <= 1
            let initialHeight = scene.input.height
            for draft in ["我", "我在", "我在海边", "我在海边🌊"] {
                editor.text = draft
                scene.input.field.textViewDidChange(editor)
                try? await Task.sleep(nanoseconds: 60_000_000)
                precondition(abs(scene.input.height - initialHeight) <= 1)
                recordViewport("single-line")
                // The Chinese suggestion strip may legitimately resize the viewport.
                let bottom = list.bounds.maxY - list.adjustedContentInset.bottom
                precondition(abs(bottom - resting) <= 1 && abs(distanceToEnd()) <= 1, "Typing displaced the bottom row")
            }
            editor.text = "第一行\n第二行"
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            scene.input.field.textViewDidChange(editor)
            try? await Task.sleep(nanoseconds: 350_000_000)
            precondition(scene.input.height > 44)
            await capture("bottom-typing")
            recordViewport("two-lines")
            precondition(bottomVisible && abs(distanceToEnd()) <= 1, "The last row must stay above the keyboard")
            for _ in 0..<4 { editor.deleteBackward() }
            try? await Task.sleep(nanoseconds: 350_000_000)
            recordViewport("backspace")
            precondition(editor.text == "第一行" && abs(editor.contentOffset.y) < 1)
            precondition(abs(distanceToEnd()) <= 1)
            scene.input.field.endEditing(true)
            scene.input.receive(["scene":true, "owner":"example", "text":"", "revision":16,
                                 "rect":[0.0,0.0,280.0,44.0]])
            let rich = """
            在海边散步，傍晚的光线最柔和。建议从**滨海公园**出发，沿步道一路向西。

            ---
            ## 二、路线与时间安排
            全程约 3 公里，留出一个半小时，途中有三个适合停留的地方。
            - **海滨步道**，从入口沿海岸线向西走，路面平缓，经过观景台时可以稍作停留。
            - `Sunset Point`，提前半小时到，等太阳接近海面再拍照。
            - **灯塔**，日落后从这里返回。
            """
            recordViewport("markdown")
            // Text changes twice while the scene metadata is unchanged.
            // Two successive frames with identical pixels indicate stale UI.
            var live = line("r", "沿着海岸线慢慢走。", false)
            live["live"] = true
            update(["order":["r"], "lines":[live]])
            await capture("partial")
            live["text"] = rich
            update(["lines":[live]])
            precondition(scene.lines.first?.text == rich)
            await capture("stream")
            update(["order":["r"], "lines":[line("r",rich,false)]])
            await capture("rich")
            let code = #"""
            ### 今日安排与代码检查
            | 时段 | 地点 | 状态 |
            |:---|:---:|---:|
            | **傍晚** | `海滨步道` | 18:00 |
            | 夜间 | 灯塔观景台 | 20:30 |

            > 记得带一件**薄外套**，海风会变凉。
            > - [ ] 带充电宝
            > - [x] 检查路线

            ```swift
            import SwiftUI

            struct Greeting {
                let title = "周末散步计划"
                func run() -> Int {
                    print(title)
                    return 42
                }
            }
            ```

            ```python
            def plan_route(stops: list[str]) -> str:
                # Format walking route
                return " -> ".join(stops)
            ```

            由二次方程求根公式与高斯积分可知 $e^{i\pi} + 1 = 0$：

            $$
            x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}, \quad \int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}
            $$
            """#
            update(["order":["c"], "lines":[line("c",code,false)]])
            await capture("code")
            let images = ["partial","stream","rich","code"].compactMap { name in
                try? Data(contentsOf: directory.appendingPathComponent(name + ".png"))
            }
            guard Set(images).count == 4 else { fatalError("Stream snapshots did not change") }
            // Verify an open fence on the actual streaming view, not an obsolete splitter.
            live["text"] = "```swift\nlet minutes = 45"
            update(["order":["r"], "lines":[live]])
            await capture("markdown-open-fence")
            await checkStreamReading(in: host.view)
            let drawer = RippleSidebar(scene: scene, meta: scene.meta!, close: {}, settings: {})
                .frame(width: 348).background(.regularMaterial).frame(maxWidth: .infinity, alignment: .leading)
            window.rootViewController = UIHostingController(rootView: drawer)
            await capture("sidebar")
            window.rootViewController = chatParent
            load(true, running: true)
            update(["order":["1","2"], "lines":[question,answer]])
            scene.input.receive(["scene":true, "owner":"sample2", "text":"", "streaming":true,
                                 "revision":2, "rect":[0.0,0.0,280.0,44.0]])
            await capture("desktop")
            await showActivity(question)
            guard scene.input.field.subviews.contains(where: {
                $0.accessibilityIdentifier == "ripple.stop" && !$0.isHidden
            }) else { fatalError("Missing stop action") }
            // A short turn must never flash a stop icon, even after a
            // delayed work item from the previous turn would have fired.
            let field = scene.input.field
            for busy in [false,true,false] {
                scene.input.receive(["scene":true, "owner":"sample2", "text":"", "streaming":busy,
                                     "revision":2, "rect":[0.0,0.0,280.0,44.0]])
            }
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !field.subviews.contains(where: {
                $0.accessibilityIdentifier == "ripple.stop" && !$0.isHidden
            }) else { fatalError("Stale stop action") }
            load(true, recording: true)
            update(["order":["1","2"], "lines":[question,answer]])
            scene.meter.level = 0.62
            scene.meter.transcript = "帮我把今天的笔记整理一下"
            await capture("voice")
            await capture("wave-motion")
            let frames = ["voice","wave-motion"].compactMap { name in
                try? Data(contentsOf: directory.appendingPathComponent(name + ".png"))
            }
            precondition(Set(frames).count == 2)
            load(true, recording: true, cancelling: true)
            update(["order":["1","2"], "lines":[question,answer]])
            await capture("voice-cancel")
            scene.meter.transcript = ""
            load(true)
            var sample = answer
            sample["usage"] = ["total": 12480, "config": "DeepSeek V4  ·  思考强度 高",
                               "metrics": "8.2 秒  ·  工具 2 次  ·  3 轮",
                               "parts": [
                                 ["key":"input","label":"新输入","value":3900,"percent":"31.3%","hint":"新输入"],
                                 ["key":"output","label":"输出","value":2340,"percent":"18.8%","hint":"输出"],
                                 ["key":"read","label":"缓存读取","value":6240,"percent":"50%","hint":"缓存读取"]
                               ]] as [String: Any]
            update(["order":["1","2"], "lines":[question,sample]])
            guard let usage = scene.lines.last?.usage, usage.total == 12480 else { fatalError("No usage") }
            precondition(usage.breakdown.count == 3)
            let invalid = RippleUsage.Part(key: "bad", label: "", hint: "", percent: "", value: Int.max)
            precondition(RippleUsage(total: 42, parts: [invalid,invalid], config: "", metrics: "").breakdown.isEmpty)
            let usageHost = UIHostingController(rootView: RippleUsageSheet(report: usage))
            usageHost.sheetPresentationController?.detents = [.medium(), .large()]
            host.present(usageHost, animated: true)
            await capture("usage")
            usageHost.overrideUserInterfaceStyle = .light
            await capture("usage-light")
            usageHost.dismiss(animated: false)
            let art = UIGraphicsImageRenderer(size: CGSize(width:120, height:100)).jpegData(withCompressionQuality:0.8) { ctx in
                UIColor.systemIndigo.setFill()
                ctx.fill(CGRect(x:0,y:0,width:120,height:100))
                UIColor.systemOrange.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x:15,y:20,width:45,height:45))
            }
            let photos = ["pic", "pic2"].map { ["id":$0,"title":$0,"source":"image"] }
            update(["order":["1","2"],"lines":[question,answer],"attachments":photos])
            let thumb = art.base64EncodedString()
            update(["attachmentThumb":["pic",thumb]])
            scene.trimPreviews()
            update(["attachmentThumb":["pic2",thumb]])
            for _ in 0..<100 where scene.attachmentImages["pic2"] == nil {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            precondition(scene.attachmentImages["pic"] == nil && scene.attachmentImages["pic2"] != nil)
            scene.trimPreviews()
            for id in ["pic2","pic"] { update(["attachmentThumb":[id,thumb]]) }
            for _ in 0..<100 where scene.attachmentImages.count < 2 {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            precondition(scene.attachmentImages.count == 2)
            update(["attachments":[photos[0]]])
            await capture("attachment")
            update(["attachments":[]])
            precondition(scene.attachmentImages.isEmpty)
            load(true, narrow: true)
            update(["order":["1","2"], "lines":[question,answer]])
            window.rootViewController = UIHostingController(rootView:
                RippleChat(scene:scene).frame(width:320).background(RippleInk.canvas))
            await capture("small")
            var long = line("narrow-progress", "", false)
            long["live"] = true
            long["activity"] = ["goal":"安排从海滨公园走到灯塔的周末散步路线。",
                                "stage":"核对步行距离，沿途留出拍照和休息的时间。",
                                "result":"根据日落时间确定出发时间。","tools":[],"busy":false,"canGenerate":false] as [String:Any]
            update(["order":["1","narrow-progress"], "lines":[question,long]])
            await capture("summary-narrow")
            // Exercise both counters with a long title at 320 pt, then just unread replies.
            load(true, narrow: true, active: 12, unread: 105)
            update(["order":["1","2"], "lines":[question,answer]])
            await capture("small-tasks")
            window.overrideUserInterfaceStyle = .light
            load(true, narrow: true, unread: 2)
            update(["order":["1","2"], "lines":[question,answer]])
            await capture("small-unread")
            window.overrideUserInterfaceStyle = .dark
            load(true)
            window.rootViewController = UIHostingController(rootView: RippleSettings(scene: scene))
            await capture("settings")
            window.overrideUserInterfaceStyle = .light
            await capture("settings-light")
            load()
            await capture("light")
            load(true)
            let presets: [[String:Any]] = [
                ["id":"follow","title":"跟随电脑","detail":"使用电脑当前的默认预设"],
                ["id":"default","title":"标准模式","active":true,"detail":"处理代码、文件和资料，适合大多数任务。"],
                ["id":"chat","title":"聊天模式","selected":true,"detail":"按需搜索、阅读链接后作答。"],
                ["id":"tools","title":"PTC 模式","detail":"适合批量使用工具、整理与汇总结果。"],
                ["id":"create","title":"创造模式","detail":"通过对话定制功能。"],
                ["id":"lite","title":"极简模式","detail":"仅使用基础工具。"],
                ["id":"legacy","title":"历史配置","disabled":true]
            ]
            let models = ["DeepSeek V4","示例模型"].enumerated().flatMap { index, name in
                ["快速","深度思考"].enumerated().map { j, level -> [String:Any] in
                    ["id":String(index) + "-" + String(j),"title":level,"group":name,"family":name,
                     "source":"本地配置","selected":index == 0 && j == 0]
                }
            }
            update(["presets":presets,"models":models,"options":presets])
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                RipplePicker(scene:self.scene, preset:true, fromSettings:false).navigationTitle("Agent 预设")
            })
            await capture("quick")
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                RipplePicker(scene:self.scene, preset:true, fromSettings:true).navigationTitle("Agent 预设")
            })
            await capture("preset")
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                RipplePicker(scene:self.scene, preset:false, fromSettings:true).navigationTitle("模型与思考")
            })
            await capture("model")
            load(true, running: true)
            var sentPhoto = question
            sentPhoto["media"] = [["id":"sent", "title":"海边", "source":"image"]]
            sentPhoto["documents"] = [["id":"doc","title":"散步路线.pdf","detail":"PDF · 420 KB"]]
            update(["order":["1","2"],"lines":[sentPhoto,answer],"messageThumb":["sent",art.base64EncodedString()]])
            await requireMessageImages(["sent"])
            // Reopening the conversation must also work when the thumbnail
            // arrives in a separate patch, after all text has rendered.
            update(["order":[String]()])
            precondition(scene.messageImages.isEmpty)
            update(["order":["1","2"],"lines":[sentPhoto,answer]])
            window.rootViewController = UIHostingController(rootView: RippleChat(scene: scene))
            try? await Task.sleep(nanoseconds: 250_000_000)
            update(["messageThumb":["sent",art.base64EncodedString()]])
            await requireMessageImages(["sent"])
            await capture("sent-photo")
            let doc = scene.lines[0].documents![0]
            var taps = 0
            scene.output = { event in
                if event["action"] as? String == "document" { taps += 1 }
            }
            scene.openDocument(line: "1", item: doc)
            let first = scene.document.ticket!
            scene.openDocument(line: "1", item: doc)
            precondition(taps == 1 && scene.document.ticket == first)
            await capture("file-loading")
            scene.document.cancel()
            scene.openDocument(line: "1", item: doc)
            let second = scene.document.ticket!
            scene.document.finish(first, error: "stale")
            precondition(first != second && scene.document.ticket == second && scene.document.failure == nil)
            scene.document.finish(second, error: "打开失败，点按重试")
            precondition(scene.document.active == nil && scene.document.failure?.id == doc.id)
            await capture("file-retry")
            scene.document.cancel()
            scene.output = nil
            var landscape = line("wide", "", true)
            var portrait = line("tall", "", false)
            landscape["media"] = [["id":"wide-img","title":"横图","source":"image"]]
            portrait["media"] = [["id":"tall-img","title":"竖图","source":"image"]]
            update(["order":["wide","tall"],"lines":[landscape,portrait]])
            for (id, size) in [("wide-img", CGSize(width: 240, height: 90)),
                               ("tall-img", CGSize(width: 90, height: 220))] {
                let bytes = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.85) { ctx in
                    UIColor.systemIndigo.setFill()
                    ctx.fill(CGRect(origin: .zero, size: size))
                    UIColor.systemOrange.setFill()
                    ctx.cgContext.fillEllipse(in: CGRect(x: 12, y: 12, width: 42, height: 42))
                }
                update(["messageThumb":[id,bytes.base64EncodedString()]])
            }
            await requireMessageImages(["wide-img", "tall-img"])
            await capture("photos-aspect")
            update(["recent": (1...3).map { ["id":String($0),"title":"照片","detail":art.base64EncodedString()] }])
            window.rootViewController = UIHostingController(rootView: RippleTray(scene:scene) { _ in })
            await capture("recent")
            let tasks: [[String: Any]] = [
                ["id":"r","title":"查找沿路咖啡馆","group":"进行中","source":"running","detail":"对比三家店的营业时间"],
                ["id":"d","title":"周末散步计划","group":"已完成","source":"new","selected":true,"detail":"已经整理好路线和公交站点。"],
                ["id":"e","title":"同步照片","group":"需要处理","source":"error","detail":"电脑暂时离线"]]
            let taskMeta: [String:Any] = ["ideas":[String](),"mode":"dsh","title":"","greeting":"","subtitle":"","context":"","accent":"deepseek",
                "ready":true,"busy":true,"streaming":false,"earlier":false,"approval":false,"panel":"tasks","panelTitle":"任务记录",
                "toast":"","banner":"","queued":"","wait":"","undo":false,"retry":false,"recording":false,"cancel":false]
            update(["options":tasks,"meta":taskMeta])
            window.rootViewController = UIHostingController(rootView: RipplePanel(scene: scene))
            await capture("tasks")
            await captureB62Previews()
            await checkB698ChatLayoutAndThinking()
            try? Data("ok".utf8).write(to: directory.appendingPathComponent("ready"))
        }
        return
    }

    // Decoding runs off the main actor. Yield so the result can be published
    // and still fail the fixture if any requested thumbnail never arrives.
    private func requireMessageImages(_ ids: [String]) async {
        for _ in 0..<200 {
            if ids.allSatisfy({ scene.messageImages[$0] != nil }) { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(ids.allSatisfy { scene.messageImages[$0] != nil }, "Missing thumbnails: \(ids)")
    }

    private var trace = "phase,ms,editorBottom,contentBottom,keyboardTop,gapError\n"
    private weak var keyboardReference: UIView?
    private var phase = ""
    private var startTime = 0.0
    private weak var measuredScroll: UIScrollView?

    // Sample presentation layers, not the destination frames UIKit has already committed.
    @objc private func sampleKeyboard() {
        guard let root = window?.layer.presentation(),
              let dock = scene.input.field.layer.presentation() else { return }
        let y = dock.convert(CGPoint(x: 0, y: dock.bounds.maxY), to: root).y
        var bottom: CGFloat = -1
        if let scroll = measuredScroll, let layer = scroll.layer.presentation() {
            bottom = layer.convert(CGPoint(x: 0, y: scroll.contentSize.height), to: root).y
        }
        guard let reference = keyboardReference?.layer.presentation() else { return }
        let keyboard = reference.convert(CGPoint.zero, to: root).y
        let error = keyboard - y - 14
        trace += "\(phase),\(Int((CACurrentMediaTime()-startTime)*1000)),\(Int(y.rounded())),\(Int(bottom.rounded())),\(keyboard),\(error)\n"
    }

    private func traceFocus(_ editor: UITextView, _ label: String) async {
        // A sibling in the outer controller moves only with UIKit's guide.
        // Comparing presentation layers detects mid-animation drift even
        // when both endpoints eventually agree.
        guard let parent = window?.rootViewController?.view else { fatalError("Missing host") }
        let reference = UIView()
        reference.translatesAutoresizingMaskIntoConstraints = false
        reference.isUserInteractionEnabled = false
        parent.addSubview(reference)
        NSLayoutConstraint.activate([
            reference.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            reference.topAnchor.constraint(equalTo: parent.keyboardLayoutGuide.topAnchor),
            reference.widthAnchor.constraint(equalToConstant: 1),
            reference.heightAnchor.constraint(equalToConstant: 1)
        ])
        keyboardReference = reference
        defer { reference.removeFromSuperview() }
        parent.layoutIfNeeded()
        phase = label
        startTime = CACurrentMediaTime()
        measuredScroll = window.flatMap { timeline(in: $0) }
        let link = CADisplayLink(target: self, selector: #selector(sampleKeyboard))
        let fps = Float(window?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, fps), maximum: fps, preferred: fps)
        link.add(to: .main, forMode: .common)
        sampleKeyboard()
        editor.becomeFirstResponder()
        try? await Task.sleep(nanoseconds: 900_000_000)
        link.invalidate()
        // The bar's bottom inset (8) and inner padding (6) are the only
        // intentional space between the editor and a docked keyboard.
        let guide = parent.keyboardLayoutGuide.layoutFrame
        let field = scene.input.field
        let gap = guide.minY - field.convert(field.bounds, to: parent).maxY
        precondition(trace.contains("\n" + label + ","), "No keyboard frames recorded for \(label)")
        do { try trace.write(to: directory.appendingPathComponent("keyboard.csv"), atomically: true, encoding: .utf8) }
        catch { fatalError("Unable to write keyboard trace: \(error)") }
        precondition(abs(gap - 14) <= 1, "Incorrect keyboard gap: \(gap)")
    }

    // Exercise the actual responder exchange, including repeated close requests.
    private func checkTray(_ editor: UITextView) async {
        let field = scene.input.field
        guard let parent = window?.rootViewController?.view else { fatalError("No chat window") }
        var dismissed = 0
        let content = UIHostingConfiguration {
            RippleTray(scene: scene) { _ in }
        }.margins(.all, 0).makeContentView()
        precondition(field.openTray(content: content, onDismiss: { dismissed += 1 }))
        // On a cold simulator, the keyboard may attach after the responder switch.
        // Wait for the real tray and keyboard guide to settle, preserving all checks.
        var stable = 0
        for _ in 0..<120 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            let currentGap = parent.keyboardLayoutGuide.layoutFrame.minY - field.convert(field.bounds, to: parent).maxY
            stable = content.window != nil && content.bounds.height > 0 && abs(currentGap - 14) <= 1 ? stable + 1 : 0
            if stable >= 6 { break }
        }
        precondition(field.isFirstResponder && !editor.isFirstResponder)
        precondition(field.inputView is UIInputView && content.bounds.height > 0, "Tray height \(content.bounds.height)")
        let gap = parent.keyboardLayoutGuide.layoutFrame.minY - field.convert(field.bounds, to: parent).maxY
        precondition(abs(gap - 14) <= 1, "The tray and keyboard must have the same inset")
        await traceFocus(editor, "tray-to-editor")
        field.closeTray()
        precondition(editor.isFirstResponder && dismissed == 1 && field.inputView == nil)
    }

    private func checkPatches() {
        let original = scene.lines
        let revision = scene.revision
        for ids in [["answer", "absent"], ["answer", "answer"]] {
            let packet: [String: Any] = ["token":"test", "generation":1, "order":ids]
            let data = try! JSONSerialization.data(withJSONObject: packet)
            precondition(!scene.consume(String(decoding: data, as: UTF8.self)))
            precondition(scene.lines == original && scene.revision == revision)
        }
        precondition(scene.consume(#"{"token":"test","generation":0,"order":[]}"#))
        precondition(scene.lines == original && scene.revision == revision)
        precondition(scene.consume(#"{"token":"old-page","generation":99,"order":[],"lines":[]}"#))
        precondition(scene.lines == original && scene.revision == revision)
        var stream = line("answer", "中文🍀", false)
        stream["live"] = true
        update(["lines":[stream]])
        update(["append":["id":"answer","offset":4,"text":"继续"]])
        precondition(scene.lines.last?.text == "中文🍀继续" && !scene.needsSnapshot)
        update(["append":["id":"answer","offset":4,"text":"重复"]])
        precondition(scene.lines.last?.text == "中文🍀继续" && scene.needsSnapshot)
        // The last position still belongs to the intact array after a bad order.
        update(["lines":[line("answer", "刷新末条", false)]])
        precondition(scene.lines.last?.text == "刷新末条")
    }

    // The simulator terminates this process and verifies the preference on a cold launch.
    private func previewRemoteSetting() async {
        load(true, nativePhone: true)
        scene.setRemoteEnabled(true)
        window?.rootViewController = UIHostingController(rootView: RippleSettings(scene: scene))
        await capture("b80-settings-on")
        let revision = scene.dockRevision
        scene.send("switch", "remote")
        guard let route = scene.phone else { fatalError("Missing enabled fourth mode") }
        scene.setRemoteEnabled(false)
        precondition(scene.phone == nil && scene.dockRevision != revision)
        precondition(scene.meta?.phoneModes == RippleMeta.allModes && scene.meta?.mode == "dsh")
        load(true, nativePhone: true)
        precondition(scene.meta?.phoneModes == RippleMeta.allModes)
        scene.openPhone("remote")
        precondition(scene.phone == nil)
        var operations: [String] = []
        scene.phoneTransport = { packet in
            let body = packet["value"] as? [String:Any]
            operations.append(body?["op"] as? String ?? "")
            return "{}"
        }
        for op in ["begin","send","poll","close"] {
            _ = try? await scene.requestPhone(["op":op,"kind":"remote","owner":route.id.uuidString])
        }
        precondition(operations == ["close"])
        scene.phoneTransport = nil
        scene.openPhone("research")
        precondition(scene.phone?.kind == "research")
        scene.phone = nil
        await capture("b80-settings-off")
        try! Data("ok".utf8).write(to: directory.appendingPathComponent("remote-disabled"))
    }

    // Exercise the actual mode picker route and SwiftUI presentation with
    // isolated data. No desktop commands, accounts, or live research jobs.
    private func previewPhoneModes() async {
        load(true, nativePhone: true)
        precondition(scene.meta?.phoneModes == ["dsh","life","muse","remote"])
        await capture("b79-modes")
        let samples: [(String, String, String)] = [
            ("remote", "workspace", #"""
            {"page":"home","title":"原生 DSH","subtitle":"sakura.r53667944.nyat.app","rows":[
              {"id":"w1","group":"workspace","title":"Pixel Survival","detail":"E:/made in AI/Pixel Survival","badge":"2"},
              {"id":"w2","group":"workspace","title":"Ripple iOS","detail":"E:/xiaobai_ai/源码/iOS","badge":"1"},
              {"id":"s1","group":"w1","title":"排查 B80 樱花隧道重连状态","detail":"Pixel Survival","badge":"DeepSeek V4 · 高","busy":true},
              {"id":"s2","group":"w2","title":"核对原生界面安全区与键盘高度","detail":"Ripple iOS","badge":"DeepSeek V4"}]}
            """#),
            ("remote", "desktop", #"""
            {"page":"chat","id":"s1","title":"排查 B80 樱花隧道重连状态","subtitle":"Pixel Survival","detail":"DeepSeek V4 · 高","host":"sakura.r53667944.nyat.app","cwd":"E:/made in AI/Pixel Survival","ready":true,
             "lines":[{"id":"1","role":"user","text":"帮我检查这个项目的构建脚本并运行测试。"},
                      {"id":"2","role":"assistant","reasoning":"先检查仓库根目录的脚本与最近改动，确认依赖完整后再运行单元测试。","text":"已检查构建配置，发现 **2 项** 待确认改动，准备运行完整测试集。","detail":"DeepSeek V4 · 2.4s · 1.2k tokens",
                       "tools":[{"id":"t1","toolName":"read_file","title":"读取文件","args":"package.json","result":"version 2.0.0","elapsed":"0.3s","group":"done"},
                                {"id":"t2","toolName":"bash","title":"执行终端命令","args":"git status -sb","result":"M server.mjs","elapsed":"0.5s","group":"done"}],
                       "files":[{"id":"f1","title":"server.mjs","detail":"E:/made in AI/xiaobai_ai · 84 KB"}]}],
             "approvals":[{"id":"a1","toolName":"pwsh","title":"执行 PowerShell","reason":"运行项目测试套件验证修改","command":"node --test tests/ripple-phone.test.mjs","detail":"node --test tests/ripple-phone.test.mjs"}]}
            """#),
            ("research", "report", #"""
            {"page":"chat","id":"r1","title":"2026 年轻薄本避坑对比","subtitle":"深度研究","lines":[
              {"id":"r","role":"report","title":"2026 年 3000～5000 元轻薄本怎么选？","stage":"done","detail":"24s",
               "queries":["2026 轻薄本 真实差评 避坑","4000 元 续航 屏幕 实测对比"],
               "learnings":["优先 100% sRGB 护眼屏与双风扇散热 [1]","避开单铜管低色域入门型号 [2]"],
               "text":"优先看 **屏幕色域、续航与实测噪音** [1]。同价位建议选择 16GB/1TB 起步、双热管散热的型号。\n\n### 核心建议\n- **综合均衡**：金属机身 + 75Wh 以上电池 [1]\n- **避坑要点**：警惕标称高刷但实测频闪严重的低价款 [2]","sources":[{"id":"1","title":"2026 轻薄本横评与续航实测","detail":"zhihu.com","group":"2026-12","snippet":"实测 12 款主流型号在办公场景下的真实续航与温控表现。","url":"https://example.org/1"},{"id":"2","title":"购机避坑清单与常见通病","detail":"smzdm.com","group":"2026-12","snippet":"汇总真实买家三个月后的长期反馈与售后要点。","url":"https://example.org/2"}],"notes":["路线长度与潮汐"]}],"choices":["4000 元档哪款续航最稳？","需要剪辑视频要加多少预算？"]}
            """#),
            ("rpg", "adventure", #"""
            {"page":"chat","id":"g1","title":"凡人修仙 · 青云问道","subtitle":"青云宗 · 外门药园","stats":["HP 112/120","灵力 84/100","道心 85","灵石 24"],"die":16,
             "rpg":{"name":"林尘","realm":"炼气一层","root":"木火双伪灵根","location":"青云宗 · 外门药园","timeLabel":"第一年春","hp":112,"maxHp":120,"mp":84,"maxMp":100,"exp":45,"maxExp":100,"san":85,"maxSan":100,"gold":24,"mpLabel":"灵力","expLabel":"修为","sanLabel":"道心","currencyLabel":"灵石"},
             "armedRoll":{"stat":"insight","label":"洞察","raw":16,"modifier":2,"total":18,"dc":12,"tier":"检定成功","adv":"adv","dropped":7,"dice":[16,7]},
             "rollHistory":[{"raw":16},{"raw":7},{"raw":20},{"raw":3},{"raw":12},{"raw":19},{"raw":9}],
             "oracleEvent":"旧识现身 · 秘密交易",
             "detail":"洞察 · 16 + 2 = 18 · DC 12 · 检定成功",
             "rows":[
              {"id":"inv-0","group":"背包","title":"青锋铁剑 × 1","detail":"外门制式凡铁法器，略刻聚灵阵纹","badge":"精良","meta":"rare"},
              {"id":"inv-1","group":"背包","title":"下品聚气丹 × 2","detail":"服下可增进修为与回复灵力","badge":"精良","meta":"rare"},
              {"id":"inv-2","group":"背包","title":"外门弟子玉牌 × 1","detail":"出入藏经阁与坊市的凭证","badge":"普通","meta":"common"},
              {"id":"inv-3","group":"背包","title":"回春药水 × 1","detail":"琉璃瓶装红玉药液","badge":"史诗","meta":"epic"},
              {"id":"inv-4","group":"背包","title":"上古残卷 × 1","detail":"火漆封印的泛黄羊皮丹方","badge":"传说","meta":"legendary"},
              {"id":"inv-5","group":"背包","title":"下品灵石 × 18","detail":"修真界通用灵晶货币","badge":"精良","meta":"rare"}
             ],
             "skills":[
              {"id":"free","title":"自由掷骰","badge":"+0","detail":"纯命运 d20 检定"},
              {"id":"body","title":"体魄 / 战斗","badge":"+1","detail":"近战交锋与抗伤"},
              {"id":"talk","title":"游说 / 魅力","badge":"+2","detail":"交涉议价与套话"},
              {"id":"insight","title":"洞察 / 侦查","badge":"+2","detail":"识破谎言与陷阱"},
              {"id":"stealth","title":"潜行 / 敏捷","badge":"+1","detail":"隐匿与灵巧闪避"},
              {"id":"arcane","title":"秘术 / 智识","badge":"+3","detail":"功法催动与破译"}
             ],
             "lines":[
              {"id":"1","role":"assistant","text":"晨雾未散，青云宗外门药园的灵露还挂在叶尖。韩铁柱压低声音朝你招手：“林师弟，坊市里有个散修在低价甩卖残破玉简，你去不去？”"},
              {"id":"2","role":"user","mode":"do","oracle":"旧识现身 · 秘密交易","text":"仔细观察韩铁柱的神色，并查看灵田长势","roll":{"label":"洞察","raw":16,"modifier":2,"total":18,"dc":12,"tier":"检定成功","adv":"adv","dropped":7}},
              {"id":"3","role":"assistant","text":"你敏锐察觉他袖口沾着黑市才有的赤砂粉，这消息多半不假，但沈师姐巡查在即。","deltas":["修为 +10","道心 +2"]}],
             "choices":["先迎候沈师姐巡查，再打听残破玉简","借口取灵泉水，悄悄随韩铁柱去坊市","运起长春吐纳诀细察玉简传闻里的灵气破绽"],
             "choiceItems":[
              {"text":"先迎候沈师姐巡查，顺口套问坊市散修底细","stat":"talk","dc":12,"style":"交涉"},
              {"text":"借口取灵泉水，冒险随韩铁柱溜去黑市抢购","stat":"stealth","dc":15,"style":"冒险"},
              {"text":"运起长春吐纳诀，推演凝露草异变与玉简真伪","stat":"arcane","dc":12,"style":"奇谋"}
             ]}
            """#),
            ("tavern", "character", #"""
            {"page":"chat","id":"t1","title":"白璃","subtitle":"沉浸剧情","art":"/tavern/baili.jpg","lines":[
              {"id":"1","role":"assistant","text":"*她将纸灯轻轻放在木桌上，火光映亮眼底。*\n\n“你也听见远处的钟声了吗？”"},
              {"id":"2","role":"user","text":"听到了，像是从雾气深处传来的。"},
              {"id":"3","role":"assistant","text":"*她侧过头，指尖轻点窗棂，等最后一声回响落下。*\n\n“是从旧港来的。你看，那边有一条船正靠岸。”","version":2,"versions":3}]}
            """#)
        ]
        for (kind, name, json) in samples {
            window?.overrideUserInterfaceStyle = ["report","character"].contains(name) ? .light : .dark
            var opened = false
            scene.phoneTransport = { packet in
                guard let body = packet["value"] as? [String:Any], body["kind"] as? String == kind,
                      body["op"] as? String == "begin" else { return "" }
                opened = true
                return json
            }
            if kind == "remote" { scene.send("switch", kind) }
            else { scene.openPhone(kind) }
            await capture("b79-" + name)
            precondition(opened && scene.meta?.mode == "dsh" && scene.phone?.kind == kind)
            scene.phone = nil
            try? await Task.sleep(nanoseconds: 650_000_000)
        }
        scene.phoneTransport = nil
        window?.overrideUserInterfaceStyle = .dark
        // Dedicated B83 visual previews: painted loot grid & material/dice studio sheet.
        let bagItems: [PhoneItem] = [
            .init(id: "i1", title: "青锋铁剑 × 1", detail: "外门制式凡铁法器，略刻聚灵阵纹", badge: "精良", meta: "rare"),
            .init(id: "i2", title: "下品聚气丹 × 2", detail: "服下可增进修为与回复灵力", badge: "精良", meta: "rare"),
            .init(id: "i3", title: "回春药水 × 1", detail: "琉璃瓶装红玉药液", badge: "史诗", meta: "epic"),
            .init(id: "i4", title: "上古残卷 × 1", detail: "火漆封印的泛黄羊皮丹方", badge: "传说", meta: "legendary"),
            .init(id: "i5", title: "外门玉牌 × 1", detail: "翠玉宗门通行凭证", badge: "普通", meta: "common"),
            .init(id: "i6", title: "下品灵石 × 18", detail: "修真界通用灵晶货币", badge: "精良", meta: "rare"),
            .init(id: "i7", title: "古铜钥匙 × 1", detail: "秘库旧门铸铜钥匙", badge: "精良", meta: "rare"),
            .init(id: "i8", title: "龙纹印戒 × 1", detail: "鎏金古印护身指环", badge: "传说", meta: "legendary")
        ]
        if let win = self.window {
            let savedRoot = win.rootViewController
            let bagGrid = ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 12) {
                    ForEach(bagItems) { it in
                        let cleanName = it.name.components(separatedBy: " × ").first ?? it.name
                        let spec = RippleItemArtSpec.resolve(name: cleanName, detail: it.detail ?? "", rarity: it.meta)
                        VStack(spacing: 8) {
                            RippleItemThumbnail(spec: spec, size: 78, rarity: it.meta)
                            Text(it.name).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                            Text(spec.materialTag + " · " + (it.badge ?? "")).font(.caption2).foregroundStyle(.white.opacity(0.75))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity)
                        .rippleTactileRounded(pack: .riceSilk, radius: 16, texOpacity: 0.44)
                    }
                }
                .padding(16)
            }
            .background {
                RippleMaterialStageBackdrop(pack: .riceSilk, sceneHint: "修仙", remoteArtPath: nil, origin: nil, texIntensity: 0.50, sceneOpacity: 0.34)
            }
            win.rootViewController = UIHostingController(rootView: bagGrid)
            await capture("b83-rpg-bag")

            let studio = RippleMaterialStudioSheet(
                isTavern: false,
                sceneHint: "修仙",
                packRaw: .constant(RippleMaterialPack.oakTavern.rawValue),
                texIntensity: .constant(0.50),
                sceneOpacity: .constant(0.36),
                useSerif: .constant(true)
            )
            win.rootViewController = UIHostingController(rootView: studio)
            await capture("b83-materials")

            win.rootViewController = savedRoot
        }
    }

    // Native DSH snapshots and input assertions without a host or model.
    private func previewDesktop() async {
        let input = scene.input
        let field = input.field
        var sentRevisions = [Int]()
        field.output = { [weak input] event in
            if event["event"] as? String == "submit", let rev = event["revision"] as? Int {
                sentRevisions.append(rev)
            }
            guard let input else { return }
            if event["event"] as? String == "edit" { input.hasText = input.field.hasContent }
            if let height = event["height"] as? CGFloat {
                DispatchQueue.main.async {
                    if input.field.matches(event) { input.height = height }
                }
            }
        }
        func apply(_ revision: Int, attached: Bool = false, busy: Bool = false) {
            input.receive(["scene":true, "owner":"dsh", "text":"", "revision":revision, "placeholder":"给电脑发消息",
                           "attached":attached, "streaming":busy, "rect":[0.0,0.0,280.0,44.0]])
        }
        func visible(_ id: String) -> Bool {
            field.subviews.contains { $0.accessibilityIdentifier == id && !$0.isHidden }
        }
        load(true)
        apply(0)
        await capture("dsh-home")
        precondition(!field.subviews.contains { ($0 as? UILabel)?.text == "给电脑发消息" && !$0.isHidden })
        // Snapshot the actual call UI without requesting microphone access or starting a live task.
        if let hostWindow = self.window {
            let voice = RippleCallCoordinator()
            let overlay = UIHostingController(rootView: RippleVoiceCallView(call: voice))
            overlay.view.frame = hostWindow.bounds
            overlay.overrideUserInterfaceStyle = .dark
            hostWindow.addSubview(overlay.view)
            await capture("dsh-call")
            voice.showCaptions = true
            await capture("dsh-transcript")
            overlay.view.removeFromSuperview()
        }
        guard let editor = field.subviews.compactMap({ $0 as? UITextView }).first else { fatalError("Missing DSH editor") }
        let width = editor.bounds.width
        precondition(width > 120 && !visible("ripple.send") && field.voice != nil)
        await traceFocus(editor, "home")
        for draft in ["我", "我在", "我在测试输入"] {
            editor.text = draft
            field.textViewDidChange(editor)
            try? await Task.sleep(nanoseconds: 100_000_000)
            precondition(editor.isFirstResponder && input.hasText && visible("ripple.send"))
            precondition(abs(width - editor.bounds.width) <= 1 && input.height <= 46)
        }
        try? Data("yes".utf8).write(to: directory.appendingPathComponent("typing"))
        await capture("dsh-typing")
        guard let send = field.subviews.first(where: { $0.accessibilityIdentifier == "ripple.send" }) as? UIButton else {
            fatalError("Missing send button")
        }
        precondition(send.currentImage?.renderingMode == .alwaysOriginal && send.currentImage?.size.width == 34)
        send.sendActions(for: .touchUpInside)
        precondition(!send.isEnabled && sentRevisions.count == 1)
        guard let sent = sentRevisions.first else { fatalError("No submission") }
        input.receive(["scene":true, "owner":"dsh", "text":editor.text ?? "", "revision":sent-1,
                       "ack":true, "rect":[0.0,0.0,280.0,44.0]])
        precondition(!send.isEnabled)
        input.receive(["scene":true, "owner":"dsh", "text":"", "revision":sent,
                       "ack":true, "rect":[0.0,0.0,280.0,44.0]])
        precondition(send.isEnabled && editor.text.isEmpty)
        await checkTray(editor)
        editor.text = ""
        field.textViewDidChange(editor)
        precondition(!input.hasText && !visible("ripple.send"))
        field.endEditing(true)
        apply(max(sent + 1, 5), attached: true)
        precondition(visible("ripple.send"))
        apply(max(sent + 2, 6))
        load(true, narrow: true)
        window?.overrideUserInterfaceStyle = .light
        await capture("dsh-long")
        var prompt = line("question", "帮我整理一下本周的工作", true)
        prompt["buttons"] = [["id":"edit","title":"编辑重发"]]
        var reply = line("answer", "整理好了，周报里有本周进展和下周计划。", false)
        reply["buttons"] = [["id":"usage", "title":"生成详情"], ["id":"again", "title":"重新生成"]]
        reply["usage"] = ["total":823, "parts":[], "config":"示例模型", "metrics":"1 秒"] as [String: Any]
        let earlier = line("earlier", "上一轮的回答", false)
        update(["order":["earlier","question","answer"], "lines":[earlier,prompt,reply]])
        guard let actionMeta = scene.meta, let last = scene.lines.last, let report = last.usage else {
            fatalError("Missing toolbar fixture")
        }
        let timeline = RippleTimeline(scene: scene, meta: actionMeta, lines: scene.lines, revision: scene.revision, focus: nil, follow: TimelineFollow())
        precondition(timeline.toolbarID == "answer")
        precondition(scene.lines[1].menuCommands.isEmpty)
        precondition(last.menuCommands.map { $0.title } == ["重新生成"])
        precondition(report.total == 823 && report.breakdown.isEmpty)
        await capture("actions-light")
        window?.overrideUserInterfaceStyle = .dark
        await capture("actions-dark")
        let selection = UIHostingController(rootView: MessageSelectionSheet(text: last.text))
        window?.rootViewController?.present(selection, animated: false)
        await capture("select-text")
        @MainActor func textInSheet(_ view: UIView) -> UITextView? {
            if let text = view as? UITextView, text.accessibilityIdentifier == "ripple.selection" { return text }
            for child in view.subviews {
                if let text = textInSheet(child) { return text }
            }
            return nil
        }
        guard let selected = textInSheet(selection.view) else { fatalError("Missing system selection view") }
        precondition(selected.isSelectable && !selected.isEditable && selected.text == last.text)
        selected.selectedRange = NSRange(location: 0, length: 3)
        precondition(selected.selectedRange.length == 3 && editor.text.isEmpty)
        selection.dismiss(animated: false)
        checkPatches()
        apply(9)
        load(true, running: true)
        var live = line("live", "", false)
        live["live"] = true
        update(["order":["question", "live"], "lines":[prompt, live]])
        await capture("answer-skeleton")
        live["text"] = "本周完成了产品设计和测试，下一步"
        update(["lines":[live]])
        await capture("answer-live")
        precondition(scene.lines.last?.offersToolbar == false && editor.text.isEmpty)
        window?.overrideUserInterfaceStyle = .light
        load(true, running: true)
        update(["order":["1"], "lines":[line("1", "项目里有哪些文件？", true)]])
        apply(10, busy: true)
        await capture("dsh-busy")
        precondition(visible("ripple.stop"))
        window?.overrideUserInterfaceStyle = .dark
        await showActivity(line("1", "帮我安排一条周末散步路线", true))
        load(true)
        apply(11)
        var answer = line("doc-row", "已生成 [周报](</D:/项目/周报 (1).docx>)", false)
        answer["displayText"] = "已生成 [周报](ripple-file:/12)"
        answer["documents"] = [["id":"12", "title":"周报 (1).docx", "detail":"42 KB · 点按预览"],
                               ["id":"13", "title":"月度数据.xlsx", "detail":"28 KB · 点按预览"]]
        update(["order":["doc-row"], "lines":[answer]])
        let doc = scene.lines[0].documents![0]
        precondition(scene.lines[0].displayText == "已生成 [周报](ripple-file:/12)")
        await capture("dsh-files")
        let failedShare = scene.document.begin(doc.id, share: true)!
        scene.document.finish(failedShare, error: "文件暂时无法分享")
        precondition(scene.document.failure?.share == true)
        await capture("share-retry")
        scene.openDocument(line: "doc-row", item: doc, share: true)
        let stale = scene.document.ticket!
        precondition(scene.document.shareOnly)
        scene.document.cancel()
        scene.openDocument(line: "doc-row", item: doc)
        scene.document.finish(stale, error: "stale")
        precondition(!scene.document.shareOnly && scene.document.active == "12")
        scene.document.cancel()
        let rows = (1...32).map { line("chat-\($0)", "这是第 \($0) 条消息。", $0 % 2 == 1) }
        update(["order":rows.compactMap { $0["id"] as? String }, "lines":rows])
        try? await Task.sleep(nanoseconds: 900_000_000)
        for round in 1...3 {
            await traceFocus(editor, "chat-\(round)")
            field.endEditing(true)
            try? await Task.sleep(nanoseconds: 650_000_000)
        }
        precondition(!field.keyboardTiming.isEmpty, "No keyboard refresh sample")
        load(true)
        guard let window, let meta = scene.meta else { fatalError("Missing DSH window or metadata") }
        window.rootViewController = UIHostingController(rootView:
            RippleSidebar(scene: scene, meta: meta, close: {}, settings: {})
                .frame(maxWidth: 340).background(RippleInk.canvas))
        await capture("dsh-sidebar")
        scene.output = { [weak self] packet in
            guard packet["action"] as? String == "archives", let ticket = packet["extra"] as? String else { return }
            let items = [["id":"a", "title":"整理项目文档", "note":"2026/12/18"],
                         ["id":"b", "title":"周末计划", "note":"2026/12/17"]]
            self?.update(["archive":["ticket":ticket, "restored":false, "error":"", "items":items] as [String:Any]])
        }
        window.rootViewController = UIHostingController(rootView: RippleArchiveList(scene: scene))
        await capture("dsh-archive")
        precondition(scene.archive?.items.count == 2)
        try? Data("ok".utf8).write(to: directory.appendingPathComponent("ready"))
    }

    // Use the real serial file store and its JSON bridge in the simulator.
    private func checkHistoryPages(_ server: URL) async {
        let store = RippleHistory.shared
        store.handle(["op": "clear"], server: server) { _ in }
        for packet in [
            ["op":"open", "mode":"dsh", "id":"missing", "tag":"miss"],
            ["op":"open", "mode":"invalid", "id":"pages", "tag":"invalid"],
            ["op":"save", "mode":"life", "id":"pages", "lines":"{", "tag":"malformed"]
        ] {
            let reply: [String: Any] = await withCheckedContinuation { continuation in
                store.handle(packet, server: server) { continuation.resume(returning: $0) }
            }
            precondition(reply["tag"] as? String == packet["tag"] && (reply["lines"] as? [Any])?.isEmpty == true)
        }
        for count in [1, 49, 50, 51, 100, 101] {
            let rows = (0..<count).map { RippleHistory.Line(user: $0 % 2 == 0, text: "行 \($0)") }
            let raw = String(decoding: try! JSONEncoder().encode(rows), as: UTF8.self)
            store.handle(["op": "save", "id": "pages", "mode": "dsh", "lines": raw], server: server) { _ in }
            let books = await store.list(server)
            precondition(books.count == 1 && books[0].pages.count == (count + 49) / 50)
            var loaded: [RippleHistory.Line] = []
            for page in books[0].pages.indices {
                let batch = await store.lines(server, books[0], page: page)
                precondition(batch.count == min(50, count - page * 50))
                loaded.append(contentsOf: batch)
            }
            precondition(loaded.map(\.text) == rows.map(\.text) && loaded.map(\.user) == rows.map(\.user))
        }
        // Simulate the cache boundary in the fixture server without writing 300 MB of pages.
        let key = SHA256.hash(data: Data(server.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RippleHistory-v1").appendingPathComponent(key)
        for (i, size) in [301, 295, 10, 2].enumerated() {
            let id = "fixture-\(size)"
            let folder = root.appendingPathComponent(id)
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let book = RippleHistory.Book(id: id, title: id, mode: "dsh", pages: [], bytes: size * 1024 * 1024,
                                          updated: Date(timeIntervalSince1970: Double(100 - i)))
            try! JSONEncoder().encode(book).write(to: folder.appendingPathComponent("index.json"))
        }
        store.handle(["op":"save", "mode":"dsh", "id":"pages", "lines":#"[{"user":true,"text":"test"}]"#],
                     server: server) { _ in }
        let remaining = await store.list(server)
        precondition(remaining.count == 3 && remaining.map(\.title).suffix(2) == ["fixture-295", "fixture-2"])
        store.handle(["op": "clear"], server: server) { _ in }
        let cleared = await store.list(server)
        precondition(cleared.isEmpty)
    }

    private func showActivity(_ question: [String:Any]) async {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "ripple.progress.expand")
        var row = line("demo-progress", "", false)
        row["live"] = true
        row["progress"] = "思考中"
        var activity: [String:Any] = ["goal":"为你安排一条适合周末的散步路线",
            "stage":"正在核对天气和步行距离", "result":"生成路线推荐与时间安排",
            "tools":[] as [[String:Any]], "busy":false, "canGenerate":false]
        row["activity"] = activity
        update(["order":["1","demo-progress"], "lines":[question,row]])
        await capture("summary-unknown")
        var tools: [[String:Any]] = [
            ["id":"0","kind":"thinking","title":"思考","preview":"Check the walking distance","caption":"确认步行距离","elapsed":"","status":"done"],
            ["id":"1","title":"查看步行路线","elapsed":"0.8 秒","status":"done"],
            ["id":"2","title":"查询日落时间","elapsed":"","status":"running"]
        ]
        activity["tools"] = tools
        activity["thinkingMs"] = 1100
        row["progress"] = "工具调用 · 3 次"
        row["activity"] = activity
        update(["lines":[row]])
        await capture("activity")
        tools[2]["status"] = "done"
        tools[2]["elapsed"] = "0.4 秒"
        activity["tools"] = tools
        activity["result"] = "日落前一小时出发，沿海滨步道步行约 3 公里"
        row["activity"] = activity
        row["live"] = false
        row["text"] = "建议从海滨公园出发，沿步道向西走到灯塔。全程约 **3 公里**。"
        update(["order":["1","demo-progress"], "lines":[row]])
        await capture("collapsed")
        window?.overrideUserInterfaceStyle = .light
        await capture("summary-light")
        window?.overrideUserInterfaceStyle = .dark
        defaults.set(false, forKey: "ripple.progress.expand")
    }

    // Exercise Build 59-62 blind spots: light-mode chat, iPad width, landscape,
    // XXL Dynamic Type, overflowing stepDetailBox, wallpaper grid and cropper.
    private func captureB62Previews() async {
        load(true)
        let sampleCode = "```swift\n// Highlighted code sample\nfunc greet(name: String) -> String {\n    return \"你好, \\(name)\"\n}\n```"
        let longDetail = (1...32).map { "第 \($0) 行：正在检查布局、滚动边界与安全区对齐情况。" }.joined(separator: "\n")
        let question = line("q-b62", "帮我检查一下代码和长思考框。", true)
        var overflowRow = line("overflow-step", "已完成检查。", false)
        overflowRow["activity"] = [
            "tools": [
                ["id":"0","kind":"thinking","title":"思考","preview":"Long reasoning trace","caption":"检查滚动小框渐隐",
                 "elapsed":"1.2 秒","status":"done","input":longDetail,"output":""]
            ]
        ]
        var codeReply = line("code-msg", sampleCode, false)
        codeReply["live"] = false
        update(["order":["q-b62","overflow-step","code-msg"], "lines":[question,overflowRow,codeReply]])
        window?.overrideUserInterfaceStyle = .light
        window?.rootViewController = UIHostingController(rootView: RippleChat(scene: scene))
        await capture("chat-light")
        window?.overrideUserInterfaceStyle = .dark
        window?.rootViewController = UIHostingController(rootView:
            RippleChat(scene: scene).frame(width: 768, height: 1024).background(RippleInk.canvas))
        await capture("chat-ipad", size: CGSize(width: 768, height: 1024))
        window?.rootViewController = UIHostingController(rootView:
            RippleChat(scene: scene).frame(width: 844, height: 390).background(RippleInk.canvas))
        await capture("chat-landscape", size: CGSize(width: 844, height: 390))
        window?.rootViewController = UIHostingController(rootView:
            RippleChat(scene: scene).environment(\.dynamicTypeSize, .accessibility4).background(RippleInk.canvas))
        await capture("chat-xxl")
        if let step = scene.lines.first(where: { $0.id == "overflow-step" }), let act = step.activity {
            window?.rootViewController = UIHostingController(rootView:
                RippleActivityView(scene: scene, line: step, activity: act).padding())
            await capture("step-detail-overflow")
        }
        let albumItems: [[String:Any]] = (1...6).map { i in
            ["id":"w\(i)", "title":"壁纸 \(i)", "selected": i == 1]
        }
        update(["album": albumItems])
        for (i, tint) in [UIColor.systemIndigo, .systemTeal, .systemPink, .systemOrange, .systemPurple, .systemBlue].enumerated() {
            let bytes = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 240)).jpegData(withCompressionQuality: 0.8) { ctx in
                tint.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 180, height: 240))
            }
            update(["thumbnail": ["w\(i+1)", bytes.base64EncodedString()]])
        }
        window?.rootViewController = UIHostingController(rootView: NavigationStack {
            RippleAlbum(scene: scene, rotation: .constant("random"))
        })
        for _ in 0..<200 where scene.thumbs.count < albumItems.count {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(albumItems.allSatisfy { scene.thumbs[$0["id"] as! String] != nil }, "Incomplete wallpaper album")
        await capture("wallpaper-album")
        if let cropSample = scene.thumbs["w1"] {
            window?.rootViewController = UIHostingController(rootView:
                RippleWallpaperCropper(image: cropSample, previewOpacity: 35) { _ in })
            await capture("wallpaper-cropper")
        }
    }

    private func verifyB67Invariants() {
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let light = UITraitCollection(userInterfaceStyle: .light)
        let themes = ["deepseek", "mist", "daiqing", "dusk", "turquoise", "amber"]
        var darkSwatches = Set<String>()
        for theme in themes {
            let p = RippleMeta.sendPalette(for: theme)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            precondition(p.fill.resolvedColor(with: dark).getRed(&r, green: &g, blue: &b, alpha: &a) && a > 0.99)
            darkSwatches.insert(String(format: "%.2f,%.2f,%.2f", r, g, b))
            precondition(p.fill.resolvedColor(with: light).getRed(&r, green: &g, blue: &b, alpha: &a) && a > 0.99)
        }
        precondition(darkSwatches.count == themes.count, "Every theme must produce a distinct Send button color")
        let mono = RippleMeta.sendPalette(for: "deepseek")
        var mr: CGFloat = 0, mg: CGFloat = 0, mb: CGFloat = 0, ma: CGFloat = 0
        mono.fill.resolvedColor(with: dark).getRed(&mr, green: &mg, blue: &mb, alpha: &ma)
        precondition(mr > 0.95 && mg > 0.95 && mb > 0.95, "Dark monochrome Send button must be high-contrast light")
        mono.fill.resolvedColor(with: light).getRed(&mr, green: &mg, blue: &mb, alpha: &ma)
        precondition(mr < 0.15 && mg < 0.15 && mb < 0.15, "Light monochrome Send button must be high-contrast dark")
        precondition(!RippleMeta.voiceCallEnabledKey.isEmpty)

        // Wallpaper crop frame must match the full screen aspect ratio and remain horizontally centered.
        let full = CGSize(width: 393, height: 852)
        let safe = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        let crop = RippleWallpaperCropper.cropFrame(fullSize: full, safeInsets: safe)
        precondition(abs((crop.width / crop.height) - (full.width / full.height)) < 0.02, "Crop aspect mismatch")
        precondition(abs(crop.midX - full.width / 2) <= 1, "Crop frame must be centered")

        // Quadrant pixel test: verify normalized crop coordinates map 1:1 without Y-flip or drift.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let sample = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 200), format: format).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            UIColor.green.setFill(); ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
            UIColor.blue.setFill(); ctx.fill(CGRect(x: 0, y: 100, width: 100, height: 100))
            UIColor.yellow.setFill(); ctx.fill(CGRect(x: 100, y: 100, width: 100, height: 100))
        }
        guard let croppedData = RippleWallpaperCropper.renderCroppedJPEG(
            image: sample,
            normalizedCrop: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        ), let decoded = UIImage(data: croppedData), let cg = decoded.cgImage else {
            fatalError("Wallpaper crop export failed")
        }
        precondition(cg.width == 100 && cg.height == 100, "Unexpected cropped size \(cg.width)x\(cg.height)")
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let probeCtx = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { fatalError("Missing pixel probe context") }
        probeCtx.draw(cg, in: CGRect(x: -50, y: -50, width: 100, height: 100))
        precondition(pixel[0] > 200 && pixel[1] > 200 && pixel[2] < 60, "Cropped quadrant color drift: \(pixel)")
    }

    private func checkStreamReading(in view: UIView) async {
        load(true, running: true)
        let question = line("walk", "请详细介绍这条海滨步道。", true)
        var text = "## 从海滨公园出发"
        var reply = line("route", text, false)
        reply["live"] = true
        reply["progress"] = "正在整理路线"
        var pending = line("outbox", "待核对", true)
        pending["pending"] = true
        update(["order":["walk","route","outbox"], "lines":[question,reply,pending]])
        try? await Task.sleep(nanoseconds: 450_000_000)
        @MainActor func append(_ chunk: String) {
            update(["append":["id":"route", "offset":text.utf16.count, "text":chunk]])
            text += chunk
            precondition(scene.lines[1].text == text)
        }
        @MainActor func marker(_ parent: UIView) -> TimelineMarker.Marker? {
            if let mark = parent as? TimelineMarker.Marker, mark.replyID == "route" { return mark }
            for child in parent.subviews {
                if let mark = marker(child) { return mark }
            }
            return nil
        }
        guard let initial = marker(view) else { fatalError("Missing heading") }
        let initialY = initial.convert(initial.bounds, to: view).minY
        append((1...32).map { "\n\n第 \($0) 站，沿着海岸线慢慢走。🌊" }.joined())
        await capture("reading-start")
        guard let list = timeline(in: view), let heading = marker(list), let follow = heading.follow else {
            fatalError("Missing live answer")
        }
        @MainActor func position() -> CGFloat {
            guard let body = marker(list) else { fatalError("Answer left the viewport") }
            return body.convert(body.bounds, to: list).minY - list.contentOffset.y - list.adjustedContentInset.top
        }
        let start = position()
        let headingShift = heading.convert(heading.bounds, to: view).minY - initialY
        precondition(!follow.pinned && follow.showReturn && abs(headingShift) <= 1, "Heading moved: \(headingShift)")
        // Model a slow advance, then stop partway through the answer.
        for step in 1...8 {
            follow.drag(CGFloat(-12 * step))
            list.setContentOffset(list.contentOffset.applying(.init(translationX: 0, y: 12)), animated: false)
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        follow.finishGesture()
        try? await Task.sleep(nanoseconds: 120_000_000)
        let resting = position()
        precondition(abs(resting - start + 96) <= 1)
        for part in 33...44 {
            append("\n\n第 \(part) 站，继续向灯塔走。")
            try? await Task.sleep(nanoseconds: 90_000_000)
            precondition(abs(position() - resting) <= 1 && !follow.pinned, "Text moved while streaming")
        }
        reply["progress"] = ""
        reply["text"] = text
        reply["live"] = false
        update(["order":["walk","route"], "lines":[reply]])
        await capture("reading-finished")
        let final = position()
        precondition(abs(final - resting) <= 1 && !follow.pinned, "Text moved on completion: \(final)")
        let log = "reading first=\(start) headingShift=\(headingShift) resting=\(resting) afterCompletion=\(final) appends=12\n"
        let file = directory.appendingPathComponent("viewport.txt")
        let previous = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (previous + log).write(to: file, atomically: true, encoding: .utf8)
        reply["live"] = true
        update(["lines":[reply], "focus":"walk"])
        append("\n\n再补充一站。")
        try? await Task.sleep(nanoseconds: 400_000_000)
        precondition(scene.focus == nil, "Unconsumed search target")
        append("\n\n到达终点。")
        precondition(scene.focus == nil)
        follow.resume()
        load()
    }

    private func checkB698ChatLayoutAndThinking() async {
        // 1. Massive thinking trace (30,000+ chars) must stay bounded without full-text height explosion.
        let hugeThinking = (1...600).map { "思考步骤 \($0)：核对消息偏移量、键盘高度、安全区与懒排版边界条件。" }.joined(separator: "\n")
        precondition(hugeThinking.count > 18_000)
        var hugeRow = line("huge-think", "这是最终回答。", false)
        hugeRow["activity"] = [
            "tools": [
                ["id":"0","kind":"thinking","title":"深度思考","preview":"Massive trace","caption":"检查超长思考性能",
                 "elapsed":"6.4 秒","status":"done","input":hugeThinking,"output":""]
            ]
        ]
        let isolated = RippleScene()
        let meta: [String: Any] = [
            "enabledModes":["dsh"], "mode":"dsh", "title":"会话 A", "greeting":"", "subtitle":"",
            "model":"DeepSeek V4", "level":"深度思考", "accent":"deepseek", "context":"", "ready":true,
            "busy":false, "streaming":false, "earlier":false, "approval":false, "panel":"", "panelTitle":"",
            "toast":"", "banner":"", "queued":"", "wait":"", "undo":false, "retry":false, "recording":false,
            "cancel":false, "ideas":[String]()
        ]
        func sendPacket(_ scene: RippleScene, generation: Int, fields: [String: Any]) {
            var packet = fields
            packet["token"] = "b698"
            packet["generation"] = generation
            let data = try! JSONSerialization.data(withJSONObject: packet)
            precondition(scene.consume(String(decoding: data, as: UTF8.self)))
        }
        sendPacket(isolated, generation: 1, fields: ["meta": meta, "order": ["huge-think"], "lines": [hugeRow]])
        if let row = isolated.lines.first, let act = row.activity {
            let expandedState = RippleActivityState(manualExpanded: true, openTool: "0")
            let t0 = CACurrentMediaTime()
            let hc = UIHostingController(rootView:
                RippleActivityView(scene: isolated, line: row, activity: act, externalState: expandedState).padding()
            )
            let fitted = hc.sizeThatFits(in: CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
            let elapsedMs = (CACurrentMediaTime() - t0) * 1000
            precondition(fitted.height > 180 && fitted.height < 460, "Huge thinking box overflowed: \(fitted.height)")
            precondition(elapsedMs < 1500, "Huge thinking layout too slow: \(elapsedMs) ms")
            window?.rootViewController = hc
            await capture("thinking-huge")
        }

        // 2. Conversation switch (generation 1 -> 2) with 24 messages must immediately mount visible cells
        //    at the bottom without appearing blank or requiring an upward drag.
        let chatHost = UIHostingController(rootView: RippleChat(scene: isolated))
        window?.rootViewController = chatHost
        window?.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 250_000_000)

        let sessionB = (1...24).map { idx -> [String: Any] in
            var row = line("b-\(idx)", "会话 B 第 \(idx) 条消息：\n\n这是用来验证切换会话后无需上滑即可直接贴底显示的较长正文内容。", idx % 2 == 1)
            if idx == 24 {
                row["live"] = true
            }
            return row
        }
        var metaB = meta
        metaB["title"] = "会话 B"
        metaB["streaming"] = true
        sendPacket(isolated, generation: 2, fields: ["meta": metaB, "order": sessionB.map { $0["id"] as! String }, "lines": sessionB])
        try? await Task.sleep(nanoseconds: 350_000_000)
        window?.layoutIfNeeded()

        @MainActor func findCollection(_ view: UIView) -> UICollectionView? {
            if let cv = view as? UICollectionView, cv.collectionViewLayout is CollectionViewChatLayout { return cv }
            for child in view.subviews {
                if let cv = findCollection(child) { return cv }
            }
            return nil
        }
        guard let cv = findCollection(chatHost.view) else { fatalError("Missing ChatLayout UICollectionView") }
        let switchGap = cv.contentSize.height + cv.adjustedContentInset.bottom - cv.bounds.maxY
        precondition(!cv.visibleCells.isEmpty, "Conversation switch rendered blank viewport")
        precondition(abs(switchGap) <= 2, "Conversation switch did not land at bottom: gap=\(switchGap)")
        await capture("switch-session-bottom")

        // 3. Scrolling up to read history must NEVER snap back to the bottom on subsequent stream updates.
        _ = cv.delegate?.scrollViewShouldScrollToTop?(cv)
        let readingY = max(-cv.adjustedContentInset.top, cv.contentOffset.y - 450)
        cv.setContentOffset(CGPoint(x: 0, y: readingY), animated: false)
        cv.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 150_000_000)
        let lockedY = cv.contentOffset.y
        var tail = sessionB.last!
        var tailText = tail["text"] as! String
        for step in 1...6 {
            let chunk = "\n\n追加流式段落 \(step)：阅读历史期间绝不能跳回底部。"
            sendPacket(isolated, generation: 2, fields: ["append": ["id": "b-24", "offset": tailText.utf16.count, "text": chunk]])
            tailText += chunk
            try? await Task.sleep(nanoseconds: 80_000_000)
            precondition(abs(cv.contentOffset.y - lockedY) <= 2, "Reading position jumped during stream: \(cv.contentOffset.y) vs \(lockedY)")
        }
        tail["text"] = tailText
        tail["live"] = false
        metaB["streaming"] = false
        sendPacket(isolated, generation: 2, fields: ["meta": metaB, "lines": [tail]])
        try? await Task.sleep(nanoseconds: 150_000_000)
        let afterGap = cv.contentSize.height + cv.adjustedContentInset.bottom - cv.bounds.maxY
        precondition(abs(cv.contentOffset.y - lockedY) <= 2 && afterGap > 200, "Reading position jumped on completion: offset=\(cv.contentOffset.y) locked=\(lockedY) gap=\(afterGap)")

        // 3b. B71 Manual scroll to bottom (without tapping ↓) + keyboard rising must push bottom messages up.
        // Settle twice so newly-streamed off-screen bottom cells finish self-sizing before simulating keyboard rise.
        for _ in 0..<3 {
            let manualBottomY = max(-cv.adjustedContentInset.top, cv.contentSize.height + cv.adjustedContentInset.bottom - cv.bounds.height - 10)
            cv.setContentOffset(CGPoint(x: 0, y: manualBottomY), animated: false)
            cv.layoutIfNeeded()
        }
        let preKbGap = cv.contentSize.height + cv.adjustedContentInset.bottom - cv.bounds.maxY
        precondition(preKbGap <= 20, "Manual bottom fixture did not settle near bottom: preKbGap=\(preKbGap)")
        try? await Task.sleep(nanoseconds: 120_000_000)
        chatHost.additionalSafeAreaInsets.bottom = 280
        window?.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 150_000_000)
        let kbPushGap = cv.contentSize.height + cv.adjustedContentInset.bottom - cv.bounds.maxY
        precondition(abs(kbPushGap) <= 2, "Manual scroll to bottom did not push up on keyboard rise: gap=\(kbPushGap)")
        chatHost.additionalSafeAreaInsets.bottom = 0
        window?.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 100_000_000)

        // 3c. B71 Hybrid speech mode defaults to cloud, persists cleanly, and VAD threshold stays sensitive.
        let speechDefaults = UserDefaults.standard
        let savedSpeechMode = speechDefaults.string(forKey: RippleSpeechMode.storageKey)
        speechDefaults.removeObject(forKey: RippleSpeechMode.storageKey)
        precondition(RippleSpeechMode.current == .cloud, "Default speech mode must be .cloud")
        RippleSpeechMode.current = .appleCloud
        precondition(RippleSpeechMode.current == .appleCloud, "Speech mode did not persist")
        RippleSpeechMode.current = .onDevice
        precondition(RippleSpeechMode.current == .onDevice)
        if let savedSpeechMode { speechDefaults.set(savedSpeechMode, forKey: RippleSpeechMode.storageKey) }
        else { speechDefaults.removeObject(forKey: RippleSpeechMode.storageKey) }
        precondition(RippleVADConfig().speechThreshold <= 0.16, "Voice call VAD threshold too insensitive")

        // MarkdownView rendering is exercised in previewMarkdown and the rich chat fixtures.
        // 5. B70 Native UIScreenEdgePanGestureRecognizer on drawer & UIScrollView photo zoomer.
        @MainActor func hasEdgePan(_ view: UIView) -> Bool {
            if view.gestureRecognizers?.contains(where: { $0 is UIScreenEdgePanGestureRecognizer }) == true { return true }
            return view.subviews.contains(where: { hasEdgePan($0) })
        }
        precondition(hasEdgePan(chatHost.view), "Missing native UIScreenEdgePanGestureRecognizer on drawer")

        let samplePhoto = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 180)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 180))
        }
        isolated.local = true
        isolated.setLocalPhoto(samplePhoto, id: "zoom-demo")
        let previewOption = RippleOption(id: "zoom-demo", title: "缩放演示")
        let photoHost = UIHostingController(rootView: RipplePhotoPreview(scene: isolated, item: previewOption))
        window?.rootViewController = photoHost
        window?.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 200_000_000)
        @MainActor func findZoomScroll(_ view: UIView) -> UIScrollView? {
            if let sv = view as? UIScrollView, sv.maximumZoomScale >= 3 { return sv }
            for child in view.subviews {
                if let sv = findZoomScroll(child) { return sv }
            }
            return nil
        }
        precondition(findZoomScroll(photoHost.view) != nil, "Missing native UIScrollView photo zoomer")
    }

    private func timeline(in view: UIView) -> UIScrollView? {
        if let scroller = view as? UIScrollView, !(view is UITextView),
           scroller.bounds.height > 100, scroller.contentSize.height > scroller.bounds.height + 100 {
            return scroller
        }
        for subview in view.subviews {
            if let scroll = timeline(in: subview) { return scroll }
        }
        return nil
    }

    private func chatList(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView, list.collectionViewLayout is CollectionViewChatLayout { return list }
        for child in view.subviews {
            if let list = chatList(in: child) { return list }
        }
        return nil
    }

    // Check the actual paragraph frames as well as the cells. A clipped row
    // can have a perfectly valid layout frame while losing most of its text.
    private func checkStreamRows(_ host: UIView) async {
        func paragraphs(_ view: UIView) -> [UITextView] {
            if let text = view as? UITextView, !text.isScrollEnabled { return [text] }
            return view.subviews.flatMap { paragraphs($0) }
        }
        load(true, running: true)
        let history = (1...9).map { "- **沿途风景 \($0)**，经过石阶、松林和白色灯塔，沿步道返回。" }.joined(separator: "\n")
        var text = "## 灯塔的清晨\n\n天刚亮。"
        var reply = line("essay", text, false)
        reply["live"] = true
        update(["order":["first","list","second","essay"], "lines":[
            line("first", "介绍海岸步道", true), line("list", history, false),
            line("second", "再写一篇长文", true), reply]])
        try? await Task.sleep(nanoseconds: 900_000_000)
        guard let list = chatList(in: host) else { fatalError("Missing ChatLayout") }
        let essay = IndexPath(item: 3, section: 0)
        let previous = IndexPath(item: 1, section: 0)
        func verify(_ stage: String, _ index: IndexPath, contains expected: String) -> CGFloat {
            list.layoutIfNeeded()
            guard let cell = list.cellForItem(at: index) else { fatalError("Missing row at \(stage)") }
            let views = paragraphs(cell)
            precondition(views.contains { $0.text.contains(expected) }, "Missing \(expected) at \(stage)")
            var bottom: CGFloat = 0
            for view in views {
                let frame = view.convert(view.bounds, to: cell)
                precondition(frame.minY >= -1 && frame.maxY <= cell.bounds.height + 1,
                             "Paragraph outside cell at \(stage): \(frame) / \(cell.bounds)")
                bottom = max(bottom, frame.maxY)
            }
            let visible = list.visibleCells.sorted { $0.frame.minY < $1.frame.minY }
            for (a, b) in zip(visible, visible.dropFirst()) {
                precondition(a.frame.maxY <= b.frame.minY + 1, "Overlapping cells at \(stage)")
            }
            let log = "STREAM_ROW \(stage) blocks=\(views.count) bottom=\(bottom) height=\(cell.bounds.height) offset=\(list.contentOffset.y)\n"
            let file = directory.appendingPathComponent("viewport.txt")
            let prior = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            try? (prior + log).write(to: file, atomically: true, encoding: .utf8)
            return cell.bounds.height
        }
        list.scrollToItem(at: essay, at: .bottom, animated: false)
        await capture("stream-short")
        let initial = verify("short", essay, contains: "天刚亮")
        let visibleRow = list.cellForItem(at: essay)
        let revisionBefore = scene.revision
        var notifications = 0
        let changes = scene.objectWillChange.sink { notifications += 1 }
        for n in 1...12 {
            let chunk = "\n\n第\(n)段，海风拂过岸边的松树。远处的小船驶出海港，海鸟跟着船尾的白浪飞向天边。🌊"
            // 120 small chunks, including Chinese text, newlines and surrogate pairs.
            let characters = Array(chunk)
            for part in 0..<10 {
                let extra = String(characters[(part * characters.count / 10)..<((part + 1) * characters.count / 10)])
                update(["append":["id":"essay","offset":text.utf16.count,"text":extra]])
                text += extra
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
        await capture("stream-live")
        changes.cancel()
        precondition(scene.lines.last?.text == text && scene.revision == revisionBefore && notifications == 0,
                     "Pure append invalidated the scene or lost text")
        precondition(visibleRow === list.cellForItem(at: essay), "Streaming replaced the visible row")
        let metrics = directory.appendingPathComponent("viewport.txt")
        let prior = (try? String(contentsOf: metrics, encoding: .utf8)) ?? ""
        let result = "STREAM_APPEND packets=120 sceneNotifications=\(notifications) sameCell=true\n"
        try? (prior + result).write(to: metrics, atomically: true, encoding: .utf8)
        let grown = verify("live", essay, contains: "第12段")
        precondition(grown > initial + 600, "Stream did not resize")
        // Pause follow using the production status-bar scroll path and read above the tail.
        _ = list.delegate?.scrollViewShouldScrollToTop?(list)
        list.scrollToItem(at: essay, at: .top, animated: false)
        try? await Task.sleep(nanoseconds: 500_000_000)
        let paused = list.contentOffset.y
        text += (13...35).map { "\n\n第\($0)段，日光慢慢落在远方的岛屿上，石阶的尽头仍然可以看到白色的灯塔。" }.joined()
        reply["text"] = text
        reply["live"] = false
        update(["lines":[reply]])
        await capture("stream-finished")
        let finished = verify("final", essay, contains: "第35段")
        precondition(finished > grown + 900 && abs(list.contentOffset.y - paused) <= 2, "Final packet lost reading position or text")
        list.scrollToItem(at: essay, at: .bottom, animated: false)
        await capture("stream-tail")
        _ = verify("tail", essay, contains: "第35段")
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        await capture("stream-history")
        _ = verify("history", previous, contains: "沿途风景")
        list.scrollToItem(at: IndexPath(item: 2, section: 0), at: .centeredVertically, animated: false)
        await capture("stream-boundary")
        _ = verify("boundary-list", previous, contains: "沿途风景")
        _ = verify("boundary-essay", essay, contains: "灯塔的清晨")
    }

    // A few large packets separated by long gaps exercise a different path
    // from the rapid small appends above. Inspect the actual TextKit views.
    private func checkBurstPlayback(_ host: UIView) async {
        load(true, running: true)
        var answer = line("burst", "", false)
        answer["live"] = true
        answer["progress"] = "正在规划路线…"
        update(["order":["old-question", "old-answer", "question", "burst"], "lines":[
            line("old-question", "周末去哪散步？", true),
            line("old-answer", "可以从车站出发，沿着海岸走到灯塔。", false),
            line("question", "沿途有什么风景？", true), answer]])
        await capture("burst-wait")
        guard let list = chatList(in: host) else { fatalError("No chat list") }
        precondition(!list.alwaysBounceVertical, "Short chat should rest without overscroll")
        let initialOffset = list.contentOffset.y
        let index = IndexPath(item: 3, section: 0)
        func paragraphs(_ view: UIView) -> [String] {
            if let text = view as? UITextView, !text.isScrollEnabled { return [text.text ?? ""] }
            return view.subviews.flatMap { paragraphs($0) }
        }
        func visibleText() -> String {
            guard let row = list.cellForItem(at: index) else { return "" }
            return paragraphs(row).joined(separator: "\n")
        }
        var text = "先走海岸步道。"
        answer["text"] = text
        answer["progress"] = ""
        update(["lines":[answer]])
        for _ in 0..<60 {
            if visibleText().contains("先走海岸步道") { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        precondition(visibleText().contains("先走海岸步道"), "Missing initial text")
        let cell = list.cellForItem(at: index)
        let baseline = visibleText().count
        func append(_ delta: String) {
            update(["append":["id":"burst","offset":text.utf16.count,"text":delta]])
            text += delta
        }
        append("一路有松林、栈桥和礁石，傍晚还能看到归港的渔船。🌊\n\n**沿途")
        var steps = Set<Int>()
        var leakedMarkers = false
        for _ in 0..<36 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            let visible = visibleText()
            if visible.count > baseline && !visible.contains("沿途") { steps.insert(visible.count) }
            if visible.contains("**") { leakedMarkers = true }
        }
        await capture("burst-partial")
        let partial = visibleText()
        let offsetChange = abs(list.contentOffset.y - initialOffset)
        let file = directory.appendingPathComponent("viewport.txt")
        let prior = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let result = "BURST intermediateLengths=\(steps.sorted()) leakedStrong=\(leakedMarkers) offsetChange=\(offsetChange) sameCell=\(cell === list.cellForItem(at: index)) partial=\(partial)\n"
        try? (prior + result).write(to: file, atomically: true, encoding: .utf8)
        precondition(steps.count >= 3 && partial.contains("沿途") && !leakedMarkers && !partial.contains("**"), "Missing pacing or incomplete heading leaked")
        precondition(cell === list.cellForItem(at: index) && offsetChange < 2, "Short chat moved")
        append("风景**\n\n- 松林\n- 白色灯塔")
        await capture("burst-heading")
        precondition(visibleText().contains("白色灯塔") && !visibleText().contains("**"))
        // A superseded backlog must not play over the server's final correction.
        append(String(repeating: "旧草稿", count: 28))
        try? await Task.sleep(nanoseconds: 95_000_000)
        answer["text"] = "路线已更新。🌊\n\n**海边日落**\n\n请在天黑前返回。"
        answer["live"] = false
        update(["lines":[answer]])
        await capture("burst-final")
        let final = visibleText()
        precondition(final.contains("海边日落") && final.contains("天黑前返回") && !final.contains("旧草稿"), "Stale backlog after finish")
    }

    // Exercise the production view with synthetic content, without a server or login.
    private func previewMarkdown() async {
        guard let window else { fatalError("No preview window") }
        window.overrideUserInterfaceStyle = .dark
        let streamingChat = UIHostingController(rootView: RippleChat(scene: scene))
        window.rootViewController = streamingChat
        load(true)
        await capture("clear-home")

        // A native tap precedes any progress. A thinking update must never be
        // counted as reply text, and later chunks cannot change the sample.
        scene.beginReplyTiming(mode: "dsh")
        var waiting = line("sample-reply", "", false)
        waiting["live"] = true
        waiting["activity"] = ["tools":[["kind":"thinking", "id":"0", "title":"思考",
                                         "input":"整理沿途景点", "status":"running", "elapsed":""]]]
        update(["order":["sample-question", "sample-reply"],
                "lines":[line("sample-question", "介绍一条散步路线", true), waiting]])
        await capture("progress")
        precondition(scene.replyTiming == nil)
        update(["append":["id":"sample-reply", "offset":0, "text":"海岸"]])
        guard let sample = scene.replyTiming, sample.contains("收到思考内容到正文") else {
            fatalError("Missing first text timing")
        }
        update(["append":["id":"sample-reply", "offset":2, "text":"步道"]])
        precondition(scene.replyTiming == sample)
        await capture("first-text")
        let measurements = directory.appendingPathComponent("viewport.txt")
        try? ("SIMULATED_TIMING " + sample + "\n").write(to: measurements, atomically: true, encoding: .utf8)
        await checkBurstPlayback(streamingChat.view)
        load(true)
        try? await Task.sleep(nanoseconds: 300_000_000)
        await checkStreamRows(streamingChat.view)
        let article = """
        # 沿着海岸散步

        傍晚出发，沿步道走到灯塔。**日落前半小时**的光线最柔和。

        ## 按路线比较

        | 路线 | 往返时间 | 地点标识 | 沿途风景 |
        | --- | ---: | --- | --- |
        | 滨海步道 | 45 分钟 | `SeasideObservationPoint` | 木栈道和海湾 |
        | 山间小径 | 80 分钟 | `NorthHillTrail` | 松林和灯塔 |

        ### 计算步行时间（示例）

        ```swift
        let minutes = 45
        let destination = "SeasideObservationPoint"
        print(destination, minutes)
        ```

        预计 18:30 返回。记得带一件薄外套。
        """
        func scrollViews(in view: UIView) -> [UIScrollView] {
            let children = view.subviews.flatMap { scrollViews(in: $0) }
            guard let scroll = view as? UIScrollView else { return children }
            return [scroll] + children
        }
        let cases: [(String, CGFloat, UIUserInterfaceStyle, DynamicTypeSize, Bool)] = [
            ("dark", 390, .dark, .large, false),
            ("light", 390, .light, .large, false),
            ("narrow", 320, .dark, .large, false),
            ("live", 390, .dark, .large, true),
            ("large", 390, .light, .xxLarge, false)
        ]
        for (name, width, style, size, live) in cases {
            window.overrideUserInterfaceStyle = style
            let host = UIHostingController(rootView:
                ScrollView {
                    RippleMarkdown(source: article, streaming: live)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                }
                .frame(width: min(width, window.bounds.width))
                .environment(\.dynamicTypeSize, size)
                .frame(maxWidth: .infinity)
                .background(RippleInk.canvas)
            )
            window.rootViewController = host
            // Both code highlighting and parsing are asynchronous on a cold simulator.
            for _ in 0..<80 {
                if scrollViews(in: host.view).filter({ $0.contentSize.width > $0.bounds.width + 4 }).count == 2 { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            await capture("markdown-" + name)
            let panes = scrollViews(in: host.view).filter { $0.contentSize.width > $0.bounds.width + 4 }
            precondition(panes.count == 2, "Only table and code should scroll horizontally: \(name), \(panes.count)")
            for pane in panes {
                precondition(pane.bounds.width <= width - 35 && pane.bounds.height > 40)
                pane.contentOffset.x = pane.contentSize.width - pane.bounds.width
            }
            if name == "narrow" { await capture("markdown-scrolled") }
        }
        // The wallpaper remains visible behind the buttons. Text stays below them.
        window.overrideUserInterfaceStyle = .dark
        let chat = UIHostingController(rootView: RippleChat(scene: scene))
        window.rootViewController = chat
        load(true)
        let paragraphs = (1...22).map { "第\($0)段  海风从灯塔那边吹来，石阶上还留着午后的暖意。" }
        update(["order":["walk"], "lines":[line("walk", paragraphs.joined(separator: "\n\n"), false)]])
        try? await Task.sleep(nanoseconds: 900_000_000)
        guard let list = chatList(in: chat.view) else { fatalError("Missing chat timeline") }
        let top = list.convert(list.bounds, to: window).minY
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        await capture("markdown-header-start")
        list.setContentOffset(CGPoint(x: 0, y: 182), animated: false)
        await capture("markdown-header")
        let restingTop = top + list.adjustedContentInset.top
        let safe = window.safeAreaInsets.top
        print("CHAT_HEADER list=\(top) resting=\(restingTop) safe=\(safe)")
        let report = (try? String(contentsOf: measurements, encoding: .utf8)) ?? ""
        try? (report + "HEADER clipTop=\(top) resting=\(restingTop) safe=\(safe)\n")
            .write(to: measurements, atomically: true, encoding: .utf8)
        precondition(list.clipsToBounds && top >= safe + 44 && restingTop <= safe + 78,
                     "Header or transcript is clipped: \(top) \(restingTop) \(safe)")
        try? Data("ok".utf8).write(to: directory.appendingPathComponent("ready"))
    }

    private func capture(_ name: String, size: CGSize? = nil) async {
        try? Data(name.utf8).write(to: directory.appendingPathComponent("step"))
        try? await Task.sleep(nanoseconds: 1_250_000_000)
        guard let window else { fatalError("No preview window") }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.5
        // A simulated large layout must render from its host, outside the phone's clipping bounds.
        let surface: UIView = size == nil ? window : (window.rootViewController?.view ?? window)
        let originalBounds = surface.bounds
        defer { surface.bounds = originalBounds }
        if let size {
            surface.bounds = CGRect(origin: .zero, size: size)
            surface.setNeedsLayout()
            surface.layoutIfNeeded()
        }
        let data = UIGraphicsImageRenderer(bounds: surface.bounds, format: format).pngData { _ in
            surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true)
        }
        do { try data.write(to: directory.appendingPathComponent(name + ".png")) }
        catch { fatalError("Could not write preview: " + name) }
    }

    private func line(_ id: String, _ text: String, _ user: Bool) -> [String:Any] {
        ["id":id,"user":user,"text":text,"files":"","progress":"","buttons":[],"live":false,"pending":false,"detail":false]
    }

    private func update(_ fields: [String:Any]) {
        let packet = fields.merging(["generation":1, "token":"test"]) { _, value in value }
        let data = try! JSONSerialization.data(withJSONObject: packet)
        precondition(scene.consume(String(decoding:data, as:UTF8.self)))
    }

    private func load(_ desktop: Bool = false, running: Bool = false, recording: Bool = false, narrow: Bool = false,
                      cancelling: Bool = false, active: Int? = nil, unread: Int? = nil, nativePhone: Bool = false) {
        var meta: [String:Any] = [
            "enabledModes":desktop && !nativePhone ? ["dsh"] : RippleMeta.allModes,
            "phoneViews":nativePhone,
            "mode":"life", "title":"周末散步计划", "greeting":"下午好", "subtitle":"今天想聊些什么？",
            "model":"DeepSeek","level":"快速","accent":"deepseek","context":"","ready":true,"busy":false,"streaming":false,
            "earlier":false,"approval":false,"panel":"","panelTitle":"","toast":"","banner":"","queued":"",
            "wait":"","undo":false,"retry":false,"recording":false,"cancel":false,
            "ideas":["今天有什么新鲜事？","附近找家好喝的咖啡店","挑件好物，查查价格"]
        ]
        if desktop {
            meta["mode"] = "dsh"
            meta["context"] = "选择项目"
            meta["ideas"] = ["梳理最近改动","查看电脑任务","了解当前项目"]
            meta["model"] = "DeepSeek V4"
            meta["preset"] = "标准模式"
            meta["current"] = "标准模式"
            meta["future"] = "聊天模式"
            meta["streaming"] = running
            if recording {
                meta["recording"] = true
                meta["voiceReady"] = true
                meta["voiceSend"] = true
                meta["cancel"] = cancelling
                // A stale web client may still supply a transcript. It must stay offscreen.
                meta["voice"] = "这行识别结果不应显示"
            }
            if narrow {
                meta["title"] = "周末海边散步路线和沿途咖啡馆"
                meta["model"] = "DeepSeek V4 预览版"
                meta["preset"] = "一个很长的自定义名称"
            }
        }
        if desktop || active != nil || unread != nil {
            meta["running"] = active ?? (running ? 1 : 0)
            meta["completed"] = unread ?? (running ? 2 : 0)
        }
        let rows: [[String:Any]] = [
            ["id":"s1","family":"1","remove":"remove:1","title":"周末散步计划","detail":"沿着海滨步道走到灯塔","note":"14:02","group":"今天","selected":true],
            ["id":"s2","family":"2","remove":"remove:2","title":"附近的咖啡馆","detail":"三家适合看书的店","note":"09:34","group":"今天"],
            ["id":"s3","family":"3","remove":"remove:3","title":"晚餐菜谱","detail":"番茄牛腩和蒜蓉蔬菜","note":"17:14","group":"昨天"]
        ]
        update(["meta":meta, "order":[], "sessions":rows,
                "prefs":["mode":window?.overrideUserInterfaceStyle == .light ? "light" : "dark","wallpaper":"纯色","accent":"deepseek","trends":"curated","notify":"background","summary":"on"]])
    }
}
