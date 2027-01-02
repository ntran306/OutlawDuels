import Foundation

/// The finger ray of docs/AIM_AND_VISUALS.md §2: the shot leaves the index fingertip along the
/// finger's own direction, taken from MediaPipe's 3D hand points. The crosshair is drawn where
/// that ray lands (`LandingTracker`).

/// Which ray the aim uses (§2.6).
public enum AimSource: UInt8, Sendable, Equatable {
    /// The camera ray through the fingertip (PLAN.md §1B.2), always available.
    case sight = 0
    /// The finger's own ray (§2.3); needs 3D hand points.
    case finger = 1
}

/// Constants of §2.3, live-tunable (`Tuning` keys `aimFinger...`).
public struct FingerRayConfig: Sendable, Equatable {
    /// Weight of the index finger's own line and of the wrist-to-knuckle line.
    public var lineWeight: Float = 0.75
    public var palmWeight: Float = 0.25
    /// The fingertip must be this far from the lens, metres.
    public var minDepthM: Float = 0.12
    public var maxDepthM: Float = 0.90
    /// Reprojection error over the fitted points above which the fit is refused, pixels.
    public var maxRmsPx: Float = 12
    /// Sign of MediaPipe's world z against "away from the lens": +1 means larger z is farther.
    /// (U) until device check D3; -1 flips it.
    public var zSign: Float = 1

    public init() {}

    public init(tuning t: Tuning) {
        lineWeight = Float(t.aimFingerLineWeight)
        palmWeight = Float(1 - t.aimFingerLineWeight)
        minDepthM = Float(t.aimFingerMinDepthM)
        maxDepthM = Float(t.aimFingerMaxDepthM)
        maxRmsPx = Float(t.aimFingerMaxRmsPx)
        zSign = t.aimFingerZSign < 0 ? -1 : 1
    }
}

/// One hand result's finger ray in camera space (ARKit camera axes: +X right, +Y up, looking
/// along -Z, in the landscape sensor's orientation).
public struct FingerRaySolution: Sendable, Equatable {
    /// Index fingertip, camera space, metres.
    public var tipCamera: Vec3
    /// Unit, camera space.
    public var directionCamera: Vec3
    /// Fingertip distance from the lens, metres.
    public var depthM: Float
    /// Mean distance of wrist and knuckles from the camera's plane, metres, by the hand's size.
    public var palmDepthM: Float
    /// Root-mean-square reprojection error of the fitted points, pixels.
    public var rmsPx: Float
    /// 0...1 (§2.3): presence x straightness x fit.
    public var quality: Float

    /// The ray in the local AR frame for a camera with this pose.
    public func ray(cameraPose: Pose) -> Ray {
        Ray(
            origin: cameraPose.position + cameraPose.rotation.rotate(tipCamera),
            direction: cameraPose.rotation.rotate(directionCamera))
    }
}

public enum FingerRay {
    /// Wrist, the index finger and the other knuckles. Never the thumb (1-4), so a thumb drop
    /// cannot move the aim; never the curled fingertips.
    public static let fitIndices = [0, 5, 6, 7, 8, 9, 13, 17]

    /// MediaPipe world axes for an unrotated landscape buffer (x right and y down along the
    /// sensor image, z away from the lens when `zSign` is +1) to ARKit camera axes.
    public static func cameraAxes(_ h: Vec3, zSign: Float) -> Vec3 {
        Vec3(h.x, -h.y, -zSign * h.z)
    }

    /// §2.3. `sample.worldM` must hold MediaPipe's 3D points and `sample.viewport` its image
    /// points. Nil when a point is missing, the fit fails, or the fingertip depth or the
    /// reprojection error is out of range.
    public static func solve(
        _ sample: HandPoseSample, camera: PortraitCamera, config: FingerRayConfig = FingerRayConfig()
    ) -> FingerRaySolution? {
        guard sample.worldM.count == HandLandmark.count, sample.viewport.count == HandLandmark.count else { return nil }
        let shape = sample.worldM.map { cameraAxes($0, zSign: config.zSign) }

        // Direction: the index finger's principal axis, tip-ward, blended with wrist -> knuckle.
        let finger = [5, 6, 7, 8].map { shape[$0] }
        guard var line = principalAxis(finger) else { return nil }
        if line.dot(shape[8] - shape[5]) < 0 { line = -line }
        let palm = (shape[5] - shape[0]).normalized
        let blended = line * config.lineWeight + palm * config.palmWeight
        guard blended.length > 1e-6 else { return nil }
        let direction = blended.normalized

        // Position: the translation that puts the fitted points on their image rays.
        var rays: [(a: Float, b: Float)] = []
        var points: [Vec3] = []
        for index in fitIndices {
            let r = camera.cameraRay(viewport: sample.viewport[index])
            guard r.z < -1e-6 else { return nil }
            rays.append((r.x / -r.z, r.y / -r.z))
            points.append(shape[index])
        }
        guard let t = translation(rays: rays, points: points) else { return nil }

        var squared: Float = 0
        for (ray, point) in zip(rays, points) {
            let p = point + t
            guard p.z < -1e-6 else { return nil }
            let da = p.x / -p.z - ray.a
            let db = p.y / -p.z - ray.b
            squared += da * da + db * db
        }
        let rmsPx = (squared / Float(points.count)).squareRoot() * Float(camera.camera.fx)
        let tip = shape[8] + t
        let depth = -tip.z
        guard depth >= config.minDepthM, depth <= config.maxDepthM, rmsPx <= config.maxRmsPx else { return nil }

        let chain = (shape[6] - shape[5]).length + (shape[7] - shape[6]).length + (shape[8] - shape[7]).length
        let straight = chain > 1e-6 ? (shape[8] - shape[5]).length / chain : 0
        let straightness = max(0, min(1, (straight - 0.80) / 0.15))
        let fit = rmsPx > 0 ? min(1, config.maxRmsPx / rmsPx * 0.5) : 1
        let quality = max(0, min(1, sample.score)) * straightness * fit
        let palmIndices = DepthProbe.palmIndices
        let palmDepth = palmIndices.reduce(Float(0)) { $0 - (shape[$1] + t).z } / Float(palmIndices.count)
        return FingerRaySolution(
            tipCamera: tip, directionCamera: direction, depthM: depth, palmDepthM: palmDepth, rmsPx: rmsPx, quality: quality)
    }

