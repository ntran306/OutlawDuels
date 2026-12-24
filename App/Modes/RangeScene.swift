import ARKit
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

/// Practice Range targets as RealityKit entities (docs/GUI.md §5.2): flat unlit discs in
/// the theme colours on a thin post, facing the player. No textures, no lighting.
@MainActor
final class RangeScene {
    private weak var view: ARView?
    private var anchor: AnchorEntity?
    private var entities: [UInt8: Entity] = [:]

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
    }

    func spawn(_ target: RangeTarget, floorY: Float) {
        guard let anchor else { return }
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

    func remove(id: UInt8, animated: Bool) {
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
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
