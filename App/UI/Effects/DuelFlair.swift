import SwiftUI

/// The playful pieces of docs/FEEL.md §4: the revolver cylinder, the streak badge and the
/// bullseye stamp. Flat shapes; Reduce Motion drops every rotation and scale.

/// Ammunition as a revolver cylinder: one chamber per round on a 22 pt circle. It turns one
/// chamber per shot, so a loaded chamber is always next at the top, and spins on to the
/// next full turn when reloaded.
struct CylinderView: View {
    let size: Int
    let rounds: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double

    init(size: Int, rounds: Int) {
        self.size = max(1, size)
        self.rounds = rounds
        // Start in place, e.g. when the HUD returns after a pause.
        _angle = State(initialValue: -Double(max(1, size) - rounds) * 360 / Double(max(1, size)))
    }

    private var step: Double { 360 / Double(size) }
    private var spent: Int { size - rounds }

    var body: some View {
        ZStack {
            Circle()
                .fill(Theme.night.opacity(0.35))
                .frame(width: 34, height: 34)
            Circle()
                .strokeBorder(Theme.hudWhite.opacity(0.6), lineWidth: 1.5)
                .frame(width: 34, height: 34)
            ForEach(0..<size, id: \.self) { index in
                chamber(loaded: index >= spent)
                    .offset(y: -11)
                    .rotationEffect(.degrees(Double(index) * step))
            }
        }
        .rotationEffect(.degrees(reduceMotion ? 0 : angle))
        .frame(width: 34, height: 34)
        .onChange(of: rounds) { old, new in
            if new < old {
                withAnimation(.spring(response: 0.18, dampingFraction: 0.7)) {
                    angle -= Double(old - new) * step
                }
            } else {
                // On to the next full turn: a whole turn from empty, less from part-used.
                let turns = (angle / 360).rounded(.down)
                let target = turns * 360 == angle ? angle - 360 : turns * 360
                withAnimation(.easeOut(duration: 0.24)) { angle = target }
            }
        }
    }

    @ViewBuilder private func chamber(loaded: Bool) -> some View {
        if loaded {
            Circle().fill(Theme.sun).frame(width: 8, height: 8)
        } else {
            Circle().strokeBorder(Theme.hudWhite.opacity(0.7), lineWidth: 1.2).frame(width: 8, height: 8)
        }
    }
}

/// "x3" beside the score, popping 1.3 -> 1.0 in 120 ms. Give it `.id(streak)` so every
/// change pops again.
struct StreakBadge: View {
    let streak: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1.3

    var body: some View {
        Text("x\(streak)")
            .font(Font.custom(Theme.alfaName, fixedSize: 20))
            .foregroundStyle(Theme.sun)
            .hudShadow()
            .scaleEffect(reduceMotion ? 1 : scale)
            .onAppear {
                withAnimation(.easeOut(duration: 0.12)) { scale = 1.0 }
            }
            .accessibilityLabel("Streak \(streak)")
    }
}

/// "BULLSEYE" stamped at -8 degrees: 1.6 -> 1.0 in 90 ms, held 350 ms, gone in 200 ms.
struct BullseyeStamp: View {
    var text = "BULLSEYE"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1.6
    @State private var opacity = 1.0

    var body: some View {
        Text(text)
            .font(Font.custom(Theme.alfaName, fixedSize: 30))
            .foregroundStyle(Theme.sun)
            .outlined()
            .rotationEffect(.degrees(-8))
            .scaleEffect(reduceMotion ? 1 : scale)
            .opacity(opacity)
            .onAppear {
                withAnimation(.easeIn(duration: 0.09)) { scale = 1.0 }
                withAnimation(.easeOut(duration: 0.20).delay(0.44)) { opacity = 0 }
            }
            .accessibilityHidden(true)
    }
}
