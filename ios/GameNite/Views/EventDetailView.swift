import SwiftUI

struct EventDetailView: View {
    let game: Game
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false

    private var alreadyIn: Bool { app.current?.id == game.id }
    private var inOtherGame: Bool { app.current != nil && !alreadyIn && !(app.current?.status.isOver ?? true) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    GameMapArt(game: game)
                        .frame(height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Pill(text: game.status.label, tint: game.status == .lobby ? Theme.ok : Theme.muted)
                        Text(game.title)
                            .font(.display(28, .black))
                        Label(game.mode == .unknown ? GameMode.updateText : game.mode.name, systemImage: "flag.checkered")
                        Label(game.whenText, systemImage: "calendar")
                        Label(game.locationName.isEmpty ? "Location TBA" : game.locationName, systemImage: "mappin.and.ellipse")
                        Label("Code \(game.joinCode)", systemImage: "number")
                            .font(.gn(.subheadline).monospacedDigit())
                    }
                    .font(.gn(.subheadline))
                    .foregroundStyle(Theme.ink)

                    GettingThereButtons(game: game)

                    if game.mode != .unknown {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("How this game works").font(.gn(.headline))
                            if game.mode.usesModeState {
                                Text(game.config.pitch).font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                                ModeRulesSummary(config: game.config)
                            } else {
                                RulesSummary(config: game.config)
                            }
                        }
                        .panel()
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Safety rules").font(.gn(.headline))
                        ForEach(SafetyRules.all, id: \.self) { rule in
                            Label(rule, systemImage: "checkmark.shield")
                                .font(.gn(.subheadline))
                                .labelStyle(RuleLabelStyle())
                        }
                    }
                    .panel()
                }
                .padding(20)
            }
            .background(Theme.bg)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if alreadyIn {
                        Button("Go to game") { app.selectedTab = .game; dismiss() }
                            .buttonStyle(.cta)
                    } else if inOtherGame {
                        Text("Leave your current game before joining another.")
                            .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    } else if game.mode == .unknown {
                        Text(GameMode.updateText).font(.gn(.footnote, .semibold)).foregroundStyle(Theme.warn)
                    } else if game.status.isJoinable {
                        Button(busy ? "Joining…" : "Join game") {
                            Task {
                                busy = true
                                if await app.join(code: game.joinCode) { dismiss() }
                                busy = false
                            }
                        }
                        .buttonStyle(.cta)
                        .disabled(busy)
                    } else {
                        Text("This game has already started.")
                            .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }
}

struct RulesSummary: View {
    let config: GameConfig

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            row("Hiders", "\(config.hiders) · \(config.hiderMethodText)")
            row("Head start", config.headStart ? "\(config.headStartMin) min" : "None")
            row("Game ends", "Everyone finds the group, or \(config.durationMin) min")
            row("Clues", config.revealText)
            row("A find counts", "GPS within \(Dist.text(config.threshold)) + a hider confirms")
            row("Players", "\(config.minPlayers)–\(config.capacity)")
        }
        .font(.gn(.subheadline))
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(Theme.muted)
            Text(v).foregroundStyle(Theme.ink)
        }
    }
}

/// The rules in short for the new games.
struct ModeRulesSummary: View {
    let config: GameConfig
    @Environment(\.dynamicTypeSize) private var typeSize

    static func rows(_ c: GameConfig) -> [(String, String)] {
        let start = c.headStart ? "\(c.headStartMin) min" : "None"
        let players = "\(c.minPlayers)–\(c.capacity)"
        switch c.mode {
        case .curfew:
            var rows = [("Hunters", "\(c.hunters) at the start, \(c.hiderMethodText)"), ("Head start", start),
                        ("Tagged", c.hasJail ? "You go to jail until a runner frees you" : "You become a hunter"),
                        ("Game ends", c.hasJail ? "Every runner is in jail, or \(c.durationMin) min"
                                                : "Every runner is caught, or \(c.durationMin) min"),
                        ("Light", c.lightShrinks ? "Shrinks during the game" : "Stays the same all game")]
            if c.hints { rows.append(("Hints", "Hunters see a rough spot every \(c.hintEveryMin) min")) }
            if c.lanterns { rows.append(("Lanterns", "Reach one to stay out of the hints for a while")) }
            return rows + [("Players", players)]
        case .hotZone:
            var rows = [("Teams", "Blue and Gold"),
                        ("Zones", "\(c.zonesLive) live at once. Each closes after \(c.zoneOpenMin) min and a new one opens."),
                        ("Taking one", "Be the only team inside for \(c.takeS) seconds. If both teams are there, tap for it.")]
            if c.headStart { rows.append(("Head start", start)) }
            return rows + [("Game ends", "After \(c.durationMin) min. Most points wins."), ("Players", players)]
        case .sardines, .unknown:
            return []
        }
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Self.rows(config), id: \.0) { k, v in
                    VStack(alignment: .leading) { Text(k).foregroundStyle(Theme.muted); Text(v) }
                }
            }
            .font(.gn(.subheadline))
        } else {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
                ForEach(Self.rows(config), id: \.0) { k, v in
                    GridRow {
                        Text(k).foregroundStyle(Theme.muted)
                        Text(v).foregroundStyle(Theme.ink)
                    }
                }
            }
            .font(.gn(.subheadline))
        }
    }
}
