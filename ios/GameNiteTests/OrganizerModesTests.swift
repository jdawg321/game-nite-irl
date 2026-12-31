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

// MARK: - Starting setup

struct GameSetupTests {
    @Test func eachGameStartsWithItsOwnRulesAndSize() {
        let curfew = GameSetup.starting(.curfew)
        #expect(curfew.config == GameConfig(mode: .curfew) && curfew.radiusM == 220)
        #expect(curfew.config.onTag == "join" && curfew.config.lightShrinks && !curfew.config.hints && !curfew.config.lanterns)
        let hot = GameSetup.starting(.hotZone)
        #expect(hot.config == GameConfig(mode: .hotZone) && hot.radiusM == 230)
        #expect(hot.config.zones == 6 && hot.config.zonesLive == 2 && hot.config.zoneOpenMin == 4)
    }

    @Test func sardinesStaysAsItWas() {
        #expect(GameSetup.starting(.sardines) == GameSetup())
        #expect(GameSetup().config == GameConfig() && GameSetup().radiusM == 600)
        #expect(GameSetup.defaultTitle(.sardines) == "Friday Night Sardines")
        #expect(AreaSize.for(.sardines).range == 100...3000 && AreaSize.for(.sardines).step == 50)
        #expect(AreaSize.for(.sardines).text(600) == Dist.text(600))
    }

    @Test func pickerSaysNothingAboutPlayerCounts() {
        for mode in GameMode.playable { #expect(mode.pitch.rangeOfCharacter(from: .decimalDigits) == nil) }
        var steady = GameConfig(mode: .curfew)
        #expect(steady.pitch.contains("light"))
        steady.lightShrinks = false
        #expect(!steady.pitch.contains("light"))
    }

    @Test func warnsWhenNoZoneWouldMove() {
        var c = GameConfig(mode: .hotZone)
        #expect(GameSetup.zonesMove(c))
        c.durationMin = 5; c.zoneOpenMin = 10
        #expect(!GameSetup.zonesMove(c))
        c.zonesLive = 3
        #expect(GameSetup.zonesMove(c))
    }

    @Test func hunterAdviceFollowsTheTagRule() {
        #expect(ModeRulesEditor.hunterAdvice(jail: false).contains("every 6"))
        #expect(ModeRulesEditor.hunterAdvice(jail: true).contains("every 4"))
    }

    @Test func steppersStopAtTheEndsAndComeBackIntoRange() {
        #expect(RuleStepper.next(5, up: true, step: 1, range: 5...10) == 6)
        #expect(RuleStepper.next(10, up: true, step: 1, range: 5...10) == nil)
        #expect(RuleStepper.next(5, up: false, step: 1, range: 5...10) == nil)
        #expect(RuleStepper.next(8, up: true, step: 5, range: 5...10) == 10)
        // A version 1 game can hold a number that isn't allowed any more.
        #expect(RuleStepper.next(3, up: true, step: 1, range: 5...10) == 5)
        #expect(RuleStepper.next(3, up: false, step: 1, range: 5...10) == nil)
    }

    @Test func theLightNeverEndsTooSmall() {
        #expect(GameSetup.lightEndM(radiusM: 100, pct: 20) == 40)
        #expect(GameSetup.lightEndM(radiusM: 300, pct: 50) == 150)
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
        #expect(step(game(.hotZone), [], even) == .spots)
        var bad = zones; bad[0].coordinate = bad[1].coordinate
        #expect(step(game(.hotZone), bad, even) == .fixSpots)
        #expect(step(game(.hotZone), zones, [.blue]) == .players(3))
        #expect(step(game(.hotZone), zones, [.blue, .blue, .blue, .blue]) == .teams)
        // The server puts anyone without a team on the smaller one.
        #expect(step(game(.hotZone), zones, [.blue, .blue, .blue, .pending]) == nil)
        #expect(step(game(.hotZone), zones, even) == nil)
        #expect(step(game(.curfew), [], [.pending, .pending, .pending, .pending]) == nil)
        #expect(step(game(.curfew, placed: false), [], even) == .startPoint)
        #expect(step(game(.sardines, placed: false), [], even) == nil)
        #expect(step(game(.hotZone), Array(zones.prefix(4)), even) == .fixSpots)
    }

    @Test func aJailTheLightLeavesBehindHasToMove() throws {
        var g = game(.curfew)
        g.config.onTag = "jail"
        let far = ZoneLayout.move(start, meters: 190, bearing: 0)
        let jail = JailSpot(lat: far.latitude, lng: far.longitude, radiusM: 15, moved: true)
        let roles = [PlayerRole](repeating: .pending, count: 4)
        #expect(GameSetup.nextStep(game: g, zones: [], jail: jail, joined: 4, roles: roles) == .moveJail)
        g.config.lightShrinks = false
        #expect(GameSetup.nextStep(game: g, zones: [], jail: jail, joined: 4, roles: roles) == nil)
        g.config.lightShrinks = true; g.config.onTag = "join"
        #expect(GameSetup.nextStep(game: g, zones: [], jail: jail, joined: 4, roles: roles) == nil)
    }
}

// MARK: - Spots

struct ZoneLayoutTests {
    private func layout(_ area: Double = 230, _ zone: Double = 20) -> ZoneLayout { ZoneLayout(center: start, areaM: area, zoneM: zone) }

