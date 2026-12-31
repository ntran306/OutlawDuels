import ARKit
import Combine
import Core
import RealityKit
import UIKit

/// Holds the live `ARView` so modes can cast rays and place entities in it.
@MainActor
final class ARViewHolder {
    weak var view: ARView?
}

extension CoreBridging {
    static func vec(_ v: SIMD3<Float>) -> Vec3 { Vec3(v.x, v.y, v.z) }
    static func simd(_ v: Vec3) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) }
}

extension ARView {
    /// The ray through a viewport point (0...1, origin bottom-left) with the current camera pose.
    func ray(throughViewport p: Vec2) -> Ray? {
        let point = CGPoint(x: CGFloat(p.x) * bounds.width, y: (1 - CGFloat(p.y)) * bounds.height)
        guard let ray = ray(through: point) else { return nil }
        return Ray(origin: CoreBridging.vec(ray.origin), direction: CoreBridging.vec(ray.direction))
    }
}

/// Practice Range targets as RealityKit entities, facing the player, unlit.
///
/// With the Blender models in the app (docs/AIM_AND_VISUALS.md §7, §8): the nearest slot is
/// the training dummy on a spring post, the others are plywood outlaw cut-outs on a post.
/// Their scoring rings sit exactly on the target's disc. A hit knocks the target down with a
/// `FallAnimation` clip about its hinge (the cut-out's bottom edge, the dummy's spring); a new
/// target rises from the ground. Without the models: the flat discs of docs/GUI.md §5.2.
@MainActor
final class RangeScene {
    private weak var view: ARView?
    private var anchor: AnchorEntity?
    private var entities: [UInt8: Entity] = [:]

    /// A target made from a model: what tips over, and what it is doing.
    private struct Animated {
        let pivot: Entity
        let halfWidth: Float
        var clip: FallClip
        var startSec: Double
        var from: FallPose
        var removeAtSec: Double?
    }
    private var animated: [UInt8: Animated] = [:]
    private var updates: Cancellable?

    private enum Kind { case outlaw, dummy }
    private static var templates: [String: Entity] = [:]
    private static var missing: Set<String> = []
    /// The cut-out's hinge is this far below its ring centre (tools/blender/models.py).
    private static let outlawHingeM: Float = 0.45
    private static let outlawHalfWidthM: Float = 0.30
    /// The dummy's sack ends this far below its ring centre; its spring top is this high.
    private static let dummySackBottomM: Float = 0.32
    private static let dummySpringTopM: Float = 0.32
    private static let dummyHalfWidthM: Float = 0.27
    private static let wood = UIColor(hex: 0xB07A45)

    private static let rim = UIColor(hex: 0x1A0F14)     // night
    private static let outer = UIColor(hex: 0xFFF1D6)   // cream
    private static let middle = UIColor(hex: 0xF6B642)  // sun
    private static let bull = UIColor(hex: 0xE2572B)    // ember

