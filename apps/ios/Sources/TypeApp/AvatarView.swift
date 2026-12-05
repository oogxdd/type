import Combine
import MobileWorkspace
import RealityKit
import SwiftUI
import UIKit

/// The face on screen (RealityKit, no AR): a head whose blend shapes carry
/// ARKit's names, moved each frame by `AvatarFace` (the mouth, from the
/// voice), plus blinks, glances and a little head motion of its own.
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
    static var bundledHead: URL? {
        Bundle.main.resourceURL.map { $0.appendingPathComponent("Avatar/AvatarHead.usdz") }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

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

    private static let blinks = [FaceShapes.at("eyeBlinkLeft"), FaceShapes.at("eyeBlinkRight")]

    init() {
        view.environment.background = .color(UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1))
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableCameraGrain]
        anchor.addChild(neck)
        view.scene.addAnchor(anchor)
        addLights()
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
            // Stand the head on the neck pivot, facing the camera (+Z).
            let bounds = root.visualBounds(relativeTo: nil)
            let height = max(bounds.extents.y, 0.01)
            let pivot = SIMD3<Float>(bounds.center.x, bounds.min.y + height * 0.2, bounds.center.z)
            root.position = -pivot
            neck.addChild(root)
            placeCamera(center: bounds.center - pivot, height: height)
            problem(driven.contains(FaceShapes.at("jawOpen")) ? nil
                    : "This face has no ARKit mouth shapes (jawOpen…): it will not talk.")
            AICallLog.add("Face: \(url.lastPathComponent), \(names.count) blend shapes, \(driven.count) of 52 ARKit")
        } catch {
            problem("Could not open the face: \(error.localizedDescription)")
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

    private func placeCamera(center: SIMD3<Float>, height: Float) {
        anchor.children.filter { $0 is PerspectiveCamera }.forEach { $0.removeFromParent() }
        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = 30
        // Head and shoulders fill about 60% of the height, a little above the
        // middle, clear of the buttons.
        let distance = (height / 0.6) / 2 / tan(15 * .pi / 180)
        let target = center - SIMD3<Float>(0, height * 0.12, 0)
        camera.look(at: target, from: target + SIMD3<Float>(0, height * 0.04, distance), relativeTo: nil)
        anchor.addChild(camera)
    }

    private func addLights() {
        let key = DirectionalLight()
        key.light.intensity = 1300
        key.look(at: .zero, from: SIMD3<Float>(-0.6, 0.7, 1), relativeTo: nil)
        let fill = DirectionalLight()
        fill.light.intensity = 450
        fill.look(at: .zero, from: SIMD3<Float>(0.8, 0.1, 0.6), relativeTo: nil)
        let rim = DirectionalLight()
        rim.light.intensity = 900
        rim.look(at: .zero, from: SIMD3<Float>(0, 0.6, -1), relativeTo: nil)
        for light in [key, fill, rim] { anchor.addChild(light) }
    }

    private func tick(_ delta: TimeInterval) {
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
