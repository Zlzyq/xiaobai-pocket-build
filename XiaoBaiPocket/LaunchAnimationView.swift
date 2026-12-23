import QuartzCore
import UIKit

/// Weak forwarding proxy so CADisplayLink never creates a retain cycle with its owner.
final class RippleDisplayLinkProxy: NSObject {
    private weak var target: AnyObject?
    private let handler: (CADisplayLink) -> Void

    init(target: AnyObject, handler: @escaping (CADisplayLink) -> Void) {
        self.target = target
        self.handler = handler
    }

    @objc func tick(_ link: CADisplayLink) {
        guard target != nil else { link.invalidate(); return }
        handler(link)
    }
}

/// 120Hz ProMotion procedural native launch animation view with customizable skins & custom accent hex.
/// Styles: "pistons" (Full-screen rolling piston ocean) | "voxels" | "matrix" | "ribbon" | "none"
/// Skins:  "ice" | "mono" | "sakura" | "emerald" | "amber" | "violet" | "custom"
final class LaunchAnimationView: UIView {
    struct SkinPalette {
        let bg: (Double, Double, Double)
        let sideL: (Double, Double, Double)
        let sideLBoost: (Double, Double, Double)
        let sideR: (Double, Double, Double)
        let sideRBoost: (Double, Double, Double)
        let topBase: (Double, Double, Double)
        let topPeak: (Double, Double, Double)
        let accent: (Double, Double, Double)
    }

    private var displayLink: CADisplayLink?
    private var wantsRunning = false
    private var startTime: CFTimeInterval = 0
    private var elapsed: Double = 0
    private var palette: SkinPalette = LaunchAnimationView.resolvePalette(skinId: "mono", customHex: "#4D6BFE") {
        didSet { rebuildGradient() }
    }
    private static let rgbSpace = CGColorSpaceCreateDeviceRGB()
    private var pistonGradient: CGGradient?

