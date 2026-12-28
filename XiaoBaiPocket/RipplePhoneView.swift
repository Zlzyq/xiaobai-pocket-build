import SwiftUI

/// Native iOS router dispatching each Ripple mode to its dedicated benchmark experience:
/// - `remote`: 1:1 native SwiftUI port of ccch1mneyyy/dsh-Go over Sakura Tunnel
/// - `research`: Perplexity iOS / ChatGPT Deep Research benchmark
/// - `rpg`: Friends & Fables / AI Dungeon / D&D Beyond Mobile TRPG benchmark
/// - `tavern`: dsh-Go ui/tavern + Character.ai iOS / SillyTavern benchmark
@MainActor struct RipplePhoneView: View {
    @ObservedObject private var scene: RippleScene
    @StateObject private var model: RipplePhoneStore
    @Environment(\.scenePhase) private var phase

    init(scene: RippleScene, route: RipplePhoneRoute) {
        self.scene = scene
        _model = StateObject(wrappedValue: RipplePhoneStore(scene, route))
    }

    private var accent: Color { scene.meta?.tint ?? .primary }

    var body: some View {
        Group {
            switch model.route.kind {
            case "remote":
                RippleNativeDSHView(scene: scene, model: model)
            case "research":
                RippleResearchView(scene: scene, model: model)
            case "rpg":
                RippleRPGView(scene: scene, model: model)
            case "tavern":
                RippleTavernView(scene: scene, model: model)
            default:
                RippleNativeDSHView(scene: scene, model: model)
            }
        }
        .tint(accent)
        .task { await model.observe() }
        .onValueChange(of: phase) { model.setActive($0 == .active) }
        .onValueChange(of: scene.meta?.phoneModes) { modes in
            if model.route.kind == "remote" && modes?.contains("remote") != true {
                scene.phone = nil
            }
        }
        .onDisappear { model.close() }
    }
}
