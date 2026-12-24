import ARKit
import Core
import RealityKit
import UIKit

/// The bot as a flat-shaded cartoon outlaw (docs/GUI.md §5.3). Its head is exactly the hit
/// sphere of PLAN.md §8, so what looks like a hit is one. Only primitive shapes and unlit
/// colours; it falls over when beaten and is never bloody.
///
/// The figure stands with its feet at the origin of `root` and faces -Z, like a camera (§5).
@MainActor
final class DuelScene {
    private var anchor: AnchorEntity?
    private var root = Entity()
    /// Everything that falls over, turning about the feet.
    private var figure = Entity()
    private var arm = Entity()
    private var spark = Entity()
    private var head: ModelEntity?
    private var floorY: Float = 0
    private var phoneHeight: Float = 1.4
    private var isArmUp = false
    private var shownLife: LifeState?
    private var flashTask: Task<Void, Never>?

    private static let night = UIColor(hex: 0x1A0F14)
    private static let plum = UIColor(hex: 0x5B1E3A)
    private static let ember = UIColor(hex: 0xE2572B)
    private static let sun = UIColor(hex: 0xF6B642)
    private static let cream = UIColor(hex: 0xFFF1D6)
    private static let skin = UIColor(hex: 0xC9A77C)

    private static let armDown = simd_quatf(angle: -.pi / 2 * 0.9, axis: SIMD3(1, 0, 0))
    private static let armUp = simd_quatf(angle: 0, axis: SIMD3(1, 0, 0))
    private static let upright = simd_quatf(angle: 0, axis: SIMD3(1, 0, 0))
    /// On its back.
    private static let fallen = simd_quatf(angle: .pi / 2 * 0.95, axis: SIMD3(1, 0, 0))

    /// `phone`: where the phone is now, `eyeHeightM` above the floor.
    func attach(to view: ARView, phone: Vec3, eyeHeightM: Float, headBackM: Float, headRadiusM: Float) {
        clear()
        floorY = phone.y - eyeHeightM
        phoneHeight = eyeHeightM
        let anchor = AnchorEntity(world: .zero)
        view.scene.addAnchor(anchor)
        self.anchor = anchor
        build(headBackM: headBackM, headRadius: headRadiusM)
        root.isEnabled = false          // until its first pose
        anchor.addChild(root)
    }

    func clear() {
        flashTask?.cancel()
        flashTask = nil
        anchor?.removeFromParent()
        anchor = nil
        shownLife = nil
        isArmUp = false
        head = nil
    }

    // MARK: Building

    private static func box(_ size: SIMD3<Float>, _ corner: Float, _ color: UIColor, at position: SIMD3<Float>) -> ModelEntity {
        let entity = ModelEntity(mesh: .generateBox(size: size, cornerRadius: corner), materials: [UnlitMaterial(color: color)])
        entity.position = position
        return entity
    }

    private static func ball(_ radius: Float, _ color: UIColor, at position: SIMD3<Float>) -> ModelEntity {
        let entity = ModelEntity(mesh: .generateSphere(radius: radius), materials: [UnlitMaterial(color: color)])
        entity.position = position
        return entity
    }

    private func build(headBackM back: Float, headRadius r: Float) {
        root = Entity()
        figure = Entity()
        arm = Entity()
        root.addChild(figure)
        let h = phoneHeight             // the phone's height, and so the head's (§8)

        let head = Self.ball(r, Self.skin, at: SIMD3(0, h, back))
        figure.addChild(head)
        self.head = head
        for x in [Float(-0.08), 0.08] {
            figure.addChild(Self.ball(0.03, Self.night, at: SIMD3(x, h + 0.04, back - r * 0.95)))
        }
        // Bandana over the lower face.
        figure.addChild(Self.box(SIMD3(r * 1.5, r * 0.62, r * 1.3), 0.06, Self.ember, at: SIMD3(0, h - r * 0.45, back - r * 0.42)))
        // Hat: a round brim, seen from above and below, and a crown.
        for turn in [Float(0), .pi] {
            let brim = ModelEntity(
                mesh: .generatePlane(width: r * 2.9, depth: r * 2.9, cornerRadius: r * 1.45),
                materials: [UnlitMaterial(color: Self.night)])
            brim.position = SIMD3(0, h + r * 0.62, back)
            brim.orientation = simd_quatf(angle: turn, axis: SIMD3(1, 0, 0))
            figure.addChild(brim)
        }
        figure.addChild(Self.box(SIMD3(r * 1.35, r * 0.85, r * 1.35), 0.07, Self.night, at: SIMD3(0, h + r * 1.02, back)))
        figure.addChild(Self.box(SIMD3(r * 1.38, r * 0.16, r * 1.38), 0.02, Self.sun, at: SIMD3(0, h + r * 0.70, back)))

        // Poncho, legs.
        let bodyTop = h - r * 0.9
        let hip: Float = 0.62
        figure.addChild(Self.box(SIMD3(0.46, bodyTop - hip, 0.26), 0.10, Self.plum, at: SIMD3(0, (bodyTop + hip) / 2, back)))
        figure.addChild(Self.box(SIMD3(0.47, 0.07, 0.27), 0.02, Self.sun, at: SIMD3(0, hip + 0.10, back)))
        for x in [Float(-0.11), 0.11] {
            figure.addChild(Self.box(SIMD3(0.15, hip + 0.04, 0.17), 0.04, Self.night, at: SIMD3(x, hip / 2, back)))
        }

        // The gun arm turns at the shoulder: down along the body, or straight at the player.
        arm.position = SIMD3(0.27, bodyTop - 0.10, back)
        arm.orientation = Self.armDown
        arm.addChild(Self.box(SIMD3(0.10, 0.10, 0.42), 0.04, Self.plum, at: SIMD3(0, 0, -0.20)))
        arm.addChild(Self.box(SIMD3(0.08, 0.08, 0.12), 0.03, Self.skin, at: SIMD3(0, 0, -0.45)))
        arm.addChild(Self.box(SIMD3(0.03, 0.03, 0.13), 0.01, Self.skin, at: SIMD3(0, 0.02, -0.56)))
        // Glows while the arm is up: the time to step aside.
        let spark = Self.ball(0.035, Self.sun, at: SIMD3(0, 0.02, -0.64))
        spark.isEnabled = false
        arm.addChild(spark)
        self.spark = spark
        figure.addChild(arm)
    }

