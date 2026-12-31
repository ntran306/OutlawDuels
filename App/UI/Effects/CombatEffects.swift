import Core
import SwiftUI

/// The effects of docs/GUI.md §5.1: flat shapes, opacity/scale/offset/rotation only,
/// cartoony and never bloody.

/// One shot's effects: where the finger was (muzzle) and where the shot aimed (impact),
/// both in viewport units with the origin bottom-left.
struct ShotFx: Identifiable, Equatable {
    let id: Int
    let muzzle: Vec2
    let impact: Vec2
    let spinDeg: Double
    /// The finger's direction on screen, knuckle to tip, viewport units (zero = unknown).
    var muzzleDir = Vec2(0, 0)

    /// Screen angle of the finger in degrees (SwiftUI: 0 = right, 90 = down). With no
    /// direction, from the muzzle toward the impact; failing that, straight up.
    func angleDeg(width: CGFloat, height: CGFloat) -> Double {
        var dx = CGFloat(muzzleDir.x) * width
        var dy = -CGFloat(muzzleDir.y) * height
        if dx * dx + dy * dy < 1 {
            dx = CGFloat(impact.x - muzzle.x) * width
            dy = -CGFloat(impact.y - muzzle.y) * height
        }
        if dx * dx + dy * dy < 1 { return -90 }
        return Double(atan2(dy, dx)) * 180 / .pi
    }
}

/// An n-point star; `innerRatio` is the inner radius over the outer radius.
struct StarburstShape: Shape {
    var points = 8
    var innerRatio: CGFloat = 0.39

    func path(in rect: CGRect) -> Path {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * innerRatio
        var path = Path()
        for i in 0..<(points * 2) {
            let radius = i % 2 == 0 ? outer : inner
            let angle = Double(i) * .pi / Double(points) - .pi / 2
            let p = CGPoint(x: centre.x + radius * CGFloat(cos(angle)), y: centre.y + radius * CGFloat(sin(angle)))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }
}

/// A cone of fire out of the fingertip (docs/AIM_AND_VISUALS.md §5.2): a starburst
/// stretched to 54 x 34 pt along the finger, its base at the tip, with a `sunCore` centre.
/// Scale 0.5 -> 1.15 in 30 ms, then gone by 110 ms. `angleDeg` is the finger's screen angle.
struct MuzzleFlash: View {
    let spinDeg: Double
    var angleDeg: Double = -90
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 0.5
    @State private var opacity = 1.0

    static let length: CGFloat = 54
    static let width: CGFloat = 34

    var body: some View {
        ZStack {
            StarburstShape(points: 9, innerRatio: 0.42)
                .fill(Theme.sun)
                .rotationEffect(.degrees(spinDeg))
                .frame(width: Self.width, height: Self.width)
                .scaleEffect(x: Self.length / Self.width, y: 1)
            Circle()
                .fill(Theme.sunCore)
                .frame(width: 14, height: 14)
                .offset(x: -Self.length * 0.18)
        }
        .frame(width: Self.length, height: Self.width)
        .scaleEffect(reduceMotion ? 1 : scale, anchor: .leading)
        .offset(x: Self.length / 2 - 4)
        .rotationEffect(.degrees(angleDeg))
        .opacity(opacity)
        .onAppear {
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.10)) { opacity = 0 }
                return
            }
            withAnimation(.easeOut(duration: 0.03)) { scale = 1.15 }
            withAnimation(.easeIn(duration: 0.08).delay(0.03)) { opacity = 0 }
        }
    }
}

/// The shot's streak from the muzzle to the impact, both in the parent's points: 3 pt cream,
/// its tail running up to the impact as it fades, gone within 80 ms (§5.2).
struct TracerStreak: View {
    let from: CGPoint
    let to: CGPoint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var done = false

    var body: some View {
        Path { path in
            path.move(to: from)
            path.addLine(to: to)
        }
        .trim(from: done && !reduceMotion ? 0.7 : 0, to: 1)
        .stroke(Theme.cream, style: StrokeStyle(lineWidth: 3, lineCap: .round))
        .opacity(done ? 0 : 0.9)
        .onAppear {
            withAnimation(.easeOut(duration: 0.08)) { done = true }
        }
    }
}

/// Three cream discs drifting up and out, growing and fading over 450 ms.
struct SmokePuff: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var done = false

    private static let puffs: [(size: CGFloat, dx: CGFloat, dy: CGFloat)] = [(10, -8, -22), (14, 2, -26), (8, 9, -18)]

    var body: some View {
        ZStack {
            ForEach(0..<Self.puffs.count, id: \.self) { i in
                let puff = Self.puffs[i]
                Circle()
                    .fill(Theme.cream.opacity(0.35))
                    .frame(width: puff.size, height: puff.size)
                    .scaleEffect(reduceMotion ? 1 : (done ? 1.4 : 0.6))
                    .offset(x: done && !reduceMotion ? puff.dx : 0, y: done && !reduceMotion ? puff.dy : 0)
            }
        }
        .opacity(done ? 0 : 1)
        .onAppear {
            // 20 ms after the flash (docs/FEEL.md §1: layered timing).
            withAnimation(.easeOut(duration: 0.45).delay(0.02)) { done = true }
        }
    }
}

