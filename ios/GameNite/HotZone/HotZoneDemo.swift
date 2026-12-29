#if DEBUG
import Foundation

/// Sample data for screenshots: launch with -demoOrganizer and one of these. No network.
///   -demoHotZoneCountdown, HeadStart    before play
///   -demoHotZoneLive (or Hot)           a hot zone, seen from outside it
///   -demoHotZoneOpen                    the first minutes, nobody ahead
///   -demoHotZoneTaking, Losing, Even, Holding, Outnumbered    standing in a zone
///   -demoHotZoneTook, Lost, TurnedHot   the change lands 2 s after launch
///   -demoHotZoneVote, VotePicked, VoteLate, Voted             your team calls the hot zone; back on the map
///   -demoHotZoneWaiting                 the other team is voting
///   -demoHotZoneGold                    the same game from Gold
///   -demoHotZoneWatching                an organizer who isn't playing
///   -demoHotZoneQuiet, Offline, Outside, LastMinute, Seven
///   -demoHotZonePaused, Results, ResultsLost, ResultsTie, ResultsStopped, ResultsMissing, Walkthrough
@MainActor
enum HotZoneDemo {
    static let title = "Friday Night Hot Zone"

    static func load(app: AppState, args: [String]) {
        guard let key = args.first(where: { $0.hasPrefix("-demoHotZone") })?.dropFirst("-demoHotZone".count) else { return }
        // Friday's lobby is Sardines; six more people make two teams worth showing.
        let more = ["Priya", "Leo", "Nina", "Dev", "Eli", "Kai"]
        if let gid = app.current?.id, app.roster.count < 12 {
            app.roster += more.map { Player(gameId: gid, userId: UUID(), status: .joined, ready: true, volunteer: false,
                                            joinedAt: .now, profile: PlayerName(displayName: $0)) }
        }
        app.live.lastReportAt = .now.addingTimeInterval(-3)

        switch key {
        case "Walkthrough":
            app.showDemoGame(.hotZone, title: title, status: .lobby)
            app.showWalkthrough = true
        case "Paused":
            app.showDemoGame(.hotZone, title: title, status: .paused, role: .blue)
        case "Results", "ResultsLost", "ResultsTie", "ResultsStopped", "ResultsMissing":
            results(app, String(key))
        default:
            live(app, String(key))
        }
    }

    // MARK: Live

    private static let base = (lat: 40.2338, lng: -111.6585)

    /// Meters east and north of the start point.
    static func place(_ east: Double, _ north: Double) -> (lat: Double, lng: Double) {
        (base.lat + north / 111_320, base.lng + east / (111_320 * cos(base.lat * .pi / 180)))
    }

    static func zone(_ id: Int, _ name: String, _ east: Double, _ north: Double, _ owner: HotZoneTeam?) -> HotZoneState.Zone {
        let p = place(east, north)
        return HotZoneState.Zone(id: id, name: name, lat: p.lat, lng: p.lng, radiusM: 20, owner: owner)
    }

    /// Mid-game: Blue holds Oak and Bridge, Gold holds the rest, and Blue called Bridge.
    static func sample(team: HotZoneTeam = .blue) -> HotZoneState {
        let blue: [(String, Double, Double)] = [("Lucas", 8, -6), ("Maya", -122, 96), ("Priya", 14, 9), ("Leo", -60, 40), ("Dev", 60, -70)]
        let gold: [(String, Double, Double)] = [("Theo", 118, 112), ("Ava", -118, -104), ("Nina", 104, -96), ("Eli", 40, 60), ("Kai", 90, 20)]
        let people = (team == .blue ? blue : gold).enumerated().map { i, p in
            let at = place(p.1, p.2)
            return HotZoneState.Person(userId: UUID(), name: p.0, lat: at.lat, lng: at.lng, group: team.rawValue, stale: i == 4)
        }
        let me = place(-20, -48)
        return HotZoneState(
            me: .init(team: team, zoneId: nil, zonesTaken: 4, zoneTimeS: 312),
            score: HotZoneScore(blue: 412, gold: 438), teams: HotZoneScore(blue: 6, gold: 6),
            zones: [zone(1, "Oak", -120, 100, .blue), zone(2, "Slide", 115, 110, .gold), zone(3, "Bridge", 0, 0, .blue),
                    zone(4, "Pond", -115, -105, .gold), zone(5, "Field", 105, -98, .gold)],
            hot: nil, nextVoteS: nil, vote: nil,
            people: people + [HotZoneState.Person(userId: UUID(), name: "Jordan", lat: me.lat, lng: me.lng, group: "me")])
    }

