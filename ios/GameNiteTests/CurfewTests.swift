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
    private func input(_ role: PlayerRole, _ el: Double, _ change: (inout CurfewPanel.Input) -> Void = { _ in }) -> CurfewPanel {
        var i = CurfewPanel.Input(state: CurfewState(me: .init(role: role), light: light), config: GameConfig(mode: .curfew), el: el, durationS: 1200)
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

    @MainActor @Test func sharingNeverNamesAnyoneElse() {
        let r = results(860, survived: false, place: 4, others: ["Maya"])
        #expect(CurfewResultsView.shareText(r, myId: me, title: "Friday") == "I lasted 14:20 in Curfew at Friday on Game Nite.")
        #expect(CurfewResultsView.shareText(r, myId: UUID(), title: "Friday") == nil)
    }
}

// MARK: - Walkthrough

struct CurfewWalkthroughTests {
    @Test func followsTheOrganizersSettings() {
        var c = GameConfig(mode: .curfew)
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
        func outside(_ t: Double) -> Bool {
            let p = SardinesScene.position(CurfewWalkthroughScene.leo, at: t)
            return hypot(p.x, p.y) > CurfewWalkthroughScene.radius(at: t)
        }
        #expect(!outside(4.8) && outside(10.8) && !outside(16.8) && !outside(28.8) && !outside(34.8))
        #expect(28.8 > CurfewWalkthroughScene.taggedAt)
    }
}
