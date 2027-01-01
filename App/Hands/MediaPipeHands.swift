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
/// (docs/AIM_AND_VISUALS.md §4.5; the user's recording of 2027-01-01 showed Vision running
/// because of this).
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
    /// Long side of the picture MediaPipe gets (T). Its palm detector looks at 192 x 192 and the
    /// landmark model at a 224 x 224 crop of the hand, so more pixels only cost time.
    static let maxLongSide = 960
    private let imageContext = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0
    /// Set once starting failed for these settings; the pipeline then uses Vision.
    private(set) var failed = false

    /// Starts (or restarts) the landmarker when the settings change. False when it cannot run.
    func prepare(_ wanted: Settings) -> Bool {
        if wanted == settings { return landmarker != nil }
        settings = wanted
        landmarker = nil
        lastTimestampMs = -1
        guard let path = Bundle.main.path(forResource: Self.modelName, ofType: "task") else {
            failed = true
            Log.event("mp_start_failed", ["reason": 0])
            return false
        }
        // GPU first when wanted; if that cannot start, the CPU (§4.5).
        for gpu in wanted.gpu ? [true, false] : [false] {
            var options = HandLandmarkerOptions()
            options.baseOptions.modelAssetPath = path
            options.baseOptions.delegate = gpu ? .gpu : .cpu
            options.runningMode = .video
            options.numHands = 1
            options.minHandDetectionConfidence = wanted.minDetect
            options.minHandPresenceConfidence = wanted.minPresence
            options.minTrackingConfidence = wanted.minTracking
            if landmarker == nil {
                do {
                    landmarker = try HandLandmarker(options: options)
                    Log.event("mp_started", ["gpu": gpu ? 1 : 0])
                } catch {
                    Log.event("mp_start_failed", ["reason": 1, "gpu": gpu ? 1 : 0])
                }
            }
        }
        failed = landmarker == nil
        return landmarker != nil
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
            if errorCount == 1 || errorCount % 100 == 0 { Log.event("mp_error", ["count": Double(errorCount)]) }
            return nil
        }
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

enum MediaPipeHandsError: Error {
    /// The camera frame could not be turned into 32BGRA.
    case conversionFailed
}
