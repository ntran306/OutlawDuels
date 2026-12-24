import Foundation

/// Shot resolution of PLAN.md §1B.3: the gun is hitscan along a straight ray.

public enum ImpactKind: UInt8, Sendable, Equatable { case none = 0, surface = 1, rangeTarget = 2, player = 3 }

/// A sphere a shot can hit: a bot or a player (§8 condition 1). `id` is the player id.
public struct TargetSphere: Sendable, Equatable {
    public var id: UInt8
    public var centre: Vec3
    public var radius: Float

    public init(id: UInt8, centre: Vec3, radius: Float) {
        self.id = id
        self.centre = centre
        self.radius = radius
    }
}

/// A Practice Range disc (§13.1). `id` is the range target's id.
public struct TargetDisc: Sendable, Equatable {
    public var id: UInt8
    public var centre: Vec3
    /// Unit, horizontal, pointing at the player.
    public var normal: Vec3
    public var radius: Float

    public init(id: UInt8, centre: Vec3, normal: Vec3, radius: Float) {
        self.id = id
        self.centre = centre
        self.normal = normal.normalized
        self.radius = radius
    }
}

/// Supplied by the App from an ARKit raycast (§1B.3 step 2).
public struct SurfaceHit: Sendable, Equatable {
    public var point: Vec3
    public var normal: Vec3
    public var rangeM: Float

    public init(point: Vec3, normal: Vec3, rangeM: Float) {
        self.point = point
        self.normal = normal
        self.rangeM = rangeM
    }
}

public struct ShotResult: Sendable, Equatable {
    /// Local frame; origin = camera position of the shot.
    public var ray: Ray
    /// Where the tracer starts.
    public var muzzle: Vec3
    /// Where the tracer ends.
    public var impact: Vec3
    /// Unit; (0, 0, 0) when `kind == .none`.
    public var impactNormal: Vec3
    public var kind: ImpactKind
    /// Origin to impact.
    public var rangeM: Float
    /// Range target or player id; 255 = none.
    public var targetId: UInt8
    /// For a disc: distance from its centre over its radius, 0...1. Otherwise 0.
    /// Added 2026-11-26 for range scoring.
    public var offsetFraction: Float
    /// The player this shot would have hit but for the wall in between (§8.1); 255 = none.
    public var coveredId: UInt8 = 255
}

public struct ShotLimits: Sendable, Equatable {
    /// `MIN_RANGE_M` (§8). Nothing nearer can be hit: the shooter's own hand is there.
    public var minRangeM: Float = 1.0
    /// `MAX_RANGE_M`, also `TRACER_MAX_M`.
    public var maxRangeM: Float = 30
    /// `MUZZLE_DIST_M`.
    public var muzzleDistM: Float = 0.45

    public init() {}
}

/// §1B.3: the nearest disc or sphere the ray passes through; else the surface; else the
/// ray's end at `maxRangeM`. Ties go to the nearer `t`.
///
/// `covered`: spheres behind a wall (§8.1). They cannot be hit; a shot that only reaches one
/// of them ends at the surface in front of it or, when that is unknown, half-way.
public func resolveShot(
    ray: Ray, discs: [TargetDisc] = [], spheres: [TargetSphere] = [], surface: SurfaceHit? = nil,
    covered: Set<UInt8> = [], limits: ShotLimits = ShotLimits()
) -> ShotResult {
    let muzzle = ray.point(at: limits.muzzleDistM)
    var best: ShotResult?
    var wall: (id: UInt8, beforeM: Float)?

    for disc in discs {
        guard let hit = HitMath.rayDisc(
            ray, centre: disc.centre, normal: disc.normal, radius: disc.radius,
            minT: limits.minRangeM, maxT: limits.maxRangeM)
        else { continue }
        if let current = best, current.rangeM <= hit.t { continue }
        best = ShotResult(
            ray: ray, muzzle: muzzle, impact: ray.point(at: hit.t), impactNormal: disc.normal,
            kind: .rangeTarget, rangeM: hit.t, targetId: disc.id, offsetFraction: hit.offset / max(disc.radius, 1e-6))
    }
    for sphere in spheres {
        guard let t = HitMath.raySphere(
            ray, centre: sphere.centre, radius: sphere.radius, minT: limits.minRangeM, maxT: limits.maxRangeM)
        else { continue }
        if covered.contains(sphere.id) {
            if wall == nil || t < wall!.beforeM { wall = (sphere.id, t) }
            continue
        }
        if let current = best, current.rangeM <= t { continue }
        let impact = ray.point(at: t)
        best = ShotResult(
            ray: ray, muzzle: muzzle, impact: impact, impactNormal: (impact - sphere.centre).normalized,
            kind: .player, rangeM: t, targetId: sphere.id, offsetFraction: 0)
    }
    if let best { return best }

    if let wall {
        let isInFront = surface.map { $0.rangeM < wall.beforeM } ?? false
        let range = isInFront ? surface!.rangeM : wall.beforeM / 2
        return ShotResult(
            ray: ray, muzzle: muzzle, impact: ray.point(at: range), impactNormal: isInFront ? surface!.normal.normalized : -ray.direction,
            kind: .surface, rangeM: range, targetId: 255, offsetFraction: 0, coveredId: wall.id)
    }
    if let surface, surface.rangeM >= limits.minRangeM, surface.rangeM <= limits.maxRangeM {
        return ShotResult(
            ray: ray, muzzle: muzzle, impact: surface.point, impactNormal: surface.normal.normalized,
            kind: .surface, rangeM: surface.rangeM, targetId: 255, offsetFraction: 0)
    }
    return ShotResult(
        ray: ray, muzzle: muzzle, impact: ray.point(at: limits.maxRangeM), impactNormal: .zero,
        kind: .none, rangeM: limits.maxRangeM, targetId: 255, offsetFraction: 0)
}
