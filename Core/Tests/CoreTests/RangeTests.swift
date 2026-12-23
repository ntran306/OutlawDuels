import Foundation
import Testing
@testable import Core

private let forwardRay = Ray(origin: .zero, direction: Vec3(0, 0, -1))

@Suite struct RayMathTests {
    @Test func quaternionRotation() {
        // 90 degrees about +Y turns -Z (forward) into -X, matching Vec3.rotatedY.
        let half = Float.pi / 4
        let q = Quat(x: 0, y: sin(half), z: 0, w: cos(half))
        let r = q.rotate(Vec3(0, 0, -1))
        let expected = Vec3(0, 0, -1).rotatedY(.pi / 2)
        #expect((r - expected).length < 1e-5)
        #expect(Pose.identity.forward == Vec3(0, 0, -1))
    }

    @Test func rayIsNormalised() {
        #expect(abs(Ray(origin: .zero, direction: Vec3(0, 3, 4)).direction.length - 1) < 1e-6)
    }

    @Test func discFacingTheRay() throws {
        let hit = try #require(HitMath.rayDisc(
            forwardRay, centre: Vec3(0.1, 0, -5), normal: Vec3(0, 0, 1), radius: 0.25, minT: 1, maxT: 30))
        #expect(abs(hit.t - 5) < 1e-5)
        #expect(abs(hit.offset - 0.1) < 1e-5)
    }

    @Test func discMissesAndEdgeCases() {
        #expect(HitMath.rayDisc(forwardRay, centre: Vec3(0.3, 0, -5), normal: Vec3(0, 0, 1), radius: 0.25, minT: 1, maxT: 30) == nil)
        #expect(HitMath.rayDisc(forwardRay, centre: Vec3(0, 0, 5), normal: Vec3(0, 0, 1), radius: 0.25, minT: 1, maxT: 30) == nil)
        #expect(HitMath.rayDisc(forwardRay, centre: Vec3(0, 0, -5), normal: Vec3(1, 0, 0), radius: 0.25, minT: 1, maxT: 30) == nil)
        #expect(HitMath.rayDisc(forwardRay, centre: Vec3(0, 0, -40), normal: Vec3(0, 0, 1), radius: 0.25, minT: 1, maxT: 30) == nil)
    }
}

/// PLAN.md §17 Phase 1: "ray through a sphere, grazing miss, sphere behind the origin,
/// nearest of two spheres, surface only, nothing hit".
@Suite struct ShotResolverTests {
    @Test func rayThroughASphere() {
        let r = resolveShot(ray: forwardRay, spheres: [TargetSphere(id: 4, centre: Vec3(0.1, 0, -5), radius: 0.25)])
        #expect(r.kind == .player)
        #expect(r.targetId == 4)
        #expect(abs(r.rangeM - 5) < 1e-5)
        #expect((r.muzzle - Vec3(0, 0, -0.45)).length < 1e-5)
    }

    @Test func grazingMiss() {
        let r = resolveShot(ray: forwardRay, spheres: [TargetSphere(id: 4, centre: Vec3(0.26, 0, -5), radius: 0.25)])
        #expect(r.kind == .none)
        #expect(r.targetId == 255)
    }

    @Test func sphereBehindTheOrigin() {
        let r = resolveShot(ray: forwardRay, spheres: [TargetSphere(id: 1, centre: Vec3(0, 0, 5), radius: 0.25)])
        #expect(r.kind == .none)
    }

    @Test func nearestOfTwoSpheres() {
        let r = resolveShot(ray: forwardRay, spheres: [
            TargetSphere(id: 1, centre: Vec3(0, 0, -8), radius: 0.25),
            TargetSphere(id: 2, centre: Vec3(0, 0, -3), radius: 0.25),
        ])
        #expect(r.targetId == 2)
    }

    @Test func surfaceOnly() {
        let wall = SurfaceHit(point: Vec3(0, 0, -3), normal: Vec3(0, 0, 1), rangeM: 3)
        let r = resolveShot(ray: forwardRay, surface: wall)
        #expect(r.kind == .surface)
        #expect(r.impact == Vec3(0, 0, -3))
    }

