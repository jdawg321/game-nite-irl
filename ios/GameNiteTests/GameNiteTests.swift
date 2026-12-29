import CoreLocation
import Foundation
import Testing
@testable import GameNite

// MARK: - Join codes

@MainActor
struct JoinCodeTests {
    @Test("Codes are normalized however players type or scan them",
          arguments: [
            ("GN-7K4Q", "GN-7K4Q"),
            ("gn-7k4q", "GN-7K4Q"),
            ("  GN-7K4Q \n", "GN-7K4Q"),
            ("7k4q", "GN-7K4Q"),
            ("gamenite://join/GN-7K4Q", "GN-7K4Q"),
          ])
    func normalize(input: String, expected: String) {
        #expect(AppState.normalize(input) == expected)
    }
}

// MARK: - Rules

struct GameConfigTests {
    @Test func missingKeysFallBackToDefaults() throws {
        let json = #"{"hiders": 2, "method": "volunteer"}"#.data(using: .utf8)!
        let c = try JSONDecoder().decode(GameConfig.self, from: json)
        #expect(c.hiders == 2)
        #expect(c.method == "volunteer")
        #expect(c.durationMin == 20)
        #expect(c.threshold == 15)
        #expect(c.distRef == "origin")
        #expect(c.hiderRank == "separate")
    }

    @Test func wrongTypesDontBreakDecoding() throws {
        let json = #"{"hiders": "lots", "capacity": 30}"#.data(using: .utf8)!
        let c = try JSONDecoder().decode(GameConfig.self, from: json)
        #expect(c.hiders == 1)
        #expect(c.capacity == 30)
    }

    @Test func roundTripsThroughJSON() throws {
        var c = GameConfig()
        c.reveal = "periodic"
        c.revealEveryMin = 4
        c.seekersSeeSeekers = true
        let back = try JSONDecoder().decode(GameConfig.self, from: JSONEncoder().encode(c))
        #expect(back == c)
    }

    @Test func plainLanguageText() {
        var c = GameConfig()
        #expect(c.hiderMethodText == "chosen at random")
        c.reveal = "periodic"; c.revealEveryMin = 3
        #expect(c.revealText.contains("every 3 min"))
    }
}

// MARK: - Server rows

struct DecodingTests {
    private var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    @Test func decodesAGameRow() throws {
        let json = """
        {"id":"8b0b1f2e-6c55-4c8e-9d7e-1b1d2c3d4e5f","title":"Friday Night Sardines","kind":"scheduled",
         "starts_at":"2026-11-27T03:00:00Z","location_name":"Downtown Provo","join_code":"GN-7K4Q",
         "status":"LOBBY","config":{"minPlayers":6},"config_version":3,"start_lat":40.2338,"start_lng":-111.6585,
         "boundary_m":500,"seek_starts_at":null,"ends_at":null,"emergency":false}
        """.data(using: .utf8)!
        let g = try decoder.decode(Game.self, from: json)
        #expect(g.status == .lobby)
        #expect(g.status.isJoinable)
        #expect(g.config.minPlayers == 6)
        #expect(g.configVersion == 3)
        #expect(g.boundaryM == 500)
    }

    @Test func profileCompleteness() {
        var p = Profile(id: UUID(), displayName: "Jordan", ageOk: true, rulesAckAt: .now, replayConsent: false, isOrganizer: false)
        #expect(p.isComplete)
        p.ageOk = false
        #expect(!p.isComplete)
        p.isAdult = true // confirmed 18+ on an older build
        #expect(p.isComplete)
        p.ageOk = true; p.displayName = ""
        #expect(!p.isComplete)
    }

    @Test func auditReasonIsReadable() throws {
        let json = #"{"id":4,"action":"remove_player","detail":{"reason":"Left the area","user":"x"},"at":"2026-11-23T20:00:00Z"}"#
        let e = try decoder.decode(AuditEntry.self, from: json.data(using: .utf8)!)
        #expect(e.title == "Remove Player")
        #expect(e.reason == "Left the area")
    }

    @Test func clueBands() {
        #expect(Clue(mode: "proximity", band: "very_close").bandText.hasPrefix("Very close"))
        #expect(Clue(mode: "proximity", band: "far").bandText.hasPrefix("Far"))
        #expect(Clue(mode: "proximity", band: nil).bandText == "Waiting for your GPS")
    }

