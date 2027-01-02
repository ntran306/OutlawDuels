import ARKit
import Core
import RealityKit
import SwiftUI

/// The rear camera through RealityKit's `ARView`, with world tracking and
/// gravity-aligned axes (PLAN.md §5: +Y up on every phone). A three-finger tap
/// anywhere on it calls `onThreeFingerTap` (§1B.6: toggles the log overlay).
/// `onFirstFrame` is called once, when the session has delivered its first frame.
struct ARCameraView: UIViewRepresentable {
    var onThreeFingerTap: () -> Void = {}
    var onFirstFrame: () -> Void = {}
    /// Receives every camera frame for hand and body detection.
    var pipeline: VisionPipeline?
    /// Receives the view so modes can cast rays and place entities.
    var holder: ARViewHolder?
    /// Zoomed in (docs/AIM_AND_VISUALS.md §6): ask for the 1920 x 1440 format at 60 fps
    /// when the phone offers it, so the enlarged picture stays sharper. Read when the view starts.
    var sharpFormat = false

    @MainActor
    final class Coordinator: NSObject {
        var onThreeFingerTap: () -> Void
        var onFirstFrame: () -> Void
        var holder: ARViewHolder?
        private var pollTask: Task<Void, Never>?

        init(onThreeFingerTap: @escaping () -> Void, onFirstFrame: @escaping () -> Void) {
            self.onThreeFingerTap = onThreeFingerTap
            self.onFirstFrame = onFirstFrame
        }

        @objc func handleThreeFingerTap(_ sender: UITapGestureRecognizer) {
            if sender.state == .ended { onThreeFingerTap() }
        }

        /// Checks every 50 ms for the first camera frame; no session delegate needed.
        func watchForFirstFrame(_ view: ARView) {
            pollTask?.cancel()
            pollTask = Task { [weak self, weak view] in
                while !Task.isCancelled {
                    guard let view else { return }
                    if view.session.currentFrame != nil {
                        self?.onFirstFrame()
                        return
                    }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
        }

        func stop() {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(onThreeFingerTap: onThreeFingerTap, onFirstFrame: onFirstFrame)
        coordinator.holder = holder
        return coordinator
    }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        // Lightest settings of PLAN.md §1B.5: nothing in the game uses lighting or reflections.
        view.renderOptions = [
            .disableMotionBlur, .disableDepthOfField, .disableHDR, .disableGroundingShadows,
            .disableFaceMesh, .disablePersonOcclusion, .disableCameraGrain, .disableAREnvironmentLighting,
        ]
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = []
        config.environmentTexturing = .none
        config.isLightEstimationEnabled = false
        // Every format this phone offers, once per session start (docs/AIM_AND_VISUALS.md §9 D0):
        // the zoom of §6 picks a sharper one when the phone has it.
        for (index, format) in ARWorldTrackingConfiguration.supportedVideoFormats.enumerated() {
            Log.event("video_format_offered", [
                "i": Double(index),
                "w": Double(format.imageResolution.width),
                "h": Double(format.imageResolution.height),
                "fps": Double(format.framesPerSecond),
            ])
        }
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats
        let sharp = sharpFormat ? formats.first(where: {
            $0.imageResolution.width == 1920 && $0.imageResolution.height == 1440 && $0.framesPerSecond == 60
        }) : nil
        if let format = sharp ?? formats.first(where: {
            $0.imageResolution.width == 1280 && $0.imageResolution.height == 720 && $0.framesPerSecond == 60
        }) {
            config.videoFormat = format
        }
        Log.event("video_format", [
            "w": Double(config.videoFormat.imageResolution.width),
            "h": Double(config.videoFormat.imageResolution.height),
            "fps": Double(config.videoFormat.framesPerSecond),
        ])
        if let pipeline {
            view.session.delegate = pipeline
            view.session.delegateQueue = pipeline.delegateQueue
        }
        view.session.run(config)

        let tap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleThreeFingerTap(_:)))
        tap.numberOfTouchesRequired = 3
        view.addGestureRecognizer(tap)
        context.coordinator.watchForFirstFrame(view)
        holder?.view = view
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {
        context.coordinator.onThreeFingerTap = onThreeFingerTap
        context.coordinator.onFirstFrame = onFirstFrame
    }

    static func dismantleUIView(_ uiView: ARView, coordinator: Coordinator) {
        coordinator.stop()
        if coordinator.holder?.view === uiView { coordinator.holder?.view = nil }
        uiView.session.pause()
    }
}