    @Test func nothingHit() {
        let r = resolveShot(ray: forwardRay)
        #expect(r.kind == .none)
        #expect(abs(r.rangeM - 30) < 1e-5)
        #expect((r.impact - Vec3(0, 0, -30)).length < 1e-4)
        #expect(r.impactNormal == .zero)
    }

    @Test func targetInFrontOfASurfaceWins() {
        let wall = SurfaceHit(point: Vec3(0, 0, -6), normal: Vec3(0, 0, 1), rangeM: 6)
        let disc = TargetDisc(id: 7, centre: Vec3(0, 0, -5), normal: Vec3(0, 0, 1), radius: 0.25)
        let r = resolveShot(ray: forwardRay, discs: [disc], surface: wall)
        #expect(r.kind == .rangeTarget)
        #expect(r.targetId == 7)
    }

    @Test func nothingNearerThanTheMinimumRange() {
        // The shooter's own hand sits within 1 m.
        let r = resolveShot(ray: forwardRay, spheres: [TargetSphere(id: 1, centre: Vec3(0, 0, -0.5), radius: 0.25)])
        #expect(r.kind == .none)
    }
}

@Suite struct ScoringTests {
    @Test func ringsMatchFletchFlow() {
        #expect(Scoring.points(Scoring.ring(offsetFraction: 0)) == 10)
        #expect(Scoring.points(Scoring.ring(offsetFraction: 0.28)) == 10)
        #expect(Scoring.points(Scoring.ring(offsetFraction: 0.29)) == 5)
        #expect(Scoring.points(Scoring.ring(offsetFraction: 0.60)) == 5)
        #expect(Scoring.points(Scoring.ring(offsetFraction: 0.61)) == 2)
        #expect(Scoring.points(Scoring.ring(offsetFraction: 1.0)) == 2)
        #expect(Scoring.ring(offsetFraction: 1.01) == nil)
    }
}

@Suite struct PracticeRangeTests {
    private func range(seed: UInt64 = 1) -> PracticeRange {
        PracticeRange(config: RangeConfig(), origin: Vec3(0, 1.4, 0), forwardYaw: 0, seed: seed)
    }

    private func ray(at target: RangeTarget, offset: Vec3 = .zero) -> Ray {
        let origin = Vec3(0, 1.4, 0)
        return Ray(origin: origin, direction: target.disc.centre + offset - origin)
    }

    @Test func threeTargetsAtThePlannedDistancesHeightsAndBearings() {
        let r = range()
        #expect(r.targets.count == 3)
        for (target, distance) in zip(r.targets.sorted { $0.slot < $1.slot }, [Float(3), 5, 8]) {
            let c = target.disc.centre
            let ground = (c.x * c.x + c.z * c.z).squareRoot()
            #expect(abs(ground - distance) < 1e-4)
            // Floor at 1.4 - 1.4 = 0; centres 1.2–1.8 m above it.
            #expect(c.y >= 1.2 - 1e-5 && c.y <= 1.8 + 1e-5)
            #expect(abs(target.bearingRad) <= 40 * .pi / 180 + 1e-5)
            // The disc faces the player.
            #expect(target.disc.normal.dot(Vec3(-c.x, 0, -c.z).normalized) > 0.999)
        }
    }

    @Test func liveTargetsStandApart() {
        for seed in UInt64(1)...50 {
            let r = range(seed: seed)
            for a in r.targets {
                for b in r.targets where a.id != b.id {
                    #expect(abs(PracticeRange.angleDifference(a.bearingRad, b.bearingRad)) >= 12 * .pi / 180 - 1e-4)
                }
            }
        }
    }

