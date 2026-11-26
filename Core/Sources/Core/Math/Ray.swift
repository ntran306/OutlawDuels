import Foundation

/// A ray in the local AR frame, metres (PLAN.md §12). `direction` is unit length.
public struct Ray: Sendable, Equatable {
    public var origin: Vec3
    public var direction: Vec3

    /// Normalises `direction`.
    public init(origin: Vec3, direction: Vec3) {
        self.origin = origin
        self.direction = direction.normalized
    }

    public func point(at t: Float) -> Vec3 { origin + direction * t }
}

extension Quat {
    /// `q * v * q^-1` for a unit quaternion.
    public func rotate(_ v: Vec3) -> Vec3 {
        let u = Vec3(x, y, z)
        let t = u.cross(v) * 2
        return v + t * w + u.cross(t)
    }
}

extension Pose {
    /// The way a camera with this pose looks: its -Z axis (PLAN.md §5).
    public var forward: Vec3 { rotation.rotate(Vec3(0, 0, -1)) }
}

/// Ray tests of PLAN.md §8 condition 1 and the Practice Range discs.
public enum HitMath {
    /// §8 condition 1: `t = (c - o) . d` within `minT...maxT` and the ray passes within
    /// `radius` of the centre. Returns `t`, or nil.
    public static func raySphere(_ ray: Ray, centre: Vec3, radius: Float, minT: Float, maxT: Float) -> Float? {
        let t = (centre - ray.origin).dot(ray.direction)
        guard t >= minT, t <= maxT else { return nil }
        return (centre - ray.point(at: t)).length <= radius ? t : nil
    }

    /// A flat disc facing along `normal`. Returns the ray distance and how far from the
    /// centre the ray crosses the disc's plane, or nil when it misses, runs parallel to
    /// the plane or meets it outside `minT...maxT`. Both faces count.
    public static func rayDisc(
        _ ray: Ray, centre: Vec3, normal: Vec3, radius: Float, minT: Float, maxT: Float
    ) -> (t: Float, offset: Float)? {
        let n = normal.normalized
        let denominator = ray.direction.dot(n)
        guard abs(denominator) > 1e-6 else { return nil }
        let t = (centre - ray.origin).dot(n) / denominator
        guard t >= minT, t <= maxT else { return nil }
        let offset = (ray.point(at: t) - centre).length
        return offset <= radius ? (t, offset) : nil
    }
}
