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

/// Lobby (GUI.md §4). The host shows its join QR; a client shows the host it scanned.
/// Roster, ready dots, the count vote and Start arrive with networking (Phase 3).
struct LobbyView: View {
    @ObservedObject var model: AppModel
    @State private var qr: UIImage?

    var body: some View {
        GeometryReader { geo in
            let top = max(geo.safeAreaInsets.top, 44)
            VStack(spacing: Theme.s4) {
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

                if model.isHost {
                    hostContent
                } else {
                    clientContent
                }

                Spacer(minLength: 0)

                panel {
                    Text("CONNECTING ARRIVES WITH MULTIPLAYER")
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.cream.opacity(0.8))
                }
                .padding(.bottom, max(geo.safeAreaInsets.bottom, 24) + 24)
                .reveal(model, 4)
            }
            .padding(.horizontal, Theme.sideMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea()
        .onAppear {
            qr = model.hostCode.flatMap { QRImage.make($0.text) }
        }
    }

    @ViewBuilder private var hostContent: some View {
        if let code = model.hostCode {
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Theme.cream)
                if let qr {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 196, height: 196)
                        .accessibilityLabel("Join code for match \(code.matchId)")
                }
            }
            .frame(width: 220, height: 220)
            .reveal(model, 2)

            panel {
                VStack(spacing: Theme.s1) {
                    label("PLAYERS SCAN THIS")
                    label("\(code.host) · MATCH \(code.matchId)")
                }
            }
            .reveal(model, 3)
        } else {
            panel {
                VStack(alignment: .leading, spacing: Theme.s2) {
                    label("NO WI-FI ADDRESS")
                    Text("Join a Wi-Fi network, or turn on Personal Hotspot, then host again.")
                        .font(Theme.body)
                        .foregroundStyle(Theme.cream)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .reveal(model, 2)
        }
    }

    @ViewBuilder private var clientContent: some View {
        panel {
            VStack(alignment: .leading, spacing: Theme.s2) {
                label("FOUND THE HOST")
                if let code = model.joinedCode {
                    Text("\(code.host)  ·  match \(code.matchId)")
                        .font(Theme.body)
                        .foregroundStyle(Theme.cream)
                }
            }
        }
        .reveal(model, 2)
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
private struct ScanBrackets: Shape {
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
