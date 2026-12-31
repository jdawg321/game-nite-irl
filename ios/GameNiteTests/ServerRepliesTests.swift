import Foundation
import Supabase
import Testing
@testable import GameNite

/// Feeds real server replies through the app's own decoding. The files in Fixtures come from
/// whole games played in supabase/tests/modes_full_game_test.sql. To make them again:
///   node supabase/tests/local/run.mjs modes_full_game --fixtures ios/GameNiteTests/Fixtures
/// The ones called old_ are from games played under version 1 of the rules. Keep them: those
/// results still have to open.
@MainActor
struct ServerRepliesTests {
    private final class Here {}

    private static func reply(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: Here.self).url(forResource: name, withExtension: "json"), "No fixture called \(name)")
        return try Data(contentsOf: url)
    }

    private static func store(_ name: String) throws -> ModeStore {
        let s = ModeStore()
        if name.contains("results") { try s.applyResults(reply(name)) } else { try s.apply(reply(name)) }
        return s
    }

    private static func json(_ value: some Encodable) throws -> Any {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return try JSONSerialization.jsonObject(with: e.encode(value))
    }

    /// Everything the server sent that the app dropped or read differently.
    private static func lost(_ server: Any, _ app: Any?, _ path: String = "") -> [String] {
        if server is NSNull { return [] }
        guard let app else { return ["\(path) is never read"] }
        if let s = server as? [String: Any] {
            guard let a = app as? [String: Any] else { return ["\(path) isn't an object"] }
            return s.flatMap { lost($0.value, a[$0.key], path.isEmpty ? $0.key : "\(path).\($0.key)") }
        }
        if let s = server as? [Any] {
            guard let a = app as? [Any], a.count == s.count else { return ["\(path) has a different length"] }
            return zip(s, a).flatMap { lost($0, $1, path) }
        }
        if path.hasSuffix("_at") { return [] }    // dates: read, but written back in another style
        if let s = server as? NSNumber, let a = app as? NSNumber { return abs(s.doubleValue - a.doubleValue) < 1e-6 ? [] : ["\(path): \(s) became \(a)"] }
        if path.hasSuffix("user_id"), let s = server as? String, let a = app as? String { return s.lowercased() == a.lowercased() ? [] : [path] }
        return "\(server)" == "\(app)" ? [] : ["\(path): \(server) became \(app)"]
    }

    static let states = ["curfew_countdown_hunter", "curfew_head_start_hunter", "curfew_head_start_runner", "curfew_outside_runner",
                         "curfew_quiet_hunter", "curfew_lantern_runner", "curfew_hint_hunter", "curfew_organizer", "curfew_at_lantern_runner",
                         "curfew_unseen_runner", "curfew_just_tagged", "curfew_late_runner", "curfew_paused", "curfew_over",
                         "curfew_jail_hunter", "curfew_jail_just_tagged", "curfew_jail_waiting", "curfew_jail_rescuing", "curfew_jail_must_leave",
                         "curfew_jail_safe", "curfew_jail_too_close", "curfew_jail_organizer",
                         "hot_zone_countdown", "hot_zone_taking", "hot_zone_not_voted", "hot_zone_voting", "hot_zone_other_team_votes",
                         "hot_zone_organizer_vote", "hot_zone_new_zone", "hot_zone_random_zone", "hot_zone_battle", "hot_zone_lost_battle",
                         "hot_zone_stepped_out", "hot_zone_organizer", "hot_zone_last_zones", "hot_zone_paused", "hot_zone_over"]

    @Test(arguments: states) func nothingInAStateIsLost(_ name: String) throws {
        let s = try Self.store(name)
        let common = try #require(s.common)
        var read = try #require(try Self.json(common) as? [String: Any])
        if let c = s.curfew { read.merge(try #require(try Self.json(c) as? [String: Any])) { a, _ in a } }
        if let h = s.hotZone { read.merge(try #require(try Self.json(h) as? [String: Any])) { a, _ in a } }
        #expect(Self.lost(try JSONSerialization.jsonObject(with: Self.reply(name)), read) == [])
        #expect((s.curfew == nil && s.hotZone == nil) == (common.phase == .paused || common.phase == .over))
        #expect(common.seekStartsAt != nil && common.endsAt != nil)
    }

    @Test(arguments: ["curfew_results_survivor", "curfew_results_caught", "curfew_results_hunter", "curfew_results_organizer",
                      "curfew_jail_results_rescuer", "curfew_jail_results_jailed", "curfew_jail_results_organizer",
                      "hot_zone_results_player", "hot_zone_results_organizer", "old_curfew_results", "old_hot_zone_results"])
    func nothingInTheResultsIsLost(_ name: String) throws {
        let s = try Self.store(name)
        let read: Any = if let c = s.curfewResults { try Self.json(c) } else { try Self.json(#require(s.hotZoneResults)) }
        // The game row already has these, and your own place is read from the list of runners.
        let known: Set = ["mode", "end_reason", "duration_s", "me.user_id", "me.name", "me.place", "me.lasted_s", "me.survived", "me.shared"]
        let missing = Self.lost(try JSONSerialization.jsonObject(with: Self.reply(name)), read)
            .filter { !known.contains($0.replacingOccurrences(of: " is never read", with: "")) }
        #expect(missing == [])
    }

    @Test(arguments: ["curfew_organizer", "curfew_jail_organizer", "hot_zone_organizer", "hot_zone_organizer_vote"])
    func theOrganizersMapReadsTheSameReply(_ name: String) throws {
        let live = try #require(try OrganizerLive.decode(Self.reply(name)))
        #expect(live.common.organizerView)
        if let c = live.curfew {
            let jail = name == "curfew_jail_organizer"
            #expect(c.everyone.count == 14 && c.light != nil && c.counts != nil && c.hasJail == jail)
            #expect((c.hint != nil) == !jail && (c.nextHintS != nil) == !jail)
            #expect(Set(c.everyone.map(\.group)) == (jail ? ["runner", "hunter", "jailed"] : ["runner", "hunter"]))
            #expect(c.jailed.map(\.arrived) == (jail ? [false] : []))
        } else {
            let h = try #require(live.hotZone)
            #expect(h.zones?.count == 2 && h.spots?.count == 4 && h.people?.count == 16 && h.zones?.first?.blue != nil && h.teams == .init(blue: 8, gold: 8))
            #expect((h.vote != nil) == (name == "hot_zone_organizer_vote"))
        }
    }

    @Test func theOrganizerSeesTheBattleAndTheVote() throws {
        let fight = try #require(try OrganizerLive.decode(Self.reply("hot_zone_organizer"))?.hotZone)
        #expect(fight.zones?.compactMap(\.battle).map(\.meter) == [-60])
        #expect(fight.zones?.first { $0.battle != nil }?.statusText == "Blue has it · tap battle, Gold is ahead")
        let voting = try #require(try OrganizerLive.decode(Self.reply("hot_zone_organizer_vote")))
        let vote = try #require(voting.hotZone?.openVote(at: voting.common.elapsedS))
        #expect(vote.team == "gold" && vote.voted == 3 && vote.voters == 8 && voting.hotZone?.tallyText(vote)?.hasSuffix(" 3") == true)
    }

    @Test func theOrganizersSetupReadsTheJailAndTheSpots() throws {
        let decoder = PostgrestClient.Configuration.jsonDecoder
        let moved = try decoder.decode(JailSpot?.self, from: Self.reply("curfew_game_jail_moved"))
        let start = try decoder.decode(JailSpot?.self, from: Self.reply("curfew_game_jail_start"))
        #expect(moved?.moved == true && start?.moved == false && start?.lat == 40.2338 && start?.radiusM == 15)
        struct Spot: Decodable { let name: String; let lat, lng: Double }
        #expect(try decoder.decode([Spot].self, from: Self.reply("hot_zone_game_zones")).map(\.name) == ["Bridge", "Oak", "Slide", "Pond", "Field", "Court"])
    }

    // MARK: What it means on screen

    private func panel(_ name: String) throws -> CurfewPanel {
        let s = try Self.store(name)
        let state = try #require(s.curfew), common = try #require(s.common), me = try #require(state.me)
        let at = try #require(s.receivedAt)
        let circle = try #require(state.light).circle(at: common.elapsedS)
        let standing = me.role == .runner ? CurfewStanding(me: me, circle: circle, fix: nil, sinceUpdate: 0, now: at) : .inside
        return .make(.init(state: state, config: GameConfig(mode: .curfew), el: common.elapsedS, durationS: common.durationS, standing: standing,
                           myId: state.people.first { $0.group == "me" }?.userId))
    }

    @Test func curfewCardsMatchTheMoment() throws {
        #expect(try panel("curfew_head_start_hunter").title == "Wait at the start")
        #expect(try panel("curfew_outside_runner").title == "Get back in the light")
        #expect(try panel("curfew_hint_hunter").title == "Someone was in the gold circle")
        #expect(try panel("curfew_at_lantern_runner").note == "At the lantern")
        #expect(try panel("curfew_unseen_runner").title == "You're unseen")
        #expect(CurfewPanel.seenText(try #require(Self.store("curfew_quiet_hunter").curfew).people)?.contains("went quiet") == true)
        #expect(try Self.store("curfew_outside_runner").curfew?.taggers.count == 2)
    }

    @Test func jailCardsMatchTheMoment() throws {
        #expect(try panel("curfew_jail_hunter").title == "No hints. Go find them")
        #expect(try panel("curfew_jail_just_tagged").title == "Walk to the gold circle")
        #expect(try panel("curfew_jail_waiting").title == "You're in jail. Wait for a rescue")
        let rescue = try panel("curfew_jail_rescuing")
        #expect(rescue.title == "Pick one person to free" && rescue.aside == "5 of 10 seconds")
        // The one they picked, not whoever has been in longest. The third is still on the way.
        #expect(rescue.picks.map(\.selected) == [false, true, false] && rescue.picks.map(\.ready) == [true, true, false])
        #expect(try panel("curfew_jail_must_leave").title == "Step out to free someone else")
        #expect(try panel("curfew_jail_safe").title == "Run. You can't be tagged yet")
        #expect(try Self.store("curfew_jail_too_close").curfew?.me?.tooClose == true)
        #expect(try Self.store("curfew_jail_hunter").curfew?.jail?.people == [])
    }

    @Test func jailResultsMatchTheReplies() throws {
        let r = try #require(Self.store("curfew_jail_results_jailed").curfewResults)
        #expect(r.hasJail && r.me?.timesJailed == 2 && r.me?.role == .jailed && r.mostRescues?.rescues == 2 && r.rescuers.map(\.rescues) == [2])
        #expect(try Self.store("curfew_jail_results_rescuer").curfewResults?.me?.rescues == 2)
    }

    /// Finished under version 1: no jail, no rescues, no taps, and no made-up zeros for them.
    @Test func olderResultsStillOpen() throws {
        let c = try #require(Self.store("old_curfew_results").curfewResults)
        #expect(!c.hasJail && c.mostRescues == nil && c.runners.count == 12 && c.survivors.count == 5)
        let z = try #require(Self.store("old_hot_zone_results").hotZoneResults)
        #expect(z.headline(stopped: false) == "Gold wins" && z.mostTaps == nil && z.me?.taps == nil && z.hotZones.count == 3)
    }

    @Test func curfewHeadlinesMatchTheResults() throws {
        func headline(_ name: String) throws -> CurfewHeadline {
            let r = try #require(Self.store(name).curfewResults)
            struct Mine: Decodable { struct Me: Decodable { let user_id: UUID }; let me: Me? }
            let me = try JSONDecoder().decode(Mine.self, from: Self.reply(name)).me?.user_id
            return CurfewHeadline(r, myId: me, stopped: false, endReason: "5 runners made it")
        }
        #expect(try headline("curfew_results_survivor").big == "You made it")
        #expect(try headline("curfew_results_caught").big == "5:00")
        #expect(try headline("curfew_results_hunter").big.hasSuffix("tags"))
        #expect(try headline("curfew_results_organizer").detail == "5 runners made it")
    }

    private func hotZone(_ name: String) throws -> (state: HotZoneState, status: HotZoneStatus) {
        let s = try Self.store(name)
        let state = try #require(s.hotZone), common = try #require(s.common)
        return (state, .make(state, config: GameConfig(mode: .hotZone), elapsed: common.elapsedS, updatedAt: common.elapsedS, duration: common.durationS))
    }

    @Test func hotZoneMomentsMatchTheReplies() throws {
        let taking = try hotZone("hot_zone_taking")
        #expect(taking.status.progress?.team == .blue && taking.status.progress?.secondsLeft == 5)

        let voting = try hotZone("hot_zone_voting").state
        let mine = try #require(voting.myTeamsVote)
        #expect(mine.myVote.map(mine.votes(for:)) == 3 && voting.spot(mine.myVote) != nil && voting.zone(mine.closingZoneId) != nil)
        #expect(HotZoneVoteCopy.turnout(mine) == "3 of 8 voted" && mine.tally?.count == voting.spots.count)
        #expect(try hotZone("hot_zone_not_voted").state.myTeamsVote?.myVote == nil)
        let others = try hotZone("hot_zone_other_team_votes")
        #expect(others.state.vote != nil && others.state.myTeamsVote == nil && others.state.vote?.tally == nil && others.state.vote?.voted == nil)
        #expect(others.status.note?.hasSuffix("Gold picks where the next one goes.") == true)

        // They stood in the one that closed, so now they're told where to go.
        #expect(try hotZone("hot_zone_new_zone").status.caption?.hasSuffix("Gold called this one") == true)
        #expect(try hotZone("hot_zone_random_zone").status.caption?.hasSuffix("Picked at random") == true)
        let last = try hotZone("hot_zone_last_zones")
        #expect(last.state.nextVoteS == nil && last.status.rows.map(\.closes) == ["open to the end", "open to the end"])

        let r = try #require(Self.store("hot_zone_results_player").hotZoneResults)
        #expect(r.headline(stopped: false) == "Gold wins" && r.me?.taps == 120 && r.mostTaps?.taps == 120 && r.hotZones.count == 8)
    }

    @Test func theTapBattleReadsRealReplies() throws {
        let state = try hotZone("hot_zone_battle").state
        #expect(state.myZone?.battle?.meter == -60 && state.myZone?.bothInside == true)
        let battle = HotZoneBattle()
        defer { battle.stop() }
        battle.sync(state.myZone, team: .blue)
        #expect(battle.active && battle.open && battle.shown == -60)

        let decoder = PostgrestClient.Configuration.jsonDecoder
        let reply = try decoder.decode(HotZoneTapReply.self, from: Self.reply("hot_zone_tap_reply"))
        #expect(reply == HotZoneTapReply(meter: -20, counted: 24, battle: true, owner: "blue"))
        #expect(try decoder.decode(HotZoneTapReply.self, from: Self.reply("hot_zone_tap_reply_won")).owner == "gold")

        // The other team walked off: the bar stays up, but taps don't count.
        let alone = try hotZone("hot_zone_stepped_out").state
        #expect(alone.myZone?.battle?.meter == -100 && alone.myZone?.bothInside == false)
        battle.sync(alone.myZone, team: .gold)
        #expect(battle.active && !battle.open)
        #expect(HotZoneBattleWords.make(zone: "Oak", team: .gold, owner: .gold, meter: -100, open: battle.open, over: battle.over).title == "Blue stepped out. Stay in")
    }

    @Test func gameRowsReadWithTheirSettings() throws {
        let decoder = PostgrestClient.Configuration.jsonDecoder
        for name in ["game_curfew_finished", "old_game_curfew_finished"] {
            let c = try decoder.decode(Game.self, from: Self.reply(name))
            #expect(c.mode == .curfew && c.status == .finished && c.endReason == "5 runners made it" && c.config.hunters == 2 && c.boundaryM == 220)
        }
        let c = try decoder.decode(Game.self, from: Self.reply("game_curfew_lobby"))
        #expect(c.config.hints && c.config.lanterns && !c.config.hasJail)
        let j = try decoder.decode(Game.self, from: Self.reply("game_curfew_jail_lobby"))
        #expect(j.config.hasJail && !j.config.hints && !j.config.lanterns && j.config.lightShrinks)
        let z = try decoder.decode(Game.self, from: Self.reply("game_hot_zone_lobby"))
        #expect(z.mode == .hotZone && z.status == .lobby && z.config == GameConfig(mode: .hotZone))
        #expect(try decoder.decode(Game.self, from: Self.reply("game_hot_zone_finished")).endReason?.hasPrefix("Gold wins") == true)
        // The settings sent back are exactly the ones the server keeps.
        for name in ["game_curfew_lobby", "game_curfew_jail_lobby", "game_hot_zone_lobby"] {
            let row = try #require(try JSONSerialization.jsonObject(with: Self.reply(name)) as? [String: Any])
            let kept = try #require(row["config"] as? [String: Any])
            let sent = try #require(try Self.json(decoder.decode(Game.self, from: Self.reply(name)).config) as? [String: Any])
            #expect(NSDictionary(dictionary: kept) == NSDictionary(dictionary: sent))
        }
    }
}