    // MARK: Every frame

    /// | Life state | Drawn |
    /// |---|---|
    /// | alive | standing |
    /// | protected | standing, blinking at 5 Hz |
    /// | deadKillcam | falls on its back in 350 ms |
    /// | anything else | not at all |
    func update(pose: Pose, life: LifeState, aiming: Bool, nowSec: Double) {
        root.position = SIMD3(pose.position.x, floorY, pose.position.z)
        root.orientation = simd_quatf(angle: pose.forward.yaw, axis: SIMD3(0, 1, 0))

        if life != shownLife {
            let wasDown = shownLife == .deadKillcam || shownLife == .respawning
            shownLife = life
            switch life {
            case .deadKillcam:
                figure.move(
                    to: Transform(rotation: Self.fallen), relativeTo: root, duration: 0.35, timingFunction: .easeIn)
            case .alive, .protected:
                figure.stopAllAnimations()
                figure.transform = Transform(rotation: Self.upright)
                if wasDown { popUp() }
            default:
                break
            }
        }
        switch life {
        case .alive, .deadKillcam: root.isEnabled = true
        case .protected: root.isEnabled = Int(nowSec * 10) % 2 == 0
        default: root.isEnabled = false
        }

        if aiming != isArmUp {
            isArmUp = aiming
            spark.isEnabled = aiming
            arm.move(
                to: Transform(rotation: aiming ? Self.armUp : Self.armDown, translation: arm.position),
                relativeTo: figure, duration: aiming ? 0.12 : 0.20, timingFunction: .easeOut)
        }
    }

    private func popUp() {
        figure.scale = SIMD3(repeating: 0.6)
        figure.move(to: Transform(rotation: Self.upright), relativeTo: root, duration: 0.18, timingFunction: .easeOut)
    }

    /// The head turns cream for 70 ms on a hit.
    func flash() {
        guard let head else { return }
        head.model?.materials = [UnlitMaterial(color: Self.cream)]
        flashTask?.cancel()
        flashTask = Task { [weak head] in
            try? await Task.sleep(nanoseconds: 70_000_000)
            guard !Task.isCancelled else { return }
            head?.model?.materials = [UnlitMaterial(color: Self.skin)]
        }
    }

    /// A streak from the bot's finger to where its shot ended (PLAN.md §1B.3), slowed down so
    /// that it can be seen: at least 90 ms.
    func tracer(to end: Vec3, speedMs: Float) {
        guard let anchor, root.isEnabled else { return }
        let from = spark.position(relativeTo: nil)
        let path = CoreBridging.simd(end) - from
        let range = simd_length(path)
        guard range > 0.5 else { return }
        let direction = path / range
        let length = min(1.0, range)
        let streak = Self.box(SIMD3(0.014, 0.014, length), 0, Self.sun, at: from + direction * length / 2)
        // The box is the same both ways round; from the nearer end, since the turn between
        // two opposite directions is undefined.
        streak.orientation = simd_quatf(from: SIMD3(0, 0, direction.z < 0 ? -1 : 1), to: direction)
        anchor.addChild(streak)
        // Past the player is far enough.
        let shown = min(range, 8)
        let duration = max(0.09, Double(shown / max(1, speedMs)))
        streak.move(
            to: Transform(rotation: streak.orientation, translation: from + direction * max(length / 2, shown - length / 2)),
            relativeTo: anchor, duration: duration, timingFunction: .linear)
        Task { [weak streak] in
            try? await Task.sleep(nanoseconds: UInt64((duration + 0.02) * 1_000_000_000))
            streak?.removeFromParent()
        }
    }
}
