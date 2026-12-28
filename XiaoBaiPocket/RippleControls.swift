import SwiftUI
import UIKit

// Use SF Symbols for standard actions. These four outline marks match the
// supplied artwork and use the same template tint in SwiftUI and UIKit.
enum RippleGlyph: String, CaseIterable {
    case copy, share, usage, checklist
    case edit = "pencil", menu = "line.3.horizontal", history = "clock.arrow.circlepath"
    case newChat = "square.and.pencil", refresh = "arrow.clockwise", layers = "square.3.layers.3d"
    case back = "chevron.backward", forward = "chevron.forward", up = "chevron.up", down = "chevron.down"
    case phone = "iphone", terminal, desktop = "desktopcomputer", sliders = "slider.horizontal.3", camera
    case photo, plus = "plus.circle", add = "plus", close = "xmark", remove = "xmark.circle", voice = "waveform.circle", mic = "mic", micFilled = "mic.fill"
    case clip = "paperclip", send = "arrow.up", stop = "stop.fill", more = "ellipsis", options = "ellipsis.circle"
    case news = "newspaper", coffee = "cup.and.saucer", bag, check = "checkmark"
    case checked = "checkmark.circle", circle, timer, archive = "archivebox", trash
    case undo = "arrow.uturn.backward", sparkle = "sparkles", list = "list.bullet", text = "text.alignleft"
    case warning = "exclamationmark.circle", message, document = "doc.text", eraser
    case external = "arrow.up.right", approval = "checkmark.square"
    case remote = "network"

    private var outline: Bool {
        switch self {
        case .copy, .share, .usage, .checklist: return true
        default: return false
        }
    }

    // Scale the original 24 pt paths as vectors, including the round stroke.
    private func draw() -> CGPath {
        let p = CGMutablePath()
        func move(_ x: CGFloat, _ y: CGFloat) { p.move(to: CGPoint(x: x, y: y)) }
        func to(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: CGPoint(x: x, y: y)) }
        func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            p.addCurve(to: CGPoint(x:x,y:y), control1: CGPoint(x:a,y:b), control2: CGPoint(x:c,y:d))
        }
        switch self {
        case .copy:
            p.addRoundedRect(in: CGRect(x:3,y:8,width:13,height:13), cornerWidth:4, cornerHeight:4)
            move(8,5); curve(8.6,3.4,9.8,2.7,12,2.7); to(17,2.7)
            curve(20,2.7,21.3,4,21.3,7); to(21.3,12); curve(21.3,14,20.6,15.5,19,16)
        case .share:
            move(2.5,19); curve(3.5,11,7,8,13,8); to(13,3); to(21.5,12)
            to(13,21); to(13,15); curve(9,15,6,16,2.5,19); p.closeSubpath()
        case .usage:
            p.addEllipse(in: CGRect(x:4,y:3,width:16,height:6))
            move(4,6); to(4,18); curve(4,22,20,22,20,18); to(20,6)
            move(4,12); curve(4,16,20,16,20,12)
        case .checklist:
            for y: CGFloat in [6,18] {
                p.addEllipse(in: CGRect(x:2.5,y:y-3,width:6,height:6))
                move(13,y); to(21.5,y)
            }
        default: break
        }
        return p
    }

    private static let paths = Dictionary(uniqueKeysWithValues: allCases.filter { $0.outline }.map { ($0, $0.draw()) })
    private static let templateCache = NSCache<NSString, UIImage>()

    func template(size: CGFloat) -> UIImage {
        let key = "\(rawValue):\(Int((size * 10).rounded()))" as NSString
        if let cached = Self.templateCache.object(forKey: key) { return cached }
        let rendered: UIImage
        if let path = Self.paths[self] {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
            rendered = renderer.image { context in
                let g = context.cgContext
                g.scaleBy(x: size / 24, y: size / 24)
                g.setLineWidth(1.75)
                g.setLineCap(.round)
                g.setLineJoin(.round)
                g.addPath(path)
                g.strokePath()
            }.withRenderingMode(.alwaysTemplate)
        } else {
            let config = UIImage.SymbolConfiguration(pointSize: size * 0.82, weight: .medium)
            rendered = UIImage(systemName: rawValue, withConfiguration: config) ?? UIImage()
        }
        Self.templateCache.setObject(rendered, forKey: key)
        return rendered
    }

    @ViewBuilder func image(size: CGFloat) -> some View {
        if let path = Self.paths[self] {
            Path(path).applying(CGAffineTransform(scaleX: size / 24, y: size / 24))
                .stroke(style: StrokeStyle(lineWidth: size * 1.75 / 24, lineCap: .round, lineJoin: .round))
        } else {
            Image(systemName: rawValue).symbolRenderingMode(.monochrome)
                .font(.system(size: size * 0.82, weight: .regular))
        }
    }
}

