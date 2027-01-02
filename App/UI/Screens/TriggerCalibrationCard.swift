import Core
import SwiftUI
import UIKit

/// The 10 s trigger calibration (docs/AIM_AND_VISUALS.md §3.2 #2): what to do now, how far it
/// is, and the result. Closes by itself 1.5 s after it ends.
struct TriggerCalibrationCard: View {
    let phase: TriggerCalibrator.Phase
    let hold: Double
    let drops: Int
    let close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            // The Blender hand outlines (docs/AIM_AND_VISUALS.md §7): what to do with the thumb.
            if let picture = HandOutline.image(thumbDown: phase == .drops || phase == .inDrop) {
                Image(uiImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 120, height: 120)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(Theme.title)
                .foregroundStyle(Theme.cream)
            Text(detail)
                .font(Theme.body)
                .foregroundStyle(Theme.cream.opacity(0.85))
                .multilineTextAlignment(.center)
            if phase == .hold {
                ProgressView(value: hold)
                    .tint(Theme.sun)
                    .frame(width: 180)
            }
            if phase == .drops || phase == .inDrop {
                HStack(spacing: 10) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle()
                            .fill(i < drops ? Theme.sun : Theme.cream.opacity(0.25))
                            .frame(width: 14, height: 14)
                    }
                }
            }
            if phase != .done && phase != .failed {
                Button("CANCEL", action: close)
                    .buttonStyle(ThemeButtonStyle(kind: .secondary))
                    .frame(width: 140)
            }
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.night.opacity(0.85)))
        .padding(.horizontal, 32)
        .task(id: phase) {
            guard phase == .done || phase == .failed else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            close()
        }
    }

    private var title: String {
        switch phase {
        case .hold: "HOLD IT COCKED"
        case .drops, .inDrop: "DROP YOUR THUMB"
        case .done: "TRIGGER SET"
        case .failed: "TRY AGAIN"
        }
    }

    private var detail: String {
        switch phase {
        case .hold: "Make the finger gun, thumb up, and hold still."
        case .drops, .inDrop: "Drop it all the way and lift it again, three times."
        case .done: "Your trigger now fits your hand."
        case .failed: "The thumb did not move far enough, or it took too long."
        }
    }
}

/// The finger-gun outlines rendered by tools/blender/models.py, or nil when the app was built
/// without them.
enum HandOutline {
    @MainActor private static var cache: [Bool: UIImage] = [:]

    @MainActor
    static func image(thumbDown: Bool) -> UIImage? {
        if let image = cache[thumbDown] { return image }
        let name = thumbDown ? "hand_fired" : "hand_cocked"
        guard let path = Bundle.main.path(forResource: name, ofType: "png"),
              let image = UIImage(contentsOfFile: path)
        else { return nil }
        cache[thumbDown] = image
        return image
    }
}
