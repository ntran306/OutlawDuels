import SwiftUI

/// "3", "2", "1" at 0 / 800 / 1600 ms; weapons live and "DRAW" at 2400 ms (GUI.md §6).
struct CountdownView: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var digit = ""
    @State private var scale = 1.4
    @State private var opacity = 0.0

    var body: some View {
        Text(digit)
            .font(Theme.countdown)
            .foregroundStyle(Theme.cream)
            .outlined()
            .scaleEffect(scale)
            .opacity(opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task { await run() }
    }

    /// Between phones the host's count is already under way when it shows here, so it ends
    /// with the host's and not 2.4 s from now.
    private func run() async {
        let elapsed = min(2.4, model.duel.countElapsedSec)
        let start: ContinuousClock.Instant = .now - .seconds(elapsed)
        for (index, text) in ["3", "2", "1"].enumerated() {
            let end: ContinuousClock.Instant = start + .milliseconds(800 * (index + 1))
            // Too short to be read.
            if ContinuousClock.now.duration(to: end) < .milliseconds(200) { continue }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                digit = text
                scale = reduceMotion ? 1.0 : 1.4
                opacity = 0
            }
            model.audio.play(.countTick)
            try? await Task.sleep(nanoseconds: 20_000_000)
            withAnimation(.easeOut(duration: 0.18)) {
                scale = 1.0
                opacity = 1
            }
            try? await Task.sleep(until: end - .milliseconds(150), clock: .continuous)
            withAnimation(.linear(duration: 0.15)) { opacity = 0 }
            try? await Task.sleep(until: end, clock: .continuous)
            if Task.isCancelled { return }
        }
        try? await Task.sleep(until: start + .milliseconds(2400), clock: .continuous)
        if Task.isCancelled { return }
        model.audio.play(.countDraw)
        model.send(.countdownFinished)
    }
}

/// Pause (GUI.md §4): a night 70 % scrim over the camera. Settings from here is pass 2.
struct PauseView: View {
    @ObservedObject var model: AppModel
    /// Between phones there is no pause.
    private var isShared: Bool { model.game == .friendDuel }

    var body: some View {
        ZStack {
            Theme.night.opacity(0.70).ignoresSafeArea()
            VStack(spacing: Theme.s3) {
                Spacer()
                Text(isShared ? "MENU" : "PAUSED")
                    .font(Theme.title)
                    .tracking(28 * 0.02)
                    .foregroundStyle(Theme.cream)
                if isShared {
                    Text("THE DUEL GOES ON")
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.cream)
                }
                Spacer().frame(height: Theme.s6)
                Button("RESUME") { model.send(.tapResume) }
                    .buttonStyle(ThemeButtonStyle(kind: .primary))
                if isShared, model.duel.canRescan {
                    Button("SCAN THE HOST AGAIN") { model.duel.rescan() }
                        .buttonStyle(ThemeButtonStyle(kind: .secondary))
                }
                Button("LEAVE") { model.send(.tapLeave) }
                    .buttonStyle(ThemeButtonStyle(kind: .tertiary(Theme.danger)))
                Spacer().frame(height: 96)
            }
            .padding(.horizontal, Theme.sideMargin)
        }
    }
}

extension View {
    /// The one shadow every HUD item gets for legibility on any room (GUI.md §5).
    func hudShadow() -> some View {
        shadow(color: Theme.night.opacity(0.7), radius: 1.5, x: 0, y: 1)
    }

    /// A 2 pt hard outline in night, drawn as four offset copies.
    func outlined() -> some View {
        self
            .shadow(color: Theme.night, radius: 0, x: 2, y: 2)
            .shadow(color: Theme.night, radius: 0, x: -2, y: -2)
            .shadow(color: Theme.night, radius: 0, x: 2, y: -2)
            .shadow(color: Theme.night, radius: 0, x: -2, y: 2)
    }
}
