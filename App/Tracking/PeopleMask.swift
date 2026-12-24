import ARKit
import Core

/// ARKit's estimate of where people are in the camera picture and how far away (PLAN.md §8.1).
/// It is the camera's costliest job, so it runs only while it is wanted.
@MainActor
final class PeopleMask {
    static let isSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth)

    private weak var session: ARSession?
    private var isOn = false
    /// What reading one frame costs, ms, smoothed over about 30 of them.
    private(set) var averageMs = 0.0

    func set(_ on: Bool, in session: ARSession) {
        if self.session !== session {
            self.session = session
            isOn = false
        }
        guard on != isOn, Self.isSupported, let config = session.configuration as? ARWorldTrackingConfiguration else { return }
        isOn = on
        if on {
            config.frameSemantics.insert(.personSegmentationWithDepth)
        } else {
            config.frameSemantics.remove(.personSegmentationWithDepth)
        }
        // Without options the world, and everything placed in it, stays as it is.
        session.run(config)
        Log.event("people_mask", ["on": on ? 1 : 0])
    }

    /// Hands `body` the people of this frame. False when ARKit has not found any out yet. The
    /// view is only good inside `body`: its pixels are locked for that long.
    @discardableResult
    func read(_ frame: ARFrame, _ body: (PeopleView) -> Void) -> Bool {
        let began = CACurrentMediaTime()
        guard let people = frame.segmentationBuffer, let depth = frame.estimatedDepthData,
              CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32
        else { return false }
        CVPixelBufferLockBaseAddress(people, .readOnly)
        CVPixelBufferLockBaseAddress(depth, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(depth, .readOnly)
            CVPixelBufferUnlockBaseAddress(people, .readOnly)
        }
        guard let peopleBase = CVPixelBufferGetBaseAddress(people), let depthBase = CVPixelBufferGetBaseAddress(depth)
        else { return false }
        let width = CVPixelBufferGetWidth(depth)
        let height = CVPixelBufferGetHeight(depth)
        let peopleWidth = CVPixelBufferGetWidth(people)
        let peopleHeight = CVPixelBufferGetHeight(people)
        let peopleRow = CVPixelBufferGetBytesPerRow(people)
        let depthRow = CVPixelBufferGetBytesPerRow(depth)
        guard width > 0, height > 0 else { return false }
        let person = ARFrame.SegmentationClass.person.rawValue

        body(PeopleView(
            camera: CoreBridging.camera(frame.camera), pose: CoreBridging.pose(frame.camera.transform),
            timeSec: frame.timestamp, width: width, height: height,
            personDepthM: { x, y in
                let column = x * peopleWidth / width
                let row = y * peopleHeight / height
                guard peopleBase.load(fromByteOffset: row * peopleRow + column, as: UInt8.self) == person else { return nil }
                let metres = depthBase.load(fromByteOffset: y * depthRow + x * 4, as: Float32.self)
                return metres.isFinite && metres > 0 ? metres : nil
            }))
        averageMs += ((CACurrentMediaTime() - began) * 1000 - averageMs) / 30
        return true
    }
}
