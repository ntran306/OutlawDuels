import ARKit
import Core
import RealityKit
import SwiftUI

/// Measures what the LiDAR sensor can do on this phone (docs/DEPTH.md L0): the distance in the
/// middle of the picture and at the palm, how often and at what cost. Changes nothing in the
/// game. Every reading also goes into `Documents/telemetry/depth_<unixMs>.jsonl`.
@MainActor
final class DepthTest: NSObject, ObservableObject {
    enum Mode { case off, depth, depthAndPeople }

    @Published private(set) var mode: Mode = .off
    @Published private(set) var lines: [String] = []
    /// Name of the last file written, for the player to find in the Files app.
    @Published private(set) var saved: String?
    /// Called when it starts: the other camera test must not run beside it.
    var onStart: (@MainActor () -> Void)?

    private static let readingSec = 0.1
    /// 10 minutes.
    private static let maxRecords = 6000

    private let holder: ARViewHolder
    private let gun: FingerGunModel
    private let fps: FpsMeter
    private var link: CADisplayLink?
    private var records: [String] = []
    private var lastFrameSec = 0.0
    private var lastReadingSec = 0.0
    private var lastLogSec = 0.0
    private var windowStartSec = 0.0
    private var mapsInWindow = 0
    private var hz = 0.0
    private var ms = 0.0

    init(holder: ARViewHolder, gun: FingerGunModel, fps: FpsMeter) {
        self.holder = holder
        self.gun = gun
        self.fps = fps
        super.init()
    }

    private static func semantics(_ mode: Mode) -> ARConfiguration.FrameSemantics {
        switch mode {
        case .off: []
        case .depth: [.sceneDepth]
        case .depthAndPeople: [.sceneDepth, .personSegmentationWithDepth]
        }
    }

    /// Off, depth, depth with people detection, off.
    func next() {
        switch mode {
        case .off:
            onStart?()
            saved = nil
            records = []
            begin(.depth)
        case .depth: begin(.depthAndPeople)
        case .depthAndPeople: stop()
        }
    }

    private func begin(_ wanted: Mode) {
        mode = wanted
        windowStartSec = 0
        mapsInWindow = 0
        hz = 0
        ms = 0
        guard ARWorldTrackingConfiguration.supportsFrameSemantics(Self.semantics(wanted)) else {
            lines = [wanted == .depth ? "THIS PHONE HAS NO LIDAR" : "NOT TOGETHER WITH PEOPLE DETECTION"]
            Log.event("depth_unsupported", ["people": wanted == .depthAndPeople ? 1 : 0])
            return
        }
        lines = ["WAITING FOR THE SENSOR"]
        run(Self.semantics(wanted))
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        guard mode != .off else { return }
        link?.invalidate()
        link = nil
        mode = .off
        lines = []
        run([])
        save()
    }

    /// Without options the world, and everything placed in it, stays as it is.
    private func run(_ semantics: ARConfiguration.FrameSemantics) {
        guard let session = holder.view?.session, let config = session.configuration as? ARWorldTrackingConfiguration,
              config.frameSemantics != semantics
        else { return }
        config.frameSemantics = semantics
        session.run(config)
        Log.event("depth_test", ["mode": Double(semantics.rawValue)])
    }

