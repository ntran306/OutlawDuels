import Core
import SwiftUI
import UIKit

/// Lining up the two phones (docs/GUI.md §4 `sync`, PLAN.md §6): the host shows the marker, the
/// other phone looks at it.
struct SyncView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var duel: DuelMode

    var body: some View {
        Group {
            if model.isHost {
                MarkerView(title: "HOLD STILL, SCREEN TO THE OTHER PLAYER", line: "THEY POINT THEIR CAMERA AT THIS")
            } else {
                MarkerScanView(duel: duel)
            }
        }
        .overlay(alignment: .topLeading) {
            Button("LEAVE") { model.send(.tapLeave) }
                .buttonStyle(ThemeButtonStyle(kind: .tertiary(Theme.cream)))
                .hudShadow()
                .padding(.leading, 8)
                .padding(.top, 8)
        }
    }
}

/// The marker at its true size in the middle of the screen, at full brightness. `Core` knows
/// where that is from the camera (`Tuning.markerRightM`, `markerUpM`), so it must stay there.
struct MarkerView: View {
    let title: String
    let line: String
    @State private var oldBrightness: CGFloat?

    private var side: CGFloat {
        CGFloat(DisplayTable.points(
            millimetres: MarkerTracker.widthMm, model: Device.model, nativeScale: Double(UIScreen.main.nativeScale)))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Theme.night
                if let image = UIImage(named: MarkerTracker.imageName) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: side, height: side)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        .accessibilityLabel("Marker for the other player's camera")
                }
                caption(title, geo, y: geo.size.height / 2 - side / 2 - 40)
                caption(line, geo, y: geo.size.height / 2 + side / 2 + 40)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            oldBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 1
        }
        .onDisappear {
            if let oldBrightness { UIScreen.main.brightness = oldBrightness }
        }
    }

    private func caption(_ text: String, _ geo: GeometryProxy, y: CGFloat) -> some View {
        Text(text)
            .font(Theme.button)
            .tracking(20 * 0.06)
            .foregroundStyle(Theme.cream)
            .multilineTextAlignment(.center)
            .frame(width: geo.size.width - 2 * Theme.sideMargin)
            .position(x: geo.size.width / 2, y: y)
    }
}

/// The camera, a frame to aim with, and what to do better.
private struct MarkerScanView: View {
    @ObservedObject var duel: DuelMode

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if duel.isAligned {
                    caption("READY — WAITING FOR THE OTHERS", geo, y: 0.5)
                } else {
                    caption("SCAN THE HOST'S SCREEN", geo, y: 0.22)
                    ScanBrackets()
                        .stroke(Theme.cream, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .frame(width: 240, height: 240)
                        .hudShadow()
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    Circle()
                        .trim(from: 0, to: CGFloat(duel.scan.progress))
                        .stroke(Theme.sun, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 72, height: 72)
                        .hudShadow()
                        .animation(.linear(duration: 0.1), value: duel.scan.progress)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    caption(advice, geo, y: 0.5, below: 120 + 36)
                }
            }
        }
        .ignoresSafeArea()
    }

    private var advice: String {
        switch duel.scan.problem {
        case .notSeen: "POINT AT THE STAR, HALF A METRE AWAY"
        case .tooFar: "MOVE CLOSER"
        case .tooClose: "MOVE BACK"
        case .tilted: "FACE THE SCREEN, BOTH PHONES UPRIGHT"
        case .hostMoving: "HOST: HOLD STILL"
        case .shaky: "HOLD STILL"
        }
    }

    private func caption(_ text: String, _ geo: GeometryProxy, y: CGFloat, below: CGFloat = 0) -> some View {
        Text(text)
            .font(Theme.button)
            .tracking(20 * 0.06)
            .foregroundStyle(Theme.hudWhite)
            .multilineTextAlignment(.center)
            .hudShadow()
            .frame(width: geo.size.width - 2 * Theme.sideMargin)
            .position(x: geo.size.width / 2, y: geo.size.height * y + below)
    }
}

/// Over every screen of a match between phones: the connection, and the other player asking for
/// the marker again.
struct MatchCalls: View {
    @ObservedObject var model: AppModel
    @ObservedObject var duel: DuelMode
    @State private var showsMarker = false

    private var mayShowMarker: Bool {
        guard model.isHost, duel.markerIsWanted else { return false }
        return [.match, .dead, .pause, .results].contains(model.screen)
    }

    var body: some View {
        ZStack {
            if showsMarker, mayShowMarker {
                MarkerView(title: "HOLD STILL, SCREEN TO THE OTHER PLAYER", line: "TAP TO CLOSE")
                    .contentShape(Rectangle())
                    .onTapGesture { showsMarker = false }
            } else {
                VStack(spacing: Theme.s2) {
                    Spacer()
                    if duel.isReconnecting {
                        Text("LOST THE HOST — CONNECTING AGAIN…")
                            .font(Theme.caption)
                            .tracking(13 * 0.12)
                            .foregroundStyle(Theme.cream)
                            .padding(.horizontal, Theme.s4)
                            .frame(minHeight: 36)
                            .background(Theme.night.opacity(0.7), in: Capsule())
                            .allowsHitTesting(false)
                    }
                    if mayShowMarker {
                        Button("SHOW THEM THE MARKER") { showsMarker = true }
                            .buttonStyle(ThemeButtonStyle(kind: .secondary))
                            .frame(maxWidth: 300)
                    }
                }
                .padding(.bottom, 150)
            }
        }
        .onChange(of: mayShowMarker) { _, may in
            if !may { showsMarker = false }
        }
    }
}

/// Why the last match ended; a tap puts it away. With a way back in when there may be one.
struct NoticeCard: View {
    let notice: Notice
    var onRejoin: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: Theme.s2) {
            message
            if let onRejoin {
                Button("TRY AGAIN", action: onRejoin)
                    .buttonStyle(ThemeButtonStyle(kind: .primary))
            }
        }
    }

    private var message: some View {
        Button(action: onClose) {
            VStack(alignment: .leading, spacing: Theme.s1) {
                Text(notice.title)
                    .font(Theme.caption)
                    .tracking(13 * 0.20)
                Text(notice.text)
                    .font(Theme.body)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.cream)
            .padding(Theme.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.night.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Closes this message")
    }
}
