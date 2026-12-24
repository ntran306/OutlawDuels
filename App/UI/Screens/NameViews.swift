import Core
import SwiftUI

/// A one-line field for the player's name, cut to what fits while typing.
struct NameField: View {
    @Binding var text: String
    let onDone: () -> Void

    var body: some View {
        TextField("Name", text: $text)
            .font(Theme.body)
            .foregroundStyle(Theme.cream)
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit(onDone)
            .onChange(of: text) { _, new in
                // Only the length: cleaning now would eat the space before a second word.
                if new.count > PlayerName.maxCharacters { text = String(new.prefix(PlayerName.maxCharacters)) }
            }
            .accessibilityLabel("Your name")
    }
}

/// Asked once, before the first duel between phones (docs/GUI.md §4 `menu`). A suggestion is
/// filled in, so one tap is enough. In the upper half: the keyboard covers the lower one.
struct NameCard: View {
    @ObservedObject var model: AppModel
    @State private var draft = ""

    var body: some View {
        ZStack(alignment: .top) {
            Theme.night.opacity(0.70)
                .ignoresSafeArea()
                .onTapGesture { model.cancelName() }
            VStack(alignment: .leading, spacing: Theme.s3) {
                Text("WHAT DO THEY CALL YOU?")
                    .font(Theme.caption)
                    .tracking(13 * 0.20)
                    .foregroundStyle(Theme.cream)
                HStack {
                    NameField(text: $draft) { model.confirmName(draft) }
                    Button("ANOTHER") { draft = AppModel.suggestedName() }
                        .font(Theme.caption)
                        .foregroundStyle(Theme.sun)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .padding(.horizontal, Theme.s4)
                .frame(minHeight: 56)
                .background(Theme.cream.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                Button("LET'S RIDE") { model.confirmName(draft) }
                    .buttonStyle(ThemeButtonStyle(kind: .primary))
            }
            .padding(Theme.s4)
            .background(Theme.night, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, Theme.sideMargin)
            .padding(.top, 96)
        }
        .onAppear { draft = AppModel.suggestedName() }
    }
}
