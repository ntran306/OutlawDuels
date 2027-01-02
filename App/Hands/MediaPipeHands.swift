import Core
import CoreImage
import CoreVideo
import Foundation
import MediaPipeTasksVision

/// MediaPipe Hand Landmarker on the AR camera frames (step 0f, docs/AIM_AND_VISUALS.md §4):
/// 21 image points and 21 world landmarks in metres, so the trigger measures are 3D.
///
/// Runs in `.video` mode: synchronous, one call per frame on the hand queue, with MediaPipe
/// tracking the hand box from frame to frame. The landscape sensor picture goes in unturned
/// (no orientation), so the world landmarks keep the sensor image's axes (x right, y down
/// along the landscape picture); the image points are turned upright here.
///
/// `MPImage` takes only 32BGRA pixel buffers, and ARKit's are YCbCr 4:2:0, so each frame is
/// converted (and scaled to at most `maxLongSide`) on the GPU with Core Image first
/// (docs/AIM_AND_VISUALS.md §4.5). When it cannot start or keeps failing, `HandEngineLadder`
/// steps down: GPU, CPU, then Apple Vision.
/// Used only on `VisionPipeline`'s hand queue.
final class MediaPipeHands {
    struct Settings: Equatable {
        var gpu = true
        var minDetect: Float = 0.5
        var minPresence: Float = 0.5
        var minTracking: Float = 0.5
    }

    static let modelName = "hand_landmarker"

    private var landmarker: HandLandmarker?
    private var settings: Settings?
    private var lastTimestampMs = -1
    private var errorCount = 0
    private var ladder = HandEngineLadder(gpu: true)
    private(set) var status = HandTrackerStatus(engine: .mediaPipeGPU)
    /// Long side of the picture MediaPipe gets (T). Its palm detector looks at 192 x 192 and the
    /// landmark model at a 224 x 224 crop of the hand, so more pixels only cost time.
    static let maxLongSide = 960
    private let imageContext = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    /// Starts (or restarts) the landmarker when the settings change or an engine gave up. False
    /// when it cannot run: use Vision.
    func prepare(_ wanted: Settings) -> Bool {
        if wanted != settings {
            settings = wanted
            landmarker = nil
            ladder = HandEngineLadder(gpu: wanted.gpu)
            status.problem = nil
        }
        while landmarker == nil, ladder.engine != .vision {
            let engine = ladder.engine
            do {
                landmarker = try start(wanted, gpu: engine == .mediaPipeGPU)
                lastTimestampMs = -1
                Log.message("mp_started", engine.rawValue)
            } catch {
                status.problem = error.localizedDescription
                Log.message("mp_start_failed", "\(engine.rawValue): \(error.localizedDescription)")
                ladder.startFailed()
            }
        }
        status.engine = ladder.engine
        return landmarker != nil
    }

    private func start(_ wanted: Settings, gpu: Bool) throws -> HandLandmarker {
        guard let path = Bundle.main.path(forResource: Self.modelName, ofType: "task") else {
            throw MediaPipeHandsError.modelMissing
        }
        var options = HandLandmarkerOptions()
        options.baseOptions.modelAssetPath = path
        options.baseOptions.delegate = gpu ? .gpu : .cpu
        options.runningMode = .video
        options.numHands = 1
        options.minHandDetectionConfidence = wanted.minDetect
        options.minHandPresenceConfidence = wanted.minPresence
        options.minTrackingConfidence = wanted.minTracking
        return try HandLandmarker(options: options)
    }

    /// The frame as 32BGRA, at most `maxLongSide` long; the buffer itself when it already is.
    private func bgraPicture(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        if CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA { return buffer }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let scale = min(1, Double(Self.maxLongSide) / Double(max(1, max(width, height))))
        let outWidth = max(1, Int((Double(width) * scale).rounded()))
        let outHeight = max(1, Int((Double(height) * scale).rounded()))
        if pool == nil || outWidth != poolWidth || outHeight != poolHeight {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: outWidth,
                kCVPixelBufferHeightKey as String: outHeight,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
            pool = created
            poolWidth = outWidth
            poolHeight = outHeight
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else { return nil }
        let picture = CIImage(cvPixelBuffer: buffer).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        imageContext.render(picture, to: out)
        return out
    }

    /// One frame. Nil when no hand was found or the call failed.
    func detect(_ buffer: CVPixelBuffer, timeSec: Double, viewAspect: Float) -> MediaPipeHandRecord? {
        guard let landmarker else { return nil }
        // Video mode needs strictly rising timestamps.
        let timestampMs = max(Int((timeSec * 1000).rounded()), lastTimestampMs + 1)
        lastTimestampMs = timestampMs
        let result: HandLandmarkerResult
        do {
            guard let picture = bgraPicture(buffer) else { throw MediaPipeHandsError.conversionFailed }
            let image = try MPImage(pixelBuffer: picture)
            result = try landmarker.detect(videoFrame: image, timestampInMilliseconds: timestampMs)
        } catch {
            // A failed call looks like a lost hand on screen; log it so the two can be told
            // apart (docs/AIM_AND_VISUALS.md §4.4): the first, then every 100th.
            errorCount += 1
            if errorCount == 1 || errorCount % 100 == 0 {
                Log.message("mp_error", "\(errorCount): \(error.localizedDescription)")
            }
            status.problem = error.localizedDescription
            if ladder.callFailed() {
                // `prepare` starts the next engine for the next frame.
                self.landmarker = nil
                Log.message("mp_gave_up", "now \(ladder.engine.rawValue): \(error.localizedDescription)")
            }
            return nil
        }
        ladder.callWorked()
        guard let points = result.landmarks.first, points.count == HandLandmark.count,
              let world = result.worldLandmarks.first, world.count == HandLandmark.count
        else { return nil }

        let sensorWidth = Float(CVPixelBufferGetWidth(buffer))
        let sensorHeight = Float(CVPixelBufferGetHeight(buffer))
        let uprightAspect = sensorHeight / max(1, sensorWidth)
        var viewport: [[Float]] = []
        viewport.reserveCapacity(HandLandmark.count)
        for point in points {
            let upright = ViewportMapping.uprightFromSensor(Vec2(Float(point.x), Float(point.y)))
            let p = ViewportMapping.aspectFill(upright, imageAspect: uprightAspect, viewAspect: viewAspect)
            viewport.append([p.x, p.y])
        }
        let category = result.handedness.first?.first
        let name: String? = category?.categoryName
        let score = Float(category?.score ?? 1)
        return MediaPipeHandRecord(
            vp: viewport,
            w: world.map { [Float($0.x), Float($0.y), Float($0.z)] },
            score: score,
            // MediaPipe assumes a mirrored selfie picture; the rear camera's is not mirrored.
            right: name == "Left")
    }
}

enum MediaPipeHandsError: LocalizedError {
    /// The camera frame could not be turned into 32BGRA.
    case conversionFailed
    /// tools/fetch_models.sh did not run before the build.
    case modelMissing

    var errorDescription: String? {
        switch self {
        case .conversionFailed: "camera frame not converted to BGRA"
        case .modelMissing: "hand_landmarker.task is not in the app"
        }
    }
}
