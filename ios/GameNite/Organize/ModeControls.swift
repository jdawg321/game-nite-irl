import SwiftUI

/// What the new games add to a game's control screen: switching to another game, the maps
/// for the spots and the jail, and undoing a tag.
struct ModeControls: ViewModifier {
    let game: Game?
    @Binding var editingZones: Bool
    @Binding var movingJail: Bool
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
            #if DEBUG
            .onAppear { if ProcessInfo.processInfo.arguments.contains("-demoModesSwitch") { switching = true } }
            #endif
            .sheet(isPresented: $switching) { picker }
            .fullScreenCover(isPresented: $editingZones) { zoneMap }
            .fullScreenCover(isPresented: $movingJail) { jailMap }
            .confirmationDialog("Undo \(undoing?.name ?? "this player")'s tag?", isPresented: undoShown, titleVisibility: .visible) {
                Button("Undo tag") {
                    if let p = undoing { Task { await store.undoTag(p) } }
                }
            } message: {
                Text(undoing.map { store.roles[$0.userId] == .jailed } == true
                     ? "They leave jail and go back to being a runner. The hunter who tagged them loses that tag."
                     : "They go back to being a runner, and the hunter who tagged them loses that tag.")
            }
    }

    private var undoShown: Binding<Bool> {
        Binding(get: { undoing != nil }, set: { if !$0 { undoing = nil } })
    }

    @ViewBuilder
    private var picker: some View {
        if let game {
            NavigationStack {
                GamePickerView(changing: game.mode) { mode in
                    switching = false
                    // The same game keeps the rules it has.
                    guard mode != game.mode else { return }
                    let setup = GameSetup.starting(mode)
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

    @ViewBuilder
    private var jailMap: some View {
        if let game, let layout = JailLayout(game: game) {
            JailMapEditor(layout: layout, saved: store.jail)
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
