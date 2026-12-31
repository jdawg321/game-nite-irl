import CoreLocation
import Foundation
import Testing
import UIKit
@testable import GameNite

private let start = CLLocationCoordinate2D(latitude: 40.2338, longitude: -111.6585)

private func zone(_ id: Int, _ name: String = "Oak", owner: HotZoneTeam? = nil, taking: HotZoneTeam? = nil, seconds: Double = 0,
                  opened: Double? = 0, closes: Double? = 240, meter: Double? = nil,
                  blue: Int? = nil, gold: Int? = nil, north: Double = 0) -> HotZoneState.Zone {
    .init(id: id, name: name, lat: start.latitude + north / 111_320, lng: start.longitude, radiusM: 20, owner: owner,
          taking: taking, takingS: seconds, openedS: opened, closesS: closes, battle: meter.map { .init(meter: $0) }, blue: blue, gold: gold)
}

private func spot(_ id: Int, _ name: String, north: Double = 0) -> HotZoneState.Spot {
    .init(id: id, name: name, lat: start.latitude + north / 111_320, lng: start.longitude)
}

private func state(_ zones: [HotZoneState.Zone], in zoneId: Int? = nil, team: HotZoneTeam? = .blue, blue: Int = 0, gold: Int = 0,
                   spots: [HotZoneState.Spot] = []) -> HotZoneState {
    .init(me: team.map { .init(team: $0, zoneId: zoneId) }, score: .init(blue: blue, gold: gold), zones: zones, spots: spots)
}

private func status(_ s: HotZoneState, elapsed: Double = 100, updatedAt: Double = 100, duration: Double = 1200,
                    here: CLLocationCoordinate2D? = nil) -> HotZoneStatus {
    .make(s, config: GameConfig(mode: .hotZone), elapsed: elapsed, updatedAt: updatedAt, duration: duration, here: here)
}

// MARK: - Only until ServerRepliesTests has version 2 replies

/// ServerRepliesTests still asks for version 1's hot zone. The synthesizer owns that file and
/// replaces those checks along with the saved replies. Delete this then.
extension HotZoneState {
    struct OldHot { var zoneId: Int; var calledBy: HotZoneTeam? }
    var hot: OldHot? { nil }
    func hot(at elapsed: Double) -> OldHot? { nil }
}

// MARK: - Decoding

@MainActor
struct HotZoneDecodingTests {
    /// A mode_state reply as the contract describes it, to a Blue player in a battle during Blue's vote.
    private let live = """
    {"mode":"hot_zone","phase":"live","elapsed_s":454.2,"duration_s":1200,"organizer_view":false,
     "seek_starts_at":"2026-12-29T03:00:00.123456+00:00","ends_at":"2026-12-29T03:20:00+00:00",
     "me":{"team":"blue","zone_id":3,"zones_taken":4,"zone_time_s":312,"taps":148},
     "score":{"blue":96,"gold":122},"teams":{"blue":6,"gold":7},
     "zones":[{"id":1,"name":"Oak","lat":40.2347,"lng":-111.6599,"radius_m":20,"owner":"blue","taking":null,"taking_s":0,"opened_s":240,"closes_s":480,"battle":null,"blue":null,"gold":null},
              {"id":3,"name":"Bridge","lat":40.2338,"lng":-111.6585,"radius_m":20,"owner":"gold","taking":null,"taking_s":0,"opened_s":360,"closes_s":600,"battle":{"meter":-12},"blue":1,"gold":3}],
     "spots":[{"id":2,"name":"Slide","lat":40.235,"lng":-111.657},{"id":4,"name":"Pond","lat":40.233,"lng":-111.657}],
     "vote":{"round":3,"team":"blue","closing_zone_id":1,"closes_at_s":480,"tally":[{"zone_id":2,"votes":2},{"zone_id":4,"votes":0}],"voted":2,"voters":6,"my_vote":null},
     "next_vote_s":570,
     "last_opened":{"zone_id":3,"called_by":"gold","opened_s":360,"closed_zone_id":4},
     "take_s":10,
     "people":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Jordan","lat":40.2338,"lng":-111.6585,"group":"me","stale":false,"recorded_at":"2026-12-29T03:10:01.5+00:00"},
               {"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e60","name":"Maya","lat":40.234,"lng":-111.659,"group":"blue","stale":true,"recorded_at":"2026-12-29T03:08:01+00:00"}]}
    """

