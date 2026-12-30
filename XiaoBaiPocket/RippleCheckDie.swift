import SwiftUI
import SceneKit
import simd

// Material skins for the 3D icosahedron D20 matching the RPG material studio.
enum RippleDiceSkin: String, CaseIterable, Identifiable {
    case astral, dragon, jade, ice, bronze, obsidian, marble

    static let storageKey = "ripple.rpg.diceSkin"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .astral: return "星空秘银"
        case .dragon: return "龙炎熔金"
        case .jade: return "翡翠古玉"
        case .ice: return "寒冰水晶"
        case .bronze: return "青铜古韵"
        case .obsidian: return "血月曜石"
        case .marble: return "白玉象牙"
        }
    }

    var baseColor: UIColor {
        switch self {
        case .astral: return UIColor(red: 0.14, green: 0.22, blue: 0.48, alpha: 1)
        case .dragon: return UIColor(red: 0.58, green: 0.12, blue: 0.12, alpha: 1)
        case .jade: return UIColor(red: 0.11, green: 0.44, blue: 0.34, alpha: 1)
        case .ice: return UIColor(red: 0.28, green: 0.62, blue: 0.78, alpha: 1)
        case .bronze: return UIColor(red: 0.46, green: 0.30, blue: 0.14, alpha: 1)
        case .obsidian: return UIColor(red: 0.14, green: 0.12, blue: 0.18, alpha: 1)
        case .marble: return UIColor(red: 0.86, green: 0.84, blue: 0.79, alpha: 1)
        }
    }

    var specularColor: UIColor {
        switch self {
        case .astral, .ice: return UIColor(red: 0.78, green: 0.90, blue: 1.0, alpha: 1)
        case .dragon, .bronze: return UIColor(red: 1.0, green: 0.86, blue: 0.48, alpha: 1)
        case .jade: return UIColor(red: 0.72, green: 1.0, blue: 0.86, alpha: 1)
        case .obsidian: return UIColor(red: 0.94, green: 0.36, blue: 0.36, alpha: 1)
        case .marble: return UIColor(red: 0.84, green: 0.68, blue: 0.28, alpha: 1)
        }
    }

    var metalness: CGFloat {
        switch self {
        case .dragon, .bronze, .obsidian: return 0.78
        case .astral: return 0.55
        case .jade, .ice: return 0.22
        case .marble: return 0.14
        }
    }

    var roughness: CGFloat {
        switch self {
        case .ice, .jade: return 0.18
        case .astral, .dragon, .bronze: return 0.32
        case .obsidian: return 0.26
        case .marble: return 0.42
        }
    }

    var numeralColor: Color {
        self == .marble || self == .ice ? Color(red: 0.16, green: 0.14, blue: 0.10) : .white
    }

    var swatchColors: [Color] {
        [Color(uiColor: baseColor), Color(uiColor: specularColor)]
    }
}

// The authoritative roll comes from unbiased CSPRNG in the engine (or preview RNG).
// SceneKit visualizes a genuine randomized tumble landing on the exact face normal
// corresponding to `value`, with flickering preview numerals during the spin.
struct RippleCheckDie: View {
    let value: Int
    var tier: String? = nil
    var isIdle: Bool = false
    var skin: RippleDiceSkin? = nil
    var rollToken: Int = 0

    @AppStorage(RippleDiceSkin.storageKey) private var skinRaw = RippleDiceSkin.astral.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false
    @State private var flickerValue = 1
    @State private var spinSeed = 0

    private var activeSkin: RippleDiceSkin {
        skin ?? RippleDiceSkin(rawValue: skinRaw) ?? .astral
    }

    private var dieTint: UIColor {
        if isIdle {
            return activeSkin.baseColor
        }
        if value == 20 || (tier?.contains("大成功") == true) || (tier?.contains("大胜") == true) {
            return UIColor(red: 0.85, green: 0.62, blue: 0.12, alpha: 1)
        }
        if value == 1 || (tier?.contains("大失败") == true) {
            return UIColor(red: 0.78, green: 0.18, blue: 0.22, alpha: 1)
        }
        if tier?.contains("失败") == true {
            return UIColor(red: 0.48, green: 0.28, blue: 0.34, alpha: 1)
        }
        if tier?.contains("成功") == true {
            return UIColor(red: 0.18, green: 0.56, blue: 0.46, alpha: 1)
        }
        return activeSkin.baseColor
    }

    private var labelColor: Color {
        if isIdle { return activeSkin.numeralColor.opacity(0.92) }
        return .white
    }

