import SwiftUI

/// Pick a game. Tapping one uses it and goes back to its rules.
struct GamePickerView: View {
    /// Set when an existing game is being changed into another one.
    var changing: GameMode?
    var onPick: (GameMode) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Pick a game")
                    .font(.display(30, .bold, relativeTo: .largeTitle))
                    .accessibilityAddTraits(.isHeader)
                Text(changing.map { "This is a \($0.name) game now. Another one starts with its own rules." }
                     ?? "Tap one, then set its rules.")
                    .font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(GameMode.playable, id: \.self) { card($0) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func card(_ mode: GameMode) -> some View {
        Button { onPick(mode) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(mode.name).font(.display(19, .bold))
                    Text(mode.pitch).font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mode.name). \(mode.pitch)")
        .accessibilityAddTraits(.isButton)
    }
}
