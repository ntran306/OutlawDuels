import Foundation

extension Quat {
    /// Applies `b` first, then `a`.
    public static func * (a: Quat, b: Quat) -> Quat {
        Quat(
            x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
            w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z)
    }

    public func dot(_ o: Quat) -> Float { x * o.x + y * o.y + z * o.z + w * o.w }

    /// Unit length; the identity for a quaternion of length 0.
    public var normalized: Quat {
        let length = dot(self).squareRoot()
        guard length > 1e-8 else { return .identity }
        return Quat(x: x / length, y: y / length, z: z / length, w: w / length)
    }

    /// Axis times angle, radians, by the short way round.
    public var rotationVector: Vec3 {
        let q = w < 0 ? Quat(x: -x, y: -y, z: -z, w: -w) : self
        let v = Vec3(q.x, q.y, q.z)
        let s = v.length
        guard s > 1e-7 else { return v * 2 }
        return v * (2 * Float(atan2(Double(s), Double(q.w))) / s)
    }

    public static func fromRotationVector(_ v: Vec3) -> Quat {
        let angle = v.length
        return angle < 1e-7 ? .identity : axisAngle(v, angle)
    }

    /// Constant turning speed from `a` (t = 0) to `b` (t = 1), by the short way round.
    public static func slerp(_ a: Quat, _ b: Quat, _ t: Float) -> Quat {
        fromRotationVector((b * a.conjugate).rotationVector * t) * a
    }

    /// A level camera looking in the horizontal direction of `d` (§5).
    public static func looking(along d: Vec3) -> Quat { axisAngle(Vec3(0, 1, 0), d.yaw) }
}
