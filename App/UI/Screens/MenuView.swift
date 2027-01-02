import SwiftUI

/// Main menu (GUI.md §4): title at y 0.24, buttons from y 0.36, version at the bottom.
struct MenuView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            VStack(spacing: 0) {
                Text("OUTLAW DUELS")
                    .font(Theme.title)
                    .tracking(28 * 0.02)
                    .foregroundStyle(Theme.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(height: 40)
                    .padding(.top, h * 0.24 - 20)
                    .reveal(model, 0)

                VStack(spacing: Theme.s3) {
                    Button("PRACTICE RANGE") { model.send(.tapPractice) }
                        .buttonStyle(ThemeButtonStyle(kind: .primary))
                        .reveal(model, 1)
                    Button("DUEL THE BOT") { model.send(.tapBotDuel) }
                        .buttonStyle(ThemeButtonStyle(kind: .secondary))
                        .reveal(model, 2)
                    // Host shows a join code and Join scans one (PLAN.md §10.7).
                    Button("HOST A DUEL") { model.open(.host) }
                    .buttonStyle(ThemeButtonStyle(kind: .secondary))
                    .reveal(model, 3)
                    Button("JOIN A DUEL") { model.open(.join) }
                    .buttonStyle(ThemeButtonStyle(kind: .secondary))
                    .reveal(model, 4)
                    // Below y 0.45, so text on the sky is night (GUI.md §9).
                    Button("SETTINGS") { model.send(.tapSettings) }
                        .buttonStyle(ThemeButtonStyle(kind: .tertiary(Theme.night)))
                        .reveal(model, 5)
                }
                .padding(.horizontal, Theme.sideMargin)
                .padding(.top, h * 0.36 - (h * 0.24 + 20))

                Spacer(minLength: 0)

                Text(Self.versionText)
                    .font(Theme.caption)
                    .tracking(13 * 0.20)
                    .foregroundStyle(Theme.cream)
                    .padding(.bottom, max(geo.safeAreaInsets.bottom, 24) + 8)
                    .reveal(model, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                NoticeCard(notice: notice, onRejoin: notice.canRejoin ? { model.rejoin() } : nil) { model.dismissNotice() }
                    .padding(.horizontal, Theme.sideMargin)
                    .padding(.bottom, 56)
                    .reveal(model, 2)
            }
        }
        .overlay {
            if model.nameIsFor != nil { NameCard(model: model).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: model.nameIsFor)
    }

    private static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "V\(version) (BUILD \(build)) \(BuildInfo.commit.uppercased())"
    }
}
