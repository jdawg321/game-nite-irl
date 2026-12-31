#if DEBUG
import Foundation

/// Sample data for screenshots: launch with -demoOrganizer and one of these. No network.
///   -demoHotZoneCountdown, HeadStart    before play
///   -demoHotZoneLive, Three, Ten        two zones live, seen from outside them (three live, ten spots)
///   -demoHotZoneOpen                    the first seconds, nobody holds anything
///   -demoHotZoneInside, Taking, Holding standing in a zone without the other team
///   -demoHotZoneBattle, BattleGold, BattleLosing, BattleAlmost    a tap battle you can really play:
///                                       Gold taps back about 3 times a second (Almost is a few taps from winning)
///   -demoHotZoneBattleHeld              your team is at its end of the bar
///   -demoHotZoneBattleAlone             the other team has just stepped out
///   -demoHotZoneBattleVote              a battle while your team votes
///   -demoHotZoneBattleOffline           taps aren't getting through
///   -demoHotZoneVote, VotePicked, VoteList, VoteInside, VoteTied, Voted    your team picks the next zone
///   -demoHotZoneWaiting                 the other team is voting
///   -demoHotZoneNew, NewRandom, NewInside    a zone just opened
///   -demoHotZoneMoves, Took, Lost       the change lands 2 s after launch
///   -demoHotZoneGold                    the same game from Gold
///   -demoHotZoneWatching                an organizer who isn't playing
///   -demoHotZoneQuiet, Offline, Outside, LastMinute
///   -demoHotZonePaused, Results, ResultsLost, ResultsTie, ResultsStopped, ResultsOld, ResultsMissing, Walkthrough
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
        case "Results", "ResultsLost", "ResultsTie", "ResultsStopped", "ResultsOld", "ResultsMissing":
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

    private static let layout: [(name: String, east: Double, north: Double)] = [
        ("Oak", -45, 105), ("Slide", 120, 50), ("Bridge", -125, 5), ("Pond", 65, -95), ("Field", -70, -100), ("Stairs", 0, 0),
        ("Gate", 45, 160), ("Court", 165, -40), ("Garden", -150, 100), ("Steps", -5, -170),
    ]

    static func zone(_ id: Int, _ owner: HotZoneTeam?, opened: Double, closes: Double) -> HotZoneState.Zone {
        let l = layout[id - 1], p = place(l.east, l.north)
        return .init(id: id, name: l.name, lat: p.lat, lng: p.lng, radiusM: 20, owner: owner, openedS: opened, closesS: closes)
    }

    static func spot(_ id: Int) -> HotZoneState.Spot {
        let l = layout[id - 1], p = place(l.east, l.north)
        return .init(id: id, name: l.name, lat: p.lat, lng: p.lng)
    }

    /// 7:20 in: Blue holds Oak for 1:48 more, Gold holds Pond for 3:20.
    static func sample(team: HotZoneTeam = .blue, elapsed: Double = 440, spots: Int = 6) -> HotZoneState {
        let blue: [(String, Double, Double)] = [("Lucas", -52, 100), ("Maya", -36, 110), ("Priya", 90, 20), ("Leo", -90, 60), ("Dev", 20, -40)]
        let gold: [(String, Double, Double)] = [("Theo", 60, -90), ("Ava", 72, -101), ("Nina", 104, -40), ("Eli", 40, 60), ("Kai", -60, -60)]
        let people = (team == .blue ? blue : gold).enumerated().map { i, p in
            let at = place(p.1, p.2)
            return HotZoneState.Person(userId: UUID(), name: p.0, lat: at.lat, lng: at.lng, group: team.rawValue, stale: i == 4)
        }
        let me = place(-20, 35)
        return HotZoneState(
            me: .init(team: team, zoneId: nil, zonesTaken: 4, zoneTimeS: 312, taps: 96),
            score: HotZoneScore(blue: 96, gold: 122), teams: HotZoneScore(blue: 6, gold: 6),
            zones: [zone(1, .blue, opened: elapsed - 132, closes: elapsed + 108), zone(4, .gold, opened: elapsed - 40, closes: elapsed + 200)],
            spots: (1...spots).filter { $0 != 1 && $0 != 4 }.map(spot),
            vote: nil, nextVoteS: elapsed + 78, lastOpened: nil, takeS: 10,
            people: people + [HotZoneState.Person(userId: UUID(), name: "Jordan", lat: me.lat, lng: me.lng, group: "me")])
    }

    private static func live(_ app: AppState, _ key: String) {
        var elapsed = 440.0
        var config = GameConfig(mode: .hotZone)
        let role: PlayerRole = key.contains("Gold") ? .gold : .blue
        var s = sample(team: HotZoneTeam(role: role)!, spots: key == "Ten" ? 10 : 6)
        /// Stands you in Oak with these players.
        func stand(_ blue: Int, _ gold: Int, owner: HotZoneTeam?, taking: HotZoneTeam? = nil, seconds: Double = 0, meter: Double? = nil) {
            s.me?.zoneId = 1
            s.zones[0].blue = blue; s.zones[0].gold = gold
            s.zones[0].owner = owner; s.zones[0].taking = taking; s.zones[0].takingS = seconds
            s.zones[0].battle = meter.map { .init(meter: $0) }
            let me = place(-48, 97)
            if let i = s.people.firstIndex(where: { $0.group == "me" }) { s.people[i].lat = me.lat; s.people[i].lng = me.lng }
        }
        /// Oak closes in `left` seconds, and Blue picks what's next.
        func vote(_ left: Double = 24, mine: Int? = nil, team: HotZoneTeam = .blue) {
            s.zones[0].closesS = elapsed + left; s.zones[0].openedS = elapsed + left - 240
            s.zones[1].closesS = elapsed + left + 92
            s.nextVoteS = nil
            s.vote = .init(round: 3, team: team, closingZoneId: 1, closesAtS: elapsed + left)
            if team.rawValue == s.me?.team.rawValue || s.me == nil {
                s.vote?.tally = [.init(zoneId: 3, votes: 3), .init(zoneId: 2, votes: 1), .init(zoneId: 5, votes: 0), .init(zoneId: 6, votes: 0)]
                s.vote?.voted = 4; s.vote?.voters = 6; s.vote?.myVote = mine
            }
        }
        /// Oak has just closed and Bridge is open.
        func moved(_ ago: Double, by team: HotZoneTeam?) {
            s.zones[0] = zone(3, nil, opened: elapsed - ago, closes: elapsed - ago + 240)
            s.zones[1].closesS = elapsed + 92
            s.spots = [1, 2, 5, 6].map(spot)
            s.vote = nil; s.nextVoteS = elapsed + 62
            s.lastOpened = .init(zoneId: 3, calledBy: team, openedS: elapsed - ago, closedZoneId: 1)
            s.score = HotZoneScore(blue: 114, gold: 140)
        }

        switch key {
        case "Countdown", "HeadStart":
            if key == "HeadStart" { config.headStart = true; config.headStartMin = 2 }
            elapsed = key == "HeadStart" ? -75 : -6
            s.score = HotZoneScore()
            s.zones = [zone(1, nil, opened: 0, closes: 120), zone(4, nil, opened: 0, closes: 240)]
            s.nextVoteS = 90
        case "Open":
            elapsed = 8
            s.score = HotZoneScore(); s.nextVoteS = 90
            s.zones = [zone(1, nil, opened: 0, closes: 120), zone(4, nil, opened: 0, closes: 240)]
            s.zones[1].taking = .gold; s.zones[1].takingS = 3
        case "Three":
            config.zonesLive = 3
            s.zones.append(zone(2, nil, opened: elapsed - 10, closes: elapsed + 230))
            s.zones[2].battle = .init(meter: 20)
            s.spots.removeAll { $0.id == 2 }
        case "Inside": stand(2, 0, owner: .gold)
        case "Taking": stand(3, 0, owner: .gold, taking: .blue, seconds: 3)
        case "Holding": stand(3, 0, owner: .blue)
        case "Battle", "BattleOffline": stand(3, 2, owner: .gold, meter: 24)
        case "BattleGold": stand(2, 3, owner: .blue, meter: 30)
        case "BattleLosing": stand(1, 3, owner: .blue, meter: -62)
        case "BattleAlmost", "Took": stand(3, 2, owner: .gold, meter: 88)
        case "BattleHeld": stand(3, 2, owner: .blue, meter: 100)
        case "BattleAlone": stand(3, 0, owner: .gold, meter: 24)
        case "BattleVote": stand(3, 2, owner: .gold, meter: 24); vote()
        case "Lost": stand(1, 3, owner: .blue, meter: -92)
        case "Vote", "VotePicked", "VoteList": vote()
        case "VoteTied": vote(); s.score = HotZoneScore(blue: 122, gold: 122)
        case "VoteInside": stand(2, 0, owner: .gold, taking: .blue, seconds: 1); vote()
        case "Voted": vote(mine: 3); s.vote?.voted = 5
        case "Waiting": s.score = HotZoneScore(blue: 122, gold: 96); vote(team: .gold)
        case "New": moved(4, by: .blue)
        case "NewRandom": moved(4, by: nil)
        case "NewInside": moved(4, by: .gold); s.me?.zoneId = 4; s.zones[1].blue = 2; s.zones[1].gold = 0
        case "Moves": vote(2, mine: 3)
        case "Watching":
            s.people = (sample().people + sample(team: .gold).people).filter { $0.group != "me" }
            s.me = nil
            for i in s.zones.indices { s.zones[i].blue = 2; s.zones[i].gold = i * 2 }
        case "LastMinute":
            elapsed = 1163; s.score = HotZoneScore(blue: 298, gold: 270)
            s.zones = [zone(1, .blue, opened: 1080, closes: 1200), zone(4, .gold, opened: 960, closes: 1200)]
            s.nextVoteS = nil
        default: break
        }

        app.showDemoGame(.hotZone, title: title, elapsed: elapsed, role: role, config: config, boundaryM: 230)
        if key == "Watching" { app.mode.common?.organizerView = true; app.myRole = nil }
        app.mode.hotZone = s
        app.live.outOfBounds = key == "Outside"
        app.mode.offline = key == "Offline" || key == "BattleOffline"
        if key == "Quiet" { app.live.lastReportAt = .now.addingTimeInterval(-75) }

        switch key {
        case "Battle", "BattleGold", "BattleLosing", "BattleAlmost", "BattleVote", "BattleHeld": opponents(app)
        case "Took", "Lost":
            later(app) {
                $0.zones[0].owner = key == "Took" ? .blue : .gold
                $0.zones[0].battle = .init(meter: key == "Took" ? 100 : -100)
            }
        case "Moves":
            let now = elapsed + 2
            elapsed = now
            moved(0, by: .blue)
            let next = s
            later(app) { $0 = next }
        default: break
        }
    }

    private static func later(_ app: AppState, _ change: @escaping (inout HotZoneState) -> Void) {
        Task {
            try? await Task.sleep(for: .seconds(2))
            if var s = app.mode.hotZone { change(&s); app.mode.hotZone = s }
        }
    }

    // MARK: Playing the other side

    private static var movedAt = 0.0

    /// Stands in for the server: the other team taps about 3 times a second, and the bar moves
    /// even when you don't.
    private static func opponents(_ app: AppState) {
        movedAt = HotZoneBattle.now
        Task {
            while app.mode.demo, app.mode.hotZone?.myZone?.battle != nil {
                try? await Task.sleep(for: .seconds(ModeStore.fastPollSeconds))
                push(app, mine: 0)
            }
        }
    }

    private static func push(_ app: AppState, mine n: Int) {
        guard var s = app.mode.hotZone, let team = s.me?.team, let i = s.zones.firstIndex(where: { $0.id == s.me?.zoneId }),
              let meter = s.zones[i].battle?.meter else { return }
        let now = HotZoneBattle.now, dt = min(now - movedAt, 4)
        movedAt = now
        let counted = min(Double(n), 4 * TapMeter.tapsPerSecond)
        let next = min(max(meter + TapMeter.sign(team) * (counted - 3 * dt), -TapMeter.end), TapMeter.end)
        s.zones[i].battle?.meter = next
        s.me?.taps += Int(counted)
        if let holder = TapMeter.holder(next) { s.zones[i].owner = holder }
        app.mode.hotZone = s
    }

    static func tap(_ app: AppState, zone: Int, _ n: Int) async -> HotZoneTapReply? {
        if app.mode.offline { return nil }
        try? await Task.sleep(for: .seconds(0.15))
        push(app, mine: n)
        guard let z = app.mode.hotZone?.zone(zone), let meter = z.battle?.meter else { return nil }
        return .init(meter: meter, counted: n, battle: true, owner: z.owner?.rawValue)
    }

    static func vote(_ app: AppState, _ id: Int) {
        guard var v = app.mode.hotZone?.vote else { return }
        for i in (v.tally ?? []).indices {
            if v.tally?[i].zoneId == v.myVote { v.tally?[i].votes -= 1 }
            if v.tally?[i].zoneId == id { v.tally?[i].votes += 1 }
        }
        if v.myVote == nil { v.voted = (v.voted ?? 0) + 1 }
        v.myVote = id
        app.mode.hotZone?.vote = v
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
                                                       zonesTaken: $0.2, zoneTimeS: $0.3, place: $0.4,
                                                       taps: key == "ResultsOld" ? nil : $0.2 * 57 + Int($0.3) % 90) }
        var mine = HotZoneResults.Me(team: .blue, zonesTaken: 6, zoneTimeS: 495, taps: key == "ResultsOld" ? nil : 387)
        if key == "ResultsLost" {
            // Further down the list, so the short list has to add you.
            players[2].zonesTaken = 1; players[2].zoneTimeS = 120; players[2].place = 12
            players.append(players.remove(at: 2))
            for i in 2..<players.count - 1 { players[i].place = max(3, players[i].place - 1) }
            mine = .init(team: .blue, zonesTaken: 0, zoneTimeS: 42, taps: 0)
            players[players.count - 1].zonesTaken = 0; players[players.count - 1].zoneTimeS = 42; players[players.count - 1].taps = 0
        }
        app.mode.hotZoneResults = HotZoneResults(
            winner: score.leader.flatMap { .init(rawValue: $0.rawValue) } ?? .tie, score: score, me: mine, players: players,
            hotZones: [.init(zone: "Bridge", calledBy: .blue, atS: 620), .init(zone: "Oak", calledBy: .blue, atS: 860),
                       .init(zone: "Pond", calledBy: .gold, atS: 1040)])
    }
}
#endif
