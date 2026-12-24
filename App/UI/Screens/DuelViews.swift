import Core
import SwiftUI

extension DuelMode {
    /// The opponent in the HUD.
    var label: String { opponentIsBot ? "BOT" : opponentName.isEmpty ? "THEM" : opponentName.uppercased() }
}

/// The duel's line of the HUD (docs/GUI.md §5.3): the score, the clock and the opponent's health.
struct DuelStatus: View {
    @ObservedObject var duel: DuelMode

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Text("YOU \(duel.myKills) – \(duel.theirKills) \(duel.label)")
                Text(clock)
                    .foregroundStyle(duel.secondsLeft <= 30 && !duel.waiting ? Theme.sun : Theme.hudWhite)
            }
            .font(Theme.hudNumber)
            .foregroundStyle(Theme.hudWhite)
            .lineLimit(1)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hudWhite.opacity(0.35)).frame(width: 120, height: 5)
                Capsule()
                    .fill(DuelMode.color(duel.theirColor))
                    .frame(width: 120 * CGFloat(duel.theirHp) / 100, height: 5)
                    .animation(.easeOut(duration: 0.2), value: duel.theirHp)
            }
            if duel.isUntracked {
                Text("LOST THE ROOM — MOVE THE PHONE SLOWLY")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.cream)
            }
        }
        .hudShadow()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You \(duel.myKills), opponent \(duel.theirKills), \(duel.secondsLeft) seconds left, their health \(duel.theirHp)")
    }

    private var clock: String { String(format: "%d:%02d", duel.secondsLeft / 60, duel.secondsLeft % 60) }
}

/// At the edge where the opponent is, while it is out of the picture.
struct TurnHint: View {
    @ObservedObject var duel: DuelMode

    var body: some View {
        HStack {
            if duel.turnSide == .left { label("◀ \(duel.label)") }
            Spacer()
            if duel.turnSide == .right { label("\(duel.label) ▶") }
        }
        .padding(.horizontal, 12)
        .allowsHitTesting(false)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(Theme.button)
            .foregroundStyle(DuelMode.color(duel.theirColor))
            .hudShadow()
    }
}

/// Beaten (docs/GUI.md §4): "DOWN", who did it and the seconds until the return.
struct DeadView: View {
    @ObservedObject var duel: DuelMode

    var body: some View {
        ZStack {
            Theme.night.opacity(0.55).ignoresSafeArea()
            VStack(spacing: Theme.s4) {
                Circle()
                    .fill(DuelMode.color(duel.theirColor))
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text("DOWN")
                    .font(Theme.countdownDraw)
                    .foregroundStyle(Theme.cream)
                    .outlined()
                Text("\(duel.label) GOT YOU")
                    .font(Theme.caption)
                    .tracking(13 * 0.20)
                    .foregroundStyle(Theme.cream)
                Text("BACK IN \(max(1, duel.respawnIn))")
                    .font(Theme.button)
                    .tracking(20 * 0.12)
                    .foregroundStyle(Theme.cream)
                    .monospacedDigit()
            }
        }
    }
}

/// Results of a duel (docs/GUI.md §4): who won, the score, four rows, Again and Menu.
struct DuelResultsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var duel: DuelMode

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
                Text("\(duel.myKills) – \(duel.theirKills)")
                    .font(Font.custom(Theme.alfaName, fixedSize: 72))
                    .foregroundStyle(Theme.cream)
                    .monospacedDigit()
                    .accessibilityLabel("You \(duel.myKills), opponent \(duel.theirKills)")
                Text("YOU AGAINST \(duel.label)")
                    .font(Theme.caption)
                    .tracking(13 * 0.20)
                    .foregroundStyle(Theme.cream)

                VStack(spacing: Theme.s2) {
                    row("SHOTS", "\(duel.shots)")
                    row("HITS", "\(duel.hits)")
                    row("ACCURACY", "\(accuracy) %")
                    if model.game == .botDuel { row("NEXT BOT LEVEL", "\(duel.level) OF 10") }
                }
                .padding(.top, Theme.s4)

                Spacer()
                if model.game == .friendDuel, !model.isHost {
                    Text("THE HOST STARTS THE NEXT DUEL")
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.cream)
                        .frame(height: 56)
                } else {
                    let mayStart = model.game == .botDuel || duel.canStart
                    Button("AGAIN") { model.again() }
                        .buttonStyle(ThemeButtonStyle(kind: .primary))
                        .disabled(!mayStart)
                        .opacity(mayStart ? 1 : 0.5)
                }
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
