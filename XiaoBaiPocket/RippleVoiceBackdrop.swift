import SwiftUI

/// Two independently drifting light sources and three moving wave fronts.
/// Silence still has motion. Only the recording overlay owns this timeline.
struct RippleVoiceBackdrop: View {
    let tone: Color
    let cancelling: Bool
    let level: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            LinearGradient(stops: [.init(color: tone.opacity(0.92), location: 0),
                                   .init(color: tone, location: 0.45),
                                   .init(color: cancelling ? .black.opacity(0.35) : tone, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .accessibilityHidden(true)
        } else {
            let interval: TimeInterval = (ProcessInfo.processInfo.isLowPowerModeEnabled || level <= 0.015) ? (1.0 / 15) : (1.0 / 30)
            TimelineView(.animation(minimumInterval: interval, paused: reduceMotion)) { tick in
                let phase = reduceMotion ? 0 : tick.date.timeIntervalSinceReferenceDate * 1.48
                let power = reduceMotion ? 0.2 : sqrt(min(1, max(0, level)))
                ZStack {
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: tone.opacity(0.45), location: 0.36),
                                           .init(color: tone, location: 0.80)],
                                   startPoint: .top, endPoint: .bottom)
                    Canvas { context, size in
                        for index in 0..<3 {
                            let t = phase * (1 + Double(index) * 0.29) + Double(index) * 2.09
                            let high = index == 1 ? Color.cyan : Color.indigo
                            let shade = cancelling ? Color.red : high
                            let center = CGPoint(x: size.width * CGFloat(0.5 + 0.43 * sin(t)),
                                                 y: size.height * CGFloat(0.64 + 0.12 * cos(t)))
                            let path = front(size, index, t, power)
                            let light = Gradient(colors: [shade.opacity(0.75), shade.opacity(0.22), .clear])
                            context.fill(path, with: .radialGradient(light, center: center,
                                startRadius: 0, endRadius: size.width * 0.84))
                            context.stroke(path, with: .color(.white.opacity(0.12)), lineWidth: 1)
                        }
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.22)], startPoint: .top, endPoint: .bottom)
                }.clipped()
            }.accessibilityHidden(true)
        }
    }

    private func front(_ size: CGSize, _ index: Int, _ t: Double, _ power: Double) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: -2, y: size.height + 2))
        for n in -1...65 {
            let u = Double(n) / 64
            let ripple = sin(u * 5.3 + t) + 0.43 * cos(u * 8.2 - t * 1.4)
            let height = 0.42 + Double(index) * 0.085 + (0.058 + power * 0.068) * ripple
            path.addLine(to: CGPoint(x: size.width * CGFloat(u), y: size.height * CGFloat(height)))
        }
        path.addLine(to: CGPoint(x: size.width + 2, y: size.height + 2))
        path.closeSubpath()
        return path
    }
}
