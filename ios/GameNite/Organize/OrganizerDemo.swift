#if DEBUG
import Foundation

/// Sample data for the organizer's new screens: launch with -demoOrganizer and an argument
/// starting with -demoModes. No network.
///   -demoModesPick (add -demoModesCurfew / -demoModesHotZone), -demoModesNewCurfew, -demoModesNewHotZone
///   -demoModesCurfewRules, -demoModesCurfewPlayers, -demoModesCurfewMap, -demoModesCurfewTagged
///   -demoModesCurfewPlaying (you organize and play), -demoModesNoLocation (add to -demoModesCurfewMap)
///   -demoModesHotZoneRules, -demoModesTeams, -demoModesZones, -demoModesZoneEdit, -demoModesHotZoneMap
///   -demoModesTeamBadge, -demoModesEvents, -demoModesDetail, -demoModesList, -demoModesDraft
///   -demoModesUnplaced (no zones yet), -demoModesSardines (Sardines controls, unchanged)
/// Add -demoModesBottom to open a game's controls scrolled to the end.
@MainActor
enum OrganizerDemo {
    static let lat = 40.2338, lng = -111.6585

    /// The section to open in the game's controls.
    static func screen(_ args: [String]) -> OrganizerGameView.Section? {
        if args.contains("-demoModesTeams") { return .teams }
        if args.contains("-demoModesCurfewPlayers") || args.contains("-demoModesCurfewTagged")
            || args.contains("-demoModesCurfewPlaying") { return .players }
        if args.contains("-demoModesCurfewMap") || args.contains("-demoModesHotZoneMap") { return .map }
        let rules = ["-demoModesCurfewRules", "-demoModesHotZoneRules", "-demoModesZones", "-demoModesZoneEdit", "-demoModesDraft",
                     "-demoModesUnplaced", "-demoModesSardines"]
        return args.contains(where: rules.contains) ? .rules : nil
    }

    /// What the New game sheet starts with.
    static func newGame(_ args: [String]) -> GameSetup? {
        if args.contains("-demoModesNewCurfew") || args.contains("-demoModesCurfew") { return .suggested(.curfew, players: 16) }
        if args.contains("-demoModesNewHotZone") || args.contains("-demoModesHotZone") { return .suggested(.hotZone, players: 24) }
        return nil
    }

    static func opensNewGame(_ args: [String]) -> Bool {
        args.contains(where: ["-demoModesPick", "-demoModesNewCurfew", "-demoModesNewHotZone", "-demoModesNewSardines"].contains)
    }

    static func load(app: AppState, args: [String]) {
        guard args.contains(where: { $0.hasPrefix("-demoModes") }), let me = app.myUserId else { return }
        let store = app.organizer
        let playing = args.contains("-demoModesCurfewPlaying")
        let live = playing || args.contains(where: ["-demoModesCurfewMap", "-demoModesCurfewTagged", "-demoModesHotZoneMap"].contains)
        let hot = args.contains(where: ["-demoModesHotZoneRules", "-demoModesTeams", "-demoModesZones", "-demoModesZoneEdit",
                                        "-demoModesHotZoneMap", "-demoModesTeamBadge", "-demoModesDetail", "-demoModesUnplaced"].contains)
        let mode: GameMode = args.contains("-demoModesSardines") ? .sardines : hot ? .hotZone : .curfew
        let status: GameStatus = live ? .active : args.contains("-demoModesDraft") ? .draft : .lobby
        var game = sample(mode, status: status, organizer: me)
        if args.contains("-demoModesCurfewPlayers") { game.config.method = "manual" }

        let names = ["Lucas", "Maya", "Priya", "Leo", "Dev", "Sam", "Jordan", "Ava", "Theo", "Nina", "Eli", "Kai"]
        store.roster = status == .draft ? [] : names.compactMap { name in
            // Watching a live game, you aren't one of the players.
            if live, !playing, name == "Jordan" { return nil }
            return Player(gameId: game.id, userId: name == "Jordan" ? me : UUID(), status: .joined, ready: name != "Eli",
                          volunteer: false, rules: .done, joinedAt: .now, profile: PlayerName(displayName: name))
        }
        store.roles = Dictionary(uniqueKeysWithValues: store.roster.enumerated().map { i, p in
            switch mode {
            case .hotZone: (p.userId, i < 6 ? PlayerRole.blue : .gold)
            default: (p.userId, live ? (i == 0 || i == 3 || i == 8 ? .hunter : .runner) : (i == 0 ? .hunter : .pending))
            }
        })
        if mode == .hotZone, !args.contains("-demoModesUnplaced"), let layout = ZoneLayout(game: game) {
            store.zones = zip(["Oak", "Slide", "Pond", "Field", "Bridge"], layout.spreadPins(5)).map { name, pin in
                ZonePin(name: name, lat: pin.lat, lng: pin.lng)
            }
        }
        if live { store.live = hot ? hotZoneLive(store) : curfewLive(store) }

        store.games = [game]
        app.games = [game]
        app.current = nil
        app.roster = []
        if args.contains("-demoModesNoLocation") {
            store.live?.curfew?.noLocation = store.roster.filter { $0.name == "Priya" }.map { CurfewName(userId: $0.userId, name: $0.name) }
            store.live?.curfew?.people?.removeAll { $0.name == "Priya" }
        }
        if playing {
            app.current = game
            app.mode.loadDemo(.curfew, elapsed: 520)
            app.mode.curfew = CurfewState(me: .init(role: .runner, startedAs: .runner), taggers: store.roster
                .filter { store.roles[$0.userId] == .hunter }.map { CurfewName(userId: $0.userId, name: $0.name) })
        }

        if args.contains("-demoModesEvents") || args.contains("-demoModesList") {
            var other = sample(.hotZone, status: .draft, organizer: me)
            other.startsAt = .now.addingTimeInterval(2 * 86_400)
            var old = sample(.sardines, status: .draft, organizer: me)
            old.startsAt = .now.addingTimeInterval(3 * 86_400)
            app.games = [game, other, old]
            store.games = app.games
            app.selectedTab = args.contains("-demoModesList") ? .organize : .events
        } else if args.contains("-demoModesDetail") {
            app.selectedTab = .events
        } else if args.contains("-demoModesTeamBadge") {
            app.current = game
            app.roster = store.roster
            app.myRole = args.contains("-demoModesGold") ? .gold : .blue
            app.selectedTab = .game
        } else {
            app.selectedTab = .organize
            if screen(args) != nil { app.organizerGameToOpen = game.id }
        }
    }

