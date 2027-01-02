import ARKit
import Core
import RealityKit
import SwiftUI

/// Runs a Practice Range round on the device (PLAN.md §13.1): places `Core.PracticeRange`
/// targets in the AR scene, turns each shot's screen point into a ray through the camera,
/// scores it, and ends the round after 60 s.
@MainActor
final class PracticeRangeMode: ObservableObject {
    @Published private(set) var active = false
    /// True until the round clock starts (with no count, the first shot starts it).
    @Published private(set) var waiting = true
    @Published private(set) var secondsLeft = 60
    @Published private(set) var score = 0
    @Published private(set) var shots = 0
    @Published private(set) var hits = 0
    @Published private(set) var bulls = 0
    @Published private(set) var streak = 0
    @Published private(set) var bestStreak = 0
    /// Running number of target hits; a change draws the hit marker and points.
    @Published private(set) var hitCount = 0
    @Published private(set) var lastHitPoints = 0
    @Published private(set) var lastHitWasBull = false
    @Published private(set) var bestScore: Int
    @Published private(set) var lastRoundWasBest = false

    /// Called when a round's time runs out.
    var onRoundOver: (() -> Void)?

    private static let bestKey = "practiceBest"
    private let holder: ARViewHolder
    private let audio: AudioPlayer
    private let tuning: @MainActor () -> Tuning
    private let scene = RangeScene()
    private var range: PracticeRange?
    private var floorY: Float = 0
    private var ticker: Task<Void, Never>?
    private var beginTask: Task<Void, Never>?

    init(holder: ARViewHolder, audio: AudioPlayer, tuning: @escaping @MainActor () -> Tuning) {
        self.holder = holder
        self.audio = audio
        self.tuning = tuning
        bestScore = UserDefaults.standard.integer(forKey: Self.bestKey)
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Places three new targets around the way the camera faces now. The clock waits for
    /// `startClock()` (after a count) or the first shot (no count).
    func beginRound() {
        endRound()
        beginTask = Task { [weak self] in
            // The camera may still be delivering its first frames.
            for _ in 0..<30 {
                guard let self, !Task.isCancelled else { return }
                if self.tryBegin() { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            Log.message("range_begin_failed", "no camera frame")
        }
    }

    private func tryBegin() -> Bool {
        guard let view = holder.view, let frame = view.session.currentFrame else { return false }
        let pose = CoreBridging.pose(frame.camera.transform)
        let config = RangeConfig(tuning: tuning())
        let round = PracticeRange(
            config: config, origin: pose.position, forwardYaw: pose.forward.yaw,
            seed: UInt64.random(in: 1...UInt64.max))
        floorY = pose.position.y - config.eyeHeightM
        scene.attach(to: view)
        scene.clear()
        range = round
        apply(round.initialEvents)
        active = true
        lastRoundWasBest = false
        publish()
        startTicker()
        Log.event("range_round_placed", ["yaw": Double(pose.forward.yaw)])
        return true
    }

    func startClock() {
        guard var round = range else { return }
        round.startClock(at: now)
        range = round
        publish()
    }

    func pause() {
        guard var round = range else { return }
        round.pause(at: now)
        range = round
    }

    func resume() {
        guard var round = range else { return }
        round.resume(at: now)
        range = round
        publish()
    }

    /// Leaves the range: removes the targets and forgets the round.
    func endRound() {
        beginTask?.cancel()
        beginTask = nil
        ticker?.cancel()
        ticker = nil
        scene.clear()
        range = nil
        active = false
    }

    /// A shot left at `aim` (viewport units, origin bottom-left). `roomRay` is the
    /// room-space shot ray of PLAN.md §1B.2 (the lookback sample's own camera pose) when
    /// `Tuning.aimRoomSpace` is on; otherwise the ray goes through `aim` with the current
    /// camera pose.
    /// The standing targets, for the crosshair's landing point (docs/AIM_AND_VISUALS.md §2.4).
    var liveDiscs: [TargetDisc] {
        range?.targets.map(\.disc) ?? []
    }

    func handleShot(aim: Vec2, ray roomRay: Ray? = nil) {
        guard var round = range, let view = holder.view else { return }
        let ray: Ray
        if let roomRay {
            ray = roomRay
        } else {
            guard let screenRay = view.ray(throughViewport: aim) else { return }
            ray = screenRay
        }
        let (outcome, events) = round.shoot(ray: ray, at: now)
        range = round
        // docs/AIM_AND_VISUALS.md §8: the hit target falls the way the shot pushes it.
        if outcome.counted, outcome.points > 0, outcome.result.kind == .rangeTarget {
            scene.knockDown(id: outcome.result.targetId, at: outcome.result.impact)
        }
        apply(events)
        guard outcome.counted else { return }

        if outcome.points > 0 {
            lastHitPoints = outcome.points
            lastHitWasBull = outcome.ring == .bull
            hitCount += 1
            if lastHitWasBull {
                audio.play(.bull)
            } else {
                // One semitone higher per consecutive hit (docs/FEEL.md §3.2).
                audio.play(.hitWood, semitones: max(0, round.streak - 1))
            }
        } else if outcome.result.kind == .none {
            audio.play(.ricochet)
        }
        Log.event("range_shot", [
            "points": Double(outcome.points), "range": Double(outcome.result.rangeM),
            "offset": Double(outcome.result.offsetFraction), "kind": Double(outcome.result.kind.rawValue),
        ])
        publish()
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, var round = self.range else { return }
                let events = round.tick(at: self.now)
                self.range = round
                self.apply(events)
                self.publish()
                if events.contains(.roundOver) {
                    self.finishRound()
                    return
                }
            }
        }
    }

    private func finishRound() {
        ticker = nil
        lastRoundWasBest = score > bestScore
        if lastRoundWasBest {
            bestScore = score
            UserDefaults.standard.set(score, forKey: Self.bestKey)
        }
        Log.event("range_round_over", [
            "score": Double(score), "shots": Double(shots), "hits": Double(hits), "bulls": Double(bulls),
        ])
        onRoundOver?()
    }

    private func apply(_ events: [RangeEvent]) {
        for event in events {
            switch event {
            case .spawned(let target): scene.spawn(target, floorY: floorY)
            case .removed(let id): scene.remove(id: id, animated: true)
            case .roundOver: break
            }
        }
    }

    private func publish() {
        guard let round = range else { return }
        waiting = round.phase == .waiting
        secondsLeft = Int(round.timeLeft(at: now).rounded(.up))
        score = round.score
        shots = round.shots
        hits = round.hits
        bulls = round.bulls
        streak = round.streak
        bestStreak = round.bestStreak
    }
}
