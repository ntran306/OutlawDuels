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

/// Runs the hand tracker on the AR camera frames (MediaPipe, or Apple Vision when MediaPipe is
/// off or cannot start; docs/AIM_AND_VISUALS.md §4), and Apple Vision for the rest: one hand at
/// the rate of `HandRate` and, when
/// wanted, body poses at 10 Hz (PLAN.md §10.8, §1B.7 `BODY_POSE_HZ`). A frame is skipped, never
/// queued, while the previous result of that detector has not returned.
///
/// It is the `ARSession` delegate; frames arrive on `delegateQueue`. Results are handed
/// to the two callbacks on worker queues, so the callbacks must hop to the main actor.
final class VisionPipeline: NSObject, ARSessionDelegate, HandTracker, @unchecked Sendable {
    typealias BodyCallback = @Sendable (_ sightings: [PlayerSighting], _ frameTimeSec: Double) -> Void
    typealias BarcodeCallback = @Sendable (_ payloads: [String]) -> Void
    /// Every processed hand frame, with or without a hand, for the recorder (PLAN.md §1B.6).
    typealias RecordCallback = @Sendable (_ frame: RecordingFrame, _ camera: CameraInfo) -> Void

    /// `.play`: hand and body detection. `.scan`: only QR codes, at 10 Hz (PLAN.md §6).
    /// `.idle`: nothing, where nobody can shoot.
    enum Mode: Sendable { case play, scan, idle }

    let delegateQueue = DispatchQueue(label: "outlawduels.arframes", qos: .userInteractive)
    private let handQueue = DispatchQueue(label: "outlawduels.hand", qos: .userInitiated)
    private let bodyQueue = DispatchQueue(label: "outlawduels.body", qos: .utility)
    private let barcodeQueue = DispatchQueue(label: "outlawduels.barcode", qos: .userInitiated)

    private static let bodyIntervalSec = 0.1          // BODY_POSE_HZ 10
    /// So a 60 fps camera gives every 2nd frame at 30 Hz, and a 30 fps one (if the 60 fps video
    /// format is not offered) every frame, not 15 Hz.
    private static let slackSec = 0.004
    private static let barcodeIntervalSec = 0.1       // 10 Hz (T), PLAN.md §10.8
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
    private var handIntervalSec = 1.0 / 30 - VisionPipeline.slackSec
    private var handCost = (sumSec: 0.0, count: 0)
    private var bodyEnabled = false
    private var onHand: HandResultHandler?
    private var onBodies: BodyCallback?
    /// docs/AIM_AND_VISUALS.md §4: MediaPipe when wanted and it starts, else Vision.
    private var useMediaPipe = true
    private var mediaPipeSettings = MediaPipeHands.Settings()
    /// Used only on `handQueue`.
    private let mediaPipe = MediaPipeHands()
    /// Which tracker gave the last hand result: true = MediaPipe. Read by the debug readout.
    private var lastWasMediaPipe = false
    /// MediaPipe was wanted but could not start, so Vision gave the last result.
    private var lastMediaPipeFailed = false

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

    /// How often to look for the hand; 60 is every camera frame. Never less than 30 while
    /// recording, so all recordings are alike.
    func setHandRate(_ hz: Double) {
        lock.lock()
        handIntervalSec = hz >= 60 ? 0 : 1 / max(1, hz) - Self.slackSec
        lock.unlock()
    }

    /// What one hand result has cost on average since the last call, ms; nil without any.
    func takeHandCostMs() -> Double? {
        lock.lock()
        defer {
            handCost = (0, 0)
            lock.unlock()
        }
        return handCost.count > 0 ? handCost.sumSec / Double(handCost.count) * 1000 : nil
    }

    /// Body detection runs only when another player may be on screen (PLAN.md §1B.7).
    func setBodyEnabled(_ on: Bool) {
        lock.lock()
        bodyEnabled = on
        lock.unlock()
    }

    /// docs/AIM_AND_VISUALS.md §4: `Tuning.handTracker` and the MediaPipe settings.
    func setHandTracker(mediaPipe: Bool, settings: MediaPipeHands.Settings) {
        lock.lock()
        useMediaPipe = mediaPipe
        mediaPipeSettings = settings
        lock.unlock()
    }

    /// True when the last hand result came from MediaPipe.
    func handTrackerIsMediaPipe() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return lastWasMediaPipe
    }

    /// True when MediaPipe was wanted for the last hand result but could not start.
    func mediaPipeFailed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return lastMediaPipeFailed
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
        let interval = onRecord == nil ? handIntervalSec : min(handIntervalSec, 1.0 / 30 - Self.slackSec)
        let runHand = playing && !handBusy && time - lastHandTime >= interval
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
        let wantsMediaPipe = useMediaPipe
        let mpSettings = mediaPipeSettings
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
                let began = CACurrentMediaTime()
                // MediaPipe's 3D points when it runs (§4); Vision's 2D ones otherwise.
                let usesMediaPipe = wantsMediaPipe && mediaPipe.prepare(mpSettings)
                var visionRecord: VisionHandRecord?
                var mpRecord: MediaPipeHandRecord?
                let sample: HandPoseSample?
                if usesMediaPipe {
                    mpRecord = mediaPipe.detect(box.buffer, timeSec: time, viewAspect: aspect)
                    sample = mpRecord?.sample(timeSec: time, pose: pose)
                } else {
                    visionRecord = detectHandRecord(box.buffer, viewAspect: aspect)
                    sample = visionRecord?.sample(timeSec: time, pose: pose, viewAspect: aspect, minConfidence: minConfidence)
                }
                lock.lock()
                handBusy = false
                handCost.sumSec += CACurrentMediaTime() - began
                handCost.count += 1
                lastWasMediaPipe = usesMediaPipe
                lastMediaPipeFailed = wantsMediaPipe && !usesMediaPipe
                let isWanted = mode == .play
                lock.unlock()
                guard isWanted else { return }
                recordCallback?(RecordingFrame(t: time, pose: pose, vis: visionRecord, track: track, mp: mpRecord), camera)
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
