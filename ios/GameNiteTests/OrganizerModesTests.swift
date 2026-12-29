import CoreLocation
import Foundation
import Testing
@testable import GameNite

private let start = CLLocationCoordinate2D(latitude: 40.2338, longitude: -111.6585)

private func game(_ mode: GameMode, status: GameStatus = .lobby, placed: Bool = true, config: GameConfig? = nil) -> Game {
    Game(id: UUID(), title: "Friday", kind: "scheduled", locationName: "", joinCode: "GN-7K4Q", status: status,
         config: config ?? GameConfig(mode: mode), startLat: placed ? start.latitude : nil, startLng: placed ? start.longitude : nil,
         boundaryM: 230, mode: mode)
}

private func player(_ name: String) -> Player {
    Player(gameId: UUID(), userId: UUID(), status: .joined, ready: true, volunteer: false, joinedAt: .now,
           profile: PlayerName(displayName: name))
}

// MARK: - Suggested setup

struct GameSetupTests {
    @Test(arguments: [(4, 1, 160, 60), (8, 1, 160, 60), (9, 2, 220, 59), (17, 2, 220, 59), (18, 4, 300, 53), (30, 4, 300, 53),
                      (31, 4, 340, 47), (42, 4, 340, 47), (43, 5, 380, 47), (50, 5, 380, 47)])
    func curfewGrowsWithTheGroup(players: Int, hunters: Int, radius: Int, end: Int) {
        let s = GameSetup.suggested(.curfew, players: players)
        #expect(s.config.mode == .curfew && s.config.hunters == hunters && s.config.lightEndPct == end && s.radiusM == radius)
    }

    @Test(arguments: [(4, 3, 15, 20, 230), (17, 3, 15, 20, 230), (18, 5, 20, 20, 230), (31, 5, 20, 20, 230), (32, 7, 20, 25, 280), (50, 7, 20, 25, 280)])
    func hotZoneGrowsWithTheGroup(players: Int, zones: Int, minutes: Int, zoneRadius: Int, radius: Int) {
        let s = GameSetup.suggested(.hotZone, players: players)
        #expect(s.config.mode == .hotZone && s.config.zones == zones && s.config.durationMin == minutes)
        #expect(s.config.zoneRadiusM == zoneRadius && s.radiusM == radius)
    }

    @Test func sardinesStaysAsItWas() {
        for players in [4, 16, 50] {
            let s = GameSetup.suggested(.sardines, players: players)
            #expect(s.config == GameConfig() && s.radiusM == 600 && s.summary == nil)
        }
        #expect(GameSetup.defaultTitle(.sardines) == "Friday Night Sardines")
        #expect(AreaSize.for(.sardines).range == 100...3000 && AreaSize.for(.sardines).step == 50)
        #expect(AreaSize.for(.sardines).text(600) == Dist.text(600))
    }