    @Test func resultPlaces() {
        let shared = ResultRow(userId: UUID(), displayName: "A", category: "unfinished", place: 4, shared: true, foundAt: nil, bestDistanceM: 31)
        let solo = ResultRow(userId: UUID(), displayName: "B", category: "found", place: 2, shared: false, foundAt: .now, bestDistanceM: nil)
        let hider = ResultRow(userId: UUID(), displayName: nil, category: "hider", place: nil, shared: false, foundAt: nil, bestDistanceM: nil)
        #expect(shared.placeText == "T-4")
        #expect(solo.placeText == "2")
        #expect(hider.placeText == "–")
        #expect(hider.name == "Player")
    }

    @Test(arguments: [(1, "1st"), (2, "2nd"), (3, "3rd"), (4, "4th"), (11, "11th"), (12, "12th"), (13, "13th"), (21, "21st"), (22, "22nd"), (101, "101st")])
    func ordinals(n: Int, expected: String) {
        #expect(Ordinal.string(n) == expected)
    }
}

// MARK: - Location

struct LocationTests {
    @Test func distanceMatchesKnownValue() {
        // Two points in downtown Provo, about one city block (~ 200 m) apart east–west.
        let a = CLLocationCoordinate2D(latitude: 40.2338, longitude: -111.6585)
        let b = CLLocationCoordinate2D(latitude: 40.2338, longitude: -111.6561)
        let d = Geo.distance(a, b)
        #expect(abs(d - 204) < 3)
        #expect(Geo.distance(a, a) == 0)
    }

    @Test func freshnessWindowIs90Seconds() {
        let now = Date()
        let fresh = LocationSample(latitude: 0, longitude: 0, accuracy: 5, recordedAt: now.addingTimeInterval(-60))
        let stale = LocationSample(latitude: 0, longitude: 0, accuracy: 5, recordedAt: now.addingTimeInterval(-120))
        #expect(fresh.isFresh(now: now))
        #expect(!stale.isFresh(now: now))
    }

    @Test(arguments: [(0.0, "0:00"), (9.2, "0:10"), (65, "1:05"), (600, "10:00"), (-5, "0:00")])
    func timerFormatting(seconds: Double, expected: String) {
        #expect(PhaseHeader.clock(seconds) == expected)
    }
}

// MARK: - GPS test stats

struct GPSTestLogTests {
    private func sample(_ secs: Double, acc: Double) -> LocationSample {
        LocationSample(latitude: 40.23, longitude: -111.65, accuracy: acc,
                       recordedAt: Date(timeIntervalSince1970: 1_800_000_000 + secs))
    }

    @Test func statsSummarizeTheWalk() {
        let log = GPSTestLog()
        log.begin()
        log.add(sample(0, acc: 5))
        log.add(sample(25, acc: 10))
        log.add(sample(50, acc: 40))
        log.add(sample(140, acc: 8))
        #expect(log.samples.count == 4)
        #expect(log.medianAccuracyText == "±33 ft")
        #expect(log.withinLimitText == "75%")
        #expect(log.maxGapText == "90 s")
        let lines = log.csv.split(separator: "\n")
        #expect(lines.first == "recorded_at,latitude,longitude,accuracy_m,gap_s,battery_pct")
        #expect(lines.count == 5)
    }

    @Test func emptyLogShowsDashes() {
        let log = GPSTestLog()
        #expect(log.medianAccuracyText == "–")
        #expect(log.maxGapText == "–")
        #expect(log.withinLimitText == "–")
    }
}

// MARK: - Countdown phases (from timestamps)

