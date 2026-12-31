import Foundation
import Testing
@testable import GameNite

private func keys(_ value: some Encodable) throws -> Set<String> {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    return Set((object as? [String: Any] ?? [:]).keys)
}

// MARK: - Which game, roles and settings

struct GameModeTests {
    private func game(_ extra: String, config: String = "{}") throws -> Game {
        let json = """
        {"id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","title":"Friday","kind":"scheduled","location_name":"",
         "join_code":"GN-7K4Q","status":"LOBBY","config":\(config)\(extra)}
        """
        return try JSONDecoder().decode(Game.self, from: Data(json.utf8))
    }

    @Test func gamesWithoutAModeAreSardines() throws {
        let g = try game("")
        #expect(g.mode == .sardines)
        #expect(g.config == GameConfig())
    }

    @Test func readsTheNewGamesWithTheirOwnDefaults() throws {
        let c = try game(#","mode":"curfew""#, config: #"{"hunters":4,"hiders":3}"#)
        #expect(c.mode == .curfew && c.config.mode == .curfew)
        #expect(c.config.hunters == 4)
        #expect(c.config.headStartMin == 2)
        let h = try game(#","mode":"hot_zone""#, config: #"{"zones":7,"takeS":"soon"}"#)
        #expect(h.mode == .hotZone && h.config.zones == 7 && h.config.takeS == 10 && !h.config.headStart)
    }

    @Test func version2Defaults() {
        let c = GameConfig(mode: .curfew), h = GameConfig(mode: .hotZone)
        #expect(c.onTag == "join" && !c.hasJail && c.lightShrinks && !c.hints && !c.lanterns)
        #expect(h.zones == 6 && h.zonesLive == 2 && h.zoneOpenMin == 4 && h.takeS == 10)
    }

    /// Settings from build 8, or from a server that doesn't know the new keys yet.
    @Test func version1SettingsStillOpen() throws {
        let c = try game(#","mode":"curfew""#, config: #"{"hunters":2,"lightEndPct":53,"hintEveryMin":3,"lanternSpots":2}"#).config
        #expect(c.lightEndPct == 53 && c.hintEveryMin == 3 && c.onTag == "join" && c.lightShrinks)
        let h = try game(#","mode":"hot_zone""#, config: #"{"zones":3,"takeS":20,"multiplier":3}"#).config
        #expect(h.zones == 3 && h.takeS == 20 && h.zonesLive == 2)
    }

    @Test func badValuesFallBack() throws {
        let c = try game(#","mode":"curfew""#, config: #"{"rules":9,"onTag":"swim","lightShrinks":"no","hints":1,"lanterns":null}"#).config
        #expect(c == GameConfig(mode: .curfew))
    }

    @Test func lanternsKeepHintsOn() throws {
        var c = GameConfig(mode: .curfew)
        c.lanterns = true
        #expect(c.hints)
        c.hints = false
        #expect(c.hints)
        c.lanterns = false
        c.hints = false
        #expect(!c.hints)
        #expect(try game(#","mode":"curfew""#, config: #"{"hints":false,"lanterns":true}"#).config.hints)
    }

    @Test func rulesAreAlwaysSentAsVersion2() throws {
        func sent(_ c: GameConfig) throws -> [String: Any]? {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as? [String: Any]
        }
        let old = try game(#","mode":"curfew""#, config: #"{"rules":1,"onTag":"jail"}"#).config
        #expect(try sent(old)?["rules"] as? Int == 2 && old.hasJail)
        #expect(try sent(GameConfig(mode: .hotZone))?["rules"] as? Int == 2)
    }

    @Test func anUnknownGameDoesntBreakTheList() throws {
        let g = try game(#","mode":"chess","something_new":[1,2]"#)
        #expect(g.mode == .unknown)
        #expect(!GameMode.playable.contains(.unknown))
        #expect(GameMode.updateText == "Update to play this one")
    }

    @Test func gamesSurviveARoundTrip() throws {
        let g = try game(#","mode":"curfew","boundary_m":220,"start_lat":40.1,"start_lng":-111.2,"emergency":true,"pause_reason":"Rain""#,
                         config: #"{"hunters":4}"#)
        #expect(try JSONDecoder().decode(Game.self, from: JSONEncoder().encode(g)) == g)
    }

    @Test func unknownRolesDontBreakDecoding() throws {
        let roles = try JSONDecoder().decode([PlayerRole].self, from: Data(#"["seeker","runner","hunter","blue","gold","jailed","wizard"]"#.utf8))
        #expect(roles == [.seeker, .runner, .hunter, .blue, .gold, .jailed, .unknown])
    }

    @Test func onlySendsSettingsThatBelongToTheGame() throws {
        // Exactly what the Sardines-only app sent.
        #expect(try keys(GameConfig()) == ["hiders", "method", "headStart", "headStartMin", "durationMin", "reveal", "revealEveryMin",
                                           "threshold", "accuracyMax", "capacity", "minPlayers", "startMode", "seekersSeeSeekers",
                                           "hidersSeeSeekers", "distRef", "hiderRank", "pingEnabled", "pingEveryMin"])
        #expect(try keys(GameConfig(mode: .curfew)) == ["rules", "hunters", "method", "headStart", "headStartMin", "durationMin", "onTag",
                                                        "lightShrinks", "lightEndPct", "hints", "hintEveryMin", "lanterns", "lanternSpots", "minPlayers", "capacity", "accuracyMax"])
        #expect(try keys(GameConfig(mode: .hotZone)) == ["rules", "headStart", "headStartMin", "durationMin", "zones", "zonesLive", "zoneOpenMin", "zoneRadiusM", "takeS",
                                                         "minPlayers", "capacity", "accuracyMax"])
    }

    @Test func joiningSaysWhichGamesThisVersionPlays() throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(JoinParams(code: "GN-7K4Q"))) as? [String: Any]
        #expect(json?["code"] as? String == "GN-7K4Q")
        #expect(json?["app_modes"] as? [String] == ["sardines", "curfew", "hot_zone", "curfew2", "hot_zone2"])
    }

    @Test func newGamesReportLocationEvery5Seconds() {
        #expect(GameMode.sardines.reportInterval == 25)
        #expect(GameMode.curfew.reportInterval == 5)
        #expect(GameMode.hotZone.reportInterval == 5)
    }
}

// MARK: - ModeStore

@MainActor
struct ModeStoreTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(_ phase: String, _ elapsed: Double, mode: String = "curfew") -> Data {
        Data("""
        {"mode":"\(mode)","phase":"\(phase)","elapsed_s":\(elapsed),"duration_s":1200,
         "seek_starts_at":"2026-12-29T03:00:00.123456+00:00","ends_at":"2026-12-29T03:20:00+00:00","organizer_view":false}
        """.utf8)
    }

    @Test func theClockCountsOnBetweenUpdates() throws {
        let s = ModeStore()
        #expect(s.elapsed(at: t0) == 0)
        try s.apply(state("live", 100), at: t0)
        #expect(s.elapsed(at: t0) == 100)
        #expect(s.elapsed(at: t0.addingTimeInterval(2.5)) == 102.5)
        #expect(s.remaining(at: t0.addingTimeInterval(100)) == 1000)
        // Never past the end, and never backward if the phone's clock jumps.
        #expect(s.elapsed(at: t0.addingTimeInterval(5000)) == 1200)
        #expect(s.elapsed(at: t0.addingTimeInterval(-50)) == 100)
        #expect(s.common?.seekStartsAt != nil)
    }

    @Test func playBeginsByItselfAfterTheHeadStart() throws {
        let s = ModeStore()
        try s.apply(state("head_start", -10), at: t0)
        #expect(!s.isPlaying(at: t0.addingTimeInterval(9)))
        #expect(s.isPlaying(at: t0.addingTimeInterval(10)))
        #expect(s.remaining(at: t0) == 1200)
    }

    @Test func pausingFreezesTheClockAndClearsTheMap() throws {
        let s = ModeStore()
        try s.apply(state("live", 100), at: t0)
        #expect(s.curfew != nil)
        try s.apply(state("paused", 130), at: t0)
        #expect(s.elapsed(at: t0.addingTimeInterval(600)) == 130)
        #expect(!s.isPlaying(at: t0))
        #expect(s.curfew == nil)
    }

    @Test func fillsInTheRightGame() throws {
        let s = ModeStore()
        try s.apply(state("live", 1, mode: "hot_zone"), at: t0)
        #expect(s.hotZone != nil && s.curfew == nil)
        try s.apply(Data("null".utf8))
        #expect(s.common?.mode == .hotZone)
        s.stop()
        #expect(s.common == nil && s.hotZone == nil)
        try s.applyResults(Data(#"{"mode":"curfew","end_reason":"1 runner made it","duration_s":1200}"#.utf8))
        #expect(s.curfewResults != nil && s.hotZoneResults == nil)
    }

    @Test func onlyFollowsNewGamesYouMaySee() async {
        let s = ModeStore()
        s.demo = true
        func game(_ mode: GameMode) -> Game {
            Game(id: UUID(), title: "T", kind: "instant", locationName: "", joinCode: "GN-AAAA", status: .active,
                 config: GameConfig(mode: mode), mode: mode)
        }
        await s.sync(game: game(.sardines), follow: true)
        #expect(s.gameId == nil)
        await s.sync(game: game(.curfew), follow: false)
        #expect(s.gameId == nil)
        let g = game(.curfew)
        await s.sync(game: g, follow: true)
        #expect(s.gameId == g.id)
        await s.sync(game: nil, follow: true)
        #expect(s.gameId == nil)
    }

    /// The poll that sees the end is stopped by what it sets off, and the results still have to load.
    @Test(arguments: [GameMode.curfew, .hotZone]) func resultsLoadWhenThePollSeesTheEndFirst(_ mode: GameMode) async throws {
        let s = ModeStore()
        var game = Game(id: UUID(), title: "T", kind: "instant", locationName: "", joinCode: "GN-AAAA", status: .active,
                        config: GameConfig(mode: mode), mode: mode)
        let over = state("over", 1200, mode: mode.rawValue)
        s.fetch = { fn, _ in
            // Like URLSession: a request made in a cancelled task fails.
            try await Task.sleep(for: .milliseconds(5))
            return fn == "mode_state" ? over : Data(#"{"mode":"\#(mode.rawValue)","end_reason":"Done","duration_s":1200}"#.utf8)
        }
        s.phaseChanged = {
            game.status = .finished
            await s.sync(game: game, follow: true)
        }
        await s.sync(game: game, follow: true)
        for _ in 0..<200 where !s.resultsLoaded { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.resultsLoaded)
        #expect(mode == .curfew ? s.curfewResults != nil : s.hotZoneResults != nil)
        #expect(!s.offline)
    }
}

// MARK: - Taps, quick updates and what people have seen

@MainActor
struct ModeStoreCallTests {
    private struct Answer: Codable, Equatable { let meter: Int }
    private struct Params: Encodable { let gid: UUID; let n: Int }

    private func following() async -> (ModeStore, UUID) {
        let s = ModeStore(), gid = UUID()
        s.fetch = { _, _ in Data("null".utf8) }
        await s.sync(game: Game(id: gid, title: "T", kind: "instant", locationName: "", joinCode: "GN-AAAA", status: .active,
                                config: GameConfig(mode: .hotZone), mode: .hotZone), follow: true)
        return (s, gid)
    }

    @Test func returnsTheAnswerQuietly() async {
        let (s, gid) = await following()
        defer { s.stop() }
        s.send = { fn, _ in Data((fn == "hot_zone_tap" ? #"{"meter":12,"counted":3}"# : "{}").utf8) }
        #expect(await s.call("hot_zone_tap", params: Params(gid: gid, n: 3), returning: Answer.self) == Answer(meter: 12))
        // Not the answer it asked for.
        #expect(await s.call("other", params: Params(gid: gid, n: 3), returning: Answer.self) == nil)
        #expect(!s.busy)
    }

    @Test func aFailedOrSlowBatchIsDroppedWithoutAnAlert() async {
        let (s, gid) = await following()
        defer { s.stop() }
        var alerts = 0
        s.report = { _ in alerts += 1 }
        s.send = { _, _ in throw URLError(.badServerResponse) }
        #expect(await s.call("hot_zone_tap", params: Params(gid: gid, n: 1), returning: Answer.self) == nil)
        s.send = { _, _ in try await Task.sleep(for: .seconds(30)); return Data(#"{"meter":1}"#.utf8) }
        let start = Date.now
        #expect(await s.call("hot_zone_tap", params: Params(gid: gid, n: 1), returning: Answer.self, timeout: .milliseconds(50)) == nil)
        #expect(Date.now.timeIntervalSince(start) < 10)
        #expect(alerts == 0)
    }

    @Test func pollsFasterOnlyWhileSomethingAsksForIt() async {
        let (s, _) = await following()
        #expect(s.pollInterval == 3)
        s.pollFast(true, for: "battle"); s.pollFast(true, for: "rescue"); s.pollFast(true, for: "battle")
        #expect(s.pollInterval == 2)
        s.pollFast(false, for: "battle")
        #expect(s.pollInterval == 2)
        s.pollFast(false, for: "rescue")
        #expect(s.pollInterval == 3)
        s.pollFast(true, for: "battle")
        s.stop()
        #expect(s.pollInterval == 3)
    }

    @Test func changedGamesShowTheirWalkthroughOnceMore() throws {
        let d = try #require(UserDefaults(suiteName: "ModeTests.walkthrough")), me = UUID()
        defer { d.removePersistentDomain(forName: "ModeTests.walkthrough") }
        let m = WalkthroughMemory(defaults: d)
        // What builds 7 and 8 saved.
        for name in ["Sardines", "Curfew", "Hot Zone"] { m.save(.done, name, by: me) }
        let sardines = Walkthrough.sardines(GameConfig()).memoryKey
        #expect(sardines == "Sardines" && m.seen(sardines, by: me) == .done)
        for key in [Walkthrough.curfew(GameConfig(mode: .curfew)).memoryKey, Walkthrough.hotZone(GameConfig(mode: .hotZone)).memoryKey] {
            #expect(m.seen(key, by: me) == nil)
            m.save(.skipped, key, by: me)
            #expect(m.seen(key, by: me) == .skipped)
        }
    }
}

// MARK: - Timer words

struct PhaseCopyTests {
    @Test func sardinesWordsAreUnchanged() {
        let hider = PhaseCopy.sardines(hiding: true, minutes: 20), seeker = PhaseCopy.sardines(hiding: false, minutes: 20)
        #expect(hider.pill == "Hiding" && hider.countdownPill == "You're hiding")
        #expect(hider.headStartTitle == "Hide! Seekers released in")
        #expect(seeker.pill == "Seeking" && seeker.headStartHelper == "Stay at the start point. Then 20:00 to find them.")
        #expect(seeker.headStartNote == "Hiders are hiding")
    }
}