    @Test func saysWhatTheCountChanges() {
        #expect(GameSetup.suggested(.curfew, players: 16).summary
            == "Sets 2 hunters and a light that starts 720 ft from the center and shrinks to 430 ft. You can change it later.")
        #expect(GameSetup.suggested(.curfew, players: 6).summary?.hasPrefix("Sets 1 hunter and") == true)
        #expect(GameSetup.suggested(.hotZone, players: 40).summary?.contains("7 zones, 20 minutes") == true)
    }

    @Test func theLightNeverEndsTooSmall() {
        #expect(GameSetup.lightEndM(radiusM: 100, pct: 20) == 40)
        #expect(GameSetup.lightEndM(radiusM: 300, pct: 50) == 150)
    }

    @Test func suggestedSizeComesBackFromTheSettings() {
        for mode in [GameMode.curfew, .hotZone] {
            for players in 4...50 {
                let s = GameSetup.suggested(mode, players: players)
                #expect(GameSetup.radiusM(for: s.config) == s.radiusM)
            }
        }
    }

    @Test func bigAreasStayInFeet() {
        #expect(GameSetup.feet(220) == "720 ft")
        #expect(GameSetup.feet(340) == "1,120 ft")
        #expect(GameSetup.feet(380) == "1,250 ft")
        #expect(GameSetup.feet(303.5) == "1,000 ft")
        #expect(GameSetup.feet(800) == "0.5 mi")
    }

    @Test func titleFollowsTheGameUntilYouWriteYourOwn() {
        #expect(GameSetup.title("Friday Night Sardines", from: .sardines, to: .curfew) == "Friday Night Curfew")
        #expect(GameSetup.title("Maya's birthday", from: .sardines, to: .curfew) == "Maya's birthday")
    }

    @Test func pointsAtWhatIsMissing() throws {
        let zones = try #require(ZoneLayout(game: game(.hotZone))).spreadPins(5)
        func step(_ g: Game, _ z: [ZonePin] = [], _ roles: [PlayerRole]) -> GameSetup.Step? {
            GameSetup.nextStep(game: g, zones: z, joined: roles.count, roles: roles)
        }
        let even: [PlayerRole] = [.blue, .blue, .gold, .gold]
        #expect(step(game(.hotZone, placed: false), zones, even) == .startPoint)
        #expect(step(game(.hotZone), [], even) == .zones)
        var bad = zones; bad[0].coordinate = bad[1].coordinate
        #expect(step(game(.hotZone), bad, even) == .fixZones)
        #expect(step(game(.hotZone), zones, [.blue]) == .players(3))
        #expect(step(game(.hotZone), zones, [.blue, .blue, .blue, .blue]) == .teams)
        // The server puts anyone without a team on the smaller one.
        #expect(step(game(.hotZone), zones, [.blue, .blue, .blue, .pending]) == nil)
        #expect(step(game(.hotZone), zones, even) == nil)
        #expect(step(game(.curfew), [], [.pending, .pending, .pending, .pending]) == nil)
        #expect(step(game(.curfew, placed: false), [], even) == .startPoint)
        #expect(step(game(.sardines, placed: false), [], even) == nil)
    }
}

// MARK: - Zones

struct ZoneLayoutTests {
    private func layout(_ area: Double = 230, _ zone: Double = 20) -> ZoneLayout { ZoneLayout(center: start, areaM: area, zoneM: zone) }