struct RippleIcon: View {
    let glyph: RippleGlyph
    let size: CGFloat
    @ScaledMetric private var scaledSize: CGFloat
    init(_ glyph: RippleGlyph, _ size: CGFloat = 22) {
        self.glyph = glyph
        self.size = size
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        let effective = min(size * 1.45, max(size, scaledSize))
        glyph.image(size: effective)
            .frame(width: effective, height: effective)
            .accessibilityHidden(true)
    }

    var target: some View { frame(width: 44, height: 44).contentShape(Rectangle()) }
}

struct RippleLabel: View {
    let title: String
    let icon: RippleGlyph
    init(_ title: String, _ icon: RippleGlyph) { self.title = title; self.icon = icon }
    var body: some View { Label { Text(title) } icon: { Image(uiImage: icon.template(size: 19)) } }
}

struct RipplePress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

// Use Apple's native ContentUnavailableView on iOS 17+ while keeping a crisp fallback on iOS 16.
struct RippleEmptyState: View {
    let title: String
    let systemImage: String
    let description: String?

    init(_ title: String, systemImage: String, description: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
    }

    var body: some View {
        if #available(iOS 17.0, *) {
            if let description, !description.isEmpty {
                ContentUnavailableView(title, systemImage: systemImage, description: Text(description))
            } else {
                ContentUnavailableView(title, systemImage: systemImage)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                if let description, !description.isEmpty {
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }
}

// Animate only the placeholder. Turning on Reduce Motion keeps the same footprint.
struct RippleSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false
    var rows = 1
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<rows, id: \.self) { row in
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.primary.opacity(bright && !reduceMotion ? 0.15 : 0.08))
                    .frame(height: rows == 1 ? 14 : 12)
                    .padding(.trailing, rows > 1 && row == rows-1 ? 80 : 0)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: bright)
        .onAppear { bright = !reduceMotion }
        .onDisappear { bright = false }
        .onValueChange(of: reduceMotion) { reduced in bright = !reduced }
        .accessibilityElement(children: .ignore).accessibilityLabel("加载中")
    }
    static var small: some View { Self().frame(width: 18) }
}

// Keep UIKit feedback generators centralized so copy and action confirmations
// match Apple's first-party tactile polish without duplicating boilerplate.
@MainActor enum RippleHaptic {
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private static let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private static let softImpact = UIImpactFeedbackGenerator(style: .soft)
    private static let selector = UISelectionFeedbackGenerator()
    private static let notifier = UINotificationFeedbackGenerator()
    static func prepareLight() { lightImpact.prepare() }
    static func light() { lightImpact.impactOccurred() }
    static func medium() { mediumImpact.impactOccurred() }
    static func heavy() { heavyImpact.impactOccurred() }
    static func rigid() { rigidImpact.impactOccurred() }
    static func soft() { softImpact.impactOccurred() }
    static func selection() { selector.selectionChanged() }
    static func success() { notifier.notificationOccurred(.success) }
    static func warning() { notifier.notificationOccurred(.warning) }
    static func error() { notifier.notificationOccurred(.error) }
}

private struct RippleDockInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var rippleDockInset: CGFloat {
        get { self[RippleDockInsetKey.self] }
        set { self[RippleDockInsetKey.self] = newValue }
    }
}

