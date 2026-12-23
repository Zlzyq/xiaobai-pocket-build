import SwiftUI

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

struct RippleActivityView: View {
    let scene: RippleScene
    let line: RippleLine
    let activity: RippleActivity
    @AppStorage("ripple.progress.expand") private var autoExpand = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var manual: Bool?
    @State private var openTool = ""

    // Explicit user control only: once expanded, steps stay open until the user
    // taps to collapse them (no 5-second auto-collapse timer).
    private var expanded: Bool { manual ?? (line.live && autoExpand) }
    private var steps: [RippleActivity.Tool] { activity.tools }
    private var heading: String {
        let count = steps.filter { $0.kind == nil || $0.kind == "tool" }.count
        let suffix = count > 0 ? " · \(count) 次工具调用" : ""
        return "\(steps.count) 个步骤" + suffix
    }

    private func toggle() {
        let opening = !expanded
        manual = opening
        if opening {
            scene.send("expandSteps", line.id)
        } else if !openTool.isEmpty {
            selectTool("")
        }
    }

    private func selectTool(_ key: String) {
        openTool = key
        scene.send("toolInfo", line.id, key)
    }

    var body: some View {
        if steps.isEmpty {
            if line.live { RippleSkeleton.small }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if !line.live || steps.count > 1 || !expanded {
                    Button(action: toggle) {
                        HStack(spacing: 7) {
                            RippleIcon(.list, 16)
                            Text(heading)
                            RippleIcon(.down, 13).rotationEffect(.degrees(expanded ? 180 : 0))
                            Spacer(minLength: 0)
                        }.font(.footnote).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(RipplePress()).accessibilityIdentifier("ripple.activity")
                        .accessibilityValue(expanded ? "已展开" : "已收起")
                }
                if expanded {
                    ForEach(steps) { step in
                        stepRow(step)
                    }
                    .transition(.opacity)
                }
            }
            .foregroundStyle(RippleInk.thought)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.88), value: expanded)
            .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9), value: openTool)
            .onValueChange(of: line.live) { live in
                // Preserve any step panel the reader manually kept open.
                if !live && manual != true && !openTool.isEmpty {
                    selectTool("")
                }
            }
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

    @ViewBuilder private func stepDetailBox(_ step: RippleActivity.Tool, text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let bodyText = Text(verbatim: text)
            .font(.system(.footnote, design: step.kind == "tool" ? .monospaced : .default))
            .foregroundStyle(RippleInk.text)
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(detailHeading(step))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RippleInk.subdued)
                Spacer(minLength: 0)
                if !text.isEmpty {
                    RippleCopyButton(text: text, compact: true)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 2)
            .frame(minHeight: 36)
            Divider().opacity(0.6)
            // Compact fit for short notes; bounded scrollable box with a subtle
            // bottom overflow fade for long logs/thinking.
            ViewThatFits(in: .vertical) {
                bodyText
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                ScrollView(.vertical) {
                    bodyText
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 26)
                }
                .scrollIndicators(.visible)
                .rippleScrollBounceBasedOnSize()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.87),
                            .init(color: .black.opacity(0.18), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .frame(maxHeight: 220)
        }
        .background(.primary.opacity(0.055), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.7).allowsHitTesting(false))
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(detailHeading(step))
        .transition(.opacity)
    }

    @ViewBuilder private func stepRow(_ step: RippleActivity.Tool) -> some View {
        let open = openTool == step.id
        let preview = step.preview ?? ""
        let caption = step.caption ?? ""
        Button {
            if !open {
                manual = true
                scene.send("expandSteps", line.id)
            }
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
                            .fixedSize(horizontal: false, vertical: true).transition(.opacity)
                    }
                }
            }
            .font(.footnote).multilineTextAlignment(.leading)
            .padding(.vertical, 6).frame(minHeight: 44).contentShape(Rectangle())
            .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.88), value: caption)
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