    /// Least-squares translation `t` with `(X + t).x = a (-(X + t).z)` and
    /// `(X + t).y = b (-(X + t).z)` for every point: two linear equations each,
    /// `tx + a tz = -X.x - a X.z` and `ty + b tz = -X.y - b X.z`. Nil when singular.
    static func translation(rays: [(a: Float, b: Float)], points: [Vec3]) -> Vec3? {
        guard rays.count == points.count, rays.count >= 2 else { return nil }
        // Normal equations A^T A t = A^T y, in Double.
        var m = [[Double]](repeating: [0, 0, 0], count: 3)
        var v = [Double](repeating: 0, count: 3)
        for (ray, x) in zip(rays, points) {
            let a = Double(ray.a)
            let b = Double(ray.b)
            let rowX: [Double] = [1, 0, a]
            let yX = -Double(x.x) - a * Double(x.z)
            let rowY: [Double] = [0, 1, b]
            let yY = -Double(x.y) - b * Double(x.z)
            for i in 0..<3 {
                for j in 0..<3 { m[i][j] += rowX[i] * rowX[j] + rowY[i] * rowY[j] }
                v[i] += rowX[i] * yX + rowY[i] * yY
            }
        }
        guard let solution = solve3(m, v) else { return nil }
        return Vec3(Float(solution[0]), Float(solution[1]), Float(solution[2]))
    }

    /// Cramer's rule for a 3x3 system; nil when nearly singular.
    static func solve3(_ m: [[Double]], _ v: [Double]) -> [Double]? {
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
                - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det(m)
        guard abs(d) > 1e-12 else { return nil }
        var out: [Double] = []
        for column in 0..<3 {
            var replaced = m
            for row in 0..<3 { replaced[row][column] = v[row] }
            out.append(det(replaced) / d)
        }
        return out
    }

    /// Unit principal axis of a point set (power iteration on the covariance), or nil when
    /// the points do not spread.
    static func principalAxis(_ points: [Vec3]) -> Vec3? {
        guard points.count >= 2 else { return nil }
        var mean = Vec3.zero
        for p in points { mean = mean + p }
        mean = mean / Float(points.count)
        var c = [[Float]](repeating: [0, 0, 0], count: 3)
        for p in points {
            let d = [p.x - mean.x, p.y - mean.y, p.z - mean.z]
            for i in 0..<3 { for j in 0..<3 { c[i][j] += d[i] * d[j] } }
        }
        var axis = (points[points.count - 1] - points[0])
        guard axis.length > 1e-6 else { return nil }
        axis = axis.normalized
        var iteration = 0
        while iteration < 20 {
            let next = Vec3(
                c[0][0] * axis.x + c[0][1] * axis.y + c[0][2] * axis.z,
                c[1][0] * axis.x + c[1][1] * axis.y + c[1][2] * axis.z,
                c[2][0] * axis.x + c[2][1] * axis.y + c[2][2] * axis.z)
            guard next.length > 1e-12 else { return nil }
            axis = next.normalized
            iteration += 1
        }
        return axis
    }
}

/// §2.6: which ray the aim uses, with hysteresis, and a blend so the crosshair never jumps.
///
/// | From | To | Condition |
/// |---|---|---|
/// | finger | sight | quality < `dropBelow` (0.40) for >= `dropSec` (150 ms), or no finger ray for `missingResults` (3) results |
/// | sight | finger | quality >= `takeAbove` (0.60) for >= `takeSec` (200 ms) |
/// A switch starts a blend of `blendSec` (120 ms) from the old direction to the new one.
public struct AimSourceSelector: Sendable {
    public var dropBelow: Float = 0.40
    public var dropSec = 0.150
    public var takeAbove: Float = 0.60
    public var takeSec = 0.200
    public var missingResults = 3
    public var blendSec = 0.120

