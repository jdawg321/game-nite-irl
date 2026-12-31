#if DEBUG
import CoreLocation
import Foundation
import SwiftUI

/// Sample data for the organizer's new screens: launch with -demoOrganizer and an argument
/// starting with -demoModes. No network.
///   -demoModesPick, -demoModesSwitch, -demoModesNewCurfew, -demoModesNewHotZone, -demoModesNewSardines
///   -demoModesCurfewRules, -demoModesCurfewPlayers, -demoModesCurfewMap, -demoModesCurfewTagged
///   -demoModesCurfewPlaying (you organize and play; add -demoModesHunting to be a hunter), -demoModesNoLocation (add to -demoModesCurfewMap)
///   -demoModesHotZoneRules, -demoModesTeams, -demoModesZones, -demoModesZoneEdit, -demoModesHotZoneMap
///   -demoModesOldZones (a game from before there were at least 5 spots; add to -demoModesZones)
///   -demoModesJailEdit (the jail's map), -demoModesBadJail (it's too far out)
///   -demoModesTeamBadge, -demoModesEvents, -demoModesDetail, -demoModesList, -demoModesDraft
///   -demoModesUnplaced (no spots yet), -demoModesSardines (Sardines controls, unchanged)
/// Settings, to add to any Curfew one:
///   -demoModesJail (tagged runners go to jail), -demoModesExtras (hints and lanterns), -demoModesSteady (no shrinking)
/// What's going on, to add to -demoModesHotZoneMap: -demoModesVote, -demoModesBattle, -demoModesLastMinutes
/// Add -demoModesBottom to open a game's controls scrolled to the end, or -demoModesCard "Extras" to
/// scroll to a card of the rules, also in New game.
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
                     "-demoModesUnplaced", "-demoModesSardines", "-demoModesJailEdit", "-demoModesBadJail", "-demoModesSwitch"]
        return args.contains(where: rules.contains) ? .rules : nil
    }

    /// What the New game sheet starts with.
    static func newGame(_ args: [String]) -> GameSetup? {
        var setup: GameSetup?
        if args.contains("-demoModesNewCurfew") { setup = .starting(.curfew) }
        if args.contains("-demoModesNewHotZone") { setup = .starting(.hotZone) }
        if var s = setup {
            apply(args, to: &s.config)
            return s
        }
        return nil
    }

    static func opensNewGame(_ args: [String]) -> Bool {
        args.contains(where: ["-demoModesPick", "-demoModesNewCurfew", "-demoModesNewHotZone", "-demoModesNewSardines"].contains)
    }

    private static func apply(_ args: [String], to config: inout GameConfig) {
        if args.contains("-demoModesJail") || args.contains("-demoModesJailEdit") || args.contains("-demoModesBadJail") { config.onTag = "jail" }
        if args.contains("-demoModesExtras") { config.lanterns = true }
        if args.contains("-demoModesSteady") { config.lightShrinks = false }
    }

    static func load(app: AppState, args: [String]) {
        guard args.contains(where: { $0.hasPrefix("-demoModes") }), let me = app.myUserId else { return }
        let store = app.organizer
        let playing = args.contains("-demoModesCurfewPlaying")
        let live = playing || args.contains(where: ["-demoModesCurfewMap", "-demoModesCurfewTagged", "-demoModesHotZoneMap"].contains)
        let hot = args.contains(where: ["-demoModesHotZoneRules", "-demoModesTeams", "-demoModesZones", "-demoModesZoneEdit",
                                        "-demoModesHotZoneMap", "-demoModesTeamBadge", "-demoModesDetail", "-demoModesUnplaced"].contains)
        let mode: GameMode = args.contains("-demoModesSardines") ? .sardines : hot ? .hotZone : .curfew
        let status: GameStatus = live ? .active : args.contains("-demoModesDraft") || args.contains("-demoModesSwitch") ? .draft : .lobby
        var game = sample(mode, status: status, organizer: me)
        apply(args, to: &game.config)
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
            let count = args.contains("-demoModesOldZones") ? 3 : 6
            store.zones = zip(["Oak", "Slide", "Pond", "Field", "Bridge", "Court"], layout.spreadPins(count)).map { name, pin in
                ZonePin(name: name, lat: pin.lat, lng: pin.lng)
            }
        }
        let jail = game.config.hasJail
        if jail, live {
            // Three of the runners were caught and wait in jail, or are walking there.
            for p in store.roster where ["Priya", "Dev", "Nina"].contains(p.name) { store.roles[p.userId] = .jailed }
        }
        if jail, let layout = JailLayout(game: game) {
            let bad = args.contains("-demoModesBadJail")
            let spot = bad ? ZoneLayout.move(layout.center, meters: 180, bearing: 120) : layout.center
            store.jail = JailSpot(lat: spot.latitude, lng: spot.longitude, radiusM: JailLayout.radiusM, moved: bad)
        }
        if live { store.live = hot ? hotZoneLive(store, args) : curfewLive(store, game.config) }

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
            let hunting = args.contains("-demoModesHunting")
            if hunting {
                store.roles[me] = .hunter
                let jailed = store.live?.curfew?.jailed.map(\.userId)
                store.live?.curfew?.undo = jailed
                store.live?.curfew?.jail?.people = []
            }
            app.mode.curfew = CurfewState(me: .init(role: hunting ? .hunter : .runner, startedAs: hunting ? .hunter : .runner), taggers: hunting ? [] : store.roster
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
        let setup = GameSetup.starting(mode)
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
            let role = store.roles[p.userId]
            // In jail, except Nina, who is still on the way.
            let inJail = role == .jailed && p.name != "Nina"
            let spot = center.point(meters: inJail ? 6 : out ? 215 : 40 + Double((i * 53) % 100), bearing: Double(i) * 79)
            return OrganizerPerson(userId: p.userId, name: p.name, lat: spot.latitude, lng: spot.longitude,
                                   group: role?.rawValue ?? "runner", stale: p.name == "Eli", outside: out)
        }
    }

    private static func curfewLive(_ store: OrganizerStore, _ c: GameConfig) -> OrganizerLive {
        let middle = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        let end = ZoneLayout.move(middle, meters: 49, bearing: 60)
        let hint = ZoneLayout.move(middle, meters: 70, bearing: 200)
        let lantern = ZoneLayout.move(middle, meters: 90, bearing: 330)
        let full = OrganizerCircle(lat: lat, lng: lng, radiusM: 220)
        let roles = store.roles.values
        let waiting = zip(["Priya", "Dev", "Nina"], [262.0, 400, 497]).compactMap { name, since in
            store.roster.first { $0.name == name }.map {
                OrganizerCurfew.Jail.Person(userId: $0.userId, name: name, sinceS: since, arrived: name != "Nina")
            }
        }
        return OrganizerLive(common: common(.curfew), receivedAt: .now, curfew: OrganizerCurfew(
            rules: .init(onTag: c.onTag, lightShrinks: c.lightShrinks),
            jail: c.hasJail ? .init(lat: lat, lng: lng, radiusM: 15, people: waiting) : nil,
            light: .init(start: full, end: c.lightShrinks ? .init(lat: end.latitude, lng: end.longitude, radiusM: 130) : full,
                         holdS: 300, shrinkS: 720),
            lantern: c.lanterns ? .init(lat: lantern.latitude, lng: lantern.longitude, spotsLeft: 1, endsAtS: 660) : nil,
            nextLanternS: c.lanterns ? 720 : nil,
            counts: .init(runners: roles.filter { $0 == .runner }.count, hunters: roles.filter { $0 == .hunter }.count,
                          jailed: c.hasJail ? waiting.count : nil),
            hint: c.hints ? .init(lat: hint.latitude, lng: hint.longitude, radiusM: 45, atS: 480) : nil, nextHintS: c.hints ? 600 : nil,
            people: people(store, outside: "Theo")))
    }

    private static func hotZoneLive(_ store: OrganizerStore, _ args: [String]) -> OrganizerLive {
        let voting = args.contains("-demoModesVote"), battle = args.contains("-demoModesBattle"), last = args.contains("-demoModesLastMinutes")
        func zone(_ i: Int, owner: String?, taking: String? = nil, closes: Double, meter: Double? = nil, blue: Int, gold: Int) -> OrganizerHotZone.Zone {
            let z = store.zones[i]
            return .init(id: i + 1, name: z.name, lat: z.lat, lng: z.lng, radiusM: 20, owner: owner, taking: taking, takingS: taking == nil ? 0 : 6,
                         openedS: closes - 240, closesS: closes, battle: meter.map { .init(meter: $0) }, blue: blue, gold: gold)
        }
        let zones = [zone(0, owner: "blue", closes: last ? 1200 : voting ? 544 : 628, meter: battle ? -34 : nil, blue: 3, gold: battle ? 2 : 0),
                     zone(3, owner: battle ? "gold" : nil, taking: battle ? nil : "gold", closes: last ? 1200 : 720, blue: 0, gold: 2)]
        let spots = store.zones.enumerated().filter { $0.offset != 0 && $0.offset != 3 }.map { i, z in
            OrganizerHotZone.Spot(id: i + 1, name: z.name, lat: z.lat, lng: z.lng)
        }
        return OrganizerLive(common: common(.hotZone), receivedAt: .now, hotZone: OrganizerHotZone(
            score: .init(blue: 96, gold: 122), teams: .init(blue: 6, gold: 5), zones: zones, spots: spots,
            vote: voting ? .init(team: "blue", closesAtS: 544, closingZoneId: 1,
                                 tally: [.init(zoneId: 2, votes: 1), .init(zoneId: 5, votes: 3)], voted: 4, voters: 6) : nil,
            nextVoteS: last || voting ? nil : 598, lastOpened: voting || last ? nil : .init(zoneId: 4, calledBy: "blue", openedS: 480),
            people: people(store)))
    }
}

/// Scrolls to a rules card for a screenshot.
struct DemoScroll: ViewModifier {
    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.task {
                guard let card = UserDefaults.standard.string(forKey: "demoModesCard") else { return }
                try? await Task.sleep(for: .seconds(1.5))
                proxy.scrollTo(card, anchor: .top)
            }
        }
    }
}
#endif