/// Dust discs flying out and a ring growing at the impact point, after `delay`.
struct ImpactPuff: View {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var dustDone = false
    @State private var ringDone = false

    private static let sizes: [CGFloat] = [5, 7, 4, 6, 5, 7]
    private static let jitterDeg: [Double] = [8, -12, 15, -5, 11, -14]

    var body: some View {
        ZStack {
            ForEach(0..<6, id: \.self) { i in
                let angle = (Double(i) * 60 + Self.jitterDeg[i]) * .pi / 180
                let distance: CGFloat = reduceMotion ? 22 : (dustDone ? 22 : 4)
                Circle()
                    .fill(Theme.dust)
                    .frame(width: Self.sizes[i], height: Self.sizes[i])
                    .offset(x: distance * CGFloat(cos(angle)), y: distance * CGFloat(sin(angle)))
                    .opacity(dustDone ? 0 : 1)
            }
            ZStack {
                Circle().stroke(Theme.night.opacity(0.4), lineWidth: 3)
                Circle().stroke(Theme.cream, lineWidth: 1.5)
            }
            .frame(width: 28, height: 28)
            .scaleEffect(reduceMotion || ringDone ? 1 : 6.0 / 28.0)
            .opacity(ringDone ? 0 : 0.9)
        }
        .opacity(shown ? 1 : 0)
        .task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            shown = true
            withAnimation(.easeOut(duration: 0.30)) { dustDone = true }
            withAnimation(.easeOut(duration: 0.22)) { ringDone = true }
        }
    }
}

/// Red screen edges: clear in the middle, `danger` toward the corners. No blur, no texture.
struct DamageVignette: View {
    let opacity: Double
    /// Where the red starts, as a fraction of the half-diagonal.
    let inner: Double

    var body: some View {
        GeometryReader { geo in
            let half = (geo.size.width * geo.size.width + geo.size.height * geo.size.height).squareRoot() / 2
            RadialGradient(
                colors: [Theme.danger.opacity(0), Theme.danger],
                center: .center,
                startRadius: half * CGFloat(inner),
                endRadius: half)
        }
        .opacity(opacity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Opacity x 0.85 <-> 1.0, 625 ms each way, while `active` and Reduce Motion is off.
struct Breathing: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content.phaseAnimator([1.0, 0.85]) { view, phase in
                view.opacity(phase)
            } animation: { _ in
                .easeInOut(duration: 0.625)
            }
        } else {
            content
        }
    }
}

/// Horizontal shake: `cycles` full swings of `amplitude` points as `progress` goes 0 -> 1
/// (animate it by +1 per shake).
struct ShakeEffect: GeometryEffect {
    var amplitude: CGFloat
    var cycles: CGFloat
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: amplitude * sin(progress * .pi * 2 * cycles), y: 0))
    }
}

/// One target hit: where it was aimed, the points and whether it was the bull.
struct HitFx: Identifiable, Equatable {
    let id: Int
    let point: Vec2
    let points: Int
    let bull: Bool
}

/// Four ticks around the shot, white or `sun` on a bull: scale 1.3 -> 1.0 in 80 ms, gone at
/// 120 ms (GUI.md §5.1).
struct HitMarker: View {
    let bull: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1.3
    @State private var opacity = 1.0

    var body: some View {
        ZStack {
            ForEach(0..<4, id: \.self) { i in
                Capsule()
                    .fill(bull ? Theme.sun : Theme.hudWhite)
                    .frame(width: 7, height: 2)
                    .offset(x: 10 + 3.5)
                    .rotationEffect(.degrees(45 + Double(i) * 90))
            }
        }
        .frame(width: 40, height: 40)
        .hudShadow()
        .scaleEffect(reduceMotion ? 1 : scale)
        .opacity(opacity)
        .onAppear {
            withAnimation(.easeOut(duration: 0.08)) { scale = 1.0 }
            withAnimation(.easeIn(duration: 0.04).delay(0.08)) { opacity = 0 }
        }
    }
}

/// "+10" in Alfa Slab rising 24 pt and fading over 600 ms; `sun` on a bull, `cream` otherwise.
struct PointsFloat: View {
    let points: Int
    let bull: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var done = false

    var body: some View {
        Text("+\(points)")
            .font(Font.custom(Theme.alfaName, fixedSize: bull ? 32 : 26))
            .foregroundStyle(bull ? Theme.sun : Theme.cream)
            .shadow(color: Theme.night, radius: 0, x: 1.5, y: 1.5)
            .shadow(color: Theme.night, radius: 0, x: -1.5, y: -1.5)
            .offset(y: done && !reduceMotion ? -24 : 0)
            .opacity(done ? 0 : 1)
            .onAppear {
                withAnimation(.easeOut(duration: 0.6)) { done = true }
            }
            .accessibilityHidden(true)
    }
}
