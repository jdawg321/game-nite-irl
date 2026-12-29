#if DEBUG
import CoreLocation
import Foundation

/// Sample data for screenshots: launch with -demoOrganizer and an argument starting with
/// -demoCurfew. No network.
///
/// Runner: HeadStart, Live, Closing, Still, Outside, Exposed, Lantern, LanternWait, Unseen, Silent, NotSent,
///   Offline, Tag (the sheet), Tagged (just switched sides)
/// Hunter: HunterWait, Hunter, HunterQuiet, HunterNoLocation, HunterLantern
/// Both: Loading, Paused, Results, ResultsWon, ResultsHunter, ResultsNobody, ResultsStopped,
///   ResultsBig, ResultsMissing, Walkthrough
@MainActor
enum CurfewDemo {
    static let title = "Friday Night Curfew"
    static let names = ["Theo", "Maya", "Leo", "Priya", "Ava", "Sam", "Lucas", "Nina", "Dev", "Eli", "Kai", "Zoe"]
    static let area = CurfewLight.Circle(lat: 40.2338, lng: -111.6585, radiusM: 220)

    static func load(app: AppState, args: [String]) {
        func has(_ s: String) -> Bool { args.contains("-demoCurfew" + s) }

        if has("Walkthrough") {
            app.showDemoGame(.curfew, title: title, status: .lobby)
            app.showWalkthrough = true
        }
        if has("Loading") { app.showDemoGame(.curfew, title: title, role: .runner); app.mode.common = nil }
        if has("Paused") { app.showDemoGame(.curfew, title: title, status: .paused, role: .runner) }

        // Runner
        if has("HeadStart") { runner(app, el: -84) }
        if has("Live") { runner(app, el: 140) }
        if has("Closing") { runner(app, el: 520) { $0.nextLanternS = 720 } }
        if has("Still") { runner(app, el: 1095, at: (10, 30)) { $0.nextLanternS = nil } }
        if has("Outside") { runner(app, el: 640, at: (290, 215)) { $0.me?.outside = true; $0.me?.outsideS = 22 } }
        if has("Exposed") { runner(app, el: 680, at: (290, 240)) { $0.me?.outside = true; $0.me?.outsideS = 64; $0.me?.exposed = true } }
        if has("Lantern") { runner(app, el: 520) { $0.lantern = lantern } }
        if has("LanternWait") { runner(app, el: 520, at: (71, 66)) { $0.lantern = lantern; $0.me?.lanternProgressS = 5 } }
        if has("Unseen") { runner(app, el: 560) { $0.me?.unseenUntilS = 752; $0.nextLanternS = 720 } }
        if has("NotSent") { runner(app, el: 520); app.live.lastReportAt = nil; app.live.trackingSince = .now.addingTimeInterval(-60) }
        if has("Silent") { runner(app, el: 520); app.live.lastReportAt = .now.addingTimeInterval(-44) }
        if has("Offline") { runner(app, el: 520); app.mode.offline = true }
        if has("Tag") || has("Tagged") { runner(app, el: 520) }
        if has("Tagged") { app.mode.curfew?.me = .init(role: .hunter, startedAs: .runner, taggedAtS: 519) }

        // Hunter
        if has("HunterWait") { hunter(app, el: -84) { $0.people.removeAll { $0.group == "runner" }; $0.hint = nil } }
        if has("Hunter") { hunter(app, el: 520) }
        if has("HunterQuiet") { hunter(app, el: 555) { $0.hint = nil; $0.people.removeAll { $0.group == "runner" } } }
        if has("HunterNoLocation") {
            hunter(app, el: 555) { $0.hint = nil; $0.people.removeAll { $0.group == "runner" }; $0.noLocation = [CurfewName(userId: UUID(), name: "Priya")] }
        }
        if has("HunterLantern") { hunter(app, el: 520) { $0.hint = nil; $0.people.removeAll { $0.group == "runner" }; $0.lantern = lantern } }

        // Results
        if has("Results") { results(app, .caught) }
        if has("ResultsWon") { results(app, .won) }
        if has("ResultsHunter") { results(app, .hunter) }
        if has("ResultsNobody") { results(app, .nobody) }
        if has("ResultsStopped") { results(app, .won, stopped: true) }
        if has("ResultsBig") { results(app, .caught, extra: 30) }
        if has("ResultsMissing") {
            app.showDemoGame(.curfew, title: title, status: .finished, elapsed: 1200, endReason: "3 runners made it")
        }
    }

    // MARK: A game in progress