    private static func live(_ app: AppState, _ key: String) {
        var s = sample()
        var elapsed = 668.0
        var config = GameConfig(mode: .hotZone)
        var role = PlayerRole.blue
        func hot(_ zone: Int, until: Double = 800) {
            s.hot = .init(zoneId: zone, calledBy: .blue, untilS: until)
            for i in s.zones.indices { s.zones[i].hot = s.zones[i].id == zone }
        }
        /// Puts you in Bridge with these players.
        func stand(_ blue: Int, _ gold: Int, owner: HotZoneTeam?, taking: HotZoneTeam? = nil, seconds: Double = 0) {
            s.me?.zoneId = 3
            s.zones[2].blue = blue; s.zones[2].gold = gold
            s.zones[2].owner = owner; s.zones[2].taking = taking; s.zones[2].takingS = seconds
            s.zones[2].contested = blue > 0 && gold > 0
        }
        /// 4:00 in, before the first vote.
        func early() {
            elapsed = 240
            s.nextVoteS = 600
            s.score = HotZoneScore(blue: 96, gold: 81)
        }

        switch key {
        case "Countdown", "HeadStart":
            if key == "HeadStart" { config.headStart = true; config.headStartMin = 2 }
            elapsed = key == "HeadStart" ? -75 : -6
            s.score = HotZoneScore()
            s.nextVoteS = 600
            for i in s.zones.indices { s.zones[i].owner = nil }
        case "Open":
            elapsed = 20
            s.score = HotZoneScore(); s.nextVoteS = 600
            for i in s.zones.indices { s.zones[i].owner = nil }
            s.zones[1].taking = .gold; s.zones[1].takingS = 6
        case "Taking": early(); stand(3, 1, owner: .gold, taking: .blue, seconds: 6)
        case "Losing": early(); stand(1, 3, owner: .blue, taking: .gold, seconds: 11)
        case "Even": early(); stand(2, 2, owner: .gold)
        case "Holding": stand(3, 2, owner: .blue); hot(3)
        case "Outnumbered": hot(5); stand(1, 3, owner: .gold)
        case "Took": early(); stand(3, 1, owner: .gold, taking: .blue, seconds: 18)
        case "Lost": early(); stand(1, 3, owner: .blue, taking: .gold, seconds: 18)
        case "TurnedHot": elapsed = 619
        case "Vote", "VotePicked", "Voted", "VoteLate":
            elapsed = key == "VoteLate" ? 1025 : 604
            s.vote = .init(round: key == "VoteLate" ? 3 : 1, team: .blue, closesAtS: key == "VoteLate" ? 1040 : 620,
                           myVote: key == "Voted" ? 3 : nil,
                           tally: [.init(zoneId: 1, votes: 2), .init(zoneId: 2, votes: 1), .init(zoneId: 3, votes: 3),
                                   .init(zoneId: 4, votes: 0), .init(zoneId: 5, votes: 0)])
        case "Waiting":
            elapsed = 604
            s.score = HotZoneScore(blue: 438, gold: 412)
            s.vote = .init(round: 1, team: .gold, closesAtS: 620)
        case "Gold":
            s = sample(team: .gold); role = .gold; hot(3)
        case "Watching":
            hot(3)
            s.people = (sample().people + sample(team: .gold).people).filter { $0.group != "me" }
            s.me = nil
            for i in s.zones.indices { s.zones[i].blue = 1; s.zones[i].gold = i % 3 }
        case "LastMinute": elapsed = 1163; s.score = HotZoneScore(blue: 690, gold: 648)
        case "Seven":
            s.zones += [zone(6, "Playground", 10, 150, nil), zone(7, "North stairs", -5, -150, .blue)]
            hot(6)
        default: hot(3)
        }

        app.showDemoGame(.hotZone, title: title, elapsed: elapsed, role: role, config: config, boundaryM: 230)
        if key == "Watching" { app.mode.common?.organizerView = true; app.myRole = nil }
        app.mode.hotZone = s
        app.live.outOfBounds = key == "Outside"
        app.mode.offline = key == "Offline"
        if key == "Quiet" { app.live.lastReportAt = .now.addingTimeInterval(-75) }

        var next = s
        switch key {
        case "Took":
            next.zones[2].owner = .blue; next.zones[2].taking = nil; next.zones[2].takingS = 0
            next.me?.zonesTaken += 1
        case "Lost":
            next.zones[2].owner = .gold; next.zones[2].taking = nil; next.zones[2].takingS = 0
        case "TurnedHot":
            next.hot = .init(zoneId: 5, calledBy: .blue, untilS: 800)
            next.zones[4].hot = true
        default: return
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            app.mode.hotZone = next
        }
    }

