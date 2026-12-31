import Foundation
import Supabase
import Testing
@testable import GameNite

/// Feeds real server replies through the app's own decoding. The files in Fixtures come from
/// whole games played in supabase/tests/modes_full_game_test.sql. To make them again:
///   node supabase/tests/local/run.mjs modes_full_game --fixtures ios/GameNiteTests/Fixtures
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
                         "hot_zone_countdown", "hot_zone_taking", "hot_zone_voting", "hot_zone_waiting_for_vote", "hot_zone_organizer_vote",
                         "hot_zone_hot", "hot_zone_losing", "hot_zone_organizer", "hot_zone_both", "hot_zone_paused", "hot_zone_over"]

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
                      "hot_zone_results_player", "hot_zone_results_organizer"])
    func nothingInTheResultsIsLost(_ name: String) throws {
        let s = try Self.store(name)
        let read: Any = if let c = s.curfewResults { try Self.json(c) } else { try Self.json(#require(s.hotZoneResults)) }
        // The game row already has these, and your own place is read from the list of runners.
        let known: Set = ["mode", "end_reason", "duration_s", "me.user_id", "me.name", "me.place", "me.lasted_s", "me.survived", "me.shared"]
        let missing = Self.lost(try JSONSerialization.jsonObject(with: Self.reply(name)), read)
            .filter { !known.contains($0.replacingOccurrences(of: " is never read", with: "")) }
        #expect(missing == [])
    }

    @Test(arguments: ["curfew_organizer", "hot_zone_organizer", "hot_zone_organizer_vote"]) func theOrganizersMapReadsTheSameReply(_ name: String) throws {
        let live = try #require(try OrganizerLive.decode(Self.reply(name)))
        #expect(live.common.organizerView)
        if let c = live.curfew {
            #expect(c.everyone.count == 14 && c.light != nil && c.counts != nil && c.hint != nil && c.nextHintS != nil)
            #expect(Set(c.everyone.map(\.group)) == ["runner", "hunter"])
        } else {
            let h = try #require(live.hotZone)
            #expect(h.zones?.count == 5 && h.people?.count == 16 && h.zones?.first?.blue != nil && h.teams == .init(blue: 8, gold: 8))
            #expect((h.vote != nil) == (name == "hot_zone_organizer_vote"))
        }
    }

    @Test func theOrganizerSeesATakeoverEvenWithBothTeamsInside() throws {
        let live = try #require(try OrganizerLive.decode(Self.reply("hot_zone_organizer")))
        #expect(live.hotZone?.zones?.first?.statusText == "Blue has it · Gold is taking it")
    }

    // MARK: What it means on screen

    private func panel(_ name: String) throws -> CurfewPanel {
        let s = try Self.store(name)
        let state = try #require(s.curfew), common = try #require(s.common), me = try #require(state.me)
        let at = try #require(s.receivedAt)
        let circle = try #require(state.light).circle(at: common.elapsedS)
        let standing = me.role == .runner ? CurfewStanding(me: me, circle: circle, fix: nil, sinceUpdate: 0, now: at) : .inside
        return .make(.init(state: state, config: GameConfig(mode: .curfew), el: common.elapsedS, durationS: common.durationS, standing: standing))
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

    @Test func hotZoneMomentsMatchTheReplies() throws {
        let voting = try #require(Self.store("hot_zone_voting").hotZone)
        #expect(voting.vote?.team == voting.me?.team && voting.vote?.votes(for: 3) == 3 && voting.vote?.myVote == 3)
        #expect(try Self.store("hot_zone_waiting_for_vote").hotZone?.vote?.tally == nil)
        let hot = try Self.store("hot_zone_hot")
        #expect(hot.hotZone?.hot(at: hot.elapsed())?.zoneId == 3 && hot.hotZone?.hot?.calledBy == .gold)
        let r = try #require(Self.store("hot_zone_results_player").hotZoneResults)
        #expect(r.headline(stopped: false) == "Gold wins" && r.score == .init(blue: 436, gold: 480) && r.hotZones.map(\.zone) == ["Slide", "Slide", "Bridge"])
    }

    @Test(.disabled("The saved replies are from version 1. The synthesizer saves new ones from modes_full_game_test.sql."))
    func gameRowsReadWithTheirSettings() throws {
        let decoder = PostgrestClient.Configuration.jsonDecoder
        let c = try decoder.decode(Game.self, from: Self.reply("game_curfew_finished"))
        #expect(c.mode == .curfew && c.status == .finished && c.endReason == "5 runners made it" && c.config.hunters == 2 && c.boundaryM == 220)
        let z = try decoder.decode(Game.self, from: Self.reply("game_hot_zone_lobby"))
        #expect(z.mode == .hotZone && z.status == .lobby && z.config == GameConfig(mode: .hotZone))
        // The settings sent back are exactly the ones the server keeps.
        for name in ["game_curfew_lobby", "game_hot_zone_lobby"] {
            let row = try #require(try JSONSerialization.jsonObject(with: Self.reply(name)) as? [String: Any])
            let kept = try #require(row["config"] as? [String: Any])
            let sent = try #require(try Self.json(decoder.decode(Game.self, from: Self.reply(name)).config) as? [String: Any])
            #expect(Set(kept.keys) == Set(sent.keys))
        }
    }
}