struct GamePhaseTests {
    private func game(status: GameStatus, started: Date?, seek: Date?, end: Date?) -> Game {
        Game(id: UUID(), title: "Test", kind: "instant", startsAt: nil, locationName: "", joinCode: "GN-TEST",
             status: status, config: GameConfig(), startedAt: started, seekStartsAt: seek, endsAt: end)
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func countdownThenHeadStartThenSeeking() {
        // Started at t0, seekers released at t0 + 10 s + 3 min, game ends 20 min later.
        let seek = t0.addingTimeInterval(190)
        let end = seek.addingTimeInterval(1200)
        let g = game(status: .preparing, started: t0, seek: seek, end: end)
        #expect(GamePhase.at(t0.addingTimeInterval(4), game: g) == .getReady(until: t0.addingTimeInterval(10)))
        #expect(GamePhase.at(t0.addingTimeInterval(60), game: g) == .headStart(until: seek, from: t0.addingTimeInterval(10)))
        #expect(GamePhase.at(seek.addingTimeInterval(1), game: g) == .seeking(until: end))
        #expect(GamePhase.at(end.addingTimeInterval(1), game: g) == .ending)
    }

    @Test func statusLabelDoesNotDelayTheCountdown() {
        // The bug from the field test: the phone still thinks the game is in the LOBBY,
        // but it has a start time. The countdown must run anyway.
        let seek = t0.addingTimeInterval(190)
        let g = game(status: .lobby, started: t0, seek: seek, end: seek.addingTimeInterval(1200))
        #expect(GamePhase.at(t0.addingTimeInterval(30), game: g).isBeforeSeeking)
    }

    @Test func pausedAndNotStarted() {
        #expect(GamePhase.at(t0, game: game(status: .paused, started: t0, seek: nil, end: nil)) == .paused)
        #expect(GamePhase.at(t0, game: game(status: .lobby, started: nil, seek: nil, end: nil)) == .notStarted)
    }

    @Test func progressBar() {
        let from = t0, until = t0.addingTimeInterval(100)
        let p = GamePhase.headStart(until: until, from: from)
        #expect(p.progress(at: t0) == 0)
        #expect(abs(p.progress(at: t0.addingTimeInterval(25)) - 0.25) < 0.001)
        #expect(p.progress(at: t0.addingTimeInterval(500)) == 1)
    }
}

// MARK: - "Here" rule

struct HereCheckTests {
    @Test(arguments: [
        (50.0, 5.0, true),     // well inside
        (100.0, 0.0, true),    // exactly at the limit
        (120.0, 25.0, true),   // GPS uncertainty allowance
        (140.0, 80.0, false),  // allowance capped at 30 m
        (300.0, 5.0, false),
    ])
    func rule(distance: Double, accuracy: Double, expected: Bool) {
        #expect(HereCheck.isHere(distance: distance, accuracy: accuracy) == expected)
    }

    @Test func describesDistance() {
        #expect(HereCheck.describe(250) == "820 ft")
        #expect(HereCheck.describe(1530) == "1.0 mi")
    }

    @Test func noStartPointMeansNoCheck() {
        let g = Game(id: UUID(), title: "Test", kind: "instant", startsAt: nil, locationName: "", joinCode: "GN-TEST",
                     status: .lobby, config: GameConfig())
        let fix = LocationSample(latitude: 40, longitude: -111, accuracy: 5, recordedAt: .now)
        #expect(HereCheck.distanceToStart(fix, g) == nil)
    }
}

// MARK: - Fonts

struct TypographyTests {
    @Test func bundledFontsLoad() {
        #expect(GNType.isAvailable(.display), "Sora should be bundled")
        #expect(GNType.isAvailable(.text), "Manrope should be bundled")
        #expect(GNType.uiFont(.display, size: 20, weight: .heavy).familyName == "Sora")
        #expect(GNType.uiFont(.text, size: 15, weight: .regular).familyName == "Manrope")
    }
}

// MARK: - Events page

struct EventsLogicTests {
    private func g(_ title: String, _ status: GameStatus, in hours: Double? = nil) -> Game {
        Game(id: UUID(), title: title, kind: "scheduled",
             startsAt: hours.map { Date(timeIntervalSince1970: 1_800_000_000 + $0 * 3600) },
             locationName: "", joinCode: "GN-TEST", status: status, config: GameConfig())
    }

    @Test func heroPrefersYourGameThenLiveThenSoonest() {
        let later = g("Later", .draft, in: 48)
        let soon = g("Soon", .draft, in: 5)
        let lobby = g("Lobby", .lobby, in: 1)
        let mine = g("Mine", .active, in: 0)
        #expect(EventsLogic.hero(games: [later, soon, lobby], current: mine)?.title == "Mine")
        #expect(EventsLogic.hero(games: [later, soon, lobby], current: nil)?.title == "Lobby")
        #expect(EventsLogic.hero(games: [later, soon], current: nil)?.title == "Soon")
        #expect(EventsLogic.hero(games: [], current: nil) == nil)
        // A finished game you were in doesn't stay featured.
        #expect(EventsLogic.hero(games: [soon], current: g("Done", .finished))?.title == "Soon")
    }