    // MARK: Results

    private static func results(_ app: AppState, _ key: String) {
        let stopped = key == "ResultsStopped"
        let score = switch key {
        case "ResultsLost": HotZoneScore(blue: 655, gold: 702)
        case "ResultsTie": HotZoneScore(blue: 700, gold: 700)
        case "ResultsStopped": HotZoneScore(blue: 212, gold: 188)
        default: HotZoneScore(blue: 702, gold: 655)
        }
        let reason = stopped ? "Stopped for lightning"
            : score.leader.map { "\($0.name) wins \(score[$0]) to \(score[$0.other])" } ?? "Tied at \(score.blue)"
        app.showDemoGame(.hotZone, title: title, status: stopped ? .terminated : .finished, elapsed: 1200, role: .blue, endReason: reason)
        guard key != "ResultsMissing" else { return }
        let me = app.myUserId ?? UUID()
        let rows: [(String, HotZoneTeam, Int, Double, Int)] = [
            ("Priya", .blue, 8, 610, 1), ("Theo", .gold, 7, 588, 2), ("Jordan", .blue, 6, 495, 3), ("Maya", .blue, 5, 470, 4),
            ("Ava", .gold, 5, 470, 4), ("Lucas", .blue, 4, 402, 6), ("Nina", .gold, 4, 377, 7), ("Leo", .blue, 3, 350, 8),
            ("Eli", .gold, 3, 301, 9), ("Dev", .blue, 2, 288, 10), ("Kai", .gold, 1, 140, 11), ("Sam", .gold, 0, 65, 12),
        ]
        var players = rows.map { HotZoneResults.Player(userId: $0.0 == "Jordan" ? me : UUID(), name: $0.0, team: $0.1,
                                                       zonesTaken: $0.2, zoneTimeS: $0.3, place: $0.4) }
        var mine = HotZoneResults.Me(team: .blue, zonesTaken: 6, zoneTimeS: 495)
        if key == "ResultsLost" {
            // Further down the list, so the short list has to add you.
            players[2].zonesTaken = 1; players[2].zoneTimeS = 120; players[2].place = 12
            players.append(players.remove(at: 2))
            for i in 2..<players.count - 1 { players[i].place = max(3, players[i].place - 1) }
            mine = .init(team: .blue, zonesTaken: 0, zoneTimeS: 42)
            players[players.count - 1].zonesTaken = 0; players[players.count - 1].zoneTimeS = 42
        }
        app.mode.hotZoneResults = HotZoneResults(
            winner: score.leader.flatMap { .init(rawValue: $0.rawValue) } ?? .tie, score: score, me: mine, players: players,
            hotZones: [.init(zone: "Bridge", calledBy: .blue, atS: 620), .init(zone: "Oak", calledBy: .blue, atS: 860),
                       .init(zone: "Pond", calledBy: .gold, atS: 1040)])
    }
}
#endif
