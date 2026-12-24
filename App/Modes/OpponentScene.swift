import Core
import RealityKit
import SwiftUI
import UIKit

/// The opponent as the duel draws it: the bot's figure or the mark above a person's phone.
/// All positions are in this phone's AR frame.
@MainActor
protocol OpponentScene: AnyObject {
    /// `eye`: where this phone is.
    func update(pose: Pose, life: LifeState, aiming: Bool, eye: Vec3, nowSec: Double)
    /// Its place is unknown.
    func hide()
    /// It is hit.
    func flash()
    func tracer(from: Vec3, to: Vec3, speedMs: Float)
    /// Takes it out of the AR scene for good.
    func clear()
}

/// A streak along a shot (PLAN.md §1B.3), slowed down so that it can be seen: at least 90 ms.
@MainActor
enum Tracer {
    static func fire(in anchor: Entity, from: SIMD3<Float>, to end: SIMD3<Float>, speedMs: Float, color: UIColor) {
        let path = end - from
        let range = simd_length(path)
        guard range > 0.5 else { return }
        let direction = path / range
        let length = min(1.0, range)
        let streak = ModelEntity(
            mesh: .generateBox(size: SIMD3(0.014, 0.014, length)), materials: [UnlitMaterial(color: color)])
        streak.position = from + direction * length / 2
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

/// A disc in the player's colour, 0.12 m across and 0.30 m above their phone, that always faces
/// this phone (PLAN.md §1B.8).
@MainActor
final class PersonScene: OpponentScene {
    private static let radiusM: Float = 0.06
    private static let aboveM: Float = 0.30

    private let anchor = AnchorEntity(world: .zero)
    private let root = Entity()
    private let disc: ModelEntity
    private let color: UIColor
    private var isGrey = false
    private var flashTask: Task<Void, Never>?

    init(in view: ARView, color: UIColor) {
        self.color = color
        func circle(_ radius: Float, _ color: UIColor) -> ModelEntity {
            ModelEntity(
                mesh: .generatePlane(width: radius * 2, height: radius * 2, cornerRadius: radius),
                materials: [UnlitMaterial(color: color)])
        }
        let rim = circle(Self.radiusM * 1.15, UIColor(hex: 0x1A0F14))
        disc = circle(Self.radiusM, color)
        disc.position = SIMD3(0, 0, 0.002)
        root.addChild(rim)
        root.addChild(disc)
        root.isEnabled = false
        anchor.addChild(root)
        view.scene.addAnchor(anchor)
    }

    /// | Life state | Drawn |
    /// |---|---|
    /// | alive | in colour |
    /// | protected | in colour, blinking at 5 Hz |
    /// | untracked | grey |
    /// | anything else | not at all |
    func update(pose: Pose, life: LifeState, aiming: Bool, eye: Vec3, nowSec: Double) {
        let position = pose.position + Vec3(0, Self.aboveM, 0)
        let toEye = (eye - position).normalized
        root.position = CoreBridging.simd(position)
        root.orientation = simd_quatf(angle: atan2(toEye.x, toEye.z), axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: -asin(max(-1, min(1, toEye.y))), axis: SIMD3(1, 0, 0))
        switch life {
        case .alive, .untracked: root.isEnabled = true
        case .protected: root.isEnabled = Int(nowSec * 10) % 2 == 0
        default: root.isEnabled = false
        }
        if (life == .untracked) != isGrey {
            isGrey = life == .untracked
            paint(isGrey ? .gray : color)
        }
    }

    private func paint(_ color: UIColor) {
        disc.model?.materials = [UnlitMaterial(color: color)]
    }

    func hide() { root.isEnabled = false }

    func flash() {
        paint(UIColor(hex: 0xFFF1D6))
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 70_000_000)
            guard !Task.isCancelled, let self else { return }
            self.paint(self.isGrey ? .gray : self.color)
        }
    }

    func tracer(from: Vec3, to: Vec3, speedMs: Float) {
        Tracer.fire(in: anchor, from: CoreBridging.simd(from), to: CoreBridging.simd(to), speedMs: speedMs, color: color)
    }

    func clear() {
        flashTask?.cancel()
        anchor.removeFromParent()
    }
}
