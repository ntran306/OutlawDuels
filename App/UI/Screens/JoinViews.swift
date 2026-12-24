import Core
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Renders a join code as a QR image with CoreImage (PLAN.md §2 "QR").
enum QRImage {
    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // Scale by a whole number so every module stays a sharp square.
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Lobby (GUI.md §4). The host shows its join QR and starts the duel; everyone sees who is in
/// and votes for the count, which happens when both want it.
struct LobbyView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var duel: DuelMode
    @State private var qr: UIImage?

    var body: some View {
        GeometryReader { geo in
            let top = max(geo.safeAreaInsets.top, 44)
            VStack(spacing: Theme.s3) {
                HStack {
                    Button("BACK") { model.send(.tapBack) }
                        .buttonStyle(ThemeButtonStyle(kind: .tertiary(Theme.cream)))
                        .padding(.leading, -Theme.s4)
                    Spacer()
                }
                .padding(.top, top)
                .reveal(model, 0)

                Text("LOBBY")
                    .font(Theme.title)
                    .tracking(28 * 0.02)
                    .foregroundStyle(Theme.cream)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .reveal(model, 1)

                if model.isHost { hostCode.reveal(model, 2) }
                if duel.myId != nil {
                    roster.reveal(model, 3)
                } else if !model.isHost {
                    connecting.reveal(model, 3)
                }

                Spacer(minLength: 0)

                if duel.myId != nil {
                    vote.reveal(model, 4)
                    start
                        .padding(.bottom, max(geo.safeAreaInsets.bottom, 24) + Theme.s4)
                        .reveal(model, 5)
                }
            }
            .padding(.horizontal, Theme.sideMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea()
        .onChange(of: model.hostCode, initial: true) { _, code in
            qr = code.flatMap { QRImage.make($0.text) }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                model.refreshHostCode()
            }
        }
    }

    private var connecting: some View {
        panel {
            VStack(alignment: .leading, spacing: Theme.s2) {
                label("CONNECTING TO THE HOST…")
                if duel.health == .connecting(isSlow: true) {
                    Text("If iOS asks for the local network, allow it. Both phones must be on the same Wi-Fi, or yours on the host's hotspot.")
                        .font(Theme.body)
                        .foregroundStyle(Theme.cream)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var hostCode: some View {
        if model.hostFailed {
            problem("CANNOT OPEN THE DUEL", "Close other copies of OutlawDuels, then host again.")
        } else if let code = model.hostCode {
            VStack(spacing: Theme.s2) {
                if let qr {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 196, height: 196)
                        .accessibilityLabel("Join code")
                }
                Text("THE OTHER PLAYER SCANS THIS")
                    .font(Theme.caption)
                    .tracking(13 * 0.12)
                    .foregroundStyle(Theme.night)
                Text(verbatim: "\(code.host)")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.night.opacity(0.7))
            }
            .padding(Theme.s3)
            .background(Theme.cream, in: RoundedRectangle(cornerRadius: 16))
        } else {
            problem("NO WI-FI ADDRESS", "Join a Wi-Fi network, or turn on Personal Hotspot. The code appears here by itself.")
        }
    }

    private func problem(_ title: String, _ text: String) -> some View {
        panel {
            VStack(alignment: .leading, spacing: Theme.s2) {
                label(title)
                Text(text)
                    .font(Theme.body)
                    .foregroundStyle(Theme.cream)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var roster: some View {
        panel {
            VStack(spacing: Theme.s3) {
                ForEach(duel.players, id: \.playerId) { player in
                    HStack(spacing: Theme.s3) {
                        Circle()
                            .fill(DuelMode.color(Int(player.colorIndex)))
                            .frame(width: 16, height: 16)
                        Text(player.name)
                            .font(Theme.body)
                            .foregroundStyle(Theme.cream)
                            .lineLimit(1)
                        if player.playerId == duel.myId { label("YOU") }
                        Spacer()
                        if player.lifeState == .disconnected {
                            label("GONE")
                        } else if player.wantsCount {
                            label("3-2-1")
                        }
                    }
                }
                if duel.players.count < 2 {
                    label("WAITING FOR ANOTHER PLAYER…")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !model.isHost {
                    label(connection)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var connection: String {
        switch duel.health {
        case .ready(let ms): "CONNECTED · \(ms) MS"
        case .checking, .connecting: "CHECKING THE CONNECTION…"
        case .lost: "CONNECTING AGAIN…"
        }
    }

    private var vote: some View {
        Toggle(isOn: Binding(get: { duel.wantsCountVote }, set: { duel.vote(wantsCount: $0) })) {
            Text("3-2-1 COUNT, IF BOTH WANT IT")
                .font(Theme.caption)
                .tracking(13 * 0.12)
                .foregroundStyle(Theme.cream)
        }
        .tint(Theme.sun)
        .padding(.horizontal, Theme.s4)
        .frame(minHeight: 52)
        .background(Theme.night.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private var start: some View {
        if model.isHost {
            Button("START") { model.startMatch() }
                .buttonStyle(ThemeButtonStyle(kind: .primary))
                .disabled(!duel.canStart)
                .opacity(duel.canStart ? 1 : 0.5)
        } else {
            label("THE HOST STARTS THE DUEL")
                .frame(height: 56)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(Theme.caption)
            .tracking(13 * 0.20)
            .foregroundStyle(Theme.cream)
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(Theme.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.night.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// The camera scanner for the host's join QR (GUI.md §4 `join`).
struct JoinScanView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Text("SCAN THE HOST'S CODE")
                    .font(Theme.caption)
                    .tracking(13 * 0.20)
                    .foregroundStyle(Theme.hudWhite)
                    .hudShadow()
                    .position(x: geo.size.width / 2, y: geo.size.height * 0.22)

                ScanBrackets()
                    .stroke(Theme.cream, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .frame(width: 240, height: 240)
                    .hudShadow()
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)

                if let message = model.scanMessage {
                    Text(message)
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.cream)
                        .multilineTextAlignment(.center)
                        .hudShadow()
                        .padding(.horizontal, Theme.sideMargin)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2 + 120 + 32)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.scanMessage)
        }
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
            Button("BACK") { model.send(.tapBack) }
                .buttonStyle(ThemeButtonStyle(kind: .tertiary(Theme.cream)))
                .hudShadow()
                .padding(.leading, 8)
                .padding(.top, 8)
        }
    }
}

/// Four corner brackets, each 36 pt long, filling the given square.
struct ScanBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        let length: CGFloat = 36
        var path = Path()
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1),
            (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.minX, y: rect.maxY), 1, -1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1),
        ]
        for (corner, dx, dy) in corners {
            path.move(to: CGPoint(x: corner.x + dx * length, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * length))
        }
        return path
    }
}
