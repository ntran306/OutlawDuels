import ARKit
import Core
import Vision
import simd

/// Converts ARKit and simd types to `Core` types at the boundary (PLAN.md §3.1).
enum CoreBridging {
    static func pose(_ m: simd_float4x4) -> Pose {
        let q = simd_quatf(m)
        let p = m.columns.3
        return Pose(
            position: Vec3(p.x, p.y, p.z),
            rotation: Quat(x: q.imag.x, y: q.imag.y, z: q.imag.z, w: q.real))
    }

    static func camera(_ camera: ARCamera) -> CameraInfo {
        let k = camera.intrinsics
        return CameraInfo(
            fx: Double(k.columns.0.x), fy: Double(k.columns.1.y), cx: Double(k.columns.2.x), cy: Double(k.columns.2.y),
            width: Int(camera.imageResolution.width), height: Int(camera.imageResolution.height))
    }
}

/// A camera frame's pixels, handed from the AR callback to a worker queue.
private struct PixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

/// Runs Apple Vision on the AR camera frames: one hand at 30 Hz, or every frame while the gun is up, and
/// body poses at 10 Hz (PLAN.md §1B.5, §1B.7 `BODY_POSE_HZ`). A frame is skipped, never
/// queued, while the previous result of that detector has not returned.
///
/// It is the `ARSession` delegate; frames arrive on `delegateQueue`. Results are handed
/// to the two callbacks on worker queues, so the callbacks must hop to the main actor.
final class VisionPipeline: NSObject, ARSessionDelegate, HandTracker, @unchecked Sendable {
    typealias BodyCallback = @Sendable (_ sightings: [PlayerSighting], _ frameTimeSec: Double) -> Void
    typealias BarcodeCallback = @Sendable (_ payloads: [String]) -> Void
    /// Every processed hand frame, with or without a hand, for the recorder (PLAN.md §1B.6).
    typealias RecordCallback = @Sendable (_ frame: RecordingFrame, _ camera: CameraInfo) -> Void

    /// `.play`: hand and body detection. `.scan`: only QR codes, at 5 Hz (PLAN.md §6).
    enum Mode: Sendable { case play, scan }

    let delegateQueue = DispatchQueue(label: "outlawduels.arframes", qos: .userInteractive)
    private let handQueue = DispatchQueue(label: "outlawduels.hand", qos: .userInitiated)
    private let bodyQueue = DispatchQueue(label: "outlawduels.body", qos: .utility)
    private let barcodeQueue = DispatchQueue(label: "outlawduels.barcode", qos: .userInitiated)

    private static let bodyIntervalSec = 0.1          // BODY_POSE_HZ 10
    /// 30 Hz with 4 ms of slack, so a 60 fps camera gives every 2nd frame and a 30 fps one
    /// (if the 60 fps video format is not offered) every frame, not 15 Hz.
    private static let handIntervalSec = 1.0 / 30 - 0.004
    private static let barcodeIntervalSec = 0.2       // 5 Hz (T), PLAN.md §6
    private static let jointMinConfidence: Float = 0.3   // BODY_JOINT_MIN_CONF

    /// Vision joints in MediaPipe landmark order 0...20.
    private static let handJoints: [VNHumanHandPoseObservation.JointName] = [
        .wrist,
        .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    private let lock = NSLock()
    private var viewAspect: Float = 390.0 / 844.0
    private var lastHandTime = -Double.infinity
    private var latestCamera: CameraInfo?
    private var handBusy = false
    private var bodyBusy = false
    private var lastBodyTime = 0.0
    private var mode: Mode = .play
    private var barcodeBusy = false
    private var lastBarcodeTime = 0.0
    private var onBarcodes: BarcodeCallback?
    private var onRecord: RecordCallback?
    private var onInterrupted: (@Sendable () -> Void)?
    /// `Tuning.handJointMinConf`: the confidence rule of `VisionHandRecord.sample`.
    private var handMinConfidence: Float = 0.3
    private var handFullRate = false
    private var bodyEnabled = false
    private var onHand: HandResultHandler?
    private var onBodies: BodyCallback?

    // Each request is used only on its own serial queue.
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
        return request
    }()
    private let bodyRequest = VNDetectHumanBodyPoseRequest()
    private let barcodeRequest: VNDetectBarcodesRequest = {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        return request
    }()

