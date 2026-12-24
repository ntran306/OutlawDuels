import Foundation

/// The people in one camera frame, as ARKit estimates them (PLAN.md §8.1). In the camera's own
/// landscape picture; `Core` never keeps it, because its pixels belong to the frame.
public struct PeopleView {
    /// Of the whole camera picture. The two maps show the same picture at a lower resolution.
    public var camera: CameraInfo
    /// The camera in this phone's AR frame.
    public var pose: Pose
    public var timeSec: Double
    /// Size of the maps in pixels.
    public var width: Int
    public var height: Int
    /// Distance in metres along the camera's axis of the person at a pixel; nil = nobody there.
    public var personDepthM: (_ x: Int, _ y: Int) -> Float?

    public init(camera: CameraInfo, pose: Pose, timeSec: Double, width: Int, height: Int, personDepthM: @escaping (_ x: Int, _ y: Int) -> Float?) {
        self.camera = camera
        self.pose = pose
        self.timeSec = timeSec
        self.width = width
        self.height = height
        self.personDepthM = personDepthM
    }
}

public enum Cover: UInt8, Sendable, Equatable {
    case seen, hidden
    /// The shooter's own hand hides nearly everything there.
    case obscured
}

public struct CoverReading: Sendable, Equatable {
    public var cover: Cover
    /// How much of the person is seen, square metres.
    public var seenAreaM2: Double
    /// The person's share of what the hand leaves free, 0...1. For the log.
    public var fraction: Double
    /// Mean distance of everybody there past the shooter's own hand; nil = nobody. For the log.
    public var personDepthM: Double? = nil
}

/// Whether a person can be seen where their phone says they are, past the shooter's own hand,
/// which is a person to ARKit too (PLAN.md §8.1).
public struct CoverCheck: Sendable, Equatable {
    public var minAreaM2: Double
    public var minPixels: Int
    public var ownHandMaxM: Double
    public var depthTolMinM: Double
    public var depthTolFraction: Double
    public var obscuredMinFraction: Double
    public var headRadiusM: Double
    /// The body below the head; the hand usually hides part of either.
    public static let bodyRadiusM = 0.30
    public static let bodyDropM = 0.45

    public init(tuning t: Tuning = Tuning()) {
        minAreaM2 = t.coverMinAreaM2
        minPixels = t.coverMinPixels
        ownHandMaxM = t.ownHandMaxM
        depthTolMinM = t.depthTolMinM
        depthTolFraction = t.depthTolFrac
        obscuredMinFraction = t.obscuredMinFraction
        headRadiusM = t.hitSphereRadiusM
    }

    private struct Circle {
        var x: Double
        var y: Double
        var radiusX: Double
        var radiusY: Double

        func contains(_ px: Int, _ py: Int) -> Bool {
            let dx = (Double(px) + 0.5 - x) / radiusX
            let dy = (Double(py) + 0.5 - y) / radiusY
            return dx * dx + dy * dy <= 1
        }
    }

    /// `head`: the centre of the hit sphere in this phone's AR frame.
    public func read(head: Vec3, in view: PeopleView) -> CoverReading {
        let nothing = CoverReading(cover: .hidden, seenAreaM2: 0, fraction: 0)
        guard view.width > 0, view.height > 0, view.camera.width > 0, view.camera.height > 0 else { return nothing }
        let scaleX = Double(view.width) / Double(view.camera.width)
        let scaleY = Double(view.height) / Double(view.camera.height)
        let fx = view.camera.fx * scaleX
        let fy = view.camera.fy * scaleY
        let toCamera = view.pose.rotation.conjugate

        /// ARKit's camera looks along -Z with +X to the right of the landscape picture and +Y up.
        func circle(_ centre: Vec3, _ radiusM: Double) -> (circle: Circle, depth: Double)? {
            let p = toCamera.rotate(centre - view.pose.position)
            let depth = -Double(p.z)
            guard depth > 0.1 else { return nil }
            return (Circle(
                x: view.camera.cx * scaleX + fx * Double(p.x) / depth, y: view.camera.cy * scaleY - fy * Double(p.y) / depth,
                radiusX: fx * radiusM / depth, radiusY: fy * radiusM / depth), depth)
        }
        guard let (headCircle, depth) = circle(head, headRadiusM) else { return nothing }
        let body = circle(head - Vec3(0, Float(Self.bodyDropM), 0), Self.bodyRadiusM)
        let circles = [headCircle] + (body.map { [$0.circle] } ?? [])

        // The part of the picture that holds both circles.
        func clamped(_ value: Double, _ limit: Int) -> Int { Int(min(max(value, 0), Double(limit))) }
        let left = clamped(circles.map { $0.x - $0.radiusX }.min()!, view.width)
        let right = clamped(circles.map { $0.x + $0.radiusX }.max()!.rounded(.up), view.width)
        let top = clamped(circles.map { $0.y - $0.radiusY }.min()!, view.height)
        let bottom = clamped(circles.map { $0.y + $0.radiusY }.max()!.rounded(.up), view.height)
        let tolerance = max(depthTolMinM, depthTolFraction * depth)

        var all = 0
        var own = 0
        var target = 0
        var others = 0
        var depthSum = 0.0
        for y in top..<max(top, bottom) {
            for x in left..<max(left, right) where circles.contains(where: { $0.contains(x, y) }) {
                all += 1
                guard let personDepth = view.personDepthM(x, y) else { continue }
                let there = Double(personDepth)
                if there < ownHandMaxM {
                    own += 1
                    continue
                }
                depthSum += there
                if abs(there - depth) <= tolerance { target += 1 } else { others += 1 }
            }
        }
        guard all > 0 else { return nothing }
        let free = all - own
        let area = Double(target) * (depth / fx) * (depth / fy)
        let isSeen = target >= minPixels && area >= minAreaM2
        let isObscured = Double(free) < obscuredMinFraction * Double(all)
        return CoverReading(
            cover: isSeen ? .seen : isObscured ? .obscured : .hidden, seenAreaM2: area,
            fraction: free > 0 ? Double(target) / Double(free) : 0,
            personDepthM: target + others > 0 ? depthSum / Double(target + others) : nil)
    }
}

/// The readings of the last second for each enemy. A shot asks about the moment it was aimed.
public struct CoverLog: Sendable {
    private var readings: [UInt8: [(sec: Double, reading: CoverReading)]] = [:]
    private static let keepSec = 1.0

    public init() {}

    public mutating func add(_ reading: CoverReading, for id: UInt8, atSec sec: Double) {
        readings[id, default: []].removeAll { sec - $0.sec > Self.keepSec }
        readings[id, default: []].append((sec, reading))
    }

    /// The best reading since `sec`, or nil when there is none: then nothing is known.
    /// Seen in any of the frames is seen: what the shooter saw counts.
    public func best(for id: UInt8, sinceSec sec: Double) -> CoverReading? {
        readings[id]?.lazy.filter { $0.sec >= sec }.map(\.reading).max {
            ($0.cover == .seen ? 1 : 0, $0.seenAreaM2) < ($1.cover == .seen ? 1 : 0, $1.seenAreaM2)
        }
    }

    public mutating func reset() { readings.removeAll() }
}