// Group adjacent Liquid Glass controls into a shared GPU sampling region on
// iOS 26/27 so they blend smoothly and avoid redundant background passes.
private struct RippleGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let interactive: Bool
    let clear: Bool
    let dim: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(dim ? Color.black.opacity(0.86) : RippleInk.summaryFill, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.7).allowsHitTesting(false))
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                if clear && dim {
                    content
                        .glassEffect(interactive ? .clear.interactive() : .clear, in: shape)
                        .background(.black.opacity(0.28), in: shape)
                } else if clear {
                    content.glassEffect(interactive ? .clear.interactive() : .clear, in: shape)
                } else {
                    content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                }
            } else {
                content
                    .background(dim ? AnyShapeStyle(Color.black.opacity(0.58)) : AnyShapeStyle(.regularMaterial), in: shape)
                    .overlay(shape.strokeBorder(LinearGradient(colors: [.primary.opacity(0.18), .primary.opacity(0.04),
                        .primary.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 0.7)
                        .allowsHitTesting(false))
            }
            #else
            content
                .background(dim ? AnyShapeStyle(Color.black.opacity(0.58)) : AnyShapeStyle(.regularMaterial), in: shape)
                .overlay(shape.strokeBorder(LinearGradient(colors: [.primary.opacity(0.18), .primary.opacity(0.04),
                    .primary.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 0.7)
                    .allowsHitTesting(false))
            #endif
        }
    }
}

struct RippleGlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

// Shared copy button with tactile confirmation and temporary checkmark feedback.
struct RippleCopyButton: View {
    let text: String
    var compact = false
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            RippleHaptic.light()
            copied = true
            resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                if !Task.isCancelled { copied = false }
            }
        } label: {
            if compact {
                Group {
                    if copied {
                        RippleIcon(.check, 22)
                            .rippleSymbolBounce(value: copied)
                    } else {
                        RippleIcon(.copy, 22)
                    }
                }
                .foregroundStyle(copied ? RippleInk.done : Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            } else {
                Group {
                    if copied {
                        Label("已复制", systemImage: "checkmark")
                            .rippleSymbolBounce(value: copied)
                    } else {
                        RippleLabel("复制", .copy)
                    }
                }
                .foregroundStyle(copied ? RippleInk.done : Color.secondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(RipplePress())
        .accessibilityLabel(copied ? "已复制" : "复制")
        .onDisappear { resetTask?.cancel(); copied = false }
        .onValueChange(of: text) { _ in resetTask?.cancel(); copied = false }
    }
}

extension View {
    // Use the iOS 17+ zero-warning onChange overload while keeping iOS 16 support.
    @ViewBuilder func onValueChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value) { _, next in action(next) }
        } else {
            onChange(of: value, perform: action)
        }
    }

    // Delegate Liquid Glass to Apple's native material on iOS 26/27 while keeping
    // the subtle rimmed material fallback on iOS 16-25 and honoring Reduce Transparency.
    @ViewBuilder func rippleGlass<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false,
        clear: Bool = false,
        dim: Bool = false
    ) -> some View {
        modifier(RippleGlassModifier(shape: shape, interactive: interactive, clear: clear, dim: dim))
    }

    @ViewBuilder func rippleSurface(_ radius: CGFloat = 24, interactive: Bool = false) -> some View {
        rippleGlass(in: RoundedRectangle(cornerRadius: radius, style: .continuous), interactive: interactive)
    }

    @ViewBuilder func rippleGlassCapsule(interactive: Bool = false, clear: Bool = false, dim: Bool = false) -> some View {
        rippleGlass(in: Capsule(), interactive: interactive, clear: clear, dim: dim)
    }

    @ViewBuilder func rippleGlassCircle(interactive: Bool = false, clear: Bool = false, dim: Bool = false) -> some View {
        rippleGlass(in: Circle(), interactive: interactive, clear: clear, dim: dim)
    }

    // Use iOS 26/27 safeAreaBar so scrolled content blends under floating chrome,
    // falling back to safeAreaInset on iOS 16-25.
    @ViewBuilder func rippleSafeAreaBar<Bar: View>(
        edge: VerticalEdge,
        spacing: CGFloat = 0,
        @ViewBuilder content: () -> Bar
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            safeAreaBar(edge: edge, spacing: spacing, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: spacing, content: content)
        }
        #else
        safeAreaInset(edge: edge, spacing: spacing, content: content)
        #endif
    }

    // Opt into iOS 26/27 Liquid Glass soft scroll-edge transitions when available.
    @ViewBuilder func rippleScrollEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder func rippleScrollBounceBasedOnSize() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }

    @ViewBuilder func rippleSymbolBounce<V: Equatable>(value: V) -> some View {
        if #available(iOS 17.0, *) {
            symbolEffect(.bounce, value: value)
        } else {
            self
        }
    }

    // Centralize pinch gesture API so iOS 17+ uses MagnifyGesture without warnings.
    @ViewBuilder func ripplePinch(
        updating: @escaping (CGFloat) -> Void,
        ended: @escaping (CGFloat) -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            gesture(MagnifyGesture()
                .onChanged { updating($0.magnification) }
                .onEnded { ended($0.magnification) })
        } else {
            gesture(MagnificationGesture()
                .onChanged { updating($0) }
                .onEnded { ended($0) })
        }
    }
}
