import CoreLocation
import Foundation
import Testing
@testable import GameNite

private let start = CLLocationCoordinate2D(latitude: 40.2338, longitude: -111.6585)

private func zone(_ id: Int, _ name: String = "Bridge", owner: HotZoneTeam? = nil, taking: HotZoneTeam? = nil, seconds: Double = 0,
                  blue: Int? = nil, gold: Int? = nil, north: Double = 0) -> HotZoneState.Zone {
    .init(id: id, name: name, lat: start.latitude + north / 111_320, lng: start.longitude, radiusM: 20, owner: owner,
          taking: taking, takingS: seconds, blue: blue, gold: gold)
}

private func state(_ zones: [HotZoneState.Zone], in zoneId: Int? = nil, team: HotZoneTeam? = .blue, blue: Int = 0, gold: Int = 0) -> HotZoneState {
    .init(me: team.map { .init(team: $0, zoneId: zoneId) }, score: .init(blue: blue, gold: gold), zones: zones)
}

private func status(_ s: HotZoneState, elapsed: Double = 100, updatedAt: Double = 100, multiplier: Int = 3,
                    here: CLLocationCoordinate2D? = nil) -> HotZoneStatus {
    var config = GameConfig(mode: .hotZone)
    config.multiplier = multiplier
    return .make(s, config: config, elapsed: elapsed, updatedAt: updatedAt, here: here)
}

// MARK: - Decoding

@MainActor
struct HotZoneDecodingTests {
    /// A mode_state reply as the server sends it to a Blue player during a vote.
    private let live = """
    {"mode":"hot_zone","phase":"live","elapsed_s":604.2,"duration_s":1200,"organizer_view":false,
     "seek_starts_at":"2026-12-29T03:00:00.123456+00:00","ends_at":"2026-12-29T03:20:00+00:00",
     "me":{"team":"blue","zone_id":3,"zones_taken":4,"zone_time_s":312},
     "score":{"blue":412,"gold":438},"teams":{"blue":6,"gold":7},
     "zones":[{"id":1,"name":"Oak","lat":40.2347,"lng":-111.6599,"radius_m":20,"owner":"blue","taking":null,"taking_s":0,"contested":false,"hot":false,"blue":null,"gold":null},
              {"id":3,"name":"Bridge","lat":40.2338,"lng":-111.6585,"radius_m":20,"owner":null,"taking":"gold","taking_s":11.5,"contested":true,"hot":true,"blue":1,"gold":3}],
     "hot":{"zone_id":3,"called_by":"gold","until_s":800.5},"next_vote_s":840,
     "vote":{"round":1,"team":"blue","closes_at_s":620,"my_vote":null,"tally":[{"zone_id":1,"votes":2},{"zone_id":3,"votes":0}]},
     "people":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Jordan","lat":40.2338,"lng":-111.6585,"group":"me","stale":false,"recorded_at":"2026-12-29T03:10:01.5+00:00"},
               {"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e60","name":"Maya","lat":40.234,"lng":-111.659,"group":"blue","stale":true,"recorded_at":"2026-12-29T03:08:01+00:00"}]}
    """

    @Test func readsAFullUpdate() throws {
        let store = ModeStore()
        try store.apply(Data(live.utf8))
        let s = try #require(store.hotZone)
        #expect(s.me?.team == .blue && s.me?.zoneId == 3 && s.me?.zonesTaken == 4)
        #expect(s.score == HotZoneScore(blue: 412, gold: 438) && s.teams[.gold] == 7)
        #expect(s.zones.count == 2 && s.zones[0].owner == .blue && s.zones[0].blue == nil)
        #expect(s.myZone?.name == "Bridge" && s.myZone?.taking == .gold && s.myZone?.takingS == 11.5 && s.myZone?.contested == true)
        #expect(s.hot == .init(zoneId: 3, calledBy: .gold, untilS: 800.5))
        #expect(s.vote?.myVote == nil && s.vote?.votes(for: 1) == 2 && s.vote?.votes(for: 9) == 0)
        #expect(s.people.map(\.group) == ["me", "blue"] && s.people[1].stale)
    }