    var styleId: String = "pistons" {
        didSet { setNeedsDisplay() }
    }
    var skinId: String = "mono" {
        didSet {
            palette = Self.resolvePalette(skinId: skinId, customHex: customHex)
            updateBg()
            setNeedsDisplay()
        }
    }
    var customHex: String = "#4D6BFE" {
        didSet {
            palette = Self.resolvePalette(skinId: skinId, customHex: customHex)
            updateBg()
            setNeedsDisplay()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        rebuildGradient()
        updateBg()
        NotificationCenter.default.addObserver(self, selector: #selector(handleBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleForeground),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleReduceMotionChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        pauseLink()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { pauseLink() }
        else if wantsRunning { attachLinkIfAllowed() }
    }

    @objc private func handleBackground() { pauseLink() }

    @objc private func handleForeground() {
        if wantsRunning && window != nil { attachLinkIfAllowed() }
    }

    @objc private func handleReduceMotionChanged() {
        if UIAccessibility.isReduceMotionEnabled {
            pauseLink()
            elapsed = 0
            setNeedsDisplay()
        } else if wantsRunning && window != nil {
            attachLinkIfAllowed()
        }
    }

    private func updateBg() {
        backgroundColor = UIColor(
            red: CGFloat(palette.bg.0 / 255.0),
            green: CGFloat(palette.bg.1 / 255.0),
            blue: CGFloat(palette.bg.2 / 255.0),
            alpha: 1.0
        )
    }

    static func resolvePalette(skinId: String, customHex: String) -> SkinPalette {
        switch skinId {
        case "mono":
            return SkinPalette(
                bg: (9, 9, 11),
                sideL: (18, 18, 21), sideLBoost: (58, 58, 64),
                sideR: (12, 12, 14), sideRBoost: (36, 36, 40),
                topBase: (28, 28, 32), topPeak: (246, 246, 250),
                accent: (235, 235, 242)
            )
        case "sakura":
            return SkinPalette(
                bg: (12, 9, 13),
                sideL: (26, 15, 24), sideLBoost: (116, 42, 84),
                sideR: (17, 10, 16), sideRBoost: (74, 26, 54),
                topBase: (42, 22, 36), topPeak: (255, 210, 234),
                accent: (244, 114, 182)
            )
        case "emerald":
            return SkinPalette(
                bg: (7, 12, 12),
                sideL: (12, 26, 25), sideLBoost: (26, 108, 92),
                sideR: (8, 18, 17), sideRBoost: (16, 68, 58),
                topBase: (20, 44, 40), topPeak: (196, 252, 238),
                accent: (52, 211, 153)
            )
        case "amber":
            return SkinPalette(
                bg: (12, 10, 8),
                sideL: (26, 20, 13), sideLBoost: (118, 78, 28),
                sideR: (17, 13, 9), sideRBoost: (76, 48, 16),
                topBase: (44, 34, 20), topPeak: (255, 236, 188),
                accent: (245, 178, 66)
            )
        case "violet":
            return SkinPalette(
                bg: (10, 9, 15),
                sideL: (22, 17, 34), sideLBoost: (88, 54, 158),
                sideR: (14, 11, 22), sideRBoost: (56, 34, 104),
                topBase: (36, 28, 58), topPeak: (234, 222, 255),
                accent: (167, 139, 250)
            )
        case "custom":
            let rgb = parseHexRGB(customHex)
            let r = rgb.0, g = rgb.1, b = rgb.2
            return SkinPalette(
                bg: (8 + r * 0.025, 8 + g * 0.025, 10 + b * 0.025),
                sideL: (14 + r * 0.05, 14 + g * 0.05, 16 + b * 0.05),
                sideLBoost: (r * 0.48, g * 0.48, b * 0.48),
                sideR: (9 + r * 0.03, 9 + g * 0.03, 11 + b * 0.03),
                sideRBoost: (r * 0.30, g * 0.30, b * 0.30),
                topBase: (22 + r * 0.10, 22 + g * 0.10, 26 + b * 0.10),
                topPeak: (min(255, 145 + r * 0.45), min(255, 145 + g * 0.45), min(255, 145 + b * 0.45)),
                accent: (r, g, b)
            )
        default: // "ice"
            return SkinPalette(
                bg: (9, 10, 14),
                sideL: (15, 19, 30), sideLBoost: (42, 64, 124),
                sideR: (10, 13, 21), sideRBoost: (26, 39, 78),
                topBase: (26, 34, 54), topPeak: (232, 238, 255),
                accent: (102, 144, 255)
            )
        }
    }

    private static func parseHexRGB(_ hex: String) -> (Double, Double, Double) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var val: UInt64 = 0
        let scanner = Scanner(string: cleaned)
        guard cleaned.count == 6, scanner.scanHexInt64(&val), scanner.isAtEnd else {
            return (77, 107, 254)
        }
        return (
            Double((val & 0xFF0000) >> 16),
            Double((val & 0x00FF00) >> 8),
            Double(val & 0x0000FF)
        )
    }

    private func rebuildGradient() {
        let bgR = CGFloat(palette.bg.0 / 255.0)
        let bgG = CGFloat(palette.bg.1 / 255.0)
        let bgB = CGFloat(palette.bg.2 / 255.0)
        let colors = [
            UIColor(red: bgR, green: bgG, blue: bgB, alpha: 0.0).cgColor,
            UIColor(red: bgR, green: bgG, blue: bgB, alpha: 0.78).cgColor,
            UIColor(red: bgR, green: bgG, blue: bgB, alpha: 0.94).cgColor,
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.55, 1.0]
        pistonGradient = CGGradient(colorsSpace: Self.rgbSpace, colors: colors, locations: locations)
    }

    func start() {
        wantsRunning = styleId != "none"
        pauseLink()
        guard wantsRunning else { return }
        attachLinkIfAllowed()
    }

    private func attachLinkIfAllowed() {
        pauseLink()
        guard wantsRunning, styleId != "none" else { return }
        if UIAccessibility.isReduceMotionEnabled {
            elapsed = 0
            setNeedsDisplay()
            return
        }
        startTime = CACurrentMediaTime() - elapsed
        let proxy = RippleDisplayLinkProxy(target: self) { [weak self] link in
            self?.onFrame(link)
        }
        let link = CADisplayLink(target: proxy, selector: #selector(RippleDisplayLinkProxy.tick(_:)))
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        link.preferredFrameRateRange = lowPower
            ? CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func pauseLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func stop() {
        wantsRunning = false
        pauseLink()
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        elapsed = max(0, link.timestamp - startTime)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let p = palette
        ctx.setFillColor(red: CGFloat(p.bg.0 / 255.0), green: CGFloat(p.bg.1 / 255.0), blue: CGFloat(p.bg.2 / 255.0), alpha: 1.0)
        ctx.fill(rect)

        let w = Double(rect.width)
        let h = Double(rect.height)
        guard w > 10, h > 10 else { return }
        let cx = w * 0.5
        let cy = h * 0.45
        let minSide = min(w, h)
        let t = elapsed

        switch styleId {
        case "voxels":
            drawVoxels(ctx: ctx, cx: cx, cy: cy, minSide: minSide, t: t, p: p)
        case "matrix":
            drawMatrix(ctx: ctx, w: w, h: h, t: t, p: p)
        case "ribbon":
            drawRibbon(ctx: ctx, w: w, cy: cy, minSide: minSide, t: t, p: p)
        case "none":
            break
        default:
            drawPistonOcean(ctx: ctx, w: w, h: h, t: t, p: p)
        }
    }

    /// Full-screen edge-to-edge rolling isometric ocean of sleek obsidian pistons
    private func drawPistonOcean(ctx: CGContext, w: Double, h: Double, t: Double, p: SkinPalette) {
        let minSide = min(w, h)
        let tileW = max(20.0, min(32.0, minSide * 0.074))
        let tileH = tileW * 0.55
        let baseH = tileW * 1.2
        let amp = tileW * 2.45

        let maxSum = Int(ceil((h + baseH + amp + tileH * 5.0) / tileH)) + 2
        let minSum = -3
        let halfSpanDiff = Int(ceil((w * 0.5 + tileW * 2.5) / tileW)) + 1

        for sum in minSum...maxSum {
            let sy = Double(sum) * tileH
            if sy < -tileH * 3.0 || sy - (baseH + amp) > h + tileH * 3.0 { continue }

            let gxMin = Int(floor(Double(sum - halfSpanDiff) * 0.5))
            let gxMax = Int(ceil(Double(sum + halfSpanDiff) * 0.5))

            for gx in gxMin...gxMax {
                let gy = sum - gx
                let sx = w * 0.5 + Double(gx - gy) * tileW
                if sx < -tileW * 1.5 || sx > w + tileW * 1.5 { continue }

                let fGx = Double(gx)
                let fGy = Double(gy)
                let primaryWave = sin(t * 2.35 - (fGx * 0.42 + fGy * 0.34))
                let crossSwell = sin(t * 1.45 - (fGx * 0.18 - fGy * 0.48) + 1.2)
                let wave = primaryWave * 0.74 + crossSwell * 0.26
                let norm = max(0.0, min(1.0, (wave + 1.0) * 0.5))
                let crest = pow(norm, 1.35)
                let colH = baseH + crest * amp
                let topY = sy - colH
                let botY = sy + tileH * 2.6

                // Left shaded face
                ctx.beginPath()
                ctx.move(to: CGPoint(x: sx - tileW, y: topY))
                ctx.addLine(to: CGPoint(x: sx, y: topY + tileH))
                ctx.addLine(to: CGPoint(x: sx, y: botY + tileH))
                ctx.addLine(to: CGPoint(x: sx - tileW, y: botY))
                ctx.closePath()
                ctx.setFillColor(
                    red: CGFloat((p.sideL.0 + crest * p.sideLBoost.0) / 255.0),
                    green: CGFloat((p.sideL.1 + crest * p.sideLBoost.1) / 255.0),
                    blue: CGFloat((p.sideL.2 + crest * p.sideLBoost.2) / 255.0),
                    alpha: 1.0
                )
                ctx.fillPath()

                // Right deep face
                ctx.beginPath()
                ctx.move(to: CGPoint(x: sx + tileW, y: topY))
                ctx.addLine(to: CGPoint(x: sx, y: topY + tileH))
                ctx.addLine(to: CGPoint(x: sx, y: botY + tileH))
                ctx.addLine(to: CGPoint(x: sx + tileW, y: botY))
                ctx.closePath()
                ctx.setFillColor(
                    red: CGFloat((p.sideR.0 + crest * p.sideRBoost.0) / 255.0),
                    green: CGFloat((p.sideR.1 + crest * p.sideRBoost.1) / 255.0),
                    blue: CGFloat((p.sideR.2 + crest * p.sideRBoost.2) / 255.0),
                    alpha: 1.0
                )
                ctx.fillPath()

                // Top specular wave crest face
                let topR = p.topBase.0 + crest * (p.topPeak.0 - p.topBase.0)
                let topG = p.topBase.1 + crest * (p.topPeak.1 - p.topBase.1)
                let topB = p.topBase.2 + crest * (p.topPeak.2 - p.topBase.2)
                let topPath = CGMutablePath()
                topPath.move(to: CGPoint(x: sx, y: topY - tileH))
                topPath.addLine(to: CGPoint(x: sx + tileW, y: topY))
                topPath.addLine(to: CGPoint(x: sx, y: topY + tileH))
                topPath.addLine(to: CGPoint(x: sx - tileW, y: topY))
                topPath.closeSubpath()
                ctx.addPath(topPath)
                ctx.setFillColor(red: CGFloat(topR / 255.0), green: CGFloat(topG / 255.0), blue: CGFloat(topB / 255.0), alpha: 1.0)
                ctx.fillPath()

                ctx.addPath(topPath)
                ctx.setStrokeColor(red: CGFloat(p.bg.0 / 255.0), green: CGFloat(p.bg.1 / 255.0), blue: CGFloat(p.bg.2 / 255.0), alpha: 0.35)
                ctx.setLineWidth(0.6)
                ctx.strokePath()
            }
        }

        if let grad = pistonGradient {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h * 0.58), end: CGPoint(x: 0, y: h), options: [])
        }
    }

    private func drawVoxels(ctx: CGContext, cx: Double, cy: Double, minSide: Double, t: Double, p: SkinPalette) {
        struct Pt {
            let sx: Double
            let sy: Double
            let z: Double
            let sz: Double
        }
        let n = 4
        let half = Double(n - 1) * 0.5
        let scale = minSide * 0.125
        let sVal = max(0.0, sin(t * 1.9))
        let breath = 1.0 + 0.24 * sVal * sVal
        let rotY = t * 0.92
        let rotX = 0.58 + sin(t * 0.65) * 0.24
        let cyY = cos(rotY), syY = sin(rotY)
        let cxX = cos(rotX), sxX = sin(rotX)

        var pts: [Pt] = []
        pts.reserveCapacity(n * n * n)
        for x in 0..<n {
            for y in 0..<n {
                for z in 0..<n {
                    let px = (Double(x) - half) * breath
                    let py = (Double(y) - half) * breath
                    let pz = (Double(z) - half) * breath
                    let x1 = px * cyY - pz * syY
                    let z1 = px * syY + pz * cyY
                    let y2 = py * cxX - z1 * sxX
                    let z2 = py * sxX + z1 * cxX
                    let persp = 4.6 / (4.6 - z2 * 0.55)
                    pts.append(Pt(
                        sx: cx + x1 * scale * persp,
                        sy: cy + y2 * scale * persp,
                        z: z2,
                        sz: max(2.2, minSide * 0.022 * persp)
                    ))
                }
            }
        }
        pts.sort { $0.z < $1.z }
        for pt in pts {
            let depth = max(0.18, min(1.0, (pt.z + 2.6) / 5.2))
            let r = p.accent.0 + depth * (p.topPeak.0 - p.accent.0)
            let g = p.accent.1 + depth * (p.topPeak.1 - p.accent.1)
            let b = p.accent.2 + depth * (p.topPeak.2 - p.accent.2)
            ctx.setFillColor(red: CGFloat(r / 255.0), green: CGFloat(g / 255.0), blue: CGFloat(b / 255.0), alpha: CGFloat(0.28 + depth * 0.72))
            ctx.fill(CGRect(x: pt.sx - pt.sz * 0.5, y: pt.sy - pt.sz * 0.5, width: pt.sz, height: pt.sz))
        }
    }

    private func drawMatrix(ctx: CGContext, w: Double, h: Double, t: Double, p: SkinPalette) {
        let step = max(24.0, min(34.0, min(w, h) * 0.072))
        let cols = Int(ceil(w / step)) + 2
        let rows = Int(ceil(h / step)) + 2
        let halfC = Double(cols - 1) * 0.5
        let halfR = Double(rows - 1) * 0.5
        let offsetX = (w - Double(cols - 1) * step) * 0.5
        let offsetY = (h - Double(rows - 1) * step) * 0.5
        let src1x = cos(t * 0.9) * 3.0
        let src1y = sin(t * 0.9) * 3.8
        let src2x = -src1x
        let src2y = -src1y

        for gx in 0..<cols {
            for gy in 0..<rows {
                let dx = Double(gx) - halfC
                let dy = Double(gy) - halfR
                let d1 = hypot(dx - src1x, dy - src1y)
                let d2 = hypot(dx - src2x, dy - src2y)
                let wv = (sin(t * 3.0 - d1 * 0.85) + sin(t * 3.0 - d2 * 0.85)) * 0.5
                let norm = (wv + 1.0) * 0.5
                let rad = 2.0 + norm * 5.2
                let sx = offsetX + Double(gx) * step
                let sy = offsetY + Double(gy) * step - wv * 5.5
                let r = p.accent.0 + norm * (p.topPeak.0 - p.accent.0)
                let g = p.accent.1 + norm * (p.topPeak.1 - p.accent.1)
                let b = p.accent.2 + norm * (p.topPeak.2 - p.accent.2)
                ctx.setFillColor(red: CGFloat(r / 255.0), green: CGFloat(g / 255.0), blue: CGFloat(b / 255.0), alpha: CGFloat(0.18 + norm * 0.80))
                ctx.fillEllipse(in: CGRect(x: sx - rad, y: sy - rad, width: rad * 2.0, height: rad * 2.0))
            }
        }
    }

    private func drawRibbon(ctx: CGContext, w: Double, cy: Double, minSide: Double, t: Double, p: SkinPalette) {
        let spanW = w * 0.88
        let startX = (w - spanW) * 0.5
        let layers = 5
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for l in 0..<layers {
            let ratio = Double(l) / Double(layers - 1)
            ctx.beginPath()
            let steps = 48
            for i in 0...steps {
                let u = Double(i) / Double(steps)
                let env = sin(u * .pi)
                let x = startX + u * spanW
                let y = cy
                    + sin(u * 5.2 + t * (2.1 + Double(l) * 0.25) + Double(l) * 0.7) * minSide * 0.14 * env
                    + cos(u * 3.1 - t * 1.4 + Double(l)) * minSide * 0.05 * env
                if i == 0 { ctx.move(to: CGPoint(x: x, y: y)) }
                else { ctx.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.setLineWidth(CGFloat(max(1.8, minSide * (0.008 + ratio * 0.005))))
            let r = p.accent.0 + ratio * (p.topPeak.0 - p.accent.0)
            let g = p.accent.1 + ratio * (p.topPeak.1 - p.accent.1)
            let b = p.accent.2 + ratio * (p.topPeak.2 - p.accent.2)
            ctx.setStrokeColor(red: CGFloat(r / 255.0), green: CGFloat(g / 255.0), blue: CGFloat(b / 255.0), alpha: CGFloat(0.28 + ratio * 0.65))
            ctx.strokePath()
        }
    }
}
