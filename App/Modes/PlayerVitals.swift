import Core
import SwiftUI

/// The local player's health and the hit-taken effects (docs/GUI.md §5.1). In a duel the host
/// decides the health; in the Practice Range hits come only from the HIT ME debug button.
@MainActor
final class PlayerVitals: ObservableObject {
    @Published private(set) var hp: Int
    /// Running number of hits taken; a change starts the hit pulse.
    @Published private(set) var hitCount = 0
    /// Peak opacity of the latest hit pulse.
    @Published private(set) var lastPulsePeak = 0.0

    let maxHp: Int
    private var health: Health
    private let audio: AudioPlayer
    private let haptics: HapticsPlayer
    private let tuning: @MainActor () -> Tuning
    private var restoreTask: Task<Void, Never>?

    init(audio: AudioPlayer, haptics: HapticsPlayer, tuning: @escaping @MainActor () -> Tuning) {
        self.audio = audio
        self.haptics = haptics
        self.tuning = tuning
        let maxHp = Int(tuning().maxHp)
        self.maxHp = max(1, maxHp)
        health = Health(maxHp: self.maxHp)
        hp = health.hp
    }

    var lowHealthOpacity: Double {
        HitEffects.lowHealthOpacity(hp: hp, maxHp: maxHp, maxOpacity: tuning().fxLowHealthMax)
    }

    /// One gun hit with the §1A.3 resistance. In the Practice Range HP returns to full one
    /// second after reaching 0, standing in for respawn.
    func takeGunHit() {
        let t = tuning()
        let before = health.hp
        let dealt = health.takeHit(base: t.gunBaseDamage, resistFloor: t.resistFloor)
        guard dealt > 0 else { return }
        hp = health.hp
        showHit(damage: dealt, before: before)

        if health.isDead {
            Log.event("died")
            restoreTask?.cancel()
            restoreTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self?.restore()
            }
        }
    }

    /// A hit the host has already counted (PLAN.md §1A.3). Coming back is the host's too.
    func takeHit(damage: Int, hpAfter: Int) {
        let before = hp
        hp = min(hp, max(0, hpAfter))
        showHit(damage: damage, before: before)
    }

    /// The host's word on the health, without an effect: after coming back into a match.
    func show(hp newHp: Int) {
        if hp != newHp { hp = newHp }
    }

    private func showHit(damage: Int, before: Int) {
        let t = tuning()
        lastPulsePeak = HitEffects.hitPulsePeak(
            hpAfter: hp, maxHp: maxHp, base: t.fxHitPulseBase, lowBoost: t.fxHitPulseLowBoost)
        hitCount += 1
        audio.play(.hurt)
        haptics.hitTaken(intensity: HitEffects.hitHapticIntensity(hpAfter: hp, maxHp: maxHp))
        Log.event("hit_taken", [
            "damage": Double(damage), "hpBefore": Double(before), "hp": Double(hp),
            "pulse": lastPulsePeak, "vignette": lowHealthOpacity,
        ])
    }

    func restore() {
        restoreTask?.cancel()
        restoreTask = nil
        health.restore()
        hp = health.hp
    }
}
