import SwiftUI
import UIKit

/// `cameraDenied` (docs/GUI.md §4, PLAN.md §1B.9): camera access is off, so the game cannot
/// see the room or the hand. Shown in place of the dusk, never a black camera picture.
struct CameraDeniedView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: Theme.s3) {
                Spacer()
                Text("CAMERA NEEDED")
                    .font(Theme.title)
                    .tracking(28 * 0.02)
                    .foregroundStyle(Theme.cream)
                    .multilineTextAlignment(.center)
                    .reveal(model, 0)
                Text("Outlaw Duels sees the room and your hand through the camera. Allow it in Settings to play.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.cream)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .reveal(model, 1)
                Spacer().frame(height: Theme.s6)
                Button("OPEN SETTINGS") { model.openAppSettings() }
                    .buttonStyle(ThemeButtonStyle(kind: .primary))
                    .reveal(model, 2)
                Button("BACK") { model.send(.tapBack) }
                    .buttonStyle(ThemeButtonStyle(kind: .tertiary(Theme.cream)))
                    .reveal(model, 3)
                Spacer().frame(height: max(geo.safeAreaInsets.bottom, 24) + 48)
            }
            .padding(.horizontal, Theme.sideMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }
}

/// `safety` (docs/GUI.md §4, PLAN.md §1B.9): once per match, over the live camera, before
/// the count or the standoff.
struct SafetyCardView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ZStack {
            Theme.night.opacity(0.70).ignoresSafeArea()
            VStack(spacing: Theme.s3) {
                Spacer()
                Text("CLEAR THE SPACE")
                    .font(Theme.title)
                    .tracking(28 * 0.02)
                    .foregroundStyle(Theme.cream)
                    .multilineTextAlignment(.center)
                Text("Watch your step, the furniture and the people around you.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.cream)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer().frame(height: Theme.s6)
                Button("READY") { model.send(.tapReady) }
                    .buttonStyle(ThemeButtonStyle(kind: .primary))
                Spacer().frame(height: 96)
            }
            .padding(.horizontal, Theme.sideMargin)
        }
    }
}
