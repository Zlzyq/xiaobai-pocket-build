import SwiftUI
import SceneKit
import simd

// The game engine rolls once. SceneKit only visualizes the recorded check.
struct RippleCheckDie: View {
    let value: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    var body: some View {
        ZStack {
            if reduceMotion {
                Image(systemName:"hexagon.fill").resizable().scaledToFit()
                    .foregroundStyle(Color.indigo).padding(7)
            } else {
                DieRenderer()
            }
            if settled || reduceMotion {
                Text(String(value)).font(.system(size:15,weight:.heavy,design:.rounded))
                    .monospacedDigit().foregroundStyle(.white)
                    .shadow(color:.black.opacity(0.75),radius:1)
            }
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("二十面骰，\(value) 点")
        .task {
            guard !reduceMotion else { return }
            do { try await Task.sleep(nanoseconds:560_000_000) } catch { return }
            settled = true
            RippleHaptic.light()
        }
    }
}

private struct DieRenderer: UIViewRepresentable {
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame:.zero)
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
        camera.camera?.orthographicScale = 2.18
        camera.position = SCNVector3(0,0,7)
        scene.rootNode.addChildNode(camera)
        view.pointOfView = camera

        let p: Float = (1 + sqrt(5 as Float)) / 2
        let v: [SIMD3<Float>] = [
            .init(-1,p,0),.init(1,p,0),.init(-1,-p,0),.init(1,-p,0),
            .init(0,-1,p),.init(0,1,p),.init(0,-1,-p),.init(0,1,-p),
            .init(p,0,-1),.init(p,0,1),.init(-p,0,-1),.init(-p,0,1)
        ]
        let faces: [[Int]] = [
            [0,11,5],[0,5,1],[0,1,7],[0,7,10],[0,10,11],
            [1,5,9],[5,11,4],[11,10,2],[10,7,6],[7,1,8],
            [3,9,4],[3,4,2],[3,2,6],[3,6,8],[3,8,9],
            [4,9,5],[2,4,11],[6,2,10],[8,6,7],[9,8,1]
        ]
        // Duplicate vertices per triangle so the light catches each flat face.
        var vertices = [SCNVector3](), normals = [SCNVector3]()
        for f in faces {
            let normal = simd_normalize(v[f[0]] + v[f[1]] + v[f[2]])
            for i in f {
                vertices.append(SCNVector3(v[i].x,v[i].y,v[i].z))
                normals.append(SCNVector3(normal.x,normal.y,normal.z))
            }
        }
        let indices = (0..<60).map { Int32($0) }
        let geometry = SCNGeometry(sources:[SCNGeometrySource(vertices:vertices),SCNGeometrySource(normals:normals)],
            elements:[SCNGeometryElement(indices:indices,primitiveType:.triangles)])
        let surface = SCNMaterial()
        surface.diffuse.contents = UIColor.systemIndigo
        surface.specular.contents = UIColor(white:0.32,alpha:1)
        surface.lightingModel = .blinn
        geometry.materials = [surface]
        let die = SCNNode(geometry:geometry)
        die.simdOrientation = simd_quatf(from:simd_normalize(v[0]+v[11]+v[5]),to:SIMD3<Float>(0,0,1))
        let pivot = SCNNode()
        pivot.addChildNode(die)
        scene.rootNode.addChildNode(pivot)
        let spin = SCNAction.rotateBy(x:.pi*2,y:.pi*4,z:.pi*2,duration:0.55)
        spin.timingMode = .easeOut
        pivot.runAction(spin)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {}
    static func dismantleUIView(_ view: SCNView, coordinator: ()) { view.scene = nil }
}