    var body: some View {
        ZStack {
            if reduceMotion {
                Image(systemName: "hexagon.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Color(uiColor: dieTint))
                    .padding(7)
            } else {
                DieRenderer(
                    targetFace: isIdle ? nil : max(1, min(20, value)),
                    tint: dieTint,
                    specular: activeSkin.specularColor,
                    metalness: activeSkin.metalness,
                    roughness: activeSkin.roughness,
                    spinSeed: spinSeed,
                    isIdle: isIdle
                )
            }

            if isIdle {
                Text("d20")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundStyle(labelColor)
                    .shadow(color: .black.opacity(0.65), radius: 1.5)
            } else if settled || reduceMotion {
                Text(String(value))
                    .font(.system(size: 17, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(labelColor)
                    .shadow(color: .black.opacity(0.82), radius: 2)
                    .transition(.scale(scale: 0.55).combined(with: .opacity))
            } else {
                Text(String(flickerValue))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(labelColor.opacity(0.72))
                    .shadow(color: .black.opacity(0.65), radius: 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isIdle ? "二十面骰，待掷" : "二十面骰，\(value) 点")
        .task(id: "\(isIdle):\(value):\(rollToken)") {
            guard !isIdle else {
                settled = true
                return
            }
            if reduceMotion {
                settled = true
                return
            }
            var rng = SystemRandomNumberGenerator()
            spinSeed = Int.random(in: 1...Int.max, using: &rng)
            settled = false
            // Cycle genuine CSPRNG preview faces during the tumble so every roll feels alive and unpredictable.
            for step in 0..<8 {
                guard !Task.isCancelled else { return }
                flickerValue = Int.random(in: 1...20, using: &rng)
                let delay: UInt64 = step < 4 ? 52_000_000 : (step < 6 ? 70_000_000 : 90_000_000)
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.26, dampingFraction: 0.68)) {
                settled = true
            }
            if value == 20 {
                RippleHaptic.heavy()
                RippleHaptic.success()
            } else if value == 1 {
                RippleHaptic.rigid()
                RippleHaptic.error()
            } else {
                RippleHaptic.light()
            }
        }
    }
}

private struct DieRenderer: UIViewRepresentable {
    let targetFace: Int?
    let tint: UIColor
    let specular: UIColor
    let metalness: CGFloat
    let roughness: CGFloat
    let spinSeed: Int
    let isIdle: Bool

    private static let goldenPhi: Float = (1 + sqrt(5 as Float)) / 2
    private static let rawVertices: [SIMD3<Float>] = {
        let p = goldenPhi
        return [
            .init(-1, p, 0), .init(1, p, 0), .init(-1, -p, 0), .init(1, -p, 0),
            .init(0, -1, p), .init(0, 1, p), .init(0, -1, -p), .init(0, 1, -p),
            .init(p, 0, -1), .init(p, 0, 1), .init(-p, 0, -1), .init(-p, 0, 1)
        ]
    }()
    private static let faceIndices: [[Int]] = [
        [0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
        [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
        [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
        [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1]
    ]

    final class Coordinator {
        var dieNode: SCNNode?
        var pivotNode: SCNNode?
        var material: SCNMaterial?
        var lastSeed: Int = -1
        var lastFace: Int?
        var lastTint: UIColor?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private static func orientation(forFace face: Int) -> simd_quatf {
        let idx = max(0, min(19, face - 1))
        let f = faceIndices[idx]
        let n = simd_normalize(rawVertices[f[0]] + rawVertices[f[1]] + rawVertices[f[2]])
        return simd_quatf(from: n, to: SIMD3<Float>(0, 0, 1))
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        let scene = SCNScene()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = false
        view.scene = scene

        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 2.22
        camera.position = SCNVector3(0, 0, 7)
        scene.rootNode.addChildNode(camera)
        view.pointOfView = camera

        // Key + rim lights bring out PBR facets so metallic/jade/marble skins read distinctly.
        let keyLight = SCNNode()
        keyLight.light = SCNLight()
        keyLight.light?.type = .omni
        keyLight.light?.intensity = 900
        keyLight.position = SCNVector3(3.5, 4.2, 6.0)
        scene.rootNode.addChildNode(keyLight)

        let rimLight = SCNNode()
        rimLight.light = SCNLight()
        rimLight.light?.type = .omni
        rimLight.light?.intensity = 420
        rimLight.light?.color = specular
        rimLight.position = SCNVector3(-4.0, -2.5, 3.0)
        scene.rootNode.addChildNode(rimLight)

        var vertices = [SCNVector3]()
        var normals = [SCNVector3]()
        for f in Self.faceIndices {
            let normal = simd_normalize(Self.rawVertices[f[0]] + Self.rawVertices[f[1]] + Self.rawVertices[f[2]])
            for i in f {
                let p = Self.rawVertices[i]
                vertices.append(SCNVector3(p.x, p.y, p.z))
                normals.append(SCNVector3(normal.x, normal.y, normal.z))
            }
        }
        let indices = (0..<60).map { Int32($0) }
        let geometry = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        let surface = SCNMaterial()
        surface.lightingModel = .physicallyBased
        surface.diffuse.contents = tint
        surface.specular.contents = specular
        surface.metalness.contents = metalness
        surface.roughness.contents = roughness
        geometry.materials = [surface]

        let die = SCNNode(geometry: geometry)
        die.simdOrientation = Self.orientation(forFace: targetFace ?? 1)
        let pivot = SCNNode()
        pivot.addChildNode(die)
        scene.rootNode.addChildNode(pivot)

        context.coordinator.dieNode = die
        context.coordinator.pivotNode = pivot
        context.coordinator.material = surface
        triggerAnimation(coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        guard let material = context.coordinator.material else { return }
        material.diffuse.contents = tint
        material.specular.contents = specular
        material.metalness.contents = metalness
        material.roughness.contents = roughness
        if context.coordinator.lastSeed != spinSeed || context.coordinator.lastFace != targetFace {
            triggerAnimation(coordinator: context.coordinator)
        }
    }

    private func triggerAnimation(coordinator: Coordinator) {
        guard let die = coordinator.dieNode, let pivot = coordinator.pivotNode else { return }
        coordinator.lastSeed = spinSeed
        coordinator.lastFace = targetFace
        pivot.removeAllActions()
        die.removeAllActions()

        if isIdle {
            // Subtle floating idle orientation so the die invites tapping.
            die.simdOrientation = Self.orientation(forFace: 1)
            let idle = SCNAction.repeatForever(SCNAction.rotateBy(x: 0.25, y: .pi * 2, z: 0.12, duration: 9.0))
            pivot.runAction(idle)
            return
        }

        // True randomized multi-axis tumble ending squarely on the target face normal.
        var rng = SystemRandomNumberGenerator()
        let extraX = Float(Int.random(in: 2...4, using: &rng)) * 2 * .pi * (Bool.random(using: &rng) ? 1 : -1)
        let extraY = Float(Int.random(in: 2...4, using: &rng)) * 2 * .pi * (Bool.random(using: &rng) ? 1 : -1)
        let extraZ = Float(Int.random(in: 1...3, using: &rng)) * 2 * .pi * (Bool.random(using: &rng) ? 1 : -1)
        let twist = Float.random(in: -0.35...0.35, using: &rng)
        let targetQuat = simd_quatf(angle: twist, axis: SIMD3<Float>(0, 0, 1)) * Self.orientation(forFace: targetFace ?? 1)
        let startQuat = simd_quatf(
            angle: Float.random(in: 0...(2 * .pi), using: &rng),
            axis: simd_normalize(SIMD3<Float>(
                Float.random(in: -1...1, using: &rng),
                Float.random(in: -1...1, using: &rng),
                Float.random(in: -1...1, using: &rng)
            ))
        )
        die.simdOrientation = targetQuat
        pivot.eulerAngles = SCNVector3(extraX * 0.25, extraY * 0.25, extraZ * 0.25)

        let spin = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 0.56)
        spin.timingMode = .easeOut
        let wobble = SCNAction.customAction(duration: 0.56) { node, elapsed in
            let t = Float(elapsed / 0.56)
            let eased = 1 - pow(1 - t, 3)
            let spinAngle = (1 - eased) * (abs(extraX) + abs(extraY)) * 0.42
            let qSpin = simd_quatf(angle: spinAngle, axis: simd_normalize(SIMD3<Float>(extraX, extraY, extraZ == 0 ? 1 : extraZ)))
            node.simdOrientation = simd_slerp(startQuat, targetQuat, eased) * qSpin
        }
        let settlePop = SCNAction.sequence([
            SCNAction.scale(to: 1.12, duration: 0.08),
            SCNAction.scale(to: 1.0, duration: 0.14)
        ])
        die.runAction(wobble)
        pivot.runAction(SCNAction.sequence([spin, settlePop]))
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        view.scene = nil
    }
}
