import Foundation
import SwiftUI

/// Results (GUI.md §4, §6 "Results in"): camera under a night 70 % scrim, the score counting
/// up over 600 ms, three stat rows, Again and Menu.
struct ResultsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var range: PracticeRangeMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shownScore = 0
    @State private var rowsShown = false

    private var accuracy: Int {
        range.shots > 0 ? Int((100 * Double(range.hits) / Double(range.shots)).rounded()) : 0
    }

    var body: some View {
        ZStack {
            Theme.night.opacity(0.70).ignoresSafeArea()
            VStack(spacing: Theme.s3) {
                Spacer()
                Text("ROUND OVER")
                    .font(Theme.caption)
                    .tracking(13 * 0.20)
                    .foregroundStyle(Theme.cream)
                Text("\(shownScore)")
                    .font(Font.custom(Theme.alfaName, fixedSize: 72))
                    .foregroundStyle(Theme.cream)
                    .monospacedDigit()
                    .accessibilityLabel("Score \(range.score)")
                if range.lastRoundWasBest, range.score > 0 {
                    Text("NEW BEST")
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.sun)
                } else if range.bestScore > 0 {
                    Text("BEST \(range.bestScore)")
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.cream.opacity(0.8))
                }

                VStack(spacing: Theme.s2) {
                    row("SHOTS", "\(range.shots)", index: 0)
                    row("HITS", "\(range.hits)", index: 1)
                    row("ACCURACY", "\(accuracy) %", index: 2)
                    row("BEST STREAK", "\(range.bestStreak)", index: 3)
                }
                .padding(.top, Theme.s4)

                Spacer()
                Button("AGAIN") { model.send(.tapAgain) }
                    .buttonStyle(ThemeButtonStyle(kind: .primary))
                Button("MENU") { model.send(.tapMenu) }
                    .buttonStyle(ThemeButtonStyle(kind: .secondary))
                Spacer().frame(height: 48)
            }
            .padding(.horizontal, Theme.sideMargin)
        }
        .task { await countUp() }
    }

    private func row(_ label: String, _ value: String, index: Int) -> some View {
        HStack {
            Text(label)
                .font(Theme.caption)
                .tracking(13 * 0.20)
                .foregroundStyle(Theme.cream)
            Spacer()
            Text(value)
                .font(Theme.body)
                .foregroundStyle(Theme.cream)
                .monospacedDigit()
        }
        .padding(.horizontal, Theme.s4)
        .frame(height: 44)
        .background(Theme.night.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
        .opacity(rowsShown ? 1 : 0)
        .animation(.easeOut(duration: 0.2).delay(reduceMotion ? 0 : Double(index) * 0.04 + 0.6), value: rowsShown)
    }

    /// 0 -> score over 600 ms, ease-out; Reduce Motion shows the final value at once.
    private func countUp() async {
        model.audio.play(.stingResults)
        rowsShown = true
        let target = range.score
        guard !reduceMotion, target > 0 else {
            shownScore = target
            return
        }
        let steps = 30
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            shownScore = Int((Double(target) * (1 - pow(1 - t, 3))).rounded())
            try? await Task.sleep(nanoseconds: 20_000_000)
            if Task.isCancelled { return }
        }
        shownScore = target
    }
}