    /// `HandTracker`: where hand results go.
    func setHandHandler(_ handler: HandResultHandler?) {
        lock.lock()
        onHand = handler
        lock.unlock()
    }

    func setBodyHandler(_ handler: BodyCallback?) {
        lock.lock()
        onBodies = handler
        lock.unlock()
    }

    func setBarcodeHandler(_ handler: BarcodeCallback?) {
        lock.lock()
        onBarcodes = handler
        lock.unlock()
    }

    func setRecordHandler(_ handler: RecordCallback?) {
        lock.lock()
        onRecord = handler
        lock.unlock()
    }

    /// The camera was taken away: another app, a call. The AR frame goes with it.
    func setInterruptionHandler(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        onInterrupted = handler
        lock.unlock()
    }

    /// Hand detection on every camera frame (60 Hz) instead of every 2nd (docs/FEEL.md §2.2).
    func setHandFullRate(_ on: Bool) {
        lock.lock()
        handFullRate = on
        lock.unlock()
    }

    /// Body detection runs only when another player may be on screen (PLAN.md §1B.7).
    func setBodyEnabled(_ on: Bool) {
        lock.lock()
        bodyEnabled = on
        lock.unlock()
    }

    func setHandMinConfidence(_ value: Float) {
        lock.lock()
        handMinConfidence = value
        lock.unlock()
    }

    func setMode(_ newMode: Mode) {
        lock.lock()
        mode = newMode
        lock.unlock()
    }

    /// Intrinsics and image size of the newest camera frame, for the room-space aim.
    func currentCamera() -> CameraInfo? {
        lock.lock()
        defer { lock.unlock() }
        return latestCamera
    }

