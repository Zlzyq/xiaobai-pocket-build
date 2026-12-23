import SwiftUI

// The server reconciles provider-specific cache accounting before drawing.
// Older servers send no usage field, so their existing detail action still works.
struct RippleUsage: Decodable, Equatable {
    let total: Int
    let parts: [Part]
    let config, metrics: String

    // Treat inconsistent accounting as totals-only. Never add untrusted Int
    // values together or feed duplicate IDs to ForEach.
    var breakdown: [Part] {
        guard total > 0 else { return [] }
        var remaining = total
        var seen = Set<String>()
        for part in parts {
            guard seen.insert(part.key).inserted, part.value >= 0, part.value <= remaining else { return [] }
            remaining -= part.value
        }
        return remaining == 0 ? parts : []
    }

    struct Part: Decodable, Identifiable, Equatable {
        let key, label, hint, percent: String
        let value: Int
        var id: String { key }
        var color: Color {
            switch key {
            case "read": return .teal
            case "write": return .orange
            case "output": return .indigo
            default: return .blue
            }
        }
    }
}

private struct UsageHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct RippleUsageSheet: View {
    let report: RippleUsage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selected: String?
    @State private var revealed = false
    @State private var measuredHeight: CGFloat = 0
    @State private var selectedDetent: PresentationDetent = .medium
    @State private var userMovedDetent = false

    private var parts: [RippleUsage.Part] { report.breakdown }
    private var focus: RippleUsage.Part? { parts.first { $0.key == selected } }

    private var targetDetent: PresentationDetent {
        if typeSize.isAccessibilitySize { return .large }
        let fallback: CGFloat = parts.isEmpty ? 200 : CGFloat(182 + parts.count * 44)
        let target = min(620, max(168, measuredHeight > 0 ? measuredHeight : fallback))
        return .height(target)
    }

    private var detents: Set<PresentationDetent> {
        if typeSize.isAccessibilitySize { return [.large] }
        return [targetDetent, .large]
    }

    var body: some View {
        let sheetContent = VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本次回复用量").font(.headline)
                Spacer(minLength: 8)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RipplePress())
                .accessibilityLabel("关闭")
            }
            .padding(.top, 2)
            HStack(spacing: 14) {
                summary
                Spacer(minLength: 0)
                if !parts.isEmpty && !typeSize.isAccessibilitySize {
                    ring.accessibilityHidden(true)
                }
            }
            if !parts.isEmpty {
                Divider()
                VStack(spacing: 0) {
                    ForEach(parts) { item in row(item) }
                }
            }
            if let focus {
                Text(focus.hint).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            } else if parts.isEmpty {
                Text("这次回复没有提供分项用量。").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: 500, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: UsageHeightKey.self, value: ceil(proxy.size.height))
            }
        )

        ScrollView { sheetContent }
            .rippleScrollBounceBasedOnSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onPreferenceChange(UsageHeightKey.self) { next in
                if abs(next - measuredHeight) > 1 {
                    measuredHeight = next
                    if !userMovedDetent && !typeSize.isAccessibilitySize {
                        selectedDetent = targetDetent
                    }
                }
            }
            .presentationDetents(detents, selection: Binding(
                get: { detents.contains(selectedDetent) ? selectedDetent : targetDetent },
                set: { next in
                    if next != targetDetent { userMovedDetent = true }
                    selectedDetent = next
                }
            ))
            .presentationDragIndicator(.visible)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.88), value: measuredHeight)
            .onAppear {
                selectedDetent = targetDetent
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { revealed = true }
            }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            if report.total > 0 {
                Text("\(report.total.formatted()) Token").font(.title2.bold())
                    .accessibilityLabel("总用量 \(report.total.formatted()) Token")
            }
            if !report.config.isEmpty { Text(report.config).font(.subheadline) }
            if !report.metrics.isEmpty { Text(report.metrics).font(.footnote).foregroundStyle(.secondary) }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ item: RippleUsage.Part) -> some View {
        let active = selected == item.key
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                selected = active ? nil : item.key
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    key(item).fixedSize()
                    Spacer(minLength: 0)
                    Text(item.value.formatted()).fontWeight(.medium).fixedSize()
                    // Reserve the widest percentage at the current text size.
                    Text(">99.9%").hidden().fixedSize()
                        .overlay(alignment: .trailing) { Text(item.percent).foregroundStyle(.secondary) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    key(item)
                    HStack {
                        Text(item.value.formatted()).fontWeight(.medium)
                        Spacer(minLength: 4)
                        Text(item.percent).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(item.color.opacity(active ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.label)，\(item.value.formatted()) Token，\(item.percent)")
        .accessibilityHint("查看计算方式")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func key(_ item: RippleUsage.Part) -> some View {
        HStack(spacing: 9) {
            Circle().fill(item.color).frame(width: 9, height: 9)
            Text(item.label)
        }
    }

    private var ring: some View {
        let entries = parts
        return ZStack {
            ForEach(entries) { part in
                let preceding = entries.prefix { $0.key != part.key }.reduce(0) { $0 + $1.value }
                let start = CGFloat(preceding) / CGFloat(report.total)
                let length = CGFloat(part.value) / CGFloat(report.total)
                let gap = min(0.004, length * 0.1)
                Circle()
                    .trim(from: start + gap, to: revealed ? start + length - gap : start + gap)
                    .stroke(part.color, lineWidth: selected == part.key ? 11 : 8)
                    .opacity(selected == nil || selected == part.key ? 1 : 0.24)
                    .rotationEffect(.degrees(-90))
            }
        }.frame(width: 68, height: 68).padding(6)
    }
}