    @Test func othersExcludeHeroAndFinishedGames() {
        let a = g("A", .draft, in: 10), b = g("B", .draft, in: 2), done = g("Done", .terminated, in: 1)
        let others = EventsLogic.others(games: [a, b, done], hero: b)
        #expect(others.map(\.title) == ["A"])
    }

    @Test(arguments: [
        (100_000.0, "Starts in 1d 3h"),
        (8_100.0, "Starts in 2h 15m"),
        (750.0, "Starts in 12:30"),
        (0.0, "Starting soon"),
    ])
    func startsIn(seconds: Double, expected: String) {
        #expect(EventsLogic.startsIn(seconds) == expected)
    }
}

// MARK: - Direction pings

struct PingMathTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func arrowAndCircleShrinkTogetherOver15Seconds() {
        #expect(PingMath.scale(firedAt: t0, now: t0) == 1)
        #expect(abs(PingMath.scale(firedAt: t0, now: t0.addingTimeInterval(7.5)) - (1 + PingMath.minScale) / 2) < 0.0001)
        #expect(abs(PingMath.scale(firedAt: t0, now: t0.addingTimeInterval(15)) - PingMath.minScale) < 1e-9)
        #expect(abs(PingMath.scale(firedAt: t0, now: t0.addingTimeInterval(40)) - PingMath.minScale) < 1e-9)
    }

    @Test(arguments: [
        (90.0, 0.0, 90.0),     // phone points north, hider east → arrow right
        (90.0, 90.0, 0.0),     // phone already points east → arrow straight up
        (10.0, 350.0, 20.0),   // wraps around north
        (200.0, nil as Double?, 200.0), // no compass → relative to north
    ])
    func arrowTurnsWithThePhone(bearing: Double, heading: Double?, expected: Double) {
        #expect(abs(PingMath.rotation(bearing: bearing, heading: heading) - expected) < 0.0001)
    }

    @Test func compassWords() {
        #expect(PingOverlay.compassWord(0) == "north")
        #expect(PingOverlay.compassWord(44) == "northeast")
        #expect(PingOverlay.compassWord(181) == "south")
        #expect(PingOverlay.compassWord(350) == "north")
    }

    @Test func decodesServerPing() throws {
        let json = #"{"enabled":true,"fired_at":"2026-12-09T20:00:00Z","active_until":"2026-12-09T20:00:15Z","next_at":"2026-12-09T20:03:00Z","bearing":88.4}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let p = try d.decode(PingInfo.self, from: json.data(using: .utf8)!)
        #expect(p.enabled && p.bearing == 88.4 && p.nextAt != nil)
    }
}

struct DistTests {
    @Test func feetUnder1000ThenMiles() {
        #expect(Dist.text(4.6) == "15 ft")
        #expect(Dist.text(142.0) == "470 ft")
        #expect(Dist.text(400.0) == "0.2 mi")
        #expect(Dist.text(3000) == "1.9 mi")
    }
}

struct PushTests {
    @Test @MainActor func deviceTokenIsLowercaseHex() {
        #expect(Push.hex(Data([0x00, 0xAB, 0x0F, 0xFF])) == "00ab0fff")
    }

    @Test @MainActor func debugBuildsUseSandbox() {
        #expect(Push.environment == "sandbox")
    }
}

@MainActor
struct GameNotificationTests {
    @Test func pingsStaySilentWhileAppIsOpen() {
        #expect(Push.presentation(kind: "ping") == [])
        #expect(Push.presentation(kind: "five_min") == [.banner, .list, .sound])
        #expect(Push.presentation(kind: nil) == [.banner, .list, .sound])
    }

    @Test func settingsListMatchesServerKinds() {
        #expect(NotificationsView.rows.map(\.id) == ["lobby", "reminder", "released", "ping", "moment", "five_min", "game_over", "find_confirm", "incident"])
        #expect(NotificationsView.rows.filter(\.locked).map(\.id) == ["find_confirm", "incident"])
    }
}

// MARK: - Incident reports

@MainActor
struct IncidentTests {
    private let start = (lat: 40.2338, lng: -111.6585)

    private func game() -> Game {
        Game(id: UUID(), title: "T", kind: "instant", locationName: "", joinCode: "GN-AAAA", status: .active,
             config: GameConfig(), startLat: start.lat, startLng: start.lng)
    }