    @Test func theWaitingTeamAndAWatcherGetLess() throws {
        let store = ModeStore()
        try store.apply(Data("""
        {"mode":"hot_zone","phase":"live","elapsed_s":604,"duration_s":1200,"organizer_view":true,"me":null,
         "score":{"blue":1,"gold":2},"zones":[],"hot":null,"next_vote_s":null,"vote":{"round":3,"team":"gold","closes_at_s":620},"people":[]}
        """.utf8))
        let s = try #require(store.hotZone)
        #expect(s.me == nil && s.vote?.tally == nil && s.vote?.votes(for: 1) == 0 && s.nextVoteS == nil)
    }

    @Test func missingPartsNeverStopTheScreen() throws {
        #expect(try JSONDecoder().decode(HotZoneState.self, from: Data("{}".utf8)) == HotZoneState())
    }

    @Test func readsResults() throws {
        let store = ModeStore()
        try store.applyResults(Data("""
        {"mode":"hot_zone","end_reason":"Blue wins 702 to 655","duration_s":1200,"winner":"blue","score":{"blue":702,"gold":655},
         "me":{"team":"blue","zones_taken":6,"zone_time_s":495},
         "players":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Priya","team":"blue","zones_taken":8,"zone_time_s":610,"place":1}],
         "hot_zones":[{"zone":"Bridge","called_by":"blue","at_s":620}]}
        """.utf8))
        let r = try #require(store.hotZoneResults)
        #expect(r.winner == .blue && r.players.first?.zonesTaken == 8 && r.hotZones.first?.zone == "Bridge")
        #expect(r.me?.zoneTimeS == 495)
        // An organizer who didn't play.
        try store.applyResults(Data(#"{"mode":"hot_zone","winner":"tie","score":{"blue":5,"gold":5},"me":null,"players":[],"hot_zones":[]}"#.utf8))
        #expect(store.hotZoneResults?.me == nil && store.hotZoneResults?.headline(stopped: false) == "Tied at 5")
    }
}

// MARK: - Score

struct HotZoneScoreTests {
    @Test func theBarSplitsByScore() {
        #expect(HotZoneScore().blueShare == 0.5)
        #expect(HotZoneScore(blue: 30, gold: 10).blueShare == 0.75)
        #expect(HotZoneScore(blue: 0, gold: 50).blueShare == 0.04)
        #expect(HotZoneScore(blue: 50, gold: 0).blueShare == 0.96)
    }

    @Test func standingIsFromYourSide() {
        let s = HotZoneScore(blue: 412, gold: 438)
        #expect(s.leader == .gold)
        #expect(s.standing(for: .blue) == "Down 26" && s.standing(for: .gold) == "Up 26")
        #expect(HotZoneScore(blue: 7, gold: 7).standing(for: .blue) == "Tied")
        #expect(HotZoneScore(blue: 7, gold: 7).leader == nil)
    }

    @Test func resultWords() {
        var r = HotZoneResults(winner: .gold, score: .init(blue: 655, gold: 702), me: .init(team: .blue, zonesTaken: 1, zoneTimeS: 60))
        #expect(r.headline(stopped: false) == "Gold wins" && r.headline(stopped: true) == "Gold was ahead")
        #expect(r.shareText(title: "Friday", stopped: false) == "My team lost 655 to 702 and I helped take 1 zone at Friday on Game Nite.")
        r.me = nil
        #expect(r.shareText(title: "Friday", stopped: false) == "Gold wins at Friday on Game Nite.")
    }

    @Test func theShortListAlwaysHasYou() {
        let players = (1...12).map { HotZoneResults.Player(userId: UUID(), name: "P\($0)", team: .blue, zonesTaken: 12 - $0, zoneTimeS: 0, place: $0) }
        let r = HotZoneResults(players: players)
        #expect(r.shortList(players[1].userId).map(\.place) == [1, 2, 3, 4, 5])
        #expect(r.shortList(players[9].userId).map(\.place) == [1, 2, 3, 4, 5, 10])
        #expect(r.shortList(nil).count == 5)
        #expect(HotZoneResults(players: Array(players.prefix(3))).shortList(nil).count == 3)
    }
}

// MARK: - Countdowns and words

struct HotZoneStatusTests {
    @Test func takingCountsOnBetweenUpdates() throws {
        let s = state([zone(3, owner: .gold, taking: .blue, seconds: 6, blue: 3, gold: 1)], in: 3)
        let now = status(s)
        #expect(now.title == "Taking Bridge" && now.inside == "3 blue · 1 gold")
        #expect(now.progress == .init(team: .blue, fraction: 0.3, secondsLeft: 14))
        #expect(status(s, elapsed: 104).progress?.secondsLeft == 10)
        // Never past the end while the server's answer is on its way.
        #expect(status(s, elapsed: 160).progress == .init(team: .blue, fraction: 1, secondsLeft: 0))
    }

    @Test func losingEvenHoldingAndOutnumbered() {
        #expect(status(state([zone(3, owner: .blue, taking: .gold, seconds: 1, blue: 1, gold: 3)], in: 3)).title == "Gold is taking Bridge")
        #expect(status(state([zone(3, owner: .gold, blue: 2, gold: 2)], in: 3)).title == "Bridge is even")
        let holding = status(state([zone(3, owner: .blue, blue: 2, gold: 2)], in: 3))
        #expect(holding.title == "Blue holds Bridge" && holding.detail.contains("even") && holding.progress == nil)
        let short = status(state([zone(3, owner: .gold, blue: 1, gold: 3)], in: 3))
        #expect(short.title == "Gold holds Bridge" && short.detail == "You need 3 more Blue players in here to start taking it.")
    }

    @Test func theHotZoneCountsDownThenGoesAway() {
        var s = state([zone(1, "Oak"), zone(3, owner: .gold)])
        s.hot = .init(zoneId: 3, calledBy: .blue, untilS: 232)
        let hot = status(s)
        #expect(hot.title == "Bridge is the hot zone")
        #expect(hot.detail == "Blue called it. Gold holds it. It scores triple for 2:12.")
        #expect(status(s, multiplier: 2).detail.contains("double"))
        #expect(s.isHot(s.zones[1], at: 231) && !s.isHot(s.zones[1], at: 232))
        #expect(status(s, elapsed: 232).title != "Bridge is the hot zone")
        // Standing somewhere else, it's the extra line.
        s.me?.zoneId = 1
        #expect(status(s).note == "Bridge is hot: triple for 2:12")
    }

    @Test func theOtherTeamsVote() {
        var s = state([zone(3)], blue: 9, gold: 5)
        s.vote = .init(round: 1, team: .gold, closesAtS: 114)
        #expect(status(s).title == "Gold is picking the hot zone" && status(s).detail.contains("0:14 left"))
        #expect(status(s, elapsed: 114).title == "Counting votes")
        s.me?.zoneId = 3
        #expect(status(s).note == "Gold is picking the hot zone: 0:14 left")
        #expect(status(s, elapsed: 115).note == "Counting votes")
    }

    @Test func pointsToTheClosestZoneThatIsntYours() {
        var s = state([zone(1, "Oak", owner: .blue, north: 30), zone(2, "Slide", owner: .gold, north: 84), zone(3, "Pond", north: 200)])
        s.nextVoteS = 180
        let st = status(s, here: start)
        #expect(st.title == "Blue holds 1 of 3 zones")
        // 84 m to the middle, 64 m to the edge.
        #expect(st.detail == "Closest to take: Slide, 210 ft away. Gold holds it.")
        #expect(st.note == "Next hot zone vote in 1:20")
        #expect(status(state([zone(1, owner: .blue)])).title == "Blue holds every zone")
        #expect(status(state([zone(1, owner: .gold)])).title == "Take a zone")
    }

    @Test func beforePlayAndWatching() {
        #expect(status(state([zone(1)]), elapsed: -5, updatedAt: -8).title == "You're on Blue")
        #expect(status(state([zone(1), zone(2, owner: .gold)], team: nil)).detail.hasPrefix("1 zone is still open."))
    }

    @Test func asksAgainRightWhenSomethingChanges() {
        var s = state([zone(1), zone(3, taking: .gold, seconds: 11)])
        #expect(s.nextChange(after: 100, takeS: 20, updatedAt: 100) == 109)
        #expect(s.nextChange(after: 109, takeS: 20, updatedAt: 100) == nil)
        s.nextVoteS = 104
        s.hot = .init(zoneId: 1, calledBy: .blue, untilS: 90)
        #expect(s.nextChange(after: 100, takeS: 20, updatedAt: 100) == 104)
    }

    @Test func howLongTheHotZoneLasts() {
        #expect(HotZoneStatus.hotSeconds(duration: 1200) == 180)
        #expect(HotZoneStatus.hotSeconds(duration: 1200, calledAt: 1040) == 160)
        #expect(HotZoneStatus.Words.length(180) == "3 minutes" && HotZoneStatus.Words.length(135) == "2:15" && HotZoneStatus.Words.length(60) == "1 minute")
    }

    @Test func voteWords() {
        #expect(HotZoneVoteView.title(.init(blue: 1, gold: 2), team: .blue) == "You're behind. Call the hot zone")
        #expect(HotZoneVoteView.title(.init(blue: 2, gold: 2), team: .blue) == "Call the hot zone")
        #expect(HotZoneVoteView.detail(.init(blue: 412, gold: 438), team: .blue, multiplier: 3, hotSeconds: 180)
                == "Blue is down 26. Pick one zone to score triple for 3 minutes.")
        #expect(HotZoneVoteView.rowNote(zone(1, owner: .blue), team: .blue, votes: 5) == "Yours · 5 votes")
        #expect(HotZoneVoteView.rowNote(zone(1, owner: .gold), team: .blue, votes: 1) == "Gold's · 1 vote")
        #expect(HotZoneVoteView.rowNote(zone(1), team: .blue, votes: 0) == "Open · no votes")
    }
}

// MARK: - Taking, losing, turning hot

struct HotZoneMomentTests {
    @Test func noticesFlips() {
        let before = state([zone(1, "Oak", owner: .gold), zone(3, owner: .blue)], in: 1)
        #expect(HotZoneMoment.between(nil, before, multiplier: 3) == nil)
        #expect(HotZoneMoment.between(before, before, multiplier: 3) == nil)
        var after = before
        after.zones[0].owner = .blue
        #expect(HotZoneMoment.between(before, after, multiplier: 3) == .init(kind: .took, text: "You took Oak for Blue", team: .blue, mine: true))
        after = before
        after.zones[1].owner = .gold
        #expect(HotZoneMoment.between(before, after, multiplier: 3) == .init(kind: .lost, text: "Gold took Bridge", team: .gold, mine: false))
    }

