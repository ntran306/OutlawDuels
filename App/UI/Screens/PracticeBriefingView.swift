import SwiftUI

/// Briefing of the Practice Range and the bot duel (GUI.md §4): three steps, the count
/// toggle, Start.
struct PracticeBriefingView: View {
    @ObservedObject var model: AppModel

    private var isDuel: Bool { model.game == .botDuel }

    private var steps: [String] {
        isDuel
            ? [
                "Aim for the head. The bot stands 3 m in front of you.",
                "When its arm comes up, step aside: it fires where you were.",
                "First to 5 wins. It gets better when you win.",
            ]
            : [
                "Point your finger gun at a target, thumb up.",
                "Drop your thumb to fire.",
                "Take your hand out of view to reload.",
            ]
    }

    /// The line under the steps, or nil before the first game.
    private var record: String? {
        if isDuel { return "BOT LEVEL \(model.duel.savedLevel)" }
        let best = UserDefaults.standard.integer(forKey: "practiceBest")
        return best > 0 ? "BEST \(best)" : nil
    }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let top = max(geo.safeAreaInsets.top, 44)
            VStack(alignment: .leading, spacing: 0) {
                // Back sits right of the sun, which is top left on this screen.
                HStack {
                    Spacer()
                    Button("BACK") { model.send(.tapBack) }
                        .buttonStyle(ThemeButtonStyle(kind: .tertiary(Theme.cream)))
                }
                .padding(.top, top)
                .reveal(model, 0)

                Text(isDuel ? "DUEL THE BOT" : "PRACTICE RANGE")
                    .font(Theme.title)
                    .tracking(28 * 0.02)
                    .foregroundStyle(Theme.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, max(Theme.s4, h * 0.22 - top - 44))
                    .reveal(model, 1)

                VStack(alignment: .leading, spacing: Theme.s3) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, text in
                        HStack(alignment: .firstTextBaseline, spacing: Theme.s3) {
                            Text("\(index + 1)")
                                .font(Theme.title)
                                .foregroundStyle(Theme.cream)
                            Text(text)
                                .font(Theme.body)
                                .foregroundStyle(Theme.cream)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .reveal(model, 2 + index)
                    }
                }
                .padding(.top, Theme.s6)

                if let record {
                    Text(record)
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.cream)
                        .padding(.top, Theme.s4)
                        .reveal(model, 5)
                }

                Spacer(minLength: Theme.s4)

                Toggle(isOn: $model.practiceCount) {
                    Text("3-2-1 COUNT")
                        .font(Theme.button)
                        .tracking(20 * 0.12)
                        .foregroundStyle(Theme.cream)
                }
                .tint(Theme.sun)
                .padding(.horizontal, Theme.s4)
                .frame(minHeight: 56)
                .background(Theme.night.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
                .reveal(model, 5)

                Button("START") { model.send(.tapStart) }
                    .buttonStyle(ThemeButtonStyle(kind: .primary))
                    .padding(.top, Theme.s3)
                    .padding(.bottom, max(geo.safeAreaInsets.bottom, 24) + 24)
                    .reveal(model, 6)
            }
            .padding(.horizontal, Theme.sideMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }
}