    public private(set) var source: AimSource = .sight
    private var lowSince: Double?
    private var highSince: Double?
    private var missing = 0
    private var switchedAt = -Double.infinity
    private var lastDirection: Vec3?
    private var blendFrom: Vec3?

    public init() {}

    /// Feeds one hand result's finger quality (nil = no finger ray). Returns the source to use.
    @discardableResult
    public mutating func update(fingerQuality: Float?, nowSec: Double) -> AimSource {
        switch source {
        case .finger:
            if let q = fingerQuality {
                missing = 0
                if q < dropBelow {
                    if lowSince == nil { lowSince = nowSec }
                } else {
                    lowSince = nil
                }
            } else {
                missing += 1
            }
            let lowTooLong = lowSince.map { nowSec - $0 >= dropSec } ?? false
            if lowTooLong || missing >= missingResults { switchTo(.sight, at: nowSec) }
        case .sight:
            if let q = fingerQuality, q >= takeAbove {
                if highSince == nil { highSince = nowSec }
            } else {
                highSince = nil
            }
            if let since = highSince, nowSec - since >= takeSec { switchTo(.finger, at: nowSec) }
        }
        return source
    }

    /// The direction to use now: the chosen source's direction, blended from the last one used
    /// over `blendSec` after a switch.
    public mutating func blend(_ direction: Vec3, nowSec: Double) -> Vec3 {
        let elapsed = nowSec - switchedAt
        var out = direction.normalized
        if let from = blendFrom, elapsed < blendSec, blendSec > 0 {
            let f = Float(max(0, elapsed) / blendSec)
            out = (from * (1 - f) + out * f).normalized
        } else {
            blendFrom = nil
        }
        lastDirection = out
        return out
    }

    public mutating func reset() {
        source = .sight
        lowSince = nil
        highSince = nil
        missing = 0
        blendFrom = nil
        lastDirection = nil
        switchedAt = -Double.infinity
    }

    private mutating func switchTo(_ next: AimSource, at nowSec: Double) {
        source = next
        lowSince = nil
        highSince = nil
        missing = 0
        switchedAt = nowSec
        blendFrom = lastDirection
    }
}

/// §2.4: where the crosshair goes, the point where the ray lands.
///
/// | Order | Test | Range kept |
/// |---|---|---|
/// | 1 | game objects (discs, spheres) by `resolveShot` | `minRangeM`...`maxRangeM` |
/// | 2 | the real surface from the last raycast, if under `surfaceHoldSec` old | same |
/// | 3 | the last surface range if under `rangeHoldSec` old, else `fallbackM` | — |
public struct LandingTracker: Sendable {
    public var minRangeM: Float = 0.7
    public var maxRangeM: Float = 30
    public var surfaceHoldSec = 0.5
    public var rangeHoldSec = 1.0
    public var fallbackM: Float = 6.0
    /// Raycasts at most this often (§2.4: 30 Hz).
    public var castIntervalSec = 1.0 / 30 - 0.004

    private var surface: (hit: SurfaceHit, timeSec: Double)?
    private var lastCastSec = -Double.infinity

    public init() {}

    public init(tuning t: Tuning) {
        fallbackM = Float(t.aimLandingFallbackM)
        rangeHoldSec = t.aimLandingHoldMs / 1000
    }

    /// True when a new surface raycast is due.
    public func wantsCast(nowSec: Double) -> Bool { nowSec - lastCastSec >= castIntervalSec }

    /// Stores a raycast result (nil = the cast found nothing).
    public mutating func castDone(_ hit: SurfaceHit?, nowSec: Double) {
        lastCastSec = nowSec
        if let hit { surface = (hit, nowSec) }
    }

    /// The landing point and its range along `ray`.
    public func landing(
        _ ray: Ray, discs: [TargetDisc] = [], spheres: [TargetSphere] = [], nowSec: Double
    ) -> (point: Vec3, rangeM: Float, kind: ImpactKind) {
        var limits = ShotLimits()
        limits.minRangeM = minRangeM
        limits.maxRangeM = maxRangeM
        let game = resolveShot(ray: ray, discs: discs, spheres: spheres, limits: limits)
        if game.kind == .rangeTarget || game.kind == .player {
            return (game.impact, game.rangeM, game.kind)
        }
        if let surface {
            let age = nowSec - surface.timeSec
            // The stored hit was cast along an earlier ray: keep its range, not its point.
            let range = surface.hit.rangeM
            if age <= surfaceHoldSec, range >= minRangeM, range <= maxRangeM {
                return (ray.point(at: range), range, .surface)
            }
            if age <= rangeHoldSec, range >= minRangeM, range <= maxRangeM {
                return (ray.point(at: range), range, .none)
            }
        }
        return (ray.point(at: fallbackM), fallbackM, .none)
    }

    public mutating func reset() {
        surface = nil
        lastCastSec = -Double.infinity
    }
}