    @Test func readsAFullUpdate() throws {
        let store = ModeStore()
        try store.apply(Data(live.utf8))
        let s = try #require(store.hotZone)
        #expect(s.me == .init(team: .blue, zoneId: 3, zonesTaken: 4, zoneTimeS: 312, taps: 148))
        #expect(s.score == HotZoneScore(blue: 96, gold: 122) && s.teams[.gold] == 7)
        #expect(s.zones.count == 2 && s.zones[0].owner == .blue && s.zones[0].blue == nil && s.zones[0].battle == nil)
        #expect(s.zones[0].openedS == 240 && s.zones[0].closesS == 480)
        #expect(s.myZone?.name == "Bridge" && s.myZone?.battle?.meter == -12 && s.myZone?.bothInside == true)
        #expect(s.spots.map(\.name) == ["Slide", "Pond"] && s.name(4) == "Pond" && s.name(1) == "Oak" && s.name(9) == nil)
        #expect(s.vote?.closingZoneId == 1 && s.vote?.myVote == nil && s.vote?.votes(for: 2) == 2 && s.vote?.votes(for: 9) == 0)
        #expect(s.vote?.voted == 2 && s.vote?.voters == 6 && s.myTeamsVote == s.vote)
        #expect(s.lastOpened == .init(zoneId: 3, calledBy: .gold, openedS: 360, closedZoneId: 4))
        #expect(s.takeS == 10 && s.nextVoteS == 570)
        #expect(s.people.map(\.group) == ["me", "blue"] && s.people[1].stale)
    }

    @Test func theWaitingTeamAndAWatcherGetLess() throws {
        let store = ModeStore()
        try store.apply(Data("""
        {"mode":"hot_zone","phase":"live","elapsed_s":604,"duration_s":1200,"organizer_view":true,"me":null,
         "score":{"blue":1,"gold":2},"zones":[],"spots":[],"next_vote_s":null,"last_opened":null,
         "vote":{"round":3,"team":"gold","closing_zone_id":2,"closes_at_s":620},"people":[]}
        """.utf8))
        let s = try #require(store.hotZone)
        #expect(s.me == nil && s.vote?.tally == nil && s.vote?.votes(for: 1) == 0 && s.nextVoteS == nil && s.myTeamsVote == nil)
        var player = s
        player.me = .init(team: .blue)
        #expect(player.myTeamsVote == nil)
    }

