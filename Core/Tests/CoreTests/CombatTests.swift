import Testing
@testable import Core

@Suite struct HealthTests {
    /// PLAN.md §1A.3: a full-health player dies to the 14th gun hit.
    @Test func fourteenGunHitsFromFullHealth() {
        var health = Health()
        var dealt: [Int] = []
        while !health.isDead {
            dealt.append(health.takeHit(base: 10))
        }
        #expect(dealt == [10, 10, 9, 9, 8, 8, 7, 7, 7, 6, 6, 6, 5, 5])
        #expect(health.hp == 0)
    }

    @Test func exactHalvesRoundUp() {
        // 10 * 0.95 = 9.5 -> 10.
        #expect(Health.damage(base: 10, hpBefore: 90) == 10)
        // 10 * 0.625 = 6.25 -> 6.
        #expect(Health.damage(base: 10, hpBefore: 25) == 6)
    }

    @Test func damageIsAtLeastOne() {
        #expect(Health.damage(base: 0.1, hpBefore: 100) == 1)
    }

    @Test func deadTakesNoDamageAndRestoreRefills() {
        var health = Health()
        while !health.isDead { health.takeHit(base: 50) }
        let after = health.takeHit(base: 10)
        #expect(after == 0)
        health.restore()
        #expect(health.hp == 100)
    }

    @Test func bowHitAtFullPower() {
        // §1A.3: BOW_BASE_DAMAGE 50 + 50 * 1.0 at full health.
        #expect(Health.damage(base: 100, hpBefore: 100) == 100)
    }
}

@Suite struct HitEffectsTests {
    @Test func lowHealthVignette() {
        #expect(HitEffects.lowHealthOpacity(hp: 100) == 0)
        #expect(abs(HitEffects.lowHealthOpacity(hp: 50) - 0.15) < 1e-12)
        #expect(abs(HitEffects.lowHealthOpacity(hp: 0) - 0.6) < 1e-12)
        #expect(HitEffects.lowHealthOpacity(hp: -5) == HitEffects.lowHealthOpacity(hp: 0))
    }

    @Test func hitPulseGrowsAsHealthFalls() {
        #expect(abs(HitEffects.hitPulsePeak(hpAfter: 100) - 0.35) < 1e-12)
        #expect(abs(HitEffects.hitPulsePeak(hpAfter: 0) - 0.60) < 1e-12)
    }

    @Test func hapticIntensity() {
        #expect(abs(HitEffects.hitHapticIntensity(hpAfter: 100) - 0.6) < 1e-12)
        #expect(abs(HitEffects.hitHapticIntensity(hpAfter: 50) - 0.8) < 1e-12)
        #expect(abs(HitEffects.hitHapticIntensity(hpAfter: 0) - 1.0) < 1e-12)
    }
}