    func currentViewAspect() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return viewAspect
    }

    /// Width / height of the screen the camera picture fills.
    func setViewAspect(_ aspect: Float) {
        guard aspect > 0 else { return }
        lock.lock()
        viewAspect = aspect
        lock.unlock()
    }

    func sessionWasInterrupted(_ session: ARSession) {
        lock.lock()
        let handler = onInterrupted
        lock.unlock()
        handler?()
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let time = frame.timestamp
        let pose = CoreBridging.pose(frame.camera.transform)
        let box = PixelBufferBox(buffer: frame.capturedImage)
        let camera = CoreBridging.camera(frame.camera)
        let track: Int
        switch frame.camera.trackingState {
        case .notAvailable: track = 0
        case .limited: track = 1
        case .normal: track = 2
        }

        lock.lock()
        latestCamera = camera
        let aspect = viewAspect
        let playing = mode == .play
        // Every frame while the gun is up (docs/FEEL.md §2.2); otherwise 30 Hz by time.
        let runHand = playing && !handBusy && (handFullRate || time - lastHandTime >= Self.handIntervalSec)
        if runHand {
            handBusy = true
            lastHandTime = time
        }
        let runBody = playing && bodyEnabled && !bodyBusy && time - lastBodyTime >= Self.bodyIntervalSec
        if runBody {
            bodyBusy = true
            lastBodyTime = time
        }
        let runBarcode = mode == .scan && !barcodeBusy && time - lastBarcodeTime >= Self.barcodeIntervalSec
        if runBarcode {
            barcodeBusy = true
            lastBarcodeTime = time
        }
        let handCallback = onHand
        let bodyCallback = onBodies
        let recordCallback = onRecord
        let minConfidence = handMinConfidence
        let barcodeCallback = onBarcodes
        lock.unlock()

        if runBarcode {
            barcodeQueue.async { [self] in
                let payloads = detectBarcodes(box.buffer)
                lock.lock()
                barcodeBusy = false
                lock.unlock()
                if !payloads.isEmpty { barcodeCallback?(payloads) }
            }
        }

        if runHand {
            handQueue.async { [self] in
                let record = detectHandRecord(box.buffer, viewAspect: aspect)
                let sample = record?.sample(timeSec: time, pose: pose, viewAspect: aspect, minConfidence: minConfidence)
                lock.lock()
                handBusy = false
                lock.unlock()
                recordCallback?(RecordingFrame(t: time, pose: pose, vis: record, track: track), camera)
                handCallback?(sample, time)
            }
        }
        if runBody {
            bodyQueue.async { [self] in
                let sightings = detectBodies(box.buffer, viewAspect: aspect)
                lock.lock()
                bodyBusy = false
                lock.unlock()
                bodyCallback?(sightings, time)
            }
        }
    }

    /// Upright image width / height: the rear camera's buffer is landscape, shown in portrait.
    private func uprightAspect(_ buffer: CVPixelBuffer) -> Float {
        Float(CVPixelBufferGetHeight(buffer)) / Float(max(1, CVPixelBufferGetWidth(buffer)))
    }

    /// Vision's hand result with all 21 joints, whatever their confidence, in viewport
    /// units. Nil when no hand was found or a joint is missing from the result.
    private func detectHandRecord(_ buffer: CVPixelBuffer, viewAspect: Float) -> VisionHandRecord? {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .right, options: [:])
        do {
            try handler.perform([handRequest])
        } catch {
            return nil
        }
        guard let observation = handRequest.results?.first,
              let points = try? observation.recognizedPoints(.all)
        else { return nil }

        let imageAspect = uprightAspect(buffer)
        var viewport: [[Float]] = []
        var confidences: [Float] = []
        viewport.reserveCapacity(HandLandmark.count)
        confidences.reserveCapacity(HandLandmark.count)
        for joint in Self.handJoints {
            guard let point = points[joint] else { return nil }
            // Vision points are 0...1 of the upright image, origin bottom-left.
            let image = Vec2(Float(point.location.x), Float(point.location.y))
            let p = ViewportMapping.aspectFill(image, imageAspect: imageAspect, viewAspect: viewAspect)
            viewport.append([p.x, p.y])
            confidences.append(point.confidence)
        }
        let score = confidences.reduce(0, +) / Float(HandLandmark.count)
        return VisionHandRecord(vp: viewport, conf: confidences, right: observation.chirality == .right, score: score)
    }

    private func detectBarcodes(_ buffer: CVPixelBuffer) -> [String] {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .right, options: [:])
        do {
            try handler.perform([barcodeRequest])
        } catch {
            return []
        }
        return (barcodeRequest.results ?? []).compactMap { $0.payloadStringValue }
    }

    private func detectBodies(_ buffer: CVPixelBuffer, viewAspect: Float) -> [PlayerSighting] {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .right, options: [:])
        do {
            try handler.perform([bodyRequest])
        } catch {
            return []
        }
        let imageAspect = uprightAspect(buffer)
        var sightings: [PlayerSighting] = []
        for observation in bodyRequest.results ?? [] {
            guard let points = try? observation.recognizedPoints(.all) else { continue }
            func joint(_ name: VNHumanBodyPoseObservation.JointName) -> BodyJoint? {
                guard let point = points[name] else { return nil }
                let image = Vec2(Float(point.location.x), Float(point.location.y))
                return BodyJoint(
                    point: ViewportMapping.aspectFill(image, imageAspect: imageAspect, viewAspect: viewAspect),
                    confidence: point.confidence)
            }
            if let sighting = BodyAnchor.sighting(
                neck: joint(.neck), leftShoulder: joint(.leftShoulder), rightShoulder: joint(.rightShoulder),
                minConfidence: Self.jointMinConfidence)
            {
                sightings.append(sighting)
            }
        }
        return sightings
    }
}
