import Combine
import ImageIO
import MobileWorkspace
import RealityKit
import SwiftUI
import UIKit

/// The face on screen (RealityKit, no AR): a head whose blend shapes carry
/// ARKit's names, moved each frame by `AvatarFace` (the mouth, from the
/// voice), plus blinks, glances and a little head motion of its own.
///
/// The scene: a room's HDR panorama lights the head (image-based light), a
/// key light casts the shadows (nose, eye sockets, chin), a spot light from
/// the room's window behind rims the head, and an out-of-focus photo of the
/// same room fills the view behind it.
struct AvatarView: UIViewRepresentable {
    let face: AvatarFace?
    /// Changes when another head file is chosen.
    var head: URL?
    var problem: (String?) -> Void = { _ in }

    func makeCoordinator() -> AvatarStage { AvatarStage() }

    func makeUIView(context: Context) -> ARView {
        context.coordinator.problem = problem
        context.coordinator.show(head)
        return context.coordinator.view
    }

    func updateUIView(_ view: ARView, context: Context) {
        context.coordinator.face = face
        context.coordinator.problem = problem
        context.coordinator.show(head)
    }

    static func dismantleUIView(_ view: ARView, coordinator: AvatarStage) {
        coordinator.stop()
    }
}

@MainActor final class AvatarStage {
    let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    var face: AvatarFace?
    var problem: (String?) -> Void = { _ in }

    /// The head the user chose (Files), else the one in the build.
    static var customHead: URL { Library.root.appendingPathComponent("avatar.usdz") }
    static var bundledHead: URL? { asset("AvatarHead.usdz") }

