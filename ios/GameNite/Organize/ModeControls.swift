import SwiftUI

/// What the new games add to a game's control screen: switching to another game, the zone
/// map and undoing a tag.
struct ModeControls: ViewModifier {
    let game: Game?
    /// The area size on screen, saved or suggested.
    let areaM: Int
    @Binding var editingZones: Bool
    @Binding var undoing: Player?
    var switched: (GameSetup) -> Void
    @Environment(AppState.self) private var app
    @State private var switching = false

    private var store: OrganizerStore { app.organizer }

    func body(content: Content) -> some View {
        content
            .toolbar {
                if store.canSwitchGame, game != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { switching = true } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                            .accessibilityLabel("Change to another game")
                    }
                }
            }
            .sheet(isPresented: $switching) { picker }
            .fullScreenCover(isPresented: $editingZones) { zoneMap }
            .confirmationDialog("Undo \(undoing?.name ?? "this player")'s tag?", isPresented: undoShown, titleVisibility: .visible) {
                Button("Undo tag") {
                    if let p = undoing { Task { await store.undoTag(p) } }
                }
            } message: {
                Text("They go back to being a runner, and the hunter who tagged them loses that tag.")
            }
    }

    private var undoShown: Binding<Bool> {
        Binding(get: { undoing != nil }, set: { if !$0 { undoing = nil } })
    }

    @ViewBuilder
    private var picker: some View {
        if let game {
            NavigationStack {
                GamePickerView(current: GameSetup(mode: game.mode, config: game.config, radiusM: areaM)) { setup in
                    switching = false
                    guard setup.mode != game.mode || setup.config != game.config else { return }
                    Task { if await store.switchGame(setup) { switched(setup) } }
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { switching = false } } }
            }
        }
    }

    @ViewBuilder
    private var zoneMap: some View {
        if let game, let layout = ZoneLayout(game: game) {
            ZoneMapEditor(game: game, layout: layout, saved: store.zones, selectFirst: opensSelected)
        }
    }

    private var opensSelected: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-demoModesZoneEdit")
        #else
        false
        #endif
    }
}