    func attach(to view: ARView) {
        guard self.view !== view || anchor == nil else { return }
        clear()
        anchor?.removeFromParent()
        let anchor = AnchorEntity(world: .zero)
        view.scene.addAnchor(anchor)
        self.anchor = anchor
        self.view = view
        updates = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: Models (docs/AIM_AND_VISUALS.md §7)

    /// A fresh copy of a model from the app bundle, its materials made unlit in their own
    /// colours; nil when the app was built without it.
    private static func model(_ name: String) -> Entity? {
        if missing.contains(name) { return nil }
        if let template = templates[name] { return template.clone(recursive: true) }
        guard let loaded = try? Entity.load(named: name) else {
            missing.insert(name)
            Log.event("model_missing", ["kind": name == "dummy" ? 1 : 0])
            return nil
        }
        makeUnlit(loaded)
        templates[name] = loaded
        return loaded.clone(recursive: true)
    }

    private static func makeUnlit(_ entity: Entity) {
        if var model = entity.components[ModelComponent.self] {
            model.materials = model.materials.map { material -> any RealityKit.Material in
                if let pbr = material as? PhysicallyBasedMaterial {
                    return UnlitMaterial(color: pbr.baseColor.tint)
                }
                return material
            }
            entity.components.set(model)
        }
        for child in entity.children { makeUnlit(child) }
    }

    private static func post(height: Float, color: UIColor) -> ModelEntity {
        ModelEntity(
            mesh: .generateBox(size: SIMD3(0.06, height, 0.06), cornerRadius: 0.02),
            materials: [UnlitMaterial(color: color)])
    }

    /// The model target for `target`, or nil to draw discs. Returns the root (at the ring
    /// centre, facing +Z) and its pivot.
    private func buildModel(_ target: RangeTarget, floorY: Float) -> (root: Entity, pivot: Entity, halfWidth: Float)? {
        let kind: Kind = target.slot == 0 ? .dummy : .outlaw
        let centreY = target.disc.centre.y
        let root = Entity()
        let pivot = Entity()
        switch kind {
        case .outlaw:
            guard let body = Self.model("target_outlaw") else { return nil }
            pivot.position = SIMD3(0, -Self.outlawHingeM, 0)
            body.position = SIMD3(0, Self.outlawHingeM, 0)
            pivot.addChild(body)
            let postHeight = centreY - Self.outlawHingeM - floorY
            if postHeight > 0.05 {
                let post = Self.post(height: postHeight, color: Self.rim)
                post.position = SIMD3(0, -Self.outlawHingeM - postHeight / 2, -0.04)
                root.addChild(post)
            }
            root.addChild(pivot)
            return (root, pivot, Self.outlawHalfWidthM)
        case .dummy:
            guard let body = Self.model("dummy"), let base = Self.model("dummy_base") else { return nil }
            let springTop = floorY + Self.dummySpringTopM - centreY        // in the root's frame
            base.position = SIMD3(0, floorY - centreY, 0)
            root.addChild(base)
            pivot.position = SIMD3(0, springTop, 0)
            body.position = SIMD3(0, -springTop, 0)
            pivot.addChild(body)
            let postHeight = -Self.dummySackBottomM - springTop
            if postHeight > 0.05 {
                let post = Self.post(height: postHeight, color: Self.wood)
                post.position = SIMD3(0, postHeight / 2, 0)
                pivot.addChild(post)
            }
            root.addChild(pivot)
            return (root, pivot, Self.dummyHalfWidthM)
        }
    }

    // MARK: Falling (docs/AIM_AND_VISUALS.md §8)

    private static func orientation(_ pose: FallPose) -> simd_quatf {
        // Back: the top away from the shooter (-Z); side: the top toward the shooter's right (+X).
        let back = simd_quatf(angle: -pose.backRad, axis: SIMD3(1, 0, 0))
        let side = simd_quatf(angle: -pose.sideRad, axis: SIMD3(0, 0, 1))
        return side * back
    }

    /// The target `id` was hit at `point` (local AR frame): it falls the way the hit pushes it.
    func knockDown(id: UInt8, at point: Vec3) {
        guard var live = animated[id], let root = entities[id] else { return }
        let local = root.convert(position: CoreBridging.simd(point), from: nil)
        let x = live.halfWidth > 0 ? local.x / live.halfWidth : 0
        live.clip = FallAnimation.pick(hitX: x, knocksDown: true)
        live.startSec = CACurrentMediaTime()
        live.from = .upright
        animated[id] = live
    }

    private func tick() {
        guard !animated.isEmpty else { return }
        let now = CACurrentMediaTime()
        for (id, live) in animated {
            let pose = FallAnimation.pose(live.clip, at: now - live.startSec, from: live.from)
            live.pivot.orientation = Self.orientation(pose)
            if let removeAt = live.removeAtSec, now >= removeAt {
                entities[id]?.removeFromParent()
                entities[id] = nil
                animated[id] = nil
            }
        }
    }

    func spawn(_ target: RangeTarget, floorY: Float) {
        guard let anchor else { return }
        if let built = buildModel(target, floorY: floorY) {
            let n = target.disc.normal
            built.root.position = CoreBridging.simd(target.disc.centre)
            built.root.orientation = simd_quatf(angle: atan2(n.x, n.z), axis: SIMD3(0, 1, 0))
            // It rises from the ground.
            let lying = FallPose(backRad: FallAnimation.downRad)
            built.pivot.orientation = Self.orientation(lying)
            anchor.addChild(built.root)
            entities[target.id] = built.root
            animated[target.id] = Animated(
                pivot: built.pivot, halfWidth: built.halfWidth, clip: .rise, startSec: CACurrentMediaTime(),
                from: lying, removeAtSec: nil)
            return
        }
        let r = target.disc.radius
        let root = Entity()
        // Rings, back to front, 2 mm apart so they never flicker into each other.
        let layers: [(Float, UIColor)] = [(1.06, Self.rim), (1.0, Self.outer), (0.60, Self.middle), (0.28, Self.bull)]
        for (index, layer) in layers.enumerated() {
            let size = 2 * r * layer.0
            let disc = ModelEntity(
                mesh: .generatePlane(width: size, height: size, cornerRadius: size / 2),
                materials: [UnlitMaterial(color: layer.1)])
            disc.position = SIMD3(0, 0, Float(index) * 0.002)
            root.addChild(disc)
        }
        // A thin post down to the floor.
        let postHeight = target.disc.centre.y - floorY - r
        if postHeight > 0.05 {
            let post = ModelEntity(
                mesh: .generatePlane(width: 0.04, height: postHeight),
                materials: [UnlitMaterial(color: Self.rim)])
            post.position = SIMD3(0, -(r + postHeight / 2), -0.002)
            root.addChild(post)
        }

        let n = target.disc.normal
        let rotation = simd_quatf(angle: atan2(n.x, n.z), axis: SIMD3(0, 1, 0))
        root.position = CoreBridging.simd(target.disc.centre)
        root.orientation = rotation
        root.scale = SIMD3(repeating: 0.01)
        anchor.addChild(root)
        root.move(
            to: Transform(scale: .one, rotation: rotation, translation: root.position),
            relativeTo: anchor, duration: 0.15, timingFunction: .easeOut)
        entities[target.id] = root
    }

    func remove(id: UInt8, animated isAnimated: Bool) {
        if var live = animated[id] {
            // A knocked-down model lies there until its fall is over, then goes; one that was
            // not hit (the round ended, or it timed out) tips back and goes.
            let now = CACurrentMediaTime()
            if live.clip == .rise {
                live.clip = .fallBack
                live.startSec = now
                live.from = .upright
            }
            let end = live.startSec + FallAnimation.duration(live.clip)
            live.removeAtSec = isAnimated ? max(now, end) + 0.4 : now
            animated[id] = live
            if !isAnimated { tick() }
            return
        }
        let animated = isAnimated
        guard let entity = entities.removeValue(forKey: id) else { return }
        guard animated, let anchor else {
            entity.removeFromParent()
            return
        }
        entity.move(
            to: Transform(scale: SIMD3(repeating: 0.01), rotation: entity.orientation, translation: entity.position),
            relativeTo: anchor, duration: 0.12, timingFunction: .easeIn)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            entity.removeFromParent()
        }
    }

    func clear() {
        for entity in entities.values { entity.removeFromParent() }
        entities.removeAll()
        animated.removeAll()
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