    /// A file of `apps/ios/scripts/prepare-avatar.sh`'s, if the build has it.
    static func asset(_ name: String) -> URL? {
        Bundle.main.resourceURL.map { $0.appendingPathComponent("Avatar/\(name)") }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Turns the room so the camera looks where `Backdrop.jpg` was taken
    /// (0.32 of the panorama's width, `prepare-avatar.sh`).
    private static let roomYaw: Float = 0
    /// The room's light, in stops (`ImageBasedLight.intensityExponent`).
    private static let roomExposure: Float = -0.6
    private static let fieldOfView: Float = 30
    #if DEBUG
    /// `-AICallFaceSky`: the panorama itself behind the head, to line the
    /// room up with the backdrop.
    private static let showsSky = ProcessInfo.processInfo.arguments.contains("-AICallFaceSky")
    #endif

    /// The head on screen; nil inside when there is none.
    private var shown: URL??
    private let anchor = AnchorEntity(world: .zero)
    /// Turns the head around the neck.
    private let neck = Entity()
    private var model: ModelEntity?
    /// For each of the mesh's blend shapes, the ARKit weight driving it.
    private var drivers: [Int?] = []
    private var weights = [Float](repeating: 0, count: FaceShapes.count)
    private var loudness: Float = 0
    private var update: (any Cancellable)?
    private var time: Double = 0
    private var nextBlink = 1.5
    private var blinkStarted = -10.0
    private var gaze = SIMD2<Float>(0, 0)
    private var gazeTarget = SIMD2<Float>(0, 0)
    private var nextGlance = 2.0
    private let key = DirectionalLight()
    /// Only without the room's light.
    private let fill = DirectionalLight()
    private let rim = SpotLight()
    /// The room's photo, on a plane far behind the head, facing the camera.
    private let backdrop = ModelEntity()
    private var backdropAspect: Float = 0.5
    private var backdropDepth: Float = 0
    /// The view size the backdrop was last fitted to.
    private var fitted = CGSize.zero

    private static let blinks = [FaceShapes.at("eyeBlinkLeft"), FaceShapes.at("eyeBlinkRight")]

    init() {
        view.environment.background = .color(UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1))
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableCameraGrain]
        anchor.addChild(neck)
        anchor.orientation = simd_quatf(angle: Self.roomYaw, axis: [0, 1, 0])
        view.scene.addAnchor(anchor)
        addLights()
        loadRoom()
        update = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            MainActor.assumeIsolated { self?.tick(event.deltaTime) }
        }
    }

    func stop() {
        update?.cancel()
        update = nil
    }

    func show(_ requested: URL?) {
        let url = requested ?? Self.bundledHead
        if let shown, shown == url { return }
        shown = .some(url)
        neck.children.removeAll()
        model = nil
        // Not while SwiftUI is updating the view.
        Task { @MainActor in
            guard let url else {
                return problem("No face in this build: run apps/ios/scripts/prepare-avatar.sh, then build again.")
            }
            await load(url)
        }
    }

    private func load(_ url: URL) async {
        do {
            let root = try await Entity(contentsOf: url)
            guard shown == .some(url) else { return }
            guard let (model, names) = Self.blendShapes(in: root) else {
                return problem("This face has no blend shapes to move.")
            }
            drivers = names.map(FaceShapes.driver(of:))
            let driven = Set(drivers.compactMap { $0 })
            self.model = model
            Self.dullHair(in: root)
            // Stand the head on the neck pivot, facing the camera (+Z).
            let bounds = root.visualBounds(relativeTo: nil)
            let height = max(bounds.extents.y, 0.01)
            let pivot = SIMD3<Float>(bounds.center.x, bounds.min.y + height * 0.2, bounds.center.z)
            root.position = -pivot
            neck.addChild(root)
            frame(center: bounds.center - pivot, height: height)
            problem(driven.contains(FaceShapes.at("jawOpen")) ? nil
                    : "This face has no ARKit mouth shapes (jawOpen…): it will not talk.")
            AICallLog.add("Face: \(url.lastPathComponent), \(names.count) blend shapes, \(driven.count) of 52 ARKit")
        } catch {
            problem("Could not open the face: \(error.localizedDescription)")
        }
    }

    /// Hair, brows and lashes are cards with an opacity mask. Blended, they
    /// keep their highlights where they are clear and look like sheets of
    /// glass: no highlights on them. (A cut-out would be better, but with an
    /// `opacityThreshold` RealityKit 18 drops the mask and draws the cards
    /// opaque, from a USD file as from code.)
    private static func dullHair(in root: Entity) {
        var stack = [root]
        while let entity = stack.popLast() {
            stack.append(contentsOf: entity.children)
            guard let model = entity as? ModelEntity, var component = model.model else { continue }
            var changed = false
            component.materials = component.materials.map { material in
                guard var surface = material as? PhysicallyBasedMaterial,
                      case .transparent(let opacity) = surface.blending, opacity.texture != nil else { return material }
                surface.specular = .init(floatLiteral: 0)
                surface.clearcoat = .init(floatLiteral: 0)
                surface.roughness = .init(floatLiteral: 1)
                changed = true
                return surface
            }
            if changed { model.model = component }
        }
    }

    /// The first model with blend shapes, and their names.
    private static func blendShapes(in root: Entity) -> (ModelEntity, [String])? {
        var stack = [root]
        while let entity = stack.popLast() {
            stack.append(contentsOf: entity.children)
            guard let model = entity as? ModelEntity, let mesh = model.model?.mesh else { continue }
            var component = model.components[BlendShapeWeightsComponent.self]
            if component == nil {
                let made = BlendShapeWeightsComponent(weightsMapping: BlendShapeWeightsMapping(meshResource: mesh))
                if made.weightSet.first.map({ !$0.weightNames.isEmpty }) == true {
                    model.components.set(made)
                    component = made
                }
            }
            if let names = component?.weightSet.first?.weightNames, !names.isEmpty { return (model, names) }
        }
        return nil
    }

    /// Camera, backdrop and lights around a head `height` tall at `center`
    /// (the anchor's space).
    private func frame(center: SIMD3<Float>, height: Float) {
        anchor.children.filter { $0 is PerspectiveCamera }.forEach { $0.removeFromParent() }
        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = Self.fieldOfView
        // A phone screen is narrow: the bust fills about 65% of the height so
        // the head fits the width; the bust's cut edge falls in the screen's
        // shade at the bottom (AICallScreen).
        let distance = (height * 1.55) / 2 / tan(Self.fieldOfView / 2 * .pi / 180)
        let target = center + SIMD3<Float>(0, height * 0.02, 0)
        anchor.addChild(camera)
        camera.look(at: target, from: target + SIMD3<Float>(0, height * 0.03, distance), relativeTo: anchor)
        // The room a few metres behind, as through a portrait lens.
        backdropDepth = distance * 4
        camera.camera.far = backdropDepth * 2
        camera.addChild(backdrop)
        backdrop.position = [0, 0, -backdropDepth]
        fitted = .zero

        // Key: high on the camera's left, the only light with a shadow.
        key.look(at: center, from: center + SIMD3<Float>(-0.8, 0.9, 1.1), relativeTo: anchor)
        key.shadow = DirectionalLightComponent.Shadow(
            shadowProjection: .automatic(maximumDistance: distance + height * 2), depthBias: 0.6)
        // Rim: the window behind on the right.
        rim.look(at: center, from: center + SIMD3<Float>(0.9, 0.8, -1.3) * height * 2.2, relativeTo: anchor)
        rim.light.attenuationRadius = height * 10
        fill.look(at: center, from: center + SIMD3<Float>(0.8, 0.1, 0.6), relativeTo: anchor)
    }

    private func addLights() {
        key.light.intensity = 1500
        key.light.color = UIColor(red: 1, green: 0.96, blue: 0.9, alpha: 1)
        fill.light.intensity = 450
        rim.light.intensity = 20000
        rim.light.color = UIColor(red: 1, green: 0.93, blue: 0.82, alpha: 1)
        rim.light.innerAngleInDegrees = 25
        rim.light.outerAngleInDegrees = 45
        for light in [key, fill, rim] as [Entity] { anchor.addChild(light) }
    }

    /// The room's HDR as light, its photo behind the head. Without them
    /// (an older build of the assets): a fill light and a plain colour.
    private func loadRoom() {
        Task { @MainActor in
            if let url = Self.asset("Room.hdr"), let image = Self.floatImage(at: url) {
                do {
                    let room = try await EnvironmentResource(equirectangular: image, withName: "Room")
                    view.environment.lighting.resource = room
                    view.environment.lighting.intensityExponent = Self.roomExposure
                    fill.light.intensity = 0
                    #if DEBUG
                    if Self.showsSky {
                        view.environment.background = .skybox(room)
                        backdrop.isEnabled = false
                    }
                    #endif
                } catch {
                    AICallLog.add("Face: no room light: \(error.localizedDescription)")
                }
            }
            if let url = Self.asset("Backdrop.jpg") {
                do {
                    let texture = try await TextureResource(contentsOf: url, options: .init(semantic: .color))
                    // As photographed: no lighting, no tone mapping.
                    var material = UnlitMaterial(applyPostProcessToneMap: false)
                    material.color = .init(tint: .white, texture: .init(texture))
                    backdrop.model = ModelComponent(mesh: .generatePlane(width: 1, height: 1), materials: [material])
                    backdropAspect = Float(texture.width) / Float(max(texture.height, 1))
                    fitted = .zero
                } catch {
                    AICallLog.add("Face: no backdrop: \(error.localizedDescription)")
                }
            }
        }
    }

    /// An HDR image as floats (above 1 where the windows are).
    private static func floatImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldAllowFloat: true] as CFDictionary)
    }

    /// Fills the view with the backdrop (cropping it, never stretching).
    private func fitBackdrop() {
        let size = view.bounds.size
        guard backdropDepth > 0, size.width > 0, size.height > 0, size != fitted else { return }
        fitted = size
        let tall = 2 * backdropDepth * tan(Self.fieldOfView / 2 * .pi / 180) * 1.04
        let screen = Float(size.width / size.height)
        var scale = SIMD2<Float>(tall * backdropAspect, tall)
        if scale.x < tall * screen * 1.04 { scale *= tall * screen * 1.04 / scale.x }
        backdrop.scale = [scale.x, scale.y, 1]
    }

    private func tick(_ delta: TimeInterval) {
        fitBackdrop()
        guard let model else { return }
        let dt = Float(min(delta, 0.1))
        time += delta
        let moment = face?.now()
        var target = moment?.weights ?? [Float](repeating: 0, count: FaceShapes.count)
        loudness += ((moment?.loudness ?? 0) - loudness) * (1 - exp(-dt * 6))

        // Blinks every few seconds, 0.18 s each.
        if time >= nextBlink {
            blinkStarted = time
            nextBlink = time + Double.random(in: 2.0...5.5)
        }
        let blinkPhase = Float((time - blinkStarted) / 0.18)
        let blink = blinkPhase < 1 ? sin(blinkPhase * .pi) : 0
        // Small glances; back to the camera more often than not.
        if time >= nextGlance {
            gazeTarget = Bool.random() ? .zero : SIMD2(Float.random(in: -0.25...0.25), Float.random(in: -0.12...0.15))
            nextGlance = time + Double.random(in: 1.2...3.5)
        }
        gaze += (gazeTarget - gaze) * (1 - exp(-dt * 18))
        for index in Self.blinks { target[index] = max(target[index], blink) }
        Self.look(gaze, into: &target)

        let mouth = 1 - exp(-dt * 24), eyes = 1 - exp(-dt * 40)
        for index in weights.indices {
            let rate = Self.blinks.contains(index) ? eyes : mouth
            weights[index] += (target[index] - weights[index]) * rate
        }
        apply(to: model)

        // Head: slow drift, a slight lean while talking.
        let t = Float(time)
        let yaw = 0.04 * sin(t * 0.37) + 0.015 * sin(t * 1.13)
        let pitch = 0.025 * sin(t * 0.29) + 0.04 * loudness * sin(t * 2.3) - 0.02 * loudness
        let roll = 0.015 * sin(t * 0.23)
        neck.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: pitch, axis: [1, 0, 0])
            * simd_quatf(angle: roll, axis: [0, 0, 1])
    }

    /// Gaze in ARKit terms: +x toward the face's own left, +y up.
    private static func look(_ gaze: SIMD2<Float>, into weights: inout [Float]) {
        let left = max(0, gaze.x), right = max(0, -gaze.x), up = max(0, gaze.y), down = max(0, -gaze.y)
        weights[FaceShapes.at("eyeLookOutLeft")] += left
        weights[FaceShapes.at("eyeLookInRight")] += left
        weights[FaceShapes.at("eyeLookInLeft")] += right
        weights[FaceShapes.at("eyeLookOutRight")] += right
        weights[FaceShapes.at("eyeLookUpLeft")] += up
        weights[FaceShapes.at("eyeLookUpRight")] += up
        weights[FaceShapes.at("eyeLookDownLeft")] += down
        weights[FaceShapes.at("eyeLookDownRight")] += down
    }

    private func apply(to model: ModelEntity) {
        guard var component = model.components[BlendShapeWeightsComponent.self], !component.weightSet.isEmpty else {
            return
        }
        var data = component.weightSet[0]
        var values = data.weights
        for (index, driver) in drivers.enumerated() where index < values.count {
            values[index] = driver.map { min(1, max(0, weights[$0])) } ?? 0
        }
        data.weights = values
        component.weightSet[0] = data
        model.components.set(component)
    }
}
