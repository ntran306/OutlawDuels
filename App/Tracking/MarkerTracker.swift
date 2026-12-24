import ARKit
import Core
import UIKit

/// Finds the host's marker in the camera picture (PLAN.md §6). ARKit looks for it only while
/// it is wanted: image tracking costs time in every frame.
@MainActor
final class MarkerTracker {
    static let imageName = "sync_marker"
    static let widthMm = 60.0

    private let image: ARReferenceImage? = {
        guard let picture = UIImage(named: MarkerTracker.imageName)?.cgImage else { return nil }
        let image = ARReferenceImage(picture, orientation: .up, physicalWidth: CGFloat(MarkerTracker.widthMm / 1000))
        image.name = MarkerTracker.imageName
        return image
    }()
    private weak var session: ARSession?
    private var isOn = false

    func set(_ on: Bool, in session: ARSession) {
        if self.session !== session {
            self.session = session
            isOn = false
        }
        guard on != isOn, let image, let config = session.configuration as? ARWorldTrackingConfiguration else { return }
        isOn = on
        config.detectionImages = on ? [image] : []
        config.maximumNumberOfTrackedImages = on ? 1 : 0
        // Without options the world, and everything placed in it, stays as it is.
        session.run(config)
        Log.event("marker_search", ["on": on ? 1 : 0])
    }

    /// The marker if this frame shows it. `eye`: the camera's position.
    func find(in frame: ARFrame, eye: Vec3) -> MarkerPose? {
        for case let anchor as ARImageAnchor in frame.anchors where anchor.isTracked {
            let m = anchor.transform
            let centre = Vec3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
            // An image anchor lies in its X-Z plane, so Y is the normal; seen, it points here.
            let up = Vec3(m.columns.1.x, m.columns.1.y, m.columns.1.z)
            let facesEye = up.dot(eye - centre) >= 0
            return MarkerPose(centre: centre, normal: facesEye ? up : -up)
        }
        return nil
    }
}

enum Device {
    /// E.g. "iPhone13,2", the iPhone 12.
    static let model: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()
}
