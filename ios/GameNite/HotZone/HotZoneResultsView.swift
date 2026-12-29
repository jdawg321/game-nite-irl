import SwiftUI

/// Hot Zone results. Stand-in until the real one lands.
struct HotZoneResultsView: View {
    let game: Game
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: game.status == .terminated ? "Game stopped" : "Game over")
            Text(game.endReason ?? game.title).font(.display(26, .black))
            Spacer()
            Button("Done") { Task { await app.dismissCurrent() } }.buttonStyle(.cta)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg)
    }
}