    @Test func everySuggestedSetupFits() {
        for players in 4...50 {
            let s = GameSetup.suggested(.hotZone, players: players)
            let l = layout(Double(s.radiusM), Double(s.config.zoneRadiusM))
            for n in 3...7 { #expect(l.problem(l.spreadPins(n)) == nil) }
        }
    }

    @Test func spreadIsEvenAndInside() {
        let l = layout()
        let spots = l.spread(5)
        let gaps = spots.indices.map { Geo.distance(spots[$0], spots[($0 + 1) % 5]) }
        #expect((gaps.max() ?? 0) - (gaps.min() ?? 0) < 1)
        #expect(spots.allSatisfy(l.contains))
    }

    @Test func addingKeepsTheRulesAndFindsAFreeName() {
        let l = layout()
        var pins = l.spreadPins(3)
        pins.remove(at: 1)
        pins = l.adding(to: pins)
        #expect(pins.last?.name == "Zone 2")
        while pins.count < 7 { pins = l.adding(to: pins) }
        #expect(l.problem(pins) == nil)
    }

    @Test func spreadAgainKeepsNames() {
        let l = layout()
        var pins = l.spreadPins(4)
        pins[2].name = "Oak"
        pins[2].coordinate = start
        let again = l.spreadAgain(pins)
        #expect(again.map(\.id) == pins.map(\.id) && again[2].name == "Oak")
        #expect(Geo.distance(again[2].coordinate, start) > 100)
    }

    @Test func draggingStopsAtTheEdge() {
        let l = layout()
        let far = l.point(meters: 900, bearing: 77)
        let spot = l.clamped(far)
        #expect(l.contains(spot))
        #expect(abs(Geo.bearing(start, spot) - 77) < 0.5)
        let near = l.point(meters: 50, bearing: 10)
        #expect(l.clamped(near).latitude == near.latitude)
    }

    @Test func explainsWhatIsWrong() {
        let l = layout()
        let good = l.spreadPins(3)
        #expect(l.problem(Array(good.prefix(2)))?.text == "A game needs 3 to 7 zones.")
        var p = good; p[0].name = "  "
        #expect(l.problem(p)?.zones == [good[0].id])
        p = good; p[1].name = "zone 1 "
        #expect(l.problem(p)?.text == "Two zones are called Zone 1.")
        p = good; p[2].coordinate = l.point(meters: 225, bearing: 0)
        #expect(l.problem(p)?.text == "Zone 3 reaches outside the game area.")
        p = good; p[1].coordinate = ZoneLayout.move(p[0].coordinate, meters: 45, bearing: 180)
        #expect(l.problem(p)?.zones == [good[0].id, good[1].id])
        p[1].coordinate = ZoneLayout.move(p[0].coordinate, meters: 51, bearing: 180)
        #expect(l.problem(p) == nil)
    }

    @Test func needsAStartPoint() {
        #expect(ZoneLayout(game: game(.hotZone, placed: false)) == nil)
        #expect(ZoneLayout(game: game(.hotZone))?.areaM == 230)
    }

    @Test func moveHereNeedsAGoodSpot() {
        let l = layout()
        func fix(_ meters: Double, _ accuracy: Double) -> LocationSample {
            let c = l.point(meters: meters, bearing: 90)
            return LocationSample(latitude: c.latitude, longitude: c.longitude, accuracy: accuracy, recordedAt: .now)
        }
        func refused(_ f: LocationSample?) -> Bool { if case .refuse = ZoneMove.check(f, layout: l) { true } else { false } }
        #expect(ZoneMove.check(fix(80, 5), layout: l) == .move(fix(80, 5).coordinate, accuracy: 5))
        #expect(refused(nil) && refused(fix(80, 36)) && refused(fix(220, 5)))
    }

    @Test func sendsTrimmedNames() {
        let sent = OrganizerStore.zoneParams([ZonePin(name: " Oak ", lat: 1, lng: 2)])
        #expect(sent == [.init(name: "Oak", lat: 1, lng: 2)])
    }
}

// MARK: - Teams

struct TeamSplitTests {
    @Test func sortsPlayersByTeam() {
        let p = ["Lucas", "Maya", "Theo", "Ava", "Sam"].map(player)
        let split = TeamSplit(players: p, roles: [p[0].userId: .blue, p[1].userId: .blue, p[2].userId: .blue, p[3].userId: .gold])
        #expect(split.blue.count == 3 && split.gold.map(\.name) == ["Ava"] && split.none.map(\.name) == ["Sam"])
        #expect(split.smaller == .gold)
        #expect(split.note == "Blue has 2 more players. Move someone or shuffle.")
        #expect(TeamSplit(players: Array(p[2...3]), roles: [p[2].userId: .blue, p[3].userId: .gold]).note == nil)
        #expect(PlayerRole.blue.otherTeam == .gold && PlayerRole.gold.otherTeam == .blue)
    }
}

// MARK: - Watching a live game

struct OrganizerLiveTests {
    private func json(_ mode: String, _ phase: String, _ extra: String) -> Data {
        Data(#"{"mode":"\#(mode)","phase":"\#(phase)","elapsed_s":480,"duration_s":1200,"seek_starts_at":"2026-12-28T20:00:00+00:00","ends_at":"2026-12-28T20:20:00+00:00","organizer_view":true\#(extra)}"#.utf8)
    }

    private let curfew = #"""
    ,"me":null,"light":{"start":{"lat":40,"lng":-111,"radius_m":220},"end":{"lat":40.0004,"lng":-111,"radius_m":130},"hold_s":300,"shrink_s":720},
     "lantern":null,"next_lantern_s":720,"counts":{"runners":8,"hunters":3},
     "hint":{"lat":40,"lng":-111,"radius_m":45,"at_s":480},"next_hint_s":600,"taggers":null,
     "people":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Theo","lat":40,"lng":-111,"group":"runner","stale":false,"outside":true,"recorded_at":"2026-12-28T20:07:59.5+00:00"}]
    """#

    private let hotZone = #"""
    ,"me":null,"score":{"blue":246,"gold":212},"teams":{"blue":6,"gold":5},
     "zones":[{"id":1,"name":"Oak","lat":40,"lng":-111,"radius_m":20,"owner":"blue","taking":"gold","taking_s":4.5,"contested":false,"hot":true,"blue":1,"gold":2},
              {"id":2,"name":"Pond","lat":40,"lng":-111,"radius_m":20,"owner":null,"taking":null,"taking_s":0,"contested":true,"hot":false,"blue":1,"gold":1}],
     "hot":{"zone_id":1,"called_by":"gold","until_s":660},"next_vote_s":840,"vote":null,"people":[]
    """#

    @Test func readsCurfew() throws {
        let live = try #require(try OrganizerLive.decode(json("curfew", "live", curfew)))
        let c = try #require(live.curfew)
        #expect(live.hotZone == nil && c.counts?.runners == 8 && c.outside.map(\.name) == ["Theo"])
        let light = try #require(c.light)
        #expect(light.circle(100).radiusM == 220)
        #expect(light.circle(660).radiusM == 175)
        #expect(abs(light.circle(660).lat - 40.0002) < 1e-9)
        #expect(light.circle(1100) == light.end)
        #expect(light.text(240) == "The light shrinks in 1:00")
        #expect(light.text(1100) == "The light has stopped shrinking")
        #expect(c.hint(at: 530) != nil && c.hint(at: 541) == nil)
    }

    @Test func readsHotZone() throws {
        let live = try #require(try OrganizerLive.decode(json("hot_zone", "live", hotZone)))
        let h = try #require(live.hotZone)
        #expect(h.score?.blue == 246 && h.zones?.count == 2)
        #expect(h.zones?[0].statusText == "Blue has it · Gold is taking it")
        #expect(h.zones?[1].statusText == "Nobody has it · both teams are inside")
        #expect(h.moment(at: 600) == "Oak is hot for 1:00")
        #expect(h.moment(at: 700) == "Next vote in 2:20")
        #expect(h.moment(at: 900) == "No more votes this game")
        var voting = h
        voting.vote = .init(team: "gold", closesAtS: 620)
        #expect(voting.moment(at: 610) == "Gold is picking the hot zone: 0:10")
    }

    @Test func pausedShowsNobody() throws {
        let live = try #require(try OrganizerLive.decode(json("curfew", "paused", "")))
        #expect(live.curfew == nil && live.hotZone == nil)
        #expect(try OrganizerLive.decode(Data("null".utf8)) == nil)
    }
}

// MARK: - Names and rules on events

struct ModeTextTests {
    @Test func rulesSayWhatTheGameNeeds() {
        let curfew = ModeRulesSummary.rows(GameConfig(mode: .curfew)).map(\.1).joined(separator: " ")
        #expect(curfew.contains("2 at the start, chosen at random") && curfew.contains("20 min"))
        let hot = ModeRulesSummary.rows(GameConfig(mode: .hotZone)).map(\.1).joined(separator: " ")
        #expect(hot.contains("Blue and Gold") && hot.contains("Worth 3 times"))
        #expect(ModeRulesSummary.rows(GameConfig()).isEmpty)
    }

    @Test @MainActor func thereIsASwitchForGameMoments() {
        let row = NotificationsView.rows.first { $0.id == "moment" }
        #expect(row?.title == "Game moments" && row?.locked == false)
    }
}