    @Test func yoursComesBeforeTheHotZone() {
        let before = state([zone(1, "Oak", owner: .gold), zone(3, owner: .blue)], in: 3)
        var after = before
        after.hot = .init(zoneId: 1, calledBy: .gold, untilS: 300)
        after.zones[0].owner = .blue
        #expect(HotZoneMoment.between(before, after, multiplier: 3)?.text == "Oak is hot. It scores triple.")
        after.zones[1].owner = .gold
        #expect(HotZoneMoment.between(before, after, multiplier: 3)?.text == "Gold took Bridge")
        // Cooling down isn't news.
        #expect(HotZoneMoment.between(after, { var s = after; s.hot = nil; return s }(), multiplier: 3) == nil)
    }
}

// MARK: - Walkthrough

struct HotZoneWalkthroughTests {
    @Test func followsTheSettings() {
        var c = GameConfig(mode: .hotZone)
        var w = Walkthrough.hotZone(c)
        #expect(w.gameName == "Hot Zone" && w.beats.count == 4)
        #expect(w.beats[0].title == "Two teams, 5 zones" && w.beats[0].text.hasSuffix("for 20 seconds, and it's yours."))
        #expect(w.beats[2].text == "Your team votes on one zone. It scores triple for 3 minutes, for whoever holds it.")
        #expect(w.beats[3].text.hasPrefix("You have 20 minutes."))
        c.zones = 3; c.durationMin = 15; c.takeS = 30; c.multiplier = 2; c.headStart = true; c.headStartMin = 1
        w = .hotZone(c)
        #expect(w.beats[0].title == "Two teams, 3 zones" && w.beats[0].text.contains("30 seconds") && w.beats[0].text.hasSuffix("You get 1 minute to spread out first."))
        #expect(w.beats[2].text.contains("double for the next 2:15"))
    }

    @Test func theSceneTellsTheSameStory() {
        let zones = HotZoneWalkthroughScene.zones
        #expect(zones.count == 7)
        #expect(HotZoneWalkthroughScene.owner(zones[0], at: 4) == nil && HotZoneWalkthroughScene.owner(zones[0], at: 4.8) == .blue)
        // Behind when the vote starts, ahead at the end.
        #expect(HotZoneWalkthroughScene.score(at: 12).leader == .gold)
        #expect(HotZoneWalkthroughScene.score(at: 24).leader == .blue)
    }
}
