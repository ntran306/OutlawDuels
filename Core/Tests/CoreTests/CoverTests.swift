import Foundation
import Testing
@testable import Core

/// A picture as an upright iPhone 12 would see it: a person holding a phone, a wall with a
/// hole for whatever is visible, and the shooter's hand 0.5 m from the lens with the fingertip
/// on the person's head.
private struct Scene {
    var distance: Double
    /// Metres from the head's centre, right and up, seen by the shooter: what no wall hides.
    var isOpen: (Double, Double) -> Bool = { _, _ in true }
    var hand = true
    var handDepth: Float = 0.5
    /// Where the network says the head is, against where it is.
    var reportedOff = Vec3.zero
    var depthError: Float = 0

    static let camera = CameraInfo(fx: 930, fy: 930, cx: 640, cy: 360, width: 1280, height: 720)

    func person(_ x: Double, _ y: Double) -> Bool {
        let head = (x / 0.08) * (x / 0.08) + (y / 0.12) * (y / 0.12) <= 1
        return head || (abs(x) <= 0.22 && y >= -1.4 && y <= -0.17)
    }

    /// In the same metres at the person's distance.
    func handCovers(_ x: Double, _ y: Double) -> Bool {
        let k = distance / 0.5
        if y <= 0.005 * k, y >= -0.025 * k { return abs(x) <= 0.008 * k }
        if y < -0.025 * k, y >= -0.115 * k { return x >= -0.05 * k && x <= 0.035 * k }
        return y < -0.115 * k && x >= -0.045 * k && x <= 0.02 * k
    }

    var view: PeopleView {
        // +X of the camera points down, +Y to the right of the upright picture.
        let pose = Pose(position: Vec3(1, 1.4, 2), rotation: .axisAngle(Vec3(0, 0, 1), -.pi / 2))
        let f = Self.camera.fx * 256 / 1280
        return PeopleView(camera: Self.camera, pose: pose, timeSec: 0, width: 256, height: 144) { px, py in
            let down = (Double(px) + 0.5 - 128) / f * distance
            let right = -(Double(py) + 0.5 - 72) / f * distance
            if hand, handCovers(right, -down) { return handDepth }
            return isOpen(right, -down) && person(right, -down) ? Float(distance) + depthError : nil
        }
    }

    func read(_ check: CoverCheck = CoverCheck()) -> CoverReading {
        check.read(head: Vec3(1, 1.4, 2 - Float(distance)) + reportedOff, in: view)
    }
}

@Suite struct CoverTests {
    @Test(arguments: [2.0, 3, 5, 8])
    func anOpenPersonIsSeenPastTheHand(distance: Double) {
        #expect(Scene(distance: distance).read().cover == .seen)
        #expect(Scene(distance: distance, hand: false).read().cover == .seen)
        for off in [Vec3(0.15, 0, 0), Vec3(-0.15, 0, 0), Vec3(0, 0.1, 0), Vec3(0, -0.15, 0)] {
            #expect(Scene(distance: distance, reportedOff: off).read().cover == .seen, "off by \(off)")
        }
        // ARKit's depth is an estimate.
        #expect(Scene(distance: distance, depthError: Float(max(0.7, 0.2 * distance))).read().cover == .seen)
    }

    /// Why the rule is an area: the plan's first one, 30 % of what the hand leaves, refuses this.
    @Test func theShareWouldHaveRefusedAnOpenPerson() {
        let reading = Scene(distance: 5).read()
        #expect(reading.fraction < 0.30 && reading.seenAreaM2 > 0.005)
    }

    @Test(arguments: [2.0, 3, 5, 8])
    func aPersonBehindAWallIsNotSeen(distance: Double) {
        for hand in [true, false] {
            let reading = Scene(distance: distance, isOpen: { _, _ in false }, hand: hand).read()
            #expect(reading.cover != .seen && reading.seenAreaM2 == 0)
        }
    }

