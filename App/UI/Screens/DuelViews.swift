import Core
import SwiftUI

/// The duel's line of the HUD (docs/GUI.md §5.3): the score, the clock and the bot's health.
struct DuelStatus: View {
    @ObservedObject var duel: BotDuelMode

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Text("YOU \(duel.myKills) – \(duel.botKills) BOT")
                Text(clock)
                    .foregroundStyle(duel.secondsLeft <= 30 && !duel.waiting ? Theme.sun : Theme.hudWhite)
            }
            .font(Theme.hudNumber)
            .foregroundStyle(Theme.hudWhite)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hudWhite.opacity(0.35)).frame(width: 120, height: 5)
                Capsule()
                    .fill(Theme.playerColors[1])
                    .frame(width: 120 * CGFloat(duel.botHp) / 100, height: 5)
                    .animation(.easeOut(duration: 0.2), value: duel.botHp)
            }
            if duel.isUntracked {
                Text("LOST THE ROOM — MOVE THE PHONE SLOWLY")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.cream)
            }
        }
        .hudShadow()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You \(duel.myKills), bot \(duel.botKills), \(duel.secondsLeft) seconds left, bot health \(duel.botHp)")
    }

    private var clock: String { String(format: "%d:%02d", duel.secondsLeft / 60, duel.secondsLeft % 60) }
}

/// At the edge where the bot is, while it is out of the picture.
struct TurnHint: View {
    let side: BotDuelMode.Side?

    var body: some View {
        HStack {
            if side == .left { label("◀ BOT") }
            Spacer()
            if side == .right { label("BOT ▶") }
        }
        .padding(.horizontal, 12)
        .allowsHitTesting(false)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(Theme.button)
            .foregroundStyle(Theme.playerColors[1])
            .hudShadow()
    }
}

/// Beaten (docs/GUI.md §4): "DOWN", who did it and the seconds until the return.
struct DeadView: View {
    @ObservedObject var duel: BotDuelMode

    var body: some View {
        ZStack {
            Theme.night.opacity(0.55).ignoresSafeArea()
            VStack(spacing: Theme.s4) {
                Circle()
                    .fill(Theme.playerColors[1])
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text("DOWN")
                    .font(Theme.countdownDraw)
                    .foregroundStyle(Theme.cream)
                    .outlined()
                Text("BACK IN \(max(1, duel.respawnIn))")
                    .font(Theme.button)
                    .tracking(20 * 0.12)
                    .foregroundStyle(Theme.cream)
                    .monospacedDigit()
            }
        }
    }
}

/// Results of a bot duel (docs/GUI.md §4): who won, the score, four rows, Again and Menu.
struct DuelResultsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var duel: BotDuelMode

    private var title: String { duel.isDraw ? "DRAW" : duel.won ? "YOU WIN" : "YOU LOSE" }

    private var accuracy: Int {
        duel.shots > 0 ? Int((100 * Double(duel.hits) / Double(duel.shots)).rounded()) : 0
    }

    var body: some View {
        ZStack {
            Theme.night.opacity(0.70).ignoresSafeArea()
            VStack(spacing: Theme.s3) {
                Spacer()
                Text(title)
                    .font(Theme.title)
                    .foregroundStyle(duel.won ? Theme.sun : Theme.cream)
                Text("\(duel.myKills) – \(duel.botKills)")
                    .font(Font.custom(Theme.alfaName, fixedSize: 72))
                    .foregroundStyle(Theme.cream)
                    .monospacedDigit()
                    .accessibilityLabel("You \(duel.myKills), bot \(duel.botKills)")

                VStack(spacing: Theme.s2) {
                    row("SHOTS", "\(duel.shots)")
                    row("HITS", "\(duel.hits)")
                    row("ACCURACY", "\(accuracy) %")
                    row("NEXT BOT LEVEL", "\(duel.level) OF 10")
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
        .onAppear { model.audio.play(.stingResults) }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(Theme.caption)
                .tracking(13 * 0.20)
            Spacer()
            Text(value)
                .font(Theme.body)
                .monospacedDigit()
        }
        .foregroundStyle(Theme.cream)
        .padding(.horizontal, Theme.s4)
        .frame(height: 44)
        .background(Theme.night.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    }
}