    @Test func missingPartsNeverStopTheScreen() throws {
        #expect(try JSONDecoder().decode(HotZoneState.self, from: Data("{}".utf8)) == HotZoneState())
        // The least a zone, a vote, a battle and you can be.
        let s = try JSONDecoder().decode(HotZoneState.self, from: Data("""
        {"me":{"team":"gold"},"zones":[{"id":1,"name":"Oak","lat":40,"lng":-111,"battle":{}}],"vote":{"round":1,"team":"gold","closes_at_s":90},
         "last_opened":{"zone_id":1,"opened_s":4}}
        """.utf8))
        #expect(s.me?.taps == 0 && s.zones[0].radiusM == 20 && s.zones[0].closesS == nil && s.zones[0].battle?.meter == 0)
        #expect(s.myTeamsVote?.closingZoneId == nil && s.lastOpened?.calledBy == nil)
        // Parts this version can't read are left out instead of failing.
        let odd = try JSONDecoder().decode(HotZoneState.self, from: Data(#"{"vote":"soon","last_opened":7,"spots":null,"take_s":"ten"}"#.utf8))
        #expect(odd == HotZoneState())
    }

    @Test func readsATapReply() throws {
        let read = { (s: String) in try JSONDecoder().decode(HotZoneTapReply.self, from: Data(s.utf8)) }
        #expect(try read(#"{"meter":-34,"counted":9,"battle":true,"owner":"gold"}"#) == .init(meter: -34, counted: 9, battle: true, owner: "gold"))
        #expect(try read(#"{"meter":0,"counted":0,"battle":false,"owner":null}"#) == .init(meter: 0, counted: 0, battle: false))
        #expect(throws: (any Error).self) { try read(#"{"meter":null,"counted":0,"battle":false}"#) }
    }

    @Test func readsResults() throws {
        let store = ModeStore()
        try store.applyResults(Data("""
        {"mode":"hot_zone","end_reason":"Blue wins 302 to 255","duration_s":1200,"winner":"blue","score":{"blue":302,"gold":255},
         "me":{"team":"blue","zones_taken":6,"zone_time_s":495,"taps":210},
         "players":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Priya","team":"blue","zones_taken":8,"zone_time_s":610,"place":1,"taps":90},
                    {"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e60","name":"Theo","team":"gold","zones_taken":7,"zone_time_s":500,"place":2,"taps":340}],
         "hot_zones":[{"zone":"Bridge","called_by":"blue","at_s":240}]}
        """.utf8))
        let r = try #require(store.hotZoneResults)
        #expect(r.winner == .blue && r.players.first?.zonesTaken == 8 && r.hotZones.first?.zone == "Bridge")
        #expect(r.me?.zoneTimeS == 495 && r.me?.taps == 210 && r.mostTaps?.name == "Theo")
        // A version 1 game has no taps, and an organizer who didn't play has no `me`.
        try store.applyResults(Data("""
        {"mode":"hot_zone","winner":"tie","score":{"blue":5,"gold":5},"me":{"team":"blue","zones_taken":1,"zone_time_s":5},
         "players":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Priya","team":"blue","zones_taken":8,"zone_time_s":610,"place":1}],"hot_zones":[]}
        """.utf8))
        #expect(store.hotZoneResults?.me?.taps == nil && store.hotZoneResults?.mostTaps == nil)
        try store.applyResults(Data(#"{"mode":"hot_zone","winner":"tie","score":{"blue":5,"gold":5},"me":null,"players":[],"hot_zones":[]}"#.utf8))
        #expect(store.hotZoneResults?.me == nil && store.hotZoneResults?.headline(stopped: false) == "Tied at 5")
    }
}

// MARK: - Score and results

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
        #expect(HotZoneStatus.Words.taps(1) == "1 tap" && HotZoneStatus.Words.taps(40) == "40 taps")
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

// MARK: - Zone clocks and words

struct HotZoneStatusTests {
    @Test func everyLiveZoneHasItsClock() {
        let s = state([zone(1, owner: .blue, closes: 208), zone(4, "Pond", owner: .gold, closes: 300)])
        let now = status(s)
        #expect(now.title == "Two zones are live")
        #expect(now.rows == [.init(id: 1, text: "Oak · Blue holds it", closes: "closes in 1:48"),
                             .init(id: 4, text: "Pond · Gold holds it", closes: "closes in 3:20")])
        // Counts on between updates, and never below zero.
        #expect(status(s, elapsed: 120).rows[0].closes == "closes in 1:28")
        #expect(status(s, elapsed: 209).rows[0].closes == "closing")
        #expect(HotZoneStatus.live(3) == "Three zones are live" && HotZoneStatus.live(1) == "One zone is live")
    }

    @Test func aZoneThatStaysToTheEndHasNoClock() {
        let s = state([zone(1, owner: .blue, closes: 1200)], in: 1)
        #expect(status(s).note == "Oak stays open to the end.")
        #expect(HotZoneStatus.closing(s.zones[0], elapsed: 100, duration: 1200) == "open to the end")
        #expect(HotZoneStatus.closing(zone(1, closes: nil), elapsed: 100, duration: 1200) == "")
    }

    @Test func takingCountsOnBetweenUpdates() {
        var s = state([zone(1, owner: .gold, taking: .blue, seconds: 3)], in: 1)
        let now = status(s)
        #expect(now.title == "Taking Oak" && now.detail == "Stay inside. If Gold steps in, it's a tap battle.")
        #expect(now.progress == .init(team: .blue, fraction: 0.3, secondsLeft: 7))
        #expect(now.note == "Oak closes in 2:20. Then a new zone opens.")
        #expect(status(s, elapsed: 104).progress?.secondsLeft == 3)
        // Never past the end while the server's answer is on its way.
        #expect(status(s, elapsed: 160).progress == .init(team: .blue, fraction: 1, secondsLeft: 0))
        // The game's own number wins over the settings on this phone.
        s.takeS = 20
        #expect(status(s).progress?.secondsLeft == 17)
    }

    @Test func holdingAndArriving() {
        let holding = status(state([zone(1, owner: .blue, taking: .blue, seconds: 9)], in: 1))
        #expect(holding.title == "Blue holds Oak" && holding.progress == nil)
        #expect(status(state([zone(1, owner: .gold)], in: 1)).detail == "Be the only team inside for 10 seconds to take it.")
        #expect(HotZoneStatus.holding(zone(1, owner: .gold, meter: 5)) == "Both teams are there")
        #expect(HotZoneStatus.holding(zone(1, taking: .gold)) == "Gold is taking it" && HotZoneStatus.holding(zone(1)) == nil)
    }

    @Test func aNewZoneIsNewsForAWhile() {
        var s = state([zone(3, "Bridge", opened: 96, closes: 336, north: 99)], spots: [spot(1, "Oak")])
        s.lastOpened = .init(zoneId: 3, calledBy: .blue, openedS: 96, closedZoneId: 1)
        let new = status(s, here: start)
        #expect(new.caption == "Oak closed · Blue called this one" && new.title == "New zone: Bridge. Go!")
        // 99 m to the middle, 79 m to the edge.
        #expect(new.lead == "Nobody holds it yet" && new.way?.text == "260 ft north" && (new.way?.bearing ?? 90) < 1)
        s.lastOpened?.calledBy = nil
        #expect(status(s).caption == "Oak closed · Picked at random")
        #expect(status(s, elapsed: 116).title == "One zone is live")
        // Standing in it, what you're doing matters more.
        s.me?.zoneId = 3
        #expect(status(s).title == "You're in Bridge")
    }

    @Test func theOtherTeamsVote() {
        var s = state([zone(1, closes: 114)], blue: 9, gold: 5)
        s.vote = .init(round: 1, team: .gold, closingZoneId: 1, closesAtS: 114)
        #expect(status(s).note == "Oak closes in 0:14. Gold picks where the next one goes.")
        #expect(status(s, elapsed: 114).note == "A new zone is about to open.")
        s.me?.zoneId = 1
        #expect(status(s).note == "Oak closes in 0:14. Gold picks where the next one goes.")
    }

    @Test func pointsToTheClosestZoneThatIsntYours() {
        var s = state([zone(1, owner: .blue, north: 30), zone(2, "Slide", owner: .gold, north: 84), zone(3, "Pond", north: 200)])
        s.nextVoteS = 180
        let st = status(s, here: start)
        #expect(st.detail == "Closest to take: Slide, 210 ft north.")
        #expect(st.note == "Next vote in 1:20. The team behind picks where.")
        #expect(status(state([zone(1, owner: .blue), zone(2, owner: .blue)])).detail == "Blue holds both. Spread out and defend them.")
        #expect(status(state([zone(1, owner: .gold)])).detail == "Every 5 seconds your team holds a zone scores a point.")
    }

    @Test func beforePlayAndWatching() {
        let before = status(state([zone(1)]), elapsed: -5, updatedAt: -8)
        #expect(before.title == "You're on Blue" && before.detail == "Be the only team inside a zone for 10 seconds to take it. The first zones are on the map.")
        #expect(status(state([]), elapsed: -5, updatedAt: -8).detail?.hasSuffix("show when play starts.") == true)
        #expect(status(state([zone(1)], team: nil)).detail?.hasPrefix("You're watching") == true)
    }

    @Test func asksAgainRightWhenSomethingChanges() {
        var s = state([zone(1, closes: 160), zone(3, taking: .gold, seconds: 1, closes: 200)])
        #expect(s.nextChange(after: 100, takeS: 10, updatedAt: 100) == 109)
        #expect(s.nextChange(after: 109, takeS: 10, updatedAt: 100) == 160)
        s.nextVoteS = 104
        #expect(s.nextChange(after: 100, takeS: 10, updatedAt: 100) == 104)
        #expect(s.nextChange(after: 200, takeS: 10, updatedAt: 100) == nil)
        // Alone in a zone you already hold, nothing is about to flip.
        #expect(state([zone(3, owner: .gold, taking: .gold, seconds: 1, closes: 200)]).nextChange(after: 100, takeS: 10, updatedAt: 100) == 200)
    }
}

// MARK: - The vote

@MainActor
struct HotZoneVoteTests {
    @Test func whoCallsItAndWhy() {
        #expect(HotZoneVoteCopy.caption(.init(blue: 1, gold: 2), team: .blue) == "You're behind, so Blue calls it")
        #expect(HotZoneVoteCopy.caption(.init(blue: 2, gold: 2), team: .gold) == "It's tied, so Gold got picked to call it")
        // They caught up after the vote opened.
        #expect(HotZoneVoteCopy.caption(.init(blue: 3, gold: 2), team: .blue) == "Blue calls this one")
        #expect(HotZoneVoteCopy.secret(.blue) == "Gold finds out when it opens, so start running early.")
    }

    @Test func turnoutAndRows() {
        var v = HotZoneState.Vote(round: 1, team: .blue, closesAtS: 90, voted: 4, voters: 6)
        #expect(HotZoneVoteCopy.turnout(v) == "4 of 6 voted")
        v.voters = nil
        #expect(HotZoneVoteCopy.turnout(v) == nil)
        #expect(HotZoneVoteView.rowNote(votes: 3, way: "260 ft west") == "3 votes · 260 ft west")
        #expect(HotZoneVoteView.rowNote(votes: 1, way: nil) == "1 vote" && HotZoneVoteView.rowNote(votes: 0, way: nil) == "no votes")
    }
}

// MARK: - Tapping

struct TapMeterTests {
    @Test func yourTapsMoveTheBarAtOnce() {
        var m = TapMeter(team: .blue, meter: 10, at: 0)
        m.tap(at: 0.1); m.tap(2, at: 0.2)
        #expect(m.shown == 13 && m.server == 10 && m.waiting == 3)
        var g = TapMeter(team: .gold, meter: 10, at: 0)
        g.tap(3, at: 0.1)
        #expect(g.shown == 7)
    }

    @Test func theBarNeverPromisesMoreThanTheServerCounts() {
        var m = TapMeter(team: .blue, meter: 0, at: 0)
        // 20 taps a second for 3 seconds: one second's worth up front, then 6 a second.
        for i in 1...60 { m.tap(at: Double(i) / 20) }
        #expect(m.waiting == 60)
        #expect(m.shown >= 22 && m.shown <= 24)
    }

    @Test func batchesGoOneAtATime() {
        var m = TapMeter(team: .blue, meter: 0, at: 0)
        #expect(m.take(at: 1) == nil)
        m.tap(4, at: 1)
        #expect(m.take(at: 1.7) == 4 && m.shown == 4)
        m.tap(2, at: 2)
        // The first is still on its way, so these wait. The bar shows both.
        #expect(m.take(at: 3.4) == nil && m.shown == 6)
        m.answered(9, at: 3.5)
        #expect(m.shown == 11 && m.take(at: 3.6) == 2)
    }

    @Test func aLostBatchIsDroppedAndNeverSentAgain() {
        var m = TapMeter(team: .blue, meter: 0, at: 0)
        m.tap(5, at: 1)
        #expect(m.take(at: 1.7) == 5)
        m.tap(1, at: 2)
        m.answered(nil, at: 5.7)
        #expect(m.shown == 1 && m.take(at: 5.8) == 1)
    }

    @Test func itSettlesOnTheServersNumber() {
        var m = TapMeter(team: .blue, meter: 0, at: 0)
        m.tap(5, at: 1)
        _ = m.take(at: 1.7)
        // Gold tapped harder.
        m.answered(-8, at: 1.9)
        #expect(m.shown == -8)
        // An update asked for before that answer is old news. A later one isn't.
        m.heard(0, at: 2.2)
        #expect(m.shown == -8)
        m.heard(-14, at: 3.2)
        #expect(m.shown == -14)
    }

    @Test func updatesWaitForAnAnswerButNotForever() {
        var m = TapMeter(team: .blue, meter: 0, at: 0)
        m.tap(5, at: 1)
        _ = m.take(at: 2)
        m.heard(-3, at: 2.5)
        #expect(m.server == 0)
        m.heard(-3, at: 4.1)
        #expect(m.server == -3)
    }

    @Test func itStopsAtBothEnds() {
        var m = TapMeter(team: .blue, meter: 98, at: 0)
        m.tap(6, at: 0.1)
        #expect(m.shown == 100 && TapMeter.holder(m.shown) == .blue && TapMeter.blueShare(m.shown) == 1)
        #expect(TapMeter(team: .blue, meter: -400, at: 0).shown == -100)
        #expect(TapMeter.holder(-100) == .gold && TapMeter.holder(99) == nil)
        #expect(TapMeter.leader(0) == nil && TapMeter.leader(-3) == .gold && TapMeter.blueShare(24) == 0.62)
    }

    @Test func droppedTapsLeaveNothingBehind() {
        var m = TapMeter(team: .blue, meter: 20, at: 0)
        m.tap(5, at: 1)
        m.drop()
        #expect(m.shown == 20 && m.take(at: 2) == nil)
    }
}

@MainActor
struct HotZoneBattleTests {
    private final class Server {
        var got: [Int] = []
        var reply: HotZoneTapReply? = .init(meter: 0)
        var refreshed = 0
    }

    private func battle(_ server: Server) -> HotZoneBattle {
        let b = HotZoneBattle()
        b.settle = nil
        b.send = { _, n in server.got.append(n); return server.reply }
        b.changed = { server.refreshed += 1 }
        return b
    }

    @Test func aBatchCarriesEveryTap() async {
        let server = Server(), b = battle(server)
        server.reply = .init(meter: 30, counted: 6, battle: true, owner: "gold")
        b.sync(zone(1, owner: .gold, meter: 24, blue: 3, gold: 2), team: .blue)
        #expect(b.active && b.open && b.shown == 24)
        for _ in 0..<8 { b.tap() }
        b.tap(2)
        #expect(b.shown == 30)
        await b.flush()
        #expect(server.got == [10] && b.shown == 30 && server.refreshed == 0)
        await b.flush()
        #expect(server.got == [10])
        b.stop()
    }

    @Test func aLostBatchSlidesBack() async {
        let server = Server(), b = battle(server)
        server.reply = nil
        b.sync(zone(1, meter: 0, blue: 1, gold: 1), team: .gold)
        b.tap(4)
        #expect(b.shown == -4)
        await b.flush()
        #expect(b.shown == 0)
        await b.flush()
        #expect(server.got == [4])
        b.stop()
    }

    @Test func asksForNewsWhenTheZoneFlipsOrTheBattleEnds() async {
        let server = Server(), b = battle(server)
        b.sync(zone(1, owner: .gold, meter: 97, blue: 1, gold: 1), team: .blue)
        server.reply = .init(meter: 100, counted: 3, battle: true, owner: "blue")
        b.tap(3); await b.flush()
        #expect(server.refreshed == 1 && b.open)
        b.sync(zone(1, owner: .blue, meter: 100, blue: 1, gold: 1), team: .blue)
        server.reply = .init(meter: 100, counted: 0, battle: false, owner: "blue")
        b.tap(); await b.flush()
        #expect(server.refreshed == 2 && !b.open)
        b.stop()
    }

    @Test func tapsDontCountWithOneTeamInside() async {
        let server = Server(), b = battle(server)
        b.sync(zone(1, meter: 24, blue: 3, gold: 0), team: .blue)
        #expect(b.active && !b.open)
        b.tap(5); await b.flush()
        #expect(b.shown == 24 && server.got.isEmpty)
        // They're back.
        b.sync(zone(1, meter: 24, blue: 3, gold: 1), team: .blue)
        b.tap(); await b.flush()
        #expect(server.got == [1])
        b.stop()
    }

    @Test func theButtonOutlivesTheBattleOnlyForBusyFingers() {
        let server = Server(), b = battle(server)
        b.sync(zone(1, meter: 24, blue: 1, gold: 1), team: .blue)
        b.sync(nil, team: .blue)
        #expect(!b.active)
        b.sync(zone(1, meter: 24, blue: 1, gold: 1), team: .blue)
        b.tap()
        b.sync(zone(1, owner: .blue), team: .blue)
        #expect(b.active && b.over && !b.open)
        // A new battle takes over right away.
        b.sync(zone(2, meter: -5, blue: 1, gold: 1), team: .blue)
        #expect(b.zoneId == 2 && !b.over && b.shown == -5)
        b.stop()
        #expect(!b.active)
    }

    @Test func batchesGoOutByThemselves() async throws {
        let server = Server(), b = battle(server)
        b.sync(zone(1, meter: 0, blue: 1, gold: 1), team: .blue)
        b.tap(3)
        try await Task.sleep(for: .seconds(2.4))
        #expect(server.got == [3])
        b.stop()
        #expect((0..<50).allSatisfy { _ in (1.5...2).contains(HotZoneBattle.batchSeconds) })
    }

    @Test func everyFingerCounts() {
        let pad = HotZoneTapView(frame: CGRect(x: 0, y: 0, width: 330, height: 184))
        var taps = 0
        pad.diameter = 184
        pad.tap = { taps += $0 }
        #expect(pad.isMultipleTouchEnabled && pad.accessibilityTraits.contains(.allowsDirectInteraction))
        // The middle, the edge and a near miss, but not the far corners of the panel.
        #expect(pad.isOnButton(.init(x: 165, y: 92)) && pad.isOnButton(.init(x: 165, y: 0)) && pad.isOnButton(.init(x: 60, y: 92)))
        #expect(!pad.isOnButton(.init(x: 10, y: 92)) && !pad.isOnButton(.init(x: 320, y: 180)))
        #expect(pad.accessibilityActivate() && taps == HotZoneTapView.activationTaps)
    }

    /// A finger at a set place. The simulator can't be made to tap with several real ones from here.
    private final class Finger: UITouch {
        let point: CGPoint
        init(_ x: CGFloat, _ y: CGFloat) { point = .init(x: x, y: y); super.init() }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    @Test func fastOverlappingFingersAllReachTheServer() async {
        let server = Server(), b = battle(server)
        server.reply = .init(meter: 18)
        b.sync(zone(1, meter: 0, blue: 1, gold: 1), team: .blue)
        let pad = HotZoneTapView(frame: CGRect(x: 0, y: 0, width: 330, height: 184))
        pad.diameter = 184
        pad.tap = { b.tap($0) }
        pad.press = { b.press($0) }
        // Two thumbs rolling: each lands before the other lifts, and one drags off before it lifts.
        var held = Finger(120, 80)
        pad.touchesBegan([held], with: nil)
        for i in 1..<20 {
            let next = Finger(i.isMultiple(of: 2) ? 120 : 210, 90)
            pad.touchesBegan([next], with: nil)
            pad.touchesMoved([held], with: nil)
            pad.touchesEnded([held], with: nil)
            #expect(b.pressed)
            held = next
        }
        // Three at once, one of them off the button, then the system takes them all away.
        let three: Set<UITouch> = [Finger(150, 60), Finger(180, 120), Finger(5, 5)]
        pad.touchesBegan(three, with: nil)
        pad.touchesCancelled(three.union([held]), with: nil)
        #expect(!b.pressed)
        await b.flush()
        #expect(server.got == [22])
        b.stop()
    }

    @Test func theButtonIsBigEnough() { #expect(HotZoneBattlePanel<Never>.diameter >= 176) }

    @Test func words() {
        func w(_ meter: Double, owner: HotZoneTeam? = .gold, open: Bool = true, over: Bool = false) -> HotZoneBattleWords {
            .make(zone: "Oak", team: .blue, owner: owner, meter: meter, open: open, over: over)
        }
        #expect(w(24) == .init(title: "Both teams are here. Tap!", left: "Blue is ahead", right: "Gold", bar: "Blue is ahead at Oak, 62 percent"))
        #expect(w(-50).right == "Gold is ahead" && w(-50).bar == "Gold is ahead at Oak, 75 percent" && w(0).bar == "Oak is even")
        #expect(w(100, owner: .blue).title == "Blue has Oak. Keep tapping" && w(-100).title == "Gold has Oak. Tap it back")
        #expect(w(24, open: false).title == "Gold stepped out. Stay in")
        #expect(w(24, owner: .blue, over: true).title == "Blue has Oak" && w(24, over: true).title == "The battle is over")
        #expect(HotZoneBattleWords.sides(zone(1, blue: 3, gold: 2), team: .gold) == "2 on 3")
        #expect(HotZoneBattleWords.sides(zone(1), team: .gold) == nil)
    }
}

// MARK: - Taking, losing, moving

struct HotZoneMomentTests {
    @Test func noticesFlips() {
        let before = state([zone(1, owner: .gold), zone(3, "Bridge", owner: .blue)], in: 1)
        #expect(HotZoneMoment.between(nil, before) == nil)
        #expect(HotZoneMoment.between(before, before) == nil)
        var after = before
        after.zones[0].owner = .blue
        #expect(HotZoneMoment.between(before, after) == .init(kind: .took, text: "You took Oak for Blue", team: .blue, mine: true))
        after = before
        after.zones[1].owner = .gold
        #expect(HotZoneMoment.between(before, after) == .init(kind: .lost, text: "Gold took Bridge", team: .gold, mine: false))
    }

    @Test func aNewZone() {
        let before = state([zone(1, owner: .gold), zone(4, "Pond", owner: .blue)], in: 1, spots: [spot(3, "Bridge")])
        var after = state([zone(3, "Bridge", opened: 240, closes: 480), zone(4, "Pond", owner: .blue)], spots: [spot(1, "Oak")])
        after.lastOpened = .init(zoneId: 3, calledBy: .blue, openedS: 240, closedZoneId: 1)
        #expect(HotZoneMoment.between(before, after) == .init(kind: .opened, text: "Oak closed. New zone: Bridge", team: .blue, mine: false))
        var elsewhere = before
        elsewhere.me?.zoneId = 4
        #expect(HotZoneMoment.between(elsewhere, after)?.text == "New zone: Bridge")
        #expect(HotZoneMoment.between(after, after) == nil)
        // Losing the zone you're in comes first.
        after.me?.zoneId = 4
        after.zones[1].owner = .gold
        #expect(HotZoneMoment.between(elsewhere, after)?.text == "Gold took Pond")
    }

    @Test func aZoneBackOnTheSameSpotIsntAFlip() {
        let before = state([zone(1, owner: .gold, opened: 0)])
        let after = state([zone(1, owner: .blue, opened: 480)])
        #expect(HotZoneMoment.between(before, after) == nil)
    }
}

// MARK: - Walkthrough

struct HotZoneWalkthroughTests {
    @Test func followsTheSettings() {
        var c = GameConfig(mode: .hotZone)
        var w = Walkthrough.hotZone(c)
        #expect(w.gameName == "Hot Zone" && w.beats.count == 5)
        #expect(w.beats[0].title == "Two teams, two live zones" && w.beats[0].text == "Be the only team inside a zone for 10 seconds, and it's yours.")
        #expect(w.beats[3].text == "Each one stays open for 4 minutes, then a new one opens. The team that's behind votes on where.")
        #expect(w.beats[4].text.hasPrefix("You have 20 minutes."))
        c.zonesLive = 3; c.durationMin = 15; c.takeS = 30; c.zoneOpenMin = 2; c.headStart = true; c.headStartMin = 1
        w = .hotZone(c)
        #expect(w.beats[0].title == "Two teams, three live zones" && w.beats[0].text.contains("30 seconds"))
        #expect(w.beats[0].text.hasSuffix("You get 1 minute to spread out first.") && w.beats[3].text.contains("2 minutes"))
    }

    @Test func theSceneTellsTheSameStory() {
        typealias Scene = HotZoneWalkthroughScene
        #expect(Scene.spots.count == 10)
        #expect(Scene.owner(Scene.spots[0], at: 4) == nil && Scene.owner(Scene.spots[0], at: 4.8) == .blue)
        // Two zones live before and after the move, or three.
        for t in [0.0, 10, 20.9, 21, 29] {
            #expect(Scene.spots.indices.filter { Scene.isLive($0, at: t, zonesLive: 2) }.count == 2)
            #expect(Scene.spots.indices.filter { Scene.isLive($0, at: t, zonesLive: 3) }.count == 3)
        }
        // Behind when the vote starts, ahead at the end. The battle dips before Blue wins it.
        #expect(Scene.score(at: 18).leader == .gold && Scene.score(at: 30).leader == .blue)
        #expect(Scene.meter(at: 12) == nil && (Scene.meter(at: 14.4) ?? 0) < 0 && Scene.meter(at: 17.5) == 100)
    }
}