    /// The light for a 20 minute game, drifting to the southeast.
    static var light: CurfewLight {
        let end = area.point(135, meters: 49)
        return CurfewLight(start: area, end: .init(lat: end.latitude, lng: end.longitude, radiusM: 130), holdS: 300, shrinkS: 720)
    }

    static var lantern: CurfewState.Lantern {
        let c = area.point(70, meters: 70)
        return .init(n: 2, lat: c.latitude, lng: c.longitude, radiusM: 15, dwellS: 10, spotsLeft: 2, litAtS: 480, endsAtS: 660)
    }

    static func person(_ name: String, _ group: String, _ degrees: Double, _ meters: Double, stale: Bool = false, outside: Bool = false) -> CurfewState.Person {
        let c = area.point(degrees, meters: meters)
        return .init(userId: UUID(), name: name, lat: c.latitude, lng: c.longitude, group: group, stale: stale, outside: outside,
                     recordedAt: .now.addingTimeInterval(stale ? -130 : -3))
    }

    static func runner(_ app: AppState, el: Double, at: (Double, Double) = (265, 100), _ change: (inout CurfewState) -> Void = { _ in }) {
        app.showDemoGame(.curfew, title: title, elapsed: el, role: .runner)
        var s = CurfewState(me: .init(role: .runner, startedAs: .runner), light: light, nextLanternS: el < 240 ? 240 : 480,
                            counts: .init(runners: 8, hunters: 4),
                            taggers: ["Lucas", "Nina", "Dev", "Eli"].map { CurfewName(userId: UUID(), name: $0) },
                            people: [person("Jordan", "me", at.0, at.1)])
        change(&s)
        app.mode.curfew = s
        app.live.lastReportAt = .now
    }

    static func hunter(_ app: AppState, el: Double, _ change: (inout CurfewState) -> Void = { _ in }) {
        app.showDemoGame(.curfew, title: title, elapsed: el, role: .hunter)
        let h = area.point(130, meters: 105)
        var s = CurfewState(me: .init(role: .hunter, startedAs: .hunter, tags: el < 0 ? 0 : 2), light: light, nextLanternS: 720,
                            counts: .init(runners: el < 0 ? 12 : 6, hunters: el < 0 ? 2 : 4),
                            hint: .init(lat: h.latitude, lng: h.longitude, radiusM: 45, atS: 482), nextHintS: 602,
                            people: [person("Jordan", "me", 285, 90), person("Nina", "hunter", 40, 150), person("Dev", "hunter", 215, 60),
                                     person("Theo", "runner", 305, 245, outside: true), person("Sam", "runner", 175, 150, stale: true)])
        change(&s)
        app.mode.curfew = s
        app.live.lastReportAt = .now
    }

    // MARK: A finished game

    enum Ending { case caught, won, hunter, nobody }

    static func results(_ app: AppState, _ ending: Ending, stopped: Bool = false, extra: Int = 0) {
        let free = ending == .nobody ? 0 : 3
        app.showDemoGame(.curfew, title: title, status: stopped ? .terminated : .finished, elapsed: stopped ? 900 : 1200,
                         endReason: free == 0 ? "Every runner was caught" : "3 runners made it")
        let me = app.myUserId ?? UUID()
        let myPlace = switch ending { case .caught, .nobody: 3; case .won: 0; case .hunter: -1 }
        let all = names.filter { $0 != "Lucas" && $0 != "Nina" } + (0..<extra).map { "Player \($0 + 1)" }
        let runners = all.enumerated().map { i, name in
            let made = i < free
            return CurfewResults.Runner(userId: i == myPlace ? me : UUID(), name: i == myPlace ? "Jordan" : name,
                                        place: made ? 1 : i + 1, lastedS: made ? (stopped ? 900 : 1200) : max(40, 1100 - Double(i - free + 1) * 79 * 14 / Double(all.count + 4)),
                                        survived: made, shared: made)
        }
        app.mode.curfewResults = CurfewResults(
            survivors: runners.filter(\.survived).map { CurfewName(userId: $0.userId, name: $0.name) },
            runners: runners,
            hunters: [.init(userId: UUID(), name: "Lucas", tags: 5, started: true),
                      .init(userId: ending == .hunter ? me : UUID(), name: ending == .hunter ? "Jordan" : "Nina", tags: 2, started: true)]
                + runners.filter { !$0.survived }.map { .init(userId: $0.userId, name: $0.name, tags: $0.userId == me ? 1 : 0, started: false) },
            mostTags: .init(name: "Lucas", tags: 5))
    }
}
#endif