    @Test func everyCountFitsTheStartingSize() {
        for n in ZoneLayout.countRange { #expect(layout().problem(layout().spreadPins(n)) == nil) }
    }

    @Test func tightAreasUseASecondRing() {
        // Ten 20 m spots don't fit in one ring here, but they do fit.
        let l = layout(110, 20)
        #expect(l.problem(l.spreadPins(10)) == nil)
        // Nothing can fit ten of these. The map opens anyway and says what's wrong.
        let full = layout(100, 40)
        #expect(full.spreadPins(10).count == 10 && full.problem(full.spreadPins(10)) != nil)
    }

    @Test func olderGamesGetTheMissingSpots() {
        let l = layout()
        let old = l.spreadPins(3).enumerated().map { i, p in ZonePin(id: p.id, name: "Zone \(i + 1)", lat: p.lat, lng: p.lng) }
        let pins = l.opening(saved: old, count: 6)
        #expect(pins.count == 5 && Array(pins.prefix(3)) == old && l.problem(pins) == nil)
        #expect(l.opening(saved: [], count: 6).count == 6 && l.opening(saved: [], count: 3).count == 5)
        #expect(l.opening(saved: l.spreadPins(7), count: 6).count == 7)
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
        var pins = l.spreadPins(5)
        pins.remove(at: 1)
        pins = l.adding(to: pins)
        #expect(pins.last?.name == "Spot 2")
        while pins.count < 10 { pins = l.adding(to: pins) }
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
        let good = l.spreadPins(5)
        #expect(l.problem(Array(good.prefix(4)))?.text == "A game needs 5 to 10 spots.")
        var p = good; p[0].name = "  "
        #expect(l.problem(p)?.zones == [good[0].id])
        p = good; p[1].name = "spot 1 "
        #expect(l.problem(p)?.text == "Two spots are called Spot 1.")
        p = good; p[2].coordinate = l.point(meters: 225, bearing: 0)
        #expect(l.problem(p)?.text == "Spot 3 reaches outside the game area.")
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
        func refused(_ f: LocationSample?) -> Bool { if case .refuse = MoveHere.check(f, layout: l) { true } else { false } }
        #expect(MoveHere.check(fix(80, 5), layout: l) == .move(fix(80, 5).coordinate, accuracy: 5))
        #expect(refused(nil) && refused(fix(80, 36)) && refused(fix(220, 5)))
    }

    @Test func sendsTrimmedNames() {
        let sent = OrganizerStore.zoneParams([ZonePin(name: " Oak ", lat: 1, lng: 2)])
        #expect(sent == [.init(name: "Oak", lat: 1, lng: 2)])
    }
}

// MARK: - Jail

struct JailTests {
    private func jailGame(shrinks: Bool = true) -> Game {
        var c = GameConfig(mode: .curfew)
        c.onTag = "jail"; c.lightShrinks = shrinks
        return game(.curfew, config: c)
    }

