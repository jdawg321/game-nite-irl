import SwiftUI

/// The live Hot Zone screen. Stand-in until the real one lands.
struct HotZoneGameView: View {
    let game: Game
    @Environment(AppState.self) private var app

    var body: some View {
        ZStack {
            VStack(spacing: 10) {
                PhaseHeader(game: game, copy: PhaseCopy(pill: "Hot Zone", countdownPill: "Hot Zone"))
                Spacer()
                ShieldButton(game: game).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            if game.status == .paused {
                PausedOverlay(game: game)
                ShieldButton(game: game)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.horizontal, 14).padding(.bottom, 20)
            }
        }
        .background(Theme.bg)
    }
}
