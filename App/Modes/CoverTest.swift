import ARKit
import Core
import RealityKit
import SwiftUI

/// Tries the wall check with one phone (PLAN.md §8.1, test F3): an imaginary opponent stands
/// at a chosen distance on the aim line, and whoever really stands there is checked.
@MainActor
final class CoverTest: NSObject, ObservableObject {
    static let distances = [2.0, 3, 5, 8]

    /// nil = off.
    @Published private(set) var distance: Double?
    @Published private(set) var line = ""
    @Published private(set) var pulls = 0
    @Published private(set) var seen = 0

    /// Called when it starts: the depth test must not run beside it.
    var onStart: (@MainActor () -> Void)?

    private let holder: ARViewHolder
    private let gun: FingerGunModel
    private let tuning: @MainActor () -> Tuning
    private let mask = PeopleMask()
    private var log = CoverLog()
    private var link: CADisplayLink?
    private var lastFrameSec = 0.0
    private var lastLineSec = 0.0

    init(holder: ARViewHolder, gun: FingerGunModel, tuning: @escaping @MainActor () -> Tuning) {
        self.holder = holder
        self.gun = gun
        self.tuning = tuning
        super.init()
    }

    /// Off, 2 m, 3 m, 5 m, 8 m, off.
    func next() {
        let index = distance.flatMap { Self.distances.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        guard index < Self.distances.count else { return stop() }
        if distance == nil { onStart?() }
        distance = Self.distances[index]
        pulls = 0
        seen = 0
        log.reset()
        line = PeopleMask.isSupported ? "WAITING FOR THE CAMERA" : "THIS PHONE CANNOT FIND PEOPLE"
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        guard distance != nil else { return }
        link?.invalidate()
        link = nil
        distance = nil
        if let view = holder.view { mask.set(false, in: view.session) }
    }

    /// A shot was fired, aimed at `aimedAtSec`: judged as in a duel.
    func pulled(aimedAtSec: Double) {
        guard let distance else { return }
        let best = log.best(for: 0, sinceSec: aimedAtSec - tuning().coverWindowMs / 1000)
        pulls += 1
        if best?.cover == .seen { seen += 1 }
        Log.event("cover_pull", [
            "distance": distance, "cover": best.map { Double($0.cover.rawValue) } ?? -1, "area": best?.seenAreaM2 ?? -1,
            "fraction": best?.fraction ?? -1, "personM": best?.personDepthM ?? -1,
        ])
    }

    @objc private func frame(_ sender: CADisplayLink) {
        guard let distance, let view = holder.view, PeopleMask.isSupported else { return }
        mask.set(true, in: view.session)
        guard let frame = view.session.currentFrame, frame.timestamp != lastFrameSec,
              let ray = view.ray(throughViewport: gun.live.frame.aim ?? Vec2(0.5, 0.5))
        else { return }
        lastFrameSec = frame.timestamp
        var reading: CoverReading?
        let began = CACurrentMediaTime()
        mask.read(frame) { people in
            reading = CoverCheck(tuning: tuning()).read(head: ray.point(at: Float(distance)), in: people)
        }
        let ms = (CACurrentMediaTime() - began) * 1000
        if let reading { log.add(reading, for: 0, atSec: frame.timestamp) }
        guard frame.timestamp - lastLineSec >= 0.1 else { return }
        lastLineSec = frame.timestamp
        line = reading.map { Self.text($0, ms: ms) } ?? "NO PEOPLE DATA"
    }

    private static func text(_ reading: CoverReading, ms: Double) -> String {
        let person = reading.personDepthM.map { String(format: "person at %.1f m", $0) } ?? "nobody there"
        return String(format: "%@  %.3f m²  %@  %.1f ms", reading.cover.label, reading.seenAreaM2, person, ms)
    }
}

extension Cover {
    var label: String {
        switch self {
        case .seen: "SEEN"
        case .hidden: "HIDDEN"
        case .obscured: "HAND IN THE WAY"
        }
    }
}

struct CoverTestControls: View {
    @ObservedObject var test: CoverTest

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(test.distance.map { "COVER TEST \(Int($0)) M" } ?? "COVER TEST") { test.next() }
                .buttonStyle(ThemeButtonStyle(kind: .secondary))
                .frame(width: 190)
            if test.distance != nil {
                VStack(alignment: .leading, spacing: 1) {
                    Text(test.line)
                    Text("seen on \(test.seen) of \(test.pulls) shots")
                }
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.hudWhite)
                .hudShadow()
            }
        }
    }
}
