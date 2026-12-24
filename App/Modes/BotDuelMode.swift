import ARKit
import Core
import RealityKit
import SwiftUI

/// Runs a duel against the bot on the device (PLAN.md §1B.4). `Core.BotDuel` has the rules,
/// the network and the bot; this passes the phone's pose and shots in, draws what comes out
/// and plays the sounds. The shared frame is this phone's AR frame.
@MainActor
final class BotDuelMode: NSObject, ObservableObject {
    enum Side { case left, right }

    /// True until the first shot of a standoff, or until the count is over.
    @Published private(set) var waiting = true
    @Published private(set) var secondsLeft = 180
    @Published private(set) var myKills = 0
    @Published private(set) var botKills = 0
    @Published private(set) var botHp = 100
    /// The bot is out of the picture on this side.
    @Published private(set) var turnSide: Side?
    /// Tracking is lost, so this player is out until it is back.
    @Published private(set) var isUntracked = false
    @Published private(set) var respawnIn = 0
    // Running numbers; a change draws the hit marker or the stamp. Never set back.
    @Published private(set) var hitCount = 0
    @Published private(set) var killCount = 0
    // For the results screen.
    @Published private(set) var won = false
    @Published private(set) var isDraw = false
    @Published private(set) var shots = 0
    @Published private(set) var hits = 0
    @Published private(set) var level = 1

    /// The screen, or nil while one is changing to another.
    var currentScreen: () -> Screen? = { nil }
    var onFlowEvent: ((FlowEvent) -> Void)?

    private static let skillKey = "botSkill"
    /// Half of what the portrait picture shows, less a margin (T).
    private static let inViewRad: Float = 16 * .pi / 180

    private let holder: ARViewHolder
    private let audio: AudioPlayer
    private let gun: FingerGunModel
    private let vitals: PlayerVitals
    private let tuning: @MainActor () -> Tuning
    private let scene = DuelScene()
    private var duel: BotDuel?
    private var link: CADisplayLink?
    private var wantsCount: Bool?
    private var lastPose: Pose?
    private var botWasAiming = false

    init(holder: ARViewHolder, audio: AudioPlayer, gun: FingerGunModel, vitals: PlayerVitals, tuning: @escaping @MainActor () -> Tuning) {
        self.holder = holder
        self.audio = audio
        self.gun = gun
        self.vitals = vitals
        self.tuning = tuning
        super.init()
    }

    private var savedSkill: Double? { UserDefaults.standard.object(forKey: Self.skillKey) as? Double }
    /// The level the next duel starts at, 1–10.
    var savedLevel: Int { BotDirector(skill: savedSkill, tuning: tuning()).level }

    // MARK: Rounds