    @Test func bullseyeScoresTenAndTheTargetRespawnsAfter800ms() throws {
        var r = range()
        r.startClock(at: 100)
        let target = r.targets[0]
        let (outcome, events) = r.shoot(ray: ray(at: target), at: 101)
        #expect(outcome.ring == .bull)
        #expect(outcome.points == 10)
        #expect(events == [.removed(id: target.id)])
        #expect(r.targets.count == 2)
        #expect(r.score == 10)
        let notYet = r.tick(at: 101.79)
        #expect(notYet.isEmpty)
        let spawned = r.tick(at: 101.81)
        #expect(spawned.count == 1)
        guard case .spawned(let fresh) = spawned[0] else {
            Issue.record("expected a spawn")
            return
        }
        #expect(fresh.slot == target.slot)
        #expect(fresh.id != target.id)
        #expect(r.targets.count == 3)
    }

    @Test func ringsAcrossTheFace() throws {
        var r = range()
        r.startClock(at: 0)
        // A point 0.15 m from the centre (0.6 of the radius) in the disc's own plane.
        let target = try #require(r.targets.first { $0.slot == 0 })
        let side = target.disc.normal.cross(Vec3(0, 1, 0)).normalized
        let (outcome, _) = r.shoot(ray: ray(at: target, offset: side * 0.15), at: 1)
        #expect(outcome.ring == .middle)
        #expect(outcome.points == 5)
    }

    @Test func aMissCountsAShotAndScoresNothing() {
        var r = range()
        r.startClock(at: 0)
        let (outcome, events) = r.shoot(ray: Ray(origin: Vec3(0, 1.4, 0), direction: Vec3(0, 1, 0)), at: 1)
        #expect(outcome.result.kind == .none)
        #expect(outcome.points == 0)
        #expect(events.isEmpty)
        #expect(r.shots == 1)
        #expect(r.hits == 0)
    }

    @Test func aStreakCountsHitsInARowAndAMissEndsIt() {
        var r = range()
        r.startClock(at: 0)
        for i in 1...3 {
            _ = r.shoot(ray: ray(at: r.targets[0]), at: Double(i) * 0.1)
            #expect(r.streak == i)
        }
        _ = r.shoot(ray: Ray(origin: Vec3(0, 1.4, 0), direction: Vec3(0, 1, 0)), at: 1)
        #expect(r.streak == 0)
        #expect(r.bestStreak == 3)
    }

    @Test func withoutACountTheFirstShotStartsTheClockAndCounts() {
        var r = range()
        #expect(r.phase == .waiting)
        #expect(r.timeLeft(at: 50) == 60)
        let (outcome, _) = r.shoot(ray: ray(at: r.targets[0]), at: 50)
        #expect(outcome.startedRound)
        #expect(outcome.counted)
        #expect(r.phase == .running)
        #expect(r.score == 10)
        #expect(abs(r.timeLeft(at: 70) - 40) < 1e-9)
    }

    @Test func roundEndsAfter60sAndIgnoresLaterShots() {
        var r = range()
        r.startClock(at: 10)
        let early = r.tick(at: 69.9)
        #expect(!early.contains(.roundOver))
        let events = r.tick(at: 70.0)
        #expect(events.last == .roundOver)
        #expect(r.phase == .over)
        #expect(r.targets.isEmpty)
        let (late, _) = r.shoot(ray: forwardRay, at: 71)
        #expect(!late.counted)
        #expect(r.shots == 0)
    }

    @Test func pauseStopsTheClock() {
        var r = range()
        r.startClock(at: 0)
        r.pause(at: 10)
        let whilePaused = r.tick(at: 100)
        #expect(whilePaused.isEmpty)
        r.resume(at: 100)
        #expect(abs(r.timeLeft(at: 100) - 50) < 1e-9)
        let (paused, _) = r.shoot(ray: forwardRay, at: 100)
        #expect(paused.counted)
        let before = r.tick(at: 149.9)
        #expect(!before.contains(.roundOver))
        let after = r.tick(at: 150.1)
        #expect(after.contains(.roundOver))
    }

    @Test func sameSeedSameRound() {
        #expect(range(seed: 9).targets == range(seed: 9).targets)
        #expect(range(seed: 9).targets != range(seed: 10).targets)
    }

    @Test func configFromTuningMatchesTheDefaults() {
        #expect(RangeConfig(tuning: Tuning()) == RangeConfig())
    }
}