    private func incident(lat: Double?, lng: Double?, status: IncidentStatus = .open, at: Date = .now, game: UUID = UUID()) -> Incident {
        Incident(id: UUID(), gameId: game, reporterName: "Maya", kind: .hurt, status: status, lat: lat, lng: lng, createdAt: at)
    }

    @Test func kindsMatchTheServer() {
        #expect(IncidentKind.allCases.map(\.rawValue) == ["hurt", "uncomfortable", "unsafe", "lost", "other"])
    }

    @Test func whereTextSaysHowFarAndWhichWay() {
        #expect(incident(lat: start.lat, lng: -111.6573).whereText(game()) == "Maya · 330 ft east of the start")
        #expect(incident(lat: start.lat, lng: start.lng).whereText(game()) == "Maya · at the start point")
        #expect(incident(lat: nil, lng: nil).whereText(game()) == "Maya · location unknown")
    }

    @Test func unansweredReportsComeOldestFirst() {
        let store = SafetyStore(location: LocationService())
        let gid = UUID()
        let old = incident(lat: nil, lng: nil, at: .now.addingTimeInterval(-60), game: gid)
        let new = incident(lat: nil, lng: nil, game: gid)
        store.incidents = [new, incident(lat: nil, lng: nil, status: .responding, game: gid), old, incident(lat: nil, lng: nil, status: .handled, game: gid)]
        #expect(store.unanswered.map(\.id) == [old.id, new.id])
        #expect(store.active(in: gid).count == 3)
        #expect(store.active(in: UUID()).isEmpty)
    }

    @Test func decodesServerStatusAndAlertsAgainAfterAMinute() throws {
        let json = #"{"id":"8f14e45f-ceea-467f-a8d9-1c1b2d3e4f50","kind":"hurt","note":null,"status":"open","created_at":"2026-12-27T20:00:00Z","alerted_at":"2026-12-27T20:00:00Z","has_location":true,"organizer":"Lucas"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        var m = try d.decode(MyIncident.self, from: Data(json.utf8))
        #expect(!m.canAlertAgain(now: m.alertedAt.addingTimeInterval(59)))
        #expect(m.canAlertAgain(now: m.alertedAt.addingTimeInterval(60)))
        m.status = .responding
        #expect(!m.canAlertAgain(now: m.alertedAt.addingTimeInterval(600)))
    }

    @Test func slowSendsGiveUp() async {
        await #expect(throws: SafetyStore.TimedOut.self) {
            try await SafetyStore.withTimeout(0.05) { try await Task.sleep(for: .seconds(5)) }
        }
    }
}

// MARK: - Dates, directions, sharing

@MainActor
struct PolishTests {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }
    private func day(_ d: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: 2027, month: 1, day: d, hour: h))! }
    private func game(status: GameStatus = .draft, kind: String = "scheduled", starts: Date? = nil, lat: Double? = nil) -> Game {
        Game(id: UUID(), title: "Friday Sardines", kind: kind, startsAt: starts, locationName: "", joinCode: "GN-AAAA",
             status: status, config: GameConfig(), startLat: lat, startLng: lat == nil ? nil : -111.6585)
    }

    @Test func datesReadLikePeopleSayThem() {
        let now = day(4, 23)
        #expect(Game.when(day(4, 20), now: now, calendar: cal).hasPrefix("Today at "))
        #expect(Game.when(day(5, 1), now: now, calendar: cal).hasPrefix("Tomorrow at "))
        #expect(Game.when(day(8, 20), now: now, calendar: cal).hasPrefix("Friday at "))
        // A week out would repeat today's weekday, so it needs a date.
        #expect(Game.when(day(11, 20), now: now, calendar: cal).contains("11"))
        #expect(Game.when(day(3, 20), now: now, calendar: cal).contains("3"))
    }

    @Test func directionsNeedAStartPoint() {
        #expect(GettingThereButtons.directionsURL(game()) == nil)
        #expect(GettingThereButtons.directionsURL(game(lat: 40.2338))?.absoluteString == "https://maps.apple.com/?daddr=40.233800,-111.658500")
        #expect(GettingThereButtons.directionsURL(game(status: .finished, lat: 40.2338)) == nil)
    }

    @Test func onlyFutureScheduledGamesGoOnTheCalendar() {
        let now = day(4, 12)
        #expect(GettingThereButtons.canAddToCalendar(game(starts: day(5, 20)), now: now))
        #expect(!GettingThereButtons.canAddToCalendar(game(starts: day(3, 20)), now: now))
        #expect(!GettingThereButtons.canAddToCalendar(game(kind: "instant", starts: day(5, 20)), now: now))
    }

    @Test func warnsWhenLocationStopsSending() {
        #expect(!LiveGameStore.isStale(.now.addingTimeInterval(-60)))
        #expect(LiveGameStore.isStale(.now.addingTimeInterval(-120)))
    }

    @Test func sharedResultIsOnlyAboutYou() {
        let r = ResultRow(userId: UUID(), displayName: "Jordan", category: "found", place: 2, shared: true, foundAt: .now, bestDistanceM: 3)
        #expect(ResultsView.shareText(r, game: game()) == "I found the hiders and came tied for 2nd at Friday Sardines on Game Nite.")
    }

    @Test func droppedSignalIsNotAnError() {
        #expect(LiveGameStore.isConnectionProblem(URLError(.notConnectedToInternet)))
        #expect(LiveGameStore.isConnectionProblem(URLError(.timedOut)))
        #expect(!LiveGameStore.isConnectionProblem(CancellationError()))
    }
}

