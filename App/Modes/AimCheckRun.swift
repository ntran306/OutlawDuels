import ARKit
import Core
import RealityKit
import SwiftUI

/// AIM CHECK (docs/AIM_AND_VISUALS.md §2.7): five gold balls 3 m away, two shots at each with
/// the crosshair hidden; the steady difference between where the shots went and where the
/// balls were becomes the player's aim correction.
@MainActor
final class AimCheckRun: ObservableObject {
    /// Shots taken and needed while running; nil otherwise.
    @Published private(set) var progress: (done: Int, of: Int)?
    /// The result just found (shown briefly), or nil.
    @Published private(set) var finished: AimCalibration?
    @Published private(set) var failed = false

    private let holder: ARViewHolder
    private let gun: FingerGunModel
    private var check: AimCheck?
    private var anchor: AnchorEntity?
    private var ball: ModelEntity?

    init(holder: ARViewHolder, gun: FingerGunModel) {
        self.holder = holder
        self.gun = gun
    }

    var isRunning: Bool { check != nil }

    func start() {
        guard let view = holder.view, let frame = view.session.currentFrame else { return }
        let pose = CoreBridging.pose(frame.camera.transform)
        check = AimCheck(eye: pose.position, cameraForward: pose.forward)
        finished = nil
        failed = false
        gun.aimCheckActive = true
        let anchor = AnchorEntity(world: .zero)
        view.scene.addAnchor(anchor)
        let ball = ModelEntity(
            mesh: .generateSphere(radius: 0.08), materials: [UnlitMaterial(color: UIColor(hex: 0xF6B642))])
        anchor.addChild(ball)
        self.anchor = anchor
        self.ball = ball
        Log.event("aim_check_start")
        update()
    }

    func cancel() {
        check = nil
        progress = nil
        gun.aimCheckActive = false
        anchor?.removeFromParent()
        anchor = nil
        ball = nil
    }

    /// A shot during the check: `ray` is the uncorrected shot ray (local frame).
    func shot(ray: Ray?, aim: Vec2) {
        guard var running = check, let view = holder.view else { return }
        guard let shotRay = ray ?? view.ray(throughViewport: aim),
              let frame = view.session.currentFrame
        else { return }
        let yaw = CoreBridging.pose(frame.camera.transform).forward.yaw
        running.record(shot: shotRay, cameraYawRad: yaw)
        check = running
        if running.isDone {
            let result = running.result
            cancel()
            if let result {
                gun.setAimCalibration(result)
                finished = result
                Log.event("aim_check_done", [
                    "yawDeg": Double(result.yawOffsetRad) * 180 / .pi,
                    "pitchDeg": Double(result.pitchOffsetRad) * 180 / .pi,
                    "gain": Double(result.yawGain),
                ])
            } else {
                failed = true
                Log.event("aim_check_failed")
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.finished = nil
                self?.failed = false
            }
            return
        }
        update()
    }

    private func update() {
        guard let running = check else { return }
        progress = (running.samples.count, running.shotsNeeded)
        if let target = running.currentTarget {
            ball?.position = CoreBridging.simd(target)
        }
    }
}

/// What AIM CHECK shows on the match screen.
struct AimCheckCard: View {
    @ObservedObject var run: AimCheckRun

    var body: some View {
        if let progress = run.progress {
            card(title: "AIM CHECK", detail: "Point at the gold ball and fire. \(progress.done) of \(progress.of).",
                 button: true)
        } else if let result = run.finished {
            card(title: "AIM SET", detail: String(
                format: "Off by %.1f° across and %.1f° up and down; corrected.",
                Double(abs(result.yawOffsetRad)) * 180 / .pi, Double(abs(result.pitchOffsetRad)) * 180 / .pi),
                 button: false)
        } else if run.failed {
            card(title: "TRY AGAIN", detail: "The shots did not spread enough to read.", button: false)
        }
    }

    private func card(title: String, detail: String, button: Bool) -> some View {
        VStack(spacing: 8) {
            Text(title).font(Theme.title).foregroundStyle(Theme.cream)
            Text(detail).font(Theme.body).foregroundStyle(Theme.cream.opacity(0.85)).multilineTextAlignment(.center)
            if button {
                Button("CANCEL") { run.cancel() }
                    .buttonStyle(ThemeButtonStyle(kind: .secondary))
                    .frame(width: 140)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.night.opacity(0.8)))
        .padding(.horizontal, 32)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 110)
    }
}
