import CoreLocation
import Foundation
import Testing
@testable import GameNite

private let start = CurfewLight.Circle(lat: 40.2338, lng: -111.6585, radiusM: 220)
private let light: CurfewLight = {
    let e = start.point(135, meters: 49)
    return CurfewLight(start: start, end: .init(lat: e.latitude, lng: e.longitude, radiusM: 130), holdS: 300, shrinkS: 720)
}()

// MARK: - Reading the server's replies

@MainActor
struct CurfewDecodingTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let common = #""mode":"curfew","phase":"live","elapsed_s":520.4,"duration_s":1200,"seek_starts_at":"2026-12-29T03:00:00+00:00","ends_at":"2026-12-29T03:20:00+00:00","organizer_view":false"#

    private func state(_ fields: String) throws -> CurfewState {
        let s = ModeStore()
        try s.apply(Data("{\(common)\(fields.isEmpty ? "" : ",")\(fields)}".utf8), at: t0)
        return try #require(s.curfew)
    }

    @Test func readsAHunter() throws {
        let s = try state(#"""
        "me":{"role":"hunter","started_as":"runner","tags":2,"tagged_at_s":300.5,"unseen_until_s":null,"outside":false,"outside_s":0,"exposed":false,"lantern_progress_s":0},
        "light":{"start":{"lat":40.2338,"lng":-111.6585,"radius_m":220},"end":{"lat":40.2335,"lng":-111.6581,"radius_m":129.8},"hold_s":300,"shrink_s":720},
        "lantern":{"n":2,"lat":40.234,"lng":-111.658,"radius_m":15,"dwell_s":10,"spots_left":1,"lit_at_s":480,"ends_at_s":660},"next_lantern_s":720,
        "counts":{"runners":6,"hunters":4},"hint":{"lat":40.233,"lng":-111.657,"radius_m":45,"at_s":480},"next_hint_s":600,"taggers":null,
        "people":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Theo","lat":40.2,"lng":-111.6,"group":"runner","stale":false,"outside":true,"recorded_at":"2026-12-29T03:08:00.123456+00:00"}]
        """#)
        #expect(s.me?.role == .hunter && s.me?.startedAs == .runner && s.me?.tags == 2 && s.me?.taggedAtS == 300.5)
        #expect(s.light?.end.radiusM == 129.8 && s.light?.holdS == 300)
        #expect(s.lantern?.spotsLeft == 1 && s.nextLanternS == 720)
        #expect(s.counts == .init(runners: 6, hunters: 4))
        #expect(s.hint?.atS == 480 && s.nextHintS == 600)
        #expect(s.taggers.isEmpty)
        #expect(s.people.first?.outside == true && s.people.first?.recordedAt != nil)
    }

    @Test func readsARunnerAndAWatchingOrganizer() throws {
        let r = try state(#""me":{"role":"runner","outside":true,"outside_s":12.5},"lantern":null,"next_lantern_s":null,"hint":null,"taggers":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":null}]"#)
        #expect(r.me?.role == .runner && r.me?.outsideS == 12.5 && r.me?.tags == 0)
        #expect(r.lantern == nil && r.hint == nil && r.nextLanternS == nil)
        #expect(r.taggers.first?.displayName == "Player")
        #expect(try state(#""me":null"#).me == nil)
        // The countdown may carry nothing of Curfew's own.
        #expect(try state("") == CurfewState())
    }

    @Test func readsResults() throws {
        let s = ModeStore()
        try s.applyResults(Data(#"""
        {"mode":"curfew","end_reason":"1 runner made it","duration_s":1200,
         "me":{"role":"hunter","started_as":"runner","tags":1,"tagged_at_s":860},
         "survivors":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Maya"}],
         "runners":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","name":"Maya","place":1,"lasted_s":1200,"survived":true,"shared":false}],
         "hunters":[{"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e50","name":"Lucas","tags":5,"started":true}],
         "most_tags":{"name":"Lucas","tags":5}}
        """#.utf8))
        let r = try #require(s.curfewResults)
        #expect(r.survivors.count == 1 && r.runners[0].survived && r.hunters[0].started && r.mostTags?.tags == 5)
        #expect(r.me?.taggedAtS == 860)
        try s.applyResults(Data(#"{"mode":"curfew","most_tags":null,"me":null}"#.utf8))
        #expect(s.curfewResults == CurfewResults())
    }

    // Everything the jail added, as the contract spells it.
    @Test func readsTheJail() throws {
        let theo = "8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f"
        let r = try state(#"""
        "rules":{"on_tag":"jail","light_shrinks":true,"hints":false,"lanterns":false},
        "me":{"role":"runner","jailed_at_s":300.5,"at_jail":false,"safe_until_s":530.4,"too_close":false,"rescues":2,
              "rescue":{"target":"\#(theo)","progress_s":4.5,"need_s":10,"must_leave":false}},
        "jail":{"lat":40.2338,"lng":-111.6585,"radius_m":15,"people":[
          {"user_id":"\#(theo)","name":"Theo","since_s":270,"arrived":true},
          {"user_id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e50","name":null,"since_s":505.2,"arrived":false}]},
        "counts":{"runners":5,"hunters":2,"jailed":2},"hint":null,"next_hint_s":null,"lantern":null,"next_lantern_s":null
        """#)
        #expect(r.rules == .init(onTag: "jail", lightShrinks: true, hints: false, lanterns: false))
        #expect(r.me?.jailedAtS == 300.5 && r.me?.safeUntilS == 530.4 && r.me?.rescues == 2)
        #expect(r.me?.rescue == .init(target: UUID(uuidString: theo), progressS: 4.5, needS: 10, mustLeave: false))
        #expect(r.jail?.people.count == 2 && r.jail?.arrived.map(\.displayName) == ["Theo"] && r.jail?.onTheWay.map(\.displayName) == ["Player"])
        #expect(r.counts?.jailed == 2)

        let j = try state(#""me":{"role":"jailed","started_as":"runner","at_jail":true,"rescue":null},"jail":{"lat":1,"lng":2}"#)
        #expect(j.me?.role == .jailed && j.me?.atJail == true && j.jail?.radiusM == 15 && j.jail?.people == [])
        #expect(try state(#""me":{"role":"hunter","too_close":true},"jail":{"lat":1,"lng":2,"radius_m":15,"people":[]}"#).me?.tooClose == true)
    }

    @Test func anOlderReplyWithoutTheNewKeysStillReads() throws {
        let s = try state(#""me":{"role":"runner","started_as":"runner","tags":0},"counts":{"runners":6,"hunters":4}"#)
        #expect(s.rules == nil && s.jail == nil && s.counts?.jailed == 0)
        #expect(s.me == .init(role: .runner, startedAs: .runner))
        // Half-filled ones too.
        let half = try state(#""rules":{},"me":{"role":"runner","rescue":{}},"counts":{},"jail":null"#)
        #expect(half.me?.rescue == .init(target: nil, progressS: 0, needS: 10, mustLeave: false))
        #expect(half.counts == .init(runners: 0, hunters: 0))
        // The settings answer for whatever the server left out.
        var c = GameConfig(mode: .curfew); c.onTag = "jail"; c.lanterns = true
        #expect(CurfewSetup(c, half.rules) == CurfewSetup(c))
        #expect(CurfewSetup(c).jail && CurfewSetup(c).hints && CurfewSetup(c).lanterns && CurfewSetup(c).shrinks)
        #expect(!CurfewSetup(c, .init(onTag: "join", lightShrinks: false, hints: false, lanterns: false)).jail)
    }

    @Test func readsJailResultsAndOldOnes() throws {
        let s = ModeStore()
        let id = "8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f"
        try s.applyResults(Data(#"""
        {"mode":"curfew","on_tag":"jail","me":{"role":"runner","rescues":2,"times_jailed":1},
         "runners":[{"user_id":"\#(id)","name":"Maya","place":1,"lasted_s":1100,"survived":true,"shared":false,"rescues":2}],
         "most_rescues":{"name":"Maya","rescues":2}}
        """#.utf8))
        let r = try #require(s.curfewResults)
        #expect(r.hasJail && r.me?.timesJailed == 1 && r.me?.rescues == 2 && r.mostRescues?.rescues == 2 && r.rescuers.count == 1)
        try s.applyResults(Data(#"{"mode":"curfew","runners":[{"user_id":"\#(id)","name":"Maya","place":1,"lasted_s":1100,"survived":true,"shared":false}]}"#.utf8))
        let old = try #require(s.curfewResults)
        #expect(!old.hasJail && old.mostRescues == nil && old.rescuers.isEmpty && old.runners.count == 1)
    }

    @Test func theLightKeepsMovingBetweenUpdatesAndStopsWhilePaused() throws {
        let s = ModeStore()
        try s.apply(Data("{\(common)}".utf8), at: t0)
        let a = light.circle(at: s.elapsed(at: t0)), b = light.circle(at: s.elapsed(at: t0.addingTimeInterval(1)))
        #expect(abs((a.radiusM - b.radiusM) - 0.125) < 0.001)
        try s.apply(Data("{\(common.replacingOccurrences(of: "\"live\"", with: "\"paused\""))}".utf8), at: t0)
        #expect(light.circle(at: s.elapsed(at: t0.addingTimeInterval(300))) == a)
    }
}

// MARK: - Where the light is

struct CurfewLightTests {
    @Test func holdsClosesThenStops() {
        for el in [-60.0, 0, 299] { #expect(light.circle(at: el) == start) }
        let half = light.circle(at: 660)
        #expect(abs(half.radiusM - 175) < 0.001)
        #expect(abs(Geo.distance(half.coordinate, start.coordinate) - 24.5) < 0.2)
        for el in [1020.0, 1100, 1200] { #expect(light.circle(at: el) == light.end) }
        #expect(light.stage(at: 299) == .full && light.stage(at: 300) == .closing && light.stage(at: 1020) == .still)
    }

    @Test func neverJumpsAndNeverLeavesTheArea() {
        var last = light.circle(at: 0)
        for el in stride(from: 0.0, through: 1200, by: 0.5) {
            let c = light.circle(at: el)
            #expect(Geo.distance(c.coordinate, start.coordinate) + c.radiusM <= start.radiusM + 0.5)
            #expect(last.radiusM - c.radiusM < 0.1 && Geo.distance(last.coordinate, c.coordinate) < 0.1)
            last = c
        }
    }

    @Test func aLightThatDoesntCloseIsSafe() {
        let l = CurfewLight(start: start, end: start, holdS: 300, shrinkS: 0)
        #expect(l.circle(at: 299) == start && l.circle(at: 301) == start && l.progress(at: 300) == 1)
    }

    @Test func roughGPSGetsSlackAtTheEdge() {
        let near = start.point(90, meters: 228), far = start.point(90, meters: 236)
        #expect(abs(start.beyondEdge(near) - 8) < 0.5)
        #expect(start.isOutside(near, accuracy: 5))
        #expect(!start.isOutside(near, accuracy: 12))
        // Never more than 15 m of it.
        #expect(start.isOutside(far, accuracy: 35))
    }

    @Test func theWayBackEndsAtTheEdge() {
        let back = CurfewMap.wayBack(from: start.point(200, meters: 400), to: start)
        #expect(abs(start.beyondEdge(back)) < 0.5)
        #expect(Geo.distance(back, start.point(200, meters: 220)) < 1)
    }

    @Test func aTallCardMakesTheMapZoomOut() {
        let whole = CurfewMap.rect(start, including: []), tight = CurfewMap.rect(start, including: [], room: 0.8)
        #expect(abs(tight.width / whole.width - 1.25) < 0.01 && abs(tight.midX - whole.midX) < 1 && abs(tight.midY - whole.midY) < 1)
        // Plenty of room changes nothing, and no room at all still shows a map.
        #expect(abs(CurfewMap.rect(start, including: [], room: 1.3).width - whole.width) < 0.01)
        #expect(CurfewMap.rect(start, including: [], room: 0.1).width < whole.width * 2.01)
    }

    @Test func theOutlineSitsOnTheEdge() {
        let pts = start.outline()
        #expect(pts.count == 120)
        #expect(pts.allSatisfy { abs(start.beyondEdge($0)) < 0.5 })
    }
}

// MARK: - Outside the light

struct CurfewStandingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func fix(_ meters: Double, accuracy: Double = 5, age: Double = 1) -> LocationSample {
        let c = start.point(90, meters: meters)
        return LocationSample(latitude: c.latitude, longitude: c.longitude, accuracy: accuracy, recordedAt: now.addingTimeInterval(-age))
    }
    private func standing(_ me: CurfewState.Me, _ f: LocationSample?, since: Double = 0) -> CurfewStanding {
        CurfewStanding(me: me, circle: start, fix: f, sinceUpdate: since, now: now)
    }

    @Test func yourPhoneWarnsYouBeforeTheServerDoes() {
        let s = standing(.init(role: .runner), fix(250))
        #expect(s.outside && !s.exposed && s.graceS == 60)
        #expect(abs((s.backM ?? 0) - 30) < 0.5)
    }

    @Test func theMinuteCountsDownBetweenUpdates() {
        let me = CurfewState.Me(role: .runner, outside: true, outsideS: 20)
        #expect(standing(me, fix(250), since: 2).graceS == 38)
        #expect(standing(me, fix(250), since: 90).graceS == 0)
    }

    @Test func exposedOnlyWhileStillOutside() {
        let me = CurfewState.Me(role: .runner, outside: true, outsideS: 70, exposed: true)
        #expect(standing(me, fix(250)).exposed)
        #expect(!standing(me, fix(100)).outside && !standing(me, fix(100)).exposed)
    }

    @Test func badOrOldGPSLeavesItToTheServer() {
        let me = CurfewState.Me(role: .runner, outside: true, outsideS: 5)
        for f in [nil, fix(100, accuracy: 60), fix(100, age: 61), fix(100, accuracy: -1)] {
            #expect(standing(me, f).outside)
            #expect(standing(me, f).backM == nil)
        }
    }
}

// MARK: - What the card says

struct CurfewPanelTests {
    private static let extras: GameConfig = { var c = GameConfig(mode: .curfew); c.lanterns = true; return c }()
    private func input(_ role: PlayerRole, _ el: Double, _ change: (inout CurfewPanel.Input) -> Void = { _ in }) -> CurfewPanel {
        var i = CurfewPanel.Input(state: CurfewState(me: .init(role: role), light: light), config: Self.extras, el: el, durationS: 1200)
        change(&i)
        return .make(i)
    }
    private let lantern: CurfewState.Lantern = {
        let c = start.point(70, meters: 70)
        return .init(n: 1, lat: c.latitude, lng: c.longitude, radiusM: 15, dwellS: 10, spotsLeft: 2, litAtS: 240, endsAtS: 420)
    }()

    @Test func beforePlayEachSideKnowsWhatToDo() {
        #expect(input(.runner, -30).title == "Get away from the start")
        #expect(input(.runner, -30).text.contains("5 minutes after the hunters go"))
        #expect(input(.hunter, -30).title == "Wait at the start")
        #expect(input(.runner, -5) { $0.config.headStart = false }.title == "Hunters start when you do")
    }

    @Test func theLightHasThreeStages() {
        #expect(input(.runner, 200).note == "The light shrinks in 1:40")
        #expect(input(.runner, 500).title == "Move toward the dashed circle")
        #expect(input(.runner, 500) { $0.me = light.end.coordinate }.title == "You're inside the last circle")
        #expect(input(.runner, 1100).note == "The light has stopped shrinking")
        #expect(input(.runner, 1200).note == "Time's up")
    }

    @Test func beingOutsideComesFirst() {
        let out = CurfewStanding(outside: true, backM: 36, exposed: false, graceS: 38)
        let p = input(.runner, 300) { $0.standing = out; $0.state.lantern = lantern; $0.state.me?.unseenUntilS = 900 }
        #expect(p.tone == .danger && p.aside == "0:38 left" && p.text.hasPrefix("The light is 120 ft away."))
        let seen = input(.runner, 300) { $0.standing = CurfewStanding(outside: true, backM: nil, exposed: true, graceS: 0) }
        #expect(seen.title == "Hunters can see you now")
    }

    @Test func theLantern() {
        let p = input(.runner, 300) { $0.state.lantern = lantern; $0.me = start.coordinate }
        #expect(p.title == "Reach it for 4 minutes unseen" && p.aside == "2 spots left" && p.note == "A lantern is lit for 2:00")
        #expect(p.text.contains("It's 180 ft away."))
        let waiting = input(.runner, 300) { $0.state.lantern = lantern; $0.state.me?.lanternProgressS = 4; $0.sinceUpdate = 2 }
        #expect(waiting.title == "Stay here for 4 seconds" && waiting.progress == 0.6)
        // It goes out on time even if no update says so.
        #expect(input(.runner, 420) { $0.state.lantern = lantern }.note == "The light is shrinking")
        #expect(input(.runner, 300) { $0.state.lantern = lantern; $0.state.me?.unseenUntilS = 540 }.aside == "4:00 left")
    }

    @Test func huntersReadTheHint() {
        let hint = CurfewState.Hint(lat: 40, lng: -111, radiusM: 45, atS: 480)
        let p = input(.hunter, 518) { $0.state.hint = hint; $0.state.nextHintS = 600 }
        #expect(p.note == "Hint from 0:38 ago" && p.aside == "Next hint in 1:22" && p.title == "Someone was in the gold circle")
        #expect(input(.hunter, 540) { $0.state.hint = hint }.title == "Search the light")
        // No hint is coming after the end.
        #expect(input(.hunter, 1190) { $0.state.nextHintS = 1200 }.aside == nil)
    }

    @Test func saysWhyHuntersCanSeeSomeone() {
        func person(_ name: String, stale: Bool = false, outside: Bool = true) -> CurfewState.Person {
            .init(userId: UUID(), name: name, lat: 0, lng: 0, group: "runner", stale: stale, outside: outside)
        }
        #expect(CurfewPanel.seenText([]) == nil)
        #expect(CurfewPanel.seenText([person("Theo")])?.hasPrefix("Theo has been outside") == true)
        #expect(CurfewPanel.seenText([person("Theo"), person("Ava")])?.hasPrefix("Theo and Ava have been") == true)
        #expect(CurfewPanel.seenText([person("Sam", stale: true, outside: false)]) == "Sam's phone went quiet. The gray dot is their last known spot.")
        #expect(input(.hunter, 500) { $0.state.people = [person("Theo")] }.title == "Theo is outside the light")
    }

    @Test func warnsWhenYourPhoneGoesQuiet() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CurfewPanel.silentText(last: nil, now: now, hunter: false) == nil)
        #expect(CurfewPanel.silentText(last: now.addingTimeInterval(-20), now: now, hunter: false) == nil)
        #expect(CurfewPanel.silentText(last: now.addingTimeInterval(-44), now: now, hunter: false)
                == "Your location hasn't sent for 0:44. At 1:30, hunters see your last spot.")
        #expect(CurfewPanel.silentText(last: now.addingTimeInterval(-95), now: now, hunter: false)?.contains("can see your last spot") == true)
        #expect(CurfewPanel.silentText(last: now.addingTimeInterval(-95), now: now, hunter: true)?.contains("last spot") == false)
    }

    @Test func warnsWhenYourPhoneNeverSentAnything() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Just opened the app: give it time to send.
        #expect(CurfewPanel.silentText(last: nil, since: now.addingTimeInterval(-10), now: now, hunter: false) == nil)
        #expect(CurfewPanel.silentText(last: nil, since: now.addingTimeInterval(-40), now: now, hunter: false)
                == "Your location hasn't sent yet. Check your signal. Hunters are told when a runner's phone is quiet.")
        #expect(CurfewPanel.silentText(last: nil, since: now.addingTimeInterval(-40), now: now, hunter: true)
                == "Your location hasn't sent yet. Check your signal.")
    }

    @Test func huntersHearAboutRunnersWithoutALocation() {
        let sam = CurfewName(userId: UUID(), name: "Sam"), ava = CurfewName(userId: UUID(), name: "Ava")
        #expect(input(.hunter, 500) { $0.state.noLocation = [sam] }.text == "Sam hasn't sent a location, so there's no dot for them.")
        #expect(input(.hunter, 500) { $0.state.noLocation = [sam, ava] }.text == "Sam and Ava haven't sent a location, so there's no dot for them.")
    }

    @Test func aPlayingOrganizerOnlyKnowsTheHuntersTheirScreenShows() {
        let me = UUID(), hunter = UUID(), runner = UUID()
        func person(_ id: UUID, _ group: String) -> CurfewState.Person { .init(userId: id, name: nil, lat: 0, lng: 0, group: group) }
        let asRunner = CurfewState(me: .init(role: .runner), taggers: [CurfewName(userId: hunter, name: nil)], people: [person(me, "me")])
        #expect(asRunner.knownHunters(me: me) == [hunter])
        let asHunter = CurfewState(me: .init(role: .hunter), people: [person(me, "me"), person(hunter, "hunter"), person(runner, "runner")])
        #expect(asHunter.knownHunters(me: me) == [me, hunter])
    }

    @Test func theTimerNamesYourSide() {
        let c = GameConfig(mode: .curfew)
        #expect(PhaseCopy.curfew(role: .runner, config: c).headStartTitle == "Run! Hunters released in")
        #expect(PhaseCopy.curfew(role: .hunter, config: c).headStartTitle == "You're released in")
        #expect(PhaseCopy.curfew(role: .pending, config: c).pill == "Curfew")
    }
}

// MARK: - Settings and the jail

struct CurfewJailTests {
    private let jail = CurfewState.Jail(lat: start.lat, lng: start.lng)
    private func inmate(_ name: String, _ since: Double, arrived: Bool = true) -> CurfewState.Inmate {
        .init(userId: UUID(), name: name, sinceS: since, arrived: arrived)
    }
    private func input(_ role: PlayerRole, _ el: Double, onTag: String = "jail", _ people: [CurfewState.Inmate] = [],
                       _ change: (inout CurfewPanel.Input) -> Void = { _ in }) -> CurfewPanel.Input {
        var c = GameConfig(mode: .curfew)
        c.onTag = onTag
        var j = jail
        j.people = people
        var i = CurfewPanel.Input(state: CurfewState(me: .init(role: role), light: light, counts: .init(runners: 5, hunters: 2, jailed: people.count),
                                                     jail: onTag == "jail" ? j : nil), config: c, el: el, durationS: 1200)
        change(&i)
        return i
    }

    // MARK: Rescue

    @Test func theRescueCountsOnButOnlyTheServerFinishesIt() {
        let r = CurfewState.Rescue(progressS: 4)
        #expect(r.progress(sinceUpdate: 0) == 4 && r.progress(sinceUpdate: 2.5) == 6.5)
        // A lost signal doesn't pretend you're done.
        #expect(r.progress(sinceUpdate: 60) == 8 && r.progress(sinceUpdate: -5) == 4)
        #expect(CurfewState.Rescue(progressS: 9).progress(sinceUpdate: 3) == 10)
    }

    @Test func picksOnePersonToFree() {
        let theo = inmate("Theo", 270), ava = inmate("Ava", 365), sam = inmate("Sam", 505, arrived: false)
        let p = CurfewPanel.make(input(.runner, 520, [sam, ava, theo]) { $0.state.me?.rescue = .init(progressS: 4); $0.sinceUpdate = 2 })
        #expect(p.title == "Pick one person to free" && p.note == "Breaking someone out" && p.aside == "6 of 10 seconds" && p.progress == 0.6)
        #expect(p.picks.map(\.name) == ["Theo", "Ava", "Sam"] && p.picks.map(\.detail) == ["for 4:10", "for 2:35", "On the way"])
        #expect(p.picks.map(\.selected) == [true, false, false] && p.picks.map(\.ready) == [true, true, false])
        #expect(p.text == "Theo gets 20 seconds to run before they can be tagged. Come back for the others.")

        let picked = CurfewPanel.make(input(.runner, 520, [theo, ava]) { $0.state.me?.rescue = .init(target: ava.userId) })
        #expect(picked.picks.first { $0.selected }?.name == "Ava" && picked.text.hasPrefix("Ava gets"))
        // Your tap shows before the server agrees.
        #expect(CurfewPanel.make(input(.runner, 520, [theo, ava]) { $0.state.me?.rescue = .init(target: ava.userId); $0.picked = theo.userId })
            .picks.first { $0.selected }?.name == "Theo")
        // A pick who was freed by someone else falls back to whoever has waited longest.
        let gone = CurfewPanel.make(input(.runner, 520, [theo, ava]) { $0.state.me?.rescue = .init(target: UUID()) })
        #expect(gone.picks[0].selected)
    }

    @Test func oneInJailNeedsNoPicking() {
        let p = CurfewPanel.make(input(.runner, 520, [inmate("Theo", 270)]) { $0.state.me?.rescue = .init(progressS: 2) })
        #expect(p.title == "Stay here to free Theo" && p.picks.isEmpty && !p.text.contains("others"))
    }

    @Test func waitsForSomeoneToArrive() {
        let p = CurfewPanel.make(input(.runner, 520, [inmate("Sam", 505, arrived: false)]) { $0.state.me?.rescue = .init(progressS: 10) })
        #expect(p.title == "Nobody has reached the jail yet" && p.aside == "10 of 10 seconds" && p.rows.first?.value == "Sam")
    }

    @Test func afterOneYouStepOut() {
        let more = CurfewPanel.make(input(.runner, 520, [inmate("Ava", 365)]) { $0.state.me?.rescue = .init(mustLeave: true) })
        #expect(more.title == "Step out to free someone else" && more.progress == nil)
        #expect(CurfewPanel.make(input(.runner, 520) { $0.state.me?.rescue = .init(mustLeave: true) }).title == "The jail is empty")
    }

    @Test func yourOwnGPSStartsTheRescueOnScreen() {
        let theo = inmate("Theo", 270)
        let near = start.point(90, meters: 8), far = start.point(90, meters: 18)
        #expect(input(.runner, 520, [theo]) { $0.me = near; $0.goodFix = true }.rescue == .init())
        #expect(input(.runner, 520, [theo]) { $0.me = near }.rescue == nil)
        #expect(input(.runner, 520, [theo]) { $0.me = far; $0.goodFix = true }.rescue == nil)
        // Nobody to free, or not a runner.
        #expect(input(.runner, 520) { $0.me = near; $0.goodFix = true; $0.state.me?.rescue = .init(progressS: 3) }.rescue == nil)
        #expect(input(.hunter, 520, [theo]) { $0.me = near; $0.goodFix = true }.rescue == nil)
    }

    @Test func runnersSeeWhoIsInJailAndHowFar() {
        let p = CurfewPanel.make(input(.runner, 520, [inmate("Ava", 365), inmate("Theo", 270)]) { $0.me = start.point(90, meters: 115) })
        #expect(p.rows == [.init(label: "In jail", value: "Theo and Ava")])
        #expect(p.text == "Stay in the jail circle for 10 seconds to free one person. It's 330 ft away.")
        #expect(CurfewPanel.make(input(.runner, 520)).rows.isEmpty)
        #expect(CurfewPanel.counts(input(.runner, 520, [inmate("Ava", 365)]))! == ("5 runners free", "1 in jail"))
        #expect(CurfewPanel.counts(input(.hunter, 520, [inmate("Ava", 365)]))! == ("5 runners free · 1 in jail", "You tagged 0"))
        #expect(CurfewPanel.counts(input(.hunter, 520, onTag: "join"))! == ("5 runners left", "You tagged 0"))
        #expect(CurfewPanel.counts(input(.runner, -5))! == ("5 runners", "2 hunters"))
    }

    // MARK: Safe after a rescue

    @Test func safeTimeRunsOutByItself() {
        let me = CurfewState.Me(role: .runner, safeUntilS: 536)
        #expect(me.safeLeft(at: 520) == 16 && me.safeLeft(at: 535.5) == 0.5)
        #expect(me.safeLeft(at: 536) == nil && me.safeLeft(at: 600) == nil)
        #expect(CurfewState.Me(role: .runner).safeLeft(at: 0) == nil)
        let p = CurfewPanel.make(input(.runner, 520) { $0.state.me?.safeUntilS = 536 })
        #expect(p.title == "Run. You can't be tagged yet" && p.aside == "0:16 left" && p.tone == .good && p.progress == 0.8)
        #expect(CurfewPanel.make(input(.runner, 536) { $0.state.me?.safeUntilS = 536 }).note == "The light is shrinking")
    }

    @Test func freedAndStillInTheCircle() {
        func panel(_ progress: Double) -> CurfewPanel {
            CurfewPanel.make(input(.runner, 520, [inmate("Ava", 365)]) { $0.state.me?.safeUntilS = 536; $0.state.me?.rescue = .init(progressS: progress) })
        }
        #expect(panel(0).note == "You're free")
        // Staying put means they're freeing the next person.
        #expect(panel(5).title == "Stay here to free Ava" && panel(5).text.hasPrefix("You can't be tagged for 16 seconds."))
    }

    // MARK: In jail

    @Test func walksToTheJailThenWaits() {
        let me = UUID()
        let mine = CurfewState.Inmate(userId: me, name: "Jordan", sinceS: 505)
        let walk = CurfewPanel.make(input(.jailed, 520, [inmate("Ava", 365), mine]) { $0.myId = me; $0.me = start.point(270, meters: 100); $0.goodFix = true })
        #expect(walk.title == "Walk to the gold circle" && walk.aside == "330 ft away")
        #expect(walk.text == "It's 330 ft to the east. Nobody can free you until you get there.")
        #expect(walk.rows == [.init(label: "Also in jail", value: "Ava"), .init(label: "Still free", value: "5 runners")])
        let there = CurfewPanel.make(input(.jailed, 520, [inmate("Ava", 365), mine]) { $0.myId = me; $0.me = start.point(270, meters: 12); $0.goodFix = true })
        #expect(there.title == "You're in jail. Wait for a rescue" && there.rows.first?.label == "In jail with you")
        // Without a good location of its own, the phone goes by the server.
        #expect(CurfewPanel.make(input(.jailed, 520, [mine]) { $0.myId = me; $0.state.me?.atJail = true }).title == "You're in jail. Wait for a rescue")
        #expect(CurfewPanel.make(input(.jailed, 520, [mine]) { $0.myId = me }).title == "Walk to the gold circle")
        #expect(CurfewPanel.counts(input(.jailed, 520)) == nil)
        #expect(PhaseCopy.curfew(role: .jailed, config: GameConfig(mode: .curfew)).pill == "In jail")
    }

    @Test func aQuietPhoneInJailCantBeFreed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CurfewPanel.silentText(last: now.addingTimeInterval(-95), now: now, hunter: false, jailed: true)
                == "Your location hasn't sent for 1:35. Check your signal. You can't be freed until it sends.")
    }

    @Test func compassWords() {
        #expect([0, 44, 90, 200, 337, 350, 360].map(CurfewWords.compass) == ["north", "northeast", "east", "south", "northwest", "north", "north"])
    }

    @Test func onlyAFreshRescuePromisesSafeTime() {
        func change(_ a: PlayerRole, _ b: PlayerRole, safe: Double? = nil, jailed: Double? = 400) -> Moment? {
            Moment.change(from: a, to: b, me: .init(role: b, safeUntilS: safe), jailedAtS: jailed)
        }
        #expect(change(.runner, .hunter) == .caught && change(.runner, .jailed) == .jailed && change(.hunter, .runner) == .backIn)
        #expect(change(.jailed, .runner, safe: 470) == .freed)
        #expect(change(.jailed, .runner) == .out)
        // Safe time left over from an earlier rescue doesn't count.
        #expect(change(.jailed, .runner, safe: 320) == .out)
        #expect(change(.runner, .runner) == nil && change(.pending, .runner) == nil)
    }

    // MARK: Words for each setting

    @Test func theTagSheetSaysWhatHappens() {
        #expect(WhoTaggedSheet.effect(lastRunner: false, jail: false) == "They get the tag, and you become a hunter right away.")
        #expect(WhoTaggedSheet.effect(lastRunner: false, jail: true) == "They get the tag, and you walk to the jail. Another runner can break you out.")
        #expect(WhoTaggedSheet.effect(lastRunner: true, jail: true).contains("last free runner"))
        #expect(CurfewPanel.touchNote(jail: true).hasSuffix("then walk to the jail.") && !CurfewPanel.touchNote(jail: false).contains("jail"))
    }

    @Test func aStandardHunterGetsNoHints() {
        let theo = CurfewState.Person(userId: UUID(), name: "Theo", lat: 0, lng: 0, group: "runner", outside: true)
        let p = CurfewPanel.make(input(.hunter, 520, onTag: "join") { $0.state.people = [theo] })
        #expect(p.title == "No hints. Go find them" && p.aside == "1 seen live")
        #expect(p.text == "You only see a runner on the map if they stay outside the light too long. Right now that's Theo.")
        #expect(CurfewPanel.make(input(.hunter, 520, onTag: "join")).text.hasSuffix("too long."))
        #expect(CurfewPanel.make(input(.hunter, -30, onTag: "join")).text.hasPrefix("There are no hints"))
    }

    /// Nothing on the card may mention a part of the game that's off.
    @Test func neverMentionsWhatIsOff() {
        for (jail, shrinks, extras) in CurfewWalkthroughTests.combinations {
            let c = CurfewWalkthroughTests.config(jail, shrinks, extras)
            for role in [PlayerRole.runner, .hunter] {
                for el in [-30.0, 100, 500, 1100, 1200] {
                    for out in [false, true] {
                        var s = CurfewState(me: .init(role: role), light: shrinks ? light : CurfewLight(start: start, end: start, holdS: 300, shrinkS: 720),
                                            counts: .init(runners: 5, hunters: 2))
                        if jail { s.jail = self.jail }
                        let i = CurfewPanel.Input(state: s, config: c, el: el, durationS: 1200,
                                                  standing: CurfewStanding(outside: out, backM: 30, exposed: false, graceS: 40))
                        let p = CurfewPanel.make(i), n = CurfewPanel.counts(i)
                        CurfewWalkthroughTests.check([p.note, p.aside ?? "", p.title, p.text, n?.left ?? "", n?.right ?? "",
                                                      CurfewPanel.touchNote(jail: jail), WhoTaggedSheet.effect(lastRunner: out, jail: jail)].joined(separator: " "),
                                                     jail: jail, shrinks: shrinks, hints: extras != .none, lanterns: extras == .lanterns, blind: true)
                    }
                }
            }
        }
    }
}

// MARK: - Words and results

struct CurfewResultsTests {
    private let me = UUID()
    private func results(_ lasted: Double, survived: Bool, place: Int, others: [String] = []) -> CurfewResults {
        CurfewResults(survivors: (survived ? [CurfewName(userId: me, name: "Jordan")] : []) + others.map { CurfewName(userId: UUID(), name: $0) },
                      runners: [.init(userId: me, name: "Jordan", place: place, lastedS: lasted, survived: survived, shared: false)]
                        + others.map { .init(userId: UUID(), name: $0, place: 1, lastedS: 1200, survived: true, shared: true) },
                      hunters: survived ? [] : [.init(userId: me, name: "Jordan", tags: 2, started: false)])
    }

    @Test func clocks() {
        #expect(CurfewWords.lasted(860.9) == "14:20")
        #expect(CurfewWords.lasted(-3) == "0:00")
        #expect(CurfewWords.span(240) == "4 minutes" && CurfewWords.span(60) == "1 minute")
        #expect(CurfewWords.span(10) == "10 seconds" && CurfewWords.span(1) == "1 second" && CurfewWords.span(216) == "3:36")
        #expect(CurfewWords.names(["Maya"]) == "Maya")
        #expect(CurfewWords.names(["Maya", "Leo", "Priya"]) == "Maya, Leo and Priya")
        #expect(CurfewWords.names(["A", "B", "C", "D", "E"]) == "A, B and 3 others")
    }

    @Test func theHeadlineIsAboutYou() {
        let caught = CurfewHeadline(results(860, survived: false, place: 4, others: ["Maya", "Leo", "Ava"]), myId: me, stopped: false, endReason: nil)
        #expect(caught.big == "14:20" && caught.kicker == "Curfew over · you were caught")
        #expect(caught.detail == "That's how long you lasted. 4th of 4 runners. Then you tagged 2.")
        let won = CurfewHeadline(results(1200, survived: true, place: 1, others: ["Maya"]), myId: me, stopped: false, endReason: nil)
        #expect(won.big == "You made it" && won.detail == "Free until the end, sharing 1st with Maya.")
        let alone = CurfewHeadline(results(1200, survived: true, place: 1), myId: me, stopped: false, endReason: nil)
        #expect(alone.detail == "The only runner never caught. 1st of 1.")
        #expect(CurfewHeadline(results(600, survived: true, place: 1), myId: me, stopped: true, endReason: nil).big == "Still free")
        let hunter = CurfewResults(hunters: [.init(userId: me, name: nil, tags: 1, started: true)])
        #expect(CurfewHeadline(hunter, myId: me, stopped: false, endReason: nil).big == "1 tag")
        #expect(CurfewHeadline(nil, myId: me, stopped: false, endReason: "3 runners made it").detail == "3 runners made it")
    }

    @Test func theHeadlineWithAJail() {
        var free = results(900, survived: true, place: 1)
        free.onTag = "jail"
        #expect(CurfewHeadline(free, myId: me, stopped: false, endReason: nil).detail == "The only runner free at the end. 1st of 1.")
        var caught = results(860, survived: false, place: 4, others: ["Maya", "Leo", "Ava"])
        caught.onTag = "jail"; caught.hunters = []; caught.me = .init(rescues: 2, timesJailed: 1)
        let h = CurfewHeadline(caught, myId: me, stopped: false, endReason: nil)
        #expect(h.kicker == "Curfew over · you were in jail" && h.big == "14:20")
        #expect(h.detail == "That's how long you stayed free. 4th of 4 runners.")
    }

    @MainActor @Test func sharingNeverNamesAnyoneElse() {
        let r = results(860, survived: false, place: 4, others: ["Maya"])
        #expect(CurfewResultsView.shareText(r, myId: me, title: "Friday") == "I lasted 14:20 in Curfew at Friday on Game Nite.")
        #expect(CurfewResultsView.shareText(r, myId: UUID(), title: "Friday") == nil)
        var jail = r
        jail.onTag = "jail"
        #expect(CurfewResultsView.shareText(jail, myId: me, title: "Friday") == "I stayed free for 14:20 in Curfew at Friday on Game Nite.")
    }
}

// MARK: - Walkthrough

struct CurfewWalkthroughTests {
    enum Extras: CaseIterable { case none, hints, lanterns }

    static let combinations: [(jail: Bool, shrinks: Bool, extras: Extras)] =
        [false, true].flatMap { j in [false, true].flatMap { s in Extras.allCases.map { (j, s, $0) } } }

    static func config(_ jail: Bool, _ shrinks: Bool, _ extras: Extras) -> GameConfig {
        var c = GameConfig(mode: .curfew)
        c.onTag = jail ? "jail" : "join"
        c.lightShrinks = shrinks
        c.hints = extras != .none
        c.lanterns = extras == .lanterns
        return c
    }

    /// `blind` allows "no hints", which hunters are told on purpose.
    static func check(_ text: String, jail: Bool, shrinks: Bool, hints: Bool, lanterns: Bool, blind: Bool = false) {
        var t = text.lowercased().replacingOccurrences(of: "light touch", with: "")
        if blind { t = t.replacingOccurrences(of: "no hints", with: "") }
        if !jail { #expect(!t.contains("jail"), "\(text)") }
        if !hints { #expect(!t.contains("hint"), "\(text)") }
        if !lanterns { #expect(!t.contains("lantern") && !t.contains("unseen"), "\(text)") }
        if !shrinks {
            for word in ["shrink", "smaller", "dashed", "last circle", "the light"] { #expect(!t.contains(word), "\(text)") }
        }
    }

    @Test func everyCombinationOnlyExplainsWhatIsOn() {
        for (jail, shrinks, extras) in Self.combinations {
            let c = Self.config(jail, shrinks, extras)
            let w = Walkthrough.curfew(c), text = w.beats.map { $0.title + " " + $0.text }.joined(separator: " ")
            Self.check(text, jail: jail, shrinks: shrinks, hints: extras != .none, lanterns: extras == .lanterns)
            #expect(w.beats.count == 4 + (jail ? 1 : 0) + (extras == .none ? 0 : extras == .hints ? 1 : 2))
            // And it does explain everything that is.
            #expect(text.contains(jail ? "Tagged? Go to jail" : "Tagged? Now you hunt"))
            #expect(text.contains("Break people out") == jail)
            #expect(text.contains(shrinks ? "gets smaller" : "Stay in the game area"))
            #expect(text.contains("Hunters get hints") == (extras != .none) && text.contains("Reach a lantern") == (extras == .lanterns))
        }
    }

    @Test func followsTheOrganizersNumbers() {
        var c = Self.config(false, true, .lanterns)
        let w = Walkthrough.curfew(c)
        #expect(w.gameName == "Curfew" && w.beats.count == 6)
        #expect(w.beats[0].title == "2 hunters, everyone else runs" && w.beats[0].text.contains("2 minutes"))
        #expect(w.beats[3].text.contains("4 minutes") && w.beats[3].text.contains("Only 2 people fit"))
        c.hunters = 1; c.headStart = false; c.lanternSpots = 1; c.hintEveryMin = 1; c.durationMin = 18
        let v = Walkthrough.curfew(c)
        #expect(v.beats[0].title == "One hunter, everyone else runs" && v.beats[0].text.contains("no head start"))
        #expect(v.beats[2].text.hasPrefix("Every minute,"))
        #expect(v.beats[3].text.contains("3:36") && v.beats[3].text.contains("Only 1 person fits"))
        #expect(v.beats[5].title == "Stay free for 18 minutes")
    }

    /// Reduce Motion shows each step 80% of the way through, so that frame has to tell the story.
    @Test func eachStepsStillPictureShowsItsPoint() {
        typealias Scene = CurfewWalkthroughScene
        for (jail, shrinks, extras) in Self.combinations {
            let steps = CurfewStep.steps(Self.config(jail, shrinks, extras))
            for (i, step) in steps.enumerated() {
                let t = Double(i) * 6 + 4.8
                func at(_ who: Scene.Who) -> CGPoint { Scene.position(who, at: t, steps: steps, jail: jail, shrinks: shrinks) }
                let r = Scene.radius(at: t, shrinks: shrinks)
                for who in Scene.Who.allCases where !(who == .leo && step == .area) { #expect(hypot(at(who).x, at(who).y) < r, "\(who) in \(step)") }
                #expect((hypot(at(.leo).x, at(.leo).y) > r) == (step == .area))
                // Rescuer and rescued stand in the jail while the hunters are clear of it.
                if step == .breakout {
                    #expect(hypot(at(.hunterA).x, at(.hunterA).y) > 0.25 && hypot(at(.hunterB).x, at(.hunterB).y) > 0.25)
                }
            }
        }
        #expect(28.8 > Scene.taggedAt && 34.8 > Scene.freedAt)
    }

    @Test func nobodyJumpsWhenAStepIsSkipped() {
        for (jail, shrinks, extras) in Self.combinations {
            let steps = CurfewStep.steps(Self.config(jail, shrinks, extras))
            for who in CurfewWalkthroughScene.Who.allCases {
                func at(_ t: Double) -> CGPoint { CurfewWalkthroughScene.position(who, at: t, steps: steps, jail: jail, shrinks: shrinks) }
                for t in stride(from: 0.0, to: Double(steps.count) * 6 - 0.05, by: 0.05) {
                    let a = at(t), b = at(t + 0.05)
                    #expect(hypot(a.x - b.x, a.y - b.y) < 0.08, "\(who) at \(t)")
                }
            }
        }
    }
}
