import Core
import CoreVideo
import Foundation
import MediaPipeTasksVision

/// MediaPipe Hand Landmarker on the AR camera frames (step 0f, docs/AIM_AND_VISUALS.md §4):
/// 21 image points and 21 world landmarks in metres, so the trigger measures are 3D.
///
/// Runs in `.video` mode: synchronous, one call per frame on the hand queue, with MediaPipe
/// tracking the hand box from frame to frame. The landscape sensor buffer goes in as is
/// (no orientation), so the world landmarks keep the sensor image's axes (x right, y down
/// along the landscape picture); the image points are turned upright here.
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
        var options = HandLandmarkerOptions()
        options.baseOptions.modelAssetPath = path
        options.baseOptions.delegate = wanted.gpu ? .gpu : .cpu
        options.runningMode = .video
        options.numHands = 1
        options.minHandDetectionConfidence = wanted.minDetect
        options.minHandPresenceConfidence = wanted.minPresence
        options.minTrackingConfidence = wanted.minTracking
        do {
            landmarker = try HandLandmarker(options: options)
            failed = false
            Log.event("mp_started", ["gpu": wanted.gpu ? 1 : 0])
            return true
        } catch {
            failed = true
            Log.event("mp_start_failed", ["reason": 1, "gpu": wanted.gpu ? 1 : 0])
            return false
        }
    }

    /// One frame. Nil when no hand was found or the call failed.
    func detect(_ buffer: CVPixelBuffer, timeSec: Double, viewAspect: Float) -> MediaPipeHandRecord? {
        guard let landmarker else { return nil }
        // Video mode needs strictly rising timestamps.
        let timestampMs = max(Int((timeSec * 1000).rounded()), lastTimestampMs + 1)
        lastTimestampMs = timestampMs
        let result: HandLandmarkerResult
        do {
            let image = try MPImage(pixelBuffer: buffer)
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