    @Test func staysWhereTheLightCanReach() throws {
        // 230 m area, last circle 135.7 m: 135.7 - 35 + 49 of drift.
        let l = try #require(JailLayout(game: jailGame()))
        #expect(abs(l.reachM - 149.7) < 0.01)
        #expect(l.contains(ZoneLayout.move(start, meters: 149, bearing: 200)))
        #expect(!l.contains(ZoneLayout.move(start, meters: 151, bearing: 200)))
        let pulled = l.clamped(ZoneLayout.move(start, meters: 400, bearing: 45))
        #expect(l.contains(pulled) && abs(Geo.bearing(start, pulled) - 45) < 0.5)
        // The light never shrinks: anywhere in the area with room to spare.
        #expect(JailLayout(game: jailGame(shrinks: false))?.reachM == 195)
    }

    @Test func onlyJailGamesHaveOne() {
        #expect(JailLayout(game: game(.curfew)) == nil && JailLayout(game: game(.hotZone)) == nil)
        #expect(JailLayout(game: game(.curfew, placed: false)) == nil)
    }

    @Test func onlyAMovedJailCanBeWrong() throws {
        let l = try #require(JailLayout(game: jailGame()))
        let far = ZoneLayout.move(start, meters: 200, bearing: 0)
        #expect(l.problem(.init(lat: far.latitude, lng: far.longitude, radiusM: 15, moved: true)) != nil)
        #expect(l.problem(.init(lat: far.latitude, lng: far.longitude, radiusM: 15, moved: false)) == nil)
        #expect(l.placeText(start) == "At the start point")
        #expect(l.placeText(ZoneLayout.move(start, meters: 50, bearing: 45)) == "160 ft northeast of the start point")
    }

    @Test func moveHereRefusesWhatTheServerWould() throws {
        let l = try #require(JailLayout(game: jailGame()))
        func check(_ meters: Double, _ accuracy: Double = 5) -> MoveHere {
            let c = ZoneLayout.move(start, meters: meters, bearing: 90)
            return MoveHere.check(LocationSample(latitude: c.latitude, longitude: c.longitude, accuracy: accuracy, recordedAt: .now), layout: l)
        }
        func refused(_ m: MoveHere) -> Bool { if case .refuse = m { true } else { false } }
        #expect(!refused(check(100)) && refused(check(180)) && refused(check(100, 50)))
    }

    @Test func readsAndSendsThePlace() throws {
        let read = try JSONDecoder().decode(JailSpot?.self, from: Data(#"{"lat":40.1,"lng":-111.2,"radius_m":15,"moved":true}"#.utf8))
        #expect(read == JailSpot(lat: 40.1, lng: -111.2, radiusM: 15, moved: true))
        #expect(try JSONDecoder().decode(JailSpot?.self, from: Data("null".utf8)) == nil)
        // Back to the start point has to send the nulls, not leave them out.
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(OrganizerStore.JailParams(gid: UUID(), spot: nil))) as? [String: Any]
        #expect(sent?["p_lat"] is NSNull && sent?["p_lng"] is NSNull)
        let moved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(OrganizerStore.JailParams(gid: UUID(), spot: start))) as? [String: Any]
        #expect(moved?["p_lat"] as? Double == start.latitude && moved?["p_lng"] as? Double == start.longitude)
    }
}

// MARK: - Undoing a tag

@MainActor
struct UndoTagTests {
    private let hunter = UUID(), jailed = UUID(), runner = UUID()

    private func store(jail: Bool) -> OrganizerStore {
        let s = OrganizerStore()
        s.demo = true
        var g = game(.curfew, status: .active)
        if jail { g.config.onTag = "jail" }
        s.selected = g
        s.roles = [hunter: .hunter, jailed: .jailed, runner: .runner]
        return s
    }

    @Test func watchingYouCanUndoWhoWasTagged() {
        let join = store(jail: false)
        #expect(join.canUndoTag(hunter, playing: false, knownHunters: []) && !join.canUndoTag(runner, playing: false, knownHunters: []))
        // With a jail, hunters are never tagged runners.
        let jail = store(jail: true)
        #expect(jail.canUndoTag(jailed, playing: false, knownHunters: []))
        #expect(!jail.canUndoTag(hunter, playing: false, knownHunters: []) && !jail.canUndoTag(runner, playing: false, knownHunters: []))
        jail.selected?.status = .finished
        #expect(!jail.canUndoTag(jailed, playing: false, knownHunters: []))
    }