// MARK: - How to play

@MainActor
struct WalkthroughTests {
    @Test func stepsFollowTheOrganizersSettings() {
        var c = GameConfig()
        var b = Walkthrough.sardines(c).beats
        #expect(b.count == 4)
        #expect(b[0].title == "One person hides")
        #expect(b[0].text.contains("3 minutes"))
        #expect(b[1].text == "You have 20 minutes. Your phone tells you if you're getting warmer.")

        c.hiders = 2; c.headStart = false; c.reveal = "periodic"; c.revealEveryMin = 1; c.pingEnabled = true; c.pingEveryMin = 4
        b = Walkthrough.sardines(c).beats
        #expect(b[0].title == "2 people hide")
        #expect(!b[0].text.contains("waits"))
        #expect(b[1].text.contains("Every minute, the map shades"))
        #expect(b[1].text.contains("Every 4 minutes, an arrow"))
    }

    @Test func opensByItselfOnlyOnce() {
        let suite = "walkthrough-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let m = WalkthroughMemory(defaults: d), me = UUID()
        #expect(m.seen("Sardines", by: me) == nil)
        m.save(.watching, "Sardines", by: me)
        #expect(m.seen("Sardines", by: me) == nil)
        m.save(.skipped, "Sardines", by: me)
        #expect(m.seen("Sardines", by: me) == .skipped)
        m.save(.done, "Sardines", by: me)
        m.save(.skipped, "Sardines", by: me)
        #expect(m.seen("Sardines", by: me) == .done)
        #expect(m.seen("Heist", by: me) == nil)
        #expect(m.seen("Sardines", by: UUID()) == nil)
    }

    @Test func startingTheGameClosesIt() {
        let app = AppState()
        var g = Game(id: UUID(), title: "T", kind: "scheduled", startsAt: nil, locationName: "", joinCode: "GN-AAAA",
                     status: .lobby, config: GameConfig())
        app.current = g
        app.showWalkthrough = true
        #expect(app.walkthroughVisible)
        g.status = .preparing
        app.current = g
        #expect(!app.walkthroughVisible)
    }

    @Test func countsOnlyPlayersWhoAreHere() {
        func p(_ ready: Bool, _ r: RulesState?, _ s: PlayerStatus = .joined) -> Player {
            Player(gameId: UUID(), userId: UUID(), status: s, ready: ready, volunteer: false, rules: r, joinedAt: .now)
        }
        let c = RulesCount([p(true, .done), p(true, .watching), p(true, nil), p(false, .done), p(true, .done, .removed)])
        #expect(c.here == 3 && c.done == 1 && c.watching == 1 && c.other == 1)
    }

    @Test func everyoneEndsUpAtTheHidingSpot() {
        for path in SardinesScene.seekers + [SardinesScene.hider] {
            let p = SardinesScene.position(path, at: 24)
            #expect(hypot(p.x - SardinesScene.spot.x, p.y - SardinesScene.spot.y) < 0.08)
        }
        #expect(SardinesScene.position(SardinesScene.hider, at: 0) == SardinesScene.start)
    }
}