    /// A new duel, with the bot in front of wherever the phone points. Starts with the first
    /// camera frame.
    func begin(useCount: Bool) {
        end()
        wantsCount = useCount
        waiting = true
        vitals.restore()
        gun.refill()
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func pause() { duel?.pause() }
    func resume() { duel?.resume() }

    func end() {
        link?.invalidate()
        link = nil
        duel = nil
        wantsCount = nil
        turnSide = nil
        isUntracked = false
        botWasAiming = false
        scene.clear()
    }

    private func start(_ view: ARView, pose: Pose, useCount: Bool) {
        let t = tuning()
        let duel = BotDuel(
            uptime: SystemTime(), player: pose, useCount: useCount, skill: savedSkill, tuning: t,
            seed: UInt64.random(in: 1...UInt64.max))
        duel.onEvent = { [weak self] event in self?.handle(event) }
        scene.attach(
            to: view, phone: pose.position, eyeHeightM: Float(t.rangeEyeHeightM),
            headBackM: Float(t.headBackOffsetM), headRadiusM: Float(t.hitSphereRadiusM))
        level = duel.director.level
        self.duel = duel
        Log.event("duel_begin", ["skill": duel.director.skill, "count": useCount ? 1 : 0])
    }

    // MARK: Every frame

    @objc private func frame(_ sender: CADisplayLink) {
        guard let view = holder.view, let frame = view.session.currentFrame else { return }
        let pose = CoreBridging.pose(frame.camera.transform)
        lastPose = pose
        if duel == nil, let wantsCount { start(view, pose: pose, useCount: wantsCount) }
        guard let duel, !duel.time.isPaused else { return }

        duel.tick(pose: pose, tracking: Self.quality(frame.camera.trackingState), isAiming: gun.gunState == .cocked)
        draw(duel)
        publish(duel)
        if let screen = currentScreen(), let event = duel.flowEvent(on: screen) {
            if event == .respawned {
                vitals.restore()
                gun.refill()
            }
            onFlowEvent?(event)
        }
    }

    /// ARKit is `limited` for its first second or two, when its pose is already usable: that
    /// must not take the player out of a duel that has just begun.
    private static func quality(_ state: ARCamera.TrackingState) -> TrackingQuality {
        switch state {
        case .normal, .limited(.initializing): return .normal
        case .limited: return .limited
        case .notAvailable: return .none
        }
    }

    private func draw(_ duel: BotDuel) {
        guard let id = duel.bot.client.playerId, let bot = duel.me.player(id),
              let pose = duel.me.pose(of: id, atSec: duel.time.nowSec)
        else { return }
        let aiming = duel.bot.isAiming
        if aiming, !botWasAiming { audio.play(.cock, semitones: -4, gain: 0.8) }
        botWasAiming = aiming
        scene.update(pose: pose, life: bot.lifeState, aiming: aiming, nowSec: duel.time.nowSec)
    }

    private func publish(_ duel: BotDuel) {
        change(waiting, to: !duel.isRunning && duel.result == nil) { waiting = $0 }
        change(secondsLeft, to: Int(duel.secondsLeft.rounded(.up))) { secondsLeft = $0 }
        change(myKills, to: duel.myKills) { myKills = $0 }
        change(botKills, to: duel.botKills) { botKills = $0 }
        change(shots, to: duel.shots) { shots = $0 }
        change(hits, to: duel.hits) { hits = $0 }
        change(level, to: duel.director.level) { level = $0 }
        change(respawnIn, to: Int(duel.respawnInSec.rounded(.up))) { respawnIn = $0 }
        change(isUntracked, to: duel.me.me?.lifeState == .untracked) { isUntracked = $0 }
        if let id = duel.bot.client.playerId, let bot = duel.me.player(id) { change(botHp, to: Int(bot.hp)) { botHp = $0 } }
        let turn = duel.turnToBotRad ?? 0
        let side: Side? = abs(turn) <= Self.inViewRad ? nil : (turn > 0 ? Side.left : Side.right)
        change(turnSide, to: side) { turnSide = $0 }
        if let result = duel.result {
            change(won, to: result.won) { won = $0 }
            change(isDraw, to: result.isDraw) { isDraw = $0 }
        }
    }

    /// Publishes only real changes: this runs 60 times a second and each one redraws the HUD.
    private func change<Value: Equatable>(_ old: Value, to new: Value, _ apply: (Value) -> Void) {
        if old != new { apply(new) }
    }

    // MARK: Shots

    /// A shot of the player's, aimed at `aimedAtSec` (`ARFrame.timestamp`, seconds of uptime).
    /// The marker and the sound do not wait for the host.
    func handleShot(aim: Vec2, ray roomRay: Ray?, aimedAtSec: Double) {
        guard let duel, let ray = roomRay ?? holder.view?.ray(throughViewport: aim),
              let result = duel.shoot(ray, atUptimeSec: aimedAtSec)
        else { return }
        if result.kind == .player {
            hitCount += 1
            audio.play(.hit)
        } else {
            audio.play(.ricochet)
        }
        Log.event("duel_shot", [
            "hit": result.kind == .player ? 1 : 0, "range": Double(result.rangeM),
            "ageMs": (ProcessInfo.processInfo.systemUptime - aimedAtSec) * 1000,
        ])
    }

    private func handle(_ event: ClientEvent) {
        guard let duel, let myId = duel.me.playerId else { return }
        switch event {
        case .hit(let hit) where hit.targetId == myId:
            vitals.takeHit(damage: Int(hit.damage), hpAfter: Int(hit.targetHpAfter))
        case .hit(let hit):
            scene.flash()
            if hit.killed {
                killCount += 1
                audio.play(.bull)
            }
            Log.event("duel_hit", ["damage": Double(hit.damage), "hp": Double(hit.targetHpAfter)])
        case .shotFx(let fx):
            audio.play(.shot, gain: 0.55)
            scene.tracer(to: fx.end, speedMs: Float(tuning().tracerSpeedMs))
            if let lastPose, !passesThroughHead(fx, lastPose, duel) { audio.play(.ricochet) }
        case .phase(let state):
            Log.event("duel_phase", ["phase": Double(state.phase.rawValue)])
            if state.phase == .end {
                UserDefaults.standard.set(duel.director.skill, forKey: Self.skillKey)
                Log.event("duel_over", [
                    "mine": Double(duel.myKills), "bots": Double(duel.botKills), "skill": duel.director.skill,
                    "shots": Double(duel.shots), "hits": Double(duel.hits),
                ])
            }
        case .life(let life) where life.playerId == myId:
            Log.event("duel_life", ["state": Double(life.state.rawValue)])
        case .life, .joined, .rejected, .closed:
            break
        }
    }

    private func passesThroughHead(_ fx: ShotFxMsg, _ pose: Pose, _ duel: BotDuel) -> Bool {
        let config = duel.me.config
        return HitMath.raySphere(
            Ray(origin: fx.origin, direction: fx.end - fx.origin), centre: config.headCentre(pose),
            radius: config.hitSphereRadiusM, minT: 0, maxT: config.shotLimits.maxRangeM) != nil
    }
}