    private func save() {
        guard !records.isEmpty else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("telemetry", isDirectory: true)
        let name = "depth_\(Int64(Date().timeIntervalSince1970 * 1000)).jsonl"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let text = records.joined(separator: "\n") + "\n"
            try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .atomic)
            saved = name
            Log.message("depth_saved", "\(name), \(records.count) lines")
        } catch {
            saved = nil
            Log.message("depth_save_failed", error.localizedDescription)
        }
        records = []
    }

    @objc private func frame(_ sender: CADisplayLink) {
        guard mode != .off, let frame = holder.view?.session.currentFrame, frame.timestamp != lastFrameSec else { return }
        lastFrameSec = frame.timestamp
        let now = frame.timestamp
        if frame.sceneDepth != nil { mapsInWindow += 1 }
        if windowStartSec == 0 {
            windowStartSec = now
            mapsInWindow = 0
        } else if now - windowStartSec >= 1 {
            hz = Double(mapsInWindow) / (now - windowStartSec)
            windowStartSec = now
            mapsInWindow = 0
        }
        guard now - lastReadingSec >= Self.readingSec else { return }
        lastReadingSec = now
        guard let depth = frame.sceneDepth else {
            lines = ["NO DEPTH YET"]
            return
        }
        read(depth, now: now)
    }

    private func read(_ depth: ARDepthData, now: Double) {
        let map = depth.depthMap
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else {
            lines = ["UNKNOWN DEPTH FORMAT"]
            return
        }
        let sample = gun.lastSample.flatMap { now - $0.captureTimeSec < 0.2 ? $0 : nil }
        let camera = gun.pipeline.currentCamera().map {
            PortraitCamera(camera: $0, viewAspect: gun.pipeline.currentViewAspect())
        }
        let began = CACurrentMediaTime()
        var middle: DepthReading?
        var palm: DepthReading?
        withView(map, depth.confidenceMap) { view in
            middle = DepthProbe.read(at: Vec2(0.5, 0.5), radius: 2, in: view)
            if let sample, let camera { palm = DepthProbe.palm(viewport: sample.viewport, camera: camera, in: view) }
        }
        ms = (CACurrentMediaTime() - began) * 1000
        // Only MediaPipe's points have a depth of their own; Vision's are flat.
        var handSizeM: Double?
        if let sample, let camera, sample.worldM.contains(where: { abs($0.z) > 1e-5 }) {
            handSizeM = FingerRay.solve(sample, camera: camera).map { Double($0.palmDepthM) }
        }
        let heat = ProcessInfo.processInfo.thermalState.rawValue
        let record = DepthLine(
            t: now, middle: middle, palm: palm, handSizeM: handSizeM, hz: hz, ms: ms, fps: fps.fps, heat: heat,
            people: mode == .depthAndPeople)
        if records.count < Self.maxRecords { records.append(record.jsonLine()) }

        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        lines = [
            String(format: "depth %dx%d  %.0f Hz  %.1f ms  heat %d", width, height, hz, ms, heat),
            "middle " + Self.text(middle),
            "palm   " + Self.text(palm) + (palm.map { "  \($0.points)/5" } ?? "")
                + (handSizeM.map { String(format: "  by size %.2f m", $0) } ?? ""),
        ]
        guard now - lastLogSec >= 5 else { return }
        lastLogSec = now
        Log.event("depth", [
            "w": Double(width), "h": Double(height), "hz": hz, "ms": ms, "fps": fps.fps, "heat": Double(heat),
            "middleM": middle?.metres ?? -1, "palmM": palm?.metres ?? -1, "handSizeM": handSizeM ?? -1,
            "people": mode == .depthAndPeople ? 1 : 0,
        ])
    }

    /// The view is only good inside `body`: its pixels are locked for that long.
    private func withView(_ map: CVPixelBuffer, _ confidence: CVPixelBuffer?, _ body: (DepthView) -> Void) {
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        if let confidence { CVPixelBufferLockBaseAddress(confidence, .readOnly) }
        defer { if let confidence { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) } }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let row = CVPixelBufferGetBytesPerRow(map)
        // Only a confidence map of the same size can be read with the same coordinates.
        let sameSize = confidence.map { CVPixelBufferGetWidth($0) == width && CVPixelBufferGetHeight($0) == height } ?? false
        let confidenceBase = sameSize ? confidence.flatMap { CVPixelBufferGetBaseAddress($0) } : nil
        let confidenceRow = confidence.map { CVPixelBufferGetBytesPerRow($0) } ?? 0
        body(DepthView(
            width: width, height: height,
            metres: { x, y in
                let metres = base.load(fromByteOffset: y * row + x * 4, as: Float32.self)
                return metres.isFinite && metres > 0 ? metres : nil
            },
            confidence: { x, y in
                guard let confidenceBase else { return .low }
                return DepthConfidence(rawValue: confidenceBase.load(fromByteOffset: y * confidenceRow + x, as: UInt8.self)) ?? .low
            }))
    }

    private static func text(_ reading: DepthReading?) -> String {
        guard let reading else { return "-" }
        let confidence = switch reading.confidence {
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        }
        return String(format: "%.2f m  +-%.2f  %@", reading.metres, reading.spreadM / 2, confidence)
    }
}

struct DepthTestControls: View {
    @ObservedObject var test: DepthTest

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(title) { test.next() }
                .buttonStyle(ThemeButtonStyle(kind: .secondary))
                .frame(width: 190)
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(test.lines.enumerated()), id: \.offset) { Text($0.element) }
                if let saved = test.saved { Text("saved \(saved)") }
            }
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.hudWhite)
            .hudShadow()
        }
    }

    private var title: String {
        switch test.mode {
        case .off: "DEPTH TEST"
        case .depth: "DEPTH ON"
        case .depthAndPeople: "DEPTH + PEOPLE"
        }
    }
}

/// Marks the middle of the picture, which is what the test measures.
struct DepthTestMark: View {
    @ObservedObject var test: DepthTest

    var body: some View {
        if test.mode != .off {
            ZStack {
                Rectangle().frame(width: 22, height: 1.5)
                Rectangle().frame(width: 1.5, height: 22)
            }
            .foregroundStyle(Theme.sun)
            .hudShadow()
            // The whole screen, as the camera picture: the safe area's middle is a little higher.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
