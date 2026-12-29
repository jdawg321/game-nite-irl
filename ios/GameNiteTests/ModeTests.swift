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
        let h = try game(#","mode":"hot_zone""#, config: #"{"zones":3,"takeS":"soon"}"#)
        #expect(h.mode == .hotZone && h.config.zones == 3 && h.config.takeS == 20 && !h.config.headStart)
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
        let roles = try JSONDecoder().decode([PlayerRole].self, from: Data(#"["seeker","runner","hunter","blue","gold","wizard"]"#.utf8))
        #expect(roles == [.seeker, .runner, .hunter, .blue, .gold, .unknown])
    }

    @Test func onlySendsSettingsThatBelongToTheGame() throws {
        // Exactly what the Sardines-only app sent.
        #expect(try keys(GameConfig()) == ["hiders", "method", "headStart", "headStartMin", "durationMin", "reveal", "revealEveryMin",
                                           "threshold", "accuracyMax", "capacity", "minPlayers", "startMode", "seekersSeeSeekers",
                                           "hidersSeeSeekers", "distRef", "hiderRank", "pingEnabled", "pingEveryMin"])
        #expect(try keys(GameConfig(mode: .curfew)) == ["hunters", "method", "headStart", "headStartMin", "durationMin", "lightEndPct",
                                                        "hintEveryMin", "lanternSpots", "minPlayers", "capacity", "accuracyMax"])
        #expect(try keys(GameConfig(mode: .hotZone)) == ["headStart", "headStartMin", "durationMin", "zones", "zoneRadiusM", "takeS", "multiplier",
                                                         "minPlayers", "capacity", "accuracyMax"])
    }

    @Test func joiningSaysWhichGamesThisVersionPlays() throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(JoinParams(code: "GN-7K4Q"))) as? [String: Any]
        #expect(json?["code"] as? String == "GN-7K4Q")
        #expect(json?["app_modes"] as? [String] == ["sardines", "curfew", "hot_zone"])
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