    @Test(arguments: [2.0, 3, 5])
    func aHeadOverAWallIsSeen(distance: Double) {
        #expect(Scene(distance: distance, isOpen: { _, y in y > -0.15 }).read().cover == .seen)
    }

    @Test(arguments: [2.0, 3, 5])
    func halfAPersonBesideADoorIsSeen(distance: Double) {
        #expect(Scene(distance: distance, isOpen: { x, _ in x > 0 }).read().cover == .seen)
    }

    @Test func anElbowIsNot() {
        #expect(Scene(distance: 5, isOpen: { x, y in x > 0.21 && y < -0.4 }).read().cover != .seen)
    }

    @Test func aBystanderInFrontIsNotTheTarget() {
        let reading = Scene(distance: 5, depthError: -2).read()
        #expect(reading.cover != .seen)
        #expect(abs((reading.personDepthM ?? 0) - 3) < 1e-3)                // the log says who was there
    }

    @Test func aHandOverEverythingIsObscured() {
        var scene = Scene(distance: 5)
        scene.hand = false
        let all = PeopleView(camera: Scene.camera, pose: scene.view.pose, timeSec: 0, width: 256, height: 144) { _, _ in 0.4 }
        #expect(CoverCheck().read(head: Vec3(1, 1.4, -3), in: all).cover == .obscured)
    }

    @Test func outsideThePictureIsHidden() {
        let view = Scene(distance: 5).view
        #expect(CoverCheck().read(head: Vec3(1, 1.4, 7), in: view).cover == .hidden)       // behind the phone
        #expect(CoverCheck().read(head: Vec3(30, 1.4, -3), in: view).cover == .hidden)
    }

    @Test func theLogKeepsTheBestOfTheWindow() {
        func reading(_ cover: Cover, _ area: Double) -> CoverReading { CoverReading(cover: cover, seenAreaM2: area, fraction: 0) }
        var log = CoverLog()
        #expect(log.best(for: 1, sinceSec: 0) == nil)
        log.add(reading(.seen, 0.01), for: 1, atSec: 10.0)
        log.add(reading(.hidden, 0), for: 1, atSec: 10.1)
        #expect(log.best(for: 1, sinceSec: 9.95)?.cover == .seen)
        #expect(log.best(for: 1, sinceSec: 10.05)?.cover == .hidden)
        #expect(log.best(for: 1, sinceSec: 10.2) == nil && log.best(for: 2, sinceSec: 0) == nil)
        log.add(reading(.hidden, 0), for: 1, atSec: 11.05)
        #expect(log.best(for: 1, sinceSec: 0)?.cover == .hidden)                             // 10.0 is gone
    }

    @Test func aCoveredSphereStopsTheShotAtTheWall() {
        let ray = Ray(origin: .zero, direction: Vec3(0, 0, -1))
        let behind = TargetSphere(id: 3, centre: Vec3(0, 0, -5), radius: 0.25)
        let wall = SurfaceHit(point: Vec3(0, 0, -4), normal: Vec3(0, 0, 1), rangeM: 4)
        let atWall = resolveShot(ray: ray, spheres: [behind], surface: wall, covered: [3])
        #expect(atWall.kind == .surface && atWall.rangeM == 4 && atWall.coveredId == 3 && atWall.targetId == 255)
        let halfWay = resolveShot(ray: ray, spheres: [behind], covered: [3])
        #expect(halfWay.kind == .surface && abs(halfWay.rangeM - 2.5) < 1e-4)
        // A surface behind the player is not the wall.
        let far = SurfaceHit(point: Vec3(0, 0, -8), normal: Vec3(0, 0, 1), rangeM: 8)
        #expect(abs(resolveShot(ray: ray, spheres: [behind], surface: far, covered: [3]).rangeM - 2.5) < 1e-4)
        // Someone else on the same line, in the open.
        let open = TargetSphere(id: 4, centre: Vec3(0, 0, -7), radius: 0.25)
        let hit = resolveShot(ray: ray, spheres: [behind, open], covered: [3])
        #expect(hit.kind == .player && hit.targetId == 4 && hit.coveredId == 255)
    }
}