    @Test func playingYouOnlyGetWhatYourGameShows() {
        let join = store(jail: false)
        #expect(!join.canUndoTag(hunter, playing: true, knownHunters: []) && join.canUndoTag(hunter, playing: true, knownHunters: [hunter]))
        let jail = store(jail: true)
        #expect(!jail.canUndoTag(jailed, playing: true, knownHunters: [jailed]))
        jail.live = OrganizerLive(common: ModeCommon(mode: .curfew, phase: .live, elapsedS: 10, durationS: 1200, organizerView: false), receivedAt: .now,
                                  curfew: OrganizerCurfew(jail: .init(lat: 40, lng: -111, people: [.init(userId: jailed)])))
        #expect(jail.canUndoTag(jailed, playing: true, knownHunters: []) && !jail.canUndoTag(runner, playing: true, knownHunters: []))
    }

    /// A hunter's own game has an empty jail list, so the server sends an organizer who hunts who they can undo.
    @Test func huntingYouCanStillUndoAJailTag() throws {
        let s = store(jail: true)
        func reply(_ extra: String) -> Data {
            Data(#"{"mode":"curfew","phase":"live","elapsed_s":10,"duration_s":1200,"organizer_view":false,"jail":{"lat":40,"lng":-111,"radius_m":15,"people":[]}\#(extra)}"#.utf8)
        }
        s.live = try OrganizerLive.decode(reply(#","undo":["\#(jailed.uuidString)"]"#))
        #expect(s.canUndoTag(jailed, playing: true, knownHunters: [hunter]))
        #expect(!s.canUndoTag(runner, playing: true, knownHunters: [hunter]) && !s.canUndoTag(hunter, playing: true, knownHunters: [hunter]))
        s.live = try OrganizerLive.decode(reply(""))
        #expect(s.live?.curfew != nil && !s.canUndoTag(jailed, playing: true, knownHunters: [hunter]))
    }

    @Test func putsThemBack() async {
        let s = store(jail: true)
        let p = Player(gameId: UUID(), userId: jailed, status: .joined, ready: true, volunteer: false, joinedAt: .now)
        #expect(await s.undoTag(p) && s.roles[jailed] == .runner)
    }

    @Test func movesTheJailAndPutsItBack() async {
        let s = store(jail: true)
        let place = ZoneLayout.move(start, meters: 60, bearing: 0)
        #expect(await s.setJail(place) && s.jail?.moved == true && s.jail?.lat == place.latitude)
        #expect(await s.setJail(nil) && s.jail?.moved == false && s.jail?.lat == start.latitude)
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
    ,"me":null,"score":{"blue":96,"gold":122},"teams":{"blue":6,"gold":5},
     "zones":[{"id":1,"name":"Oak","lat":40,"lng":-111,"radius_m":20,"owner":"blue","taking":null,"taking_s":0,"opened_s":240,"closes_s":600,"battle":{"meter":-34},"blue":3,"gold":2},
              {"id":4,"name":"Pond","lat":40,"lng":-111,"radius_m":20,"owner":null,"taking":"gold","taking_s":4.5,"opened_s":480,"closes_s":1200,"battle":null,"blue":0,"gold":1}],
     "spots":[{"id":2,"name":"Bridge","lat":40,"lng":-111},{"id":3,"name":"Slide","lat":40,"lng":-111}],
     "vote":{"round":2,"team":"blue","closing_zone_id":1,"closes_at_s":600,"tally":[{"zone_id":3,"votes":1},{"zone_id":2,"votes":3}],"voted":4,"voters":6},
     "next_vote_s":null,"last_opened":{"zone_id":4,"called_by":"gold","opened_s":480,"closed_zone_id":2},"take_s":10,"people":[]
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

    @Test func readsTheJail() throws {
        let extra = curfew.replacingOccurrences(of: #""counts":{"runners":8,"hunters":3}"#, with: #""counts":{"runners":6,"hunters":3,"jailed":2}"#) + #"""
        ,"rules":{"on_tag":"jail","light_shrinks":false,"hints":false,"lanterns":false},
         "jail":{"lat":40,"lng":-111,"radius_m":15,"people":[
           {"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Ava","since_s":470,"arrived":false},
           {"user_id":"9b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Sam","since_s":300,"arrived":true}]}
        """#
        let c = try #require(try OrganizerLive.decode(json("curfew", "live", extra))?.curfew)
        #expect(c.hasJail && !c.lightShrinks && c.counts?.jailed == 2)
        #expect(c.jailed.map(\.name) == ["Sam", "Ava"])
        #expect(c.jailed.map { $0.text(480) } == ["In jail · 3:00", "On the way · 0:10"])
        // Without the new keys it reads as a version 1 game.
        let old = try #require(try OrganizerLive.decode(json("curfew", "live", curfew))?.curfew)
        #expect(!old.hasJail && old.lightShrinks && old.jailed.isEmpty)
    }

    @Test func readsHotZone() throws {
        let live = try #require(try OrganizerLive.decode(json("hot_zone", "live", hotZone)))
        let h = try #require(live.hotZone)
        #expect(h.score?.blue == 96 && h.zones?.count == 2 && h.spots?.map(\.name) == ["Bridge", "Slide"])
        let oak = try #require(h.zones?[0]), pond = try #require(h.zones?[1])
        #expect(oak.statusText == "Blue has it · tap battle, Gold is ahead")
        #expect(pond.statusText == "Nobody has it · Gold is taking it")
        #expect(oak.battle?.blueShare == 0.33)
        #expect(oak.closesIn(576, duration: 1200) == 24 && pond.closesIn(576, duration: 1200) == nil)
    }

    @Test func followsTheVote() throws {
        var h = try #require(try OrganizerLive.decode(json("hot_zone", "live", hotZone))?.hotZone)
        let vote = try #require(h.openVote(at: 576))
        #expect(h.moment(at: 576) == "Blue is picking the next zone: 0:24")
        #expect(h.name(vote.closingZoneId) == "Oak" && h.tallyText(vote) == "Bridge 3 · Slide 1")
        #expect(h.openVote(at: 600) == nil)
        #expect(h.openedText(at: 500) == "Gold called Pond" && h.openedText(at: 545) == nil)
        h.vote = nil
        h.nextVoteS = 690
        #expect(h.moment(at: 630) == "Next vote in 1:00")
        h.nextVoteS = nil
        #expect(h.moment(at: 1100) == "No more votes. These zones stay open to the end.")
        h.lastOpened = nil
        #expect(h.openedText(at: 500) == nil)
    }

    @Test func aMissingKeyNeverFailsTheMap() throws {
        let bare = #","zones":[{"id":1,"name":"Oak","lat":40,"lng":-111,"radius_m":20}],"vote":{"team":"gold","closes_at_s":600}"#
        let h = try #require(try OrganizerLive.decode(json("hot_zone", "live", bare))?.hotZone)
        #expect(h.zones?[0].statusText == "Nobody has it" && h.zones?[0].closesIn(10, duration: 1200) == nil)
        #expect(h.vote.flatMap(h.tallyText) == nil)
        #expect(try OrganizerLive.decode(json("curfew", "live", ""))?.curfew != nil)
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
        #expect(!curfew.contains("spot") && !curfew.contains("Reach one") && !curfew.contains("jail"))
        var full = GameConfig(mode: .curfew)
        full.lanterns = true; full.onTag = "jail"; full.lightShrinks = false
        let text = ModeRulesSummary.rows(full).map(\.1).joined(separator: " ")
        #expect(text.contains("every 2 min") && text.contains("Reach one") && text.contains("jail") && text.contains("Stays the same"))
        let hot = ModeRulesSummary.rows(GameConfig(mode: .hotZone)).map(\.1).joined(separator: " ")
        #expect(hot.contains("Blue and Gold") && hot.contains("2 live at once") && hot.contains("10 seconds"))
        #expect(ModeRulesSummary.rows(GameConfig()).isEmpty)
    }

    @Test @MainActor func thereIsASwitchForGameMoments() {
        let row = NotificationsView.rows.first { $0.id == "moment" }
        #expect(row?.title == "Game moments" && row?.locked == false)
    }
}