    static func sample(_ mode: GameMode, status: GameStatus, organizer: UUID) -> Game {
        let setup = GameSetup.suggested(mode, players: mode == .hotZone ? 24 : 16)
        let started = !status.isJoinable
        return Game(id: UUID(), title: GameSetup.defaultTitle(mode), kind: "scheduled", startsAt: .now.addingTimeInterval(86_400),
                    locationName: "Kiwanis Park", joinCode: mode == .hotZone ? "GN-4ZNE" : "GN-7K4Q", status: status, config: setup.config,
                    startedAt: started ? .now.addingTimeInterval(-600) : nil, configVersion: 2, startLat: lat, startLng: lng,
                    boundaryM: setup.radiusM, seekStartsAt: started ? .now.addingTimeInterval(-520) : nil,
                    endsAt: started ? .now.addingTimeInterval(680) : nil, organizerId: organizer, mode: mode)
    }

    private static func common(_ mode: GameMode) -> ModeCommon {
        ModeCommon(mode: mode, phase: .live, elapsedS: 520, durationS: 1200, seekStartsAt: .now.addingTimeInterval(-520),
                   endsAt: .now.addingTimeInterval(680), organizerView: true)
    }

    private static func people(_ store: OrganizerStore, outside: String? = nil) -> [OrganizerPerson] {
        let center = ZoneLayout(center: .init(latitude: lat, longitude: lng), areaM: 200, zoneM: 20)
        return store.roster.enumerated().map { i, p in
            let out = p.name == outside
            let spot = center.point(meters: out ? 215 : 40 + Double((i * 53) % 100), bearing: Double(i) * 79)
            return OrganizerPerson(userId: p.userId, name: p.name, lat: spot.latitude, lng: spot.longitude,
                                   group: store.roles[p.userId]?.rawValue ?? "runner", stale: p.name == "Eli", outside: out)
        }
    }

    private static func curfewLive(_ store: OrganizerStore) -> OrganizerLive {
        let end = ZoneLayout.move(.init(latitude: lat, longitude: lng), meters: 49, bearing: 60)
        let hint = ZoneLayout.move(.init(latitude: lat, longitude: lng), meters: 70, bearing: 200)
        let lantern = ZoneLayout.move(.init(latitude: lat, longitude: lng), meters: 90, bearing: 330)
        return OrganizerLive(common: common(.curfew), receivedAt: .now, curfew: OrganizerCurfew(
            light: .init(start: .init(lat: lat, lng: lng, radiusM: 220), end: .init(lat: end.latitude, lng: end.longitude, radiusM: 130),
                         holdS: 300, shrinkS: 720),
            lantern: .init(lat: lantern.latitude, lng: lantern.longitude, spotsLeft: 1, endsAtS: 660),
            nextLanternS: 720, counts: .init(runners: 8, hunters: 3),
            hint: .init(lat: hint.latitude, lng: hint.longitude, radiusM: 45, atS: 480), nextHintS: 600,
            people: people(store, outside: "Theo")))
    }

    private static func hotZoneLive(_ store: OrganizerStore) -> OrganizerLive {
        let owners: [String?] = ["blue", "gold", nil, "blue", "gold"]
        let zones = store.zones.enumerated().map { i, z in
            OrganizerHotZone.Zone(id: i + 1, name: z.name, lat: z.lat, lng: z.lng, radiusM: 20, owner: owners[i],
                                  taking: i == 2 ? "gold" : nil, takingS: i == 2 ? 12 : 0, contested: i == 3, hot: i == 1,
                                  blue: [2, 0, 0, 1, 0][i], gold: [0, 1, 2, 1, 1][i])
        }
        return OrganizerLive(common: common(.hotZone), receivedAt: .now, hotZone: OrganizerHotZone(
            score: .init(blue: 246, gold: 212), teams: .init(blue: 6, gold: 5), zones: zones,
            hot: .init(zoneId: 2, untilS: 640), nextVoteS: 840, people: people(store)))
    }
}
#endif
