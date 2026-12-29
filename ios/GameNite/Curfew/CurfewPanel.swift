import CoreLocation
import Foundation

/// The words on the card at the bottom of the live screen. Worked out from the state and
/// the clock alone, so every moment of the game can be tested without a screen.
struct CurfewPanel: Equatable {
    enum Tone: Equatable { case normal, hint, danger, good }

    /// Small line at the top left, and on the right.
    var note: String
    var aside: String?
    var tone: Tone = .normal
    var icon: String
    var title: String
    var text: String
    /// 0…1, when something is filling up.
    var progress: Double?

    struct Input {
        var state: CurfewState
        var config: GameConfig
        /// Seconds of play. Negative before play begins.
        var el: Double
        var durationS: Double
        var standing: CurfewStanding = .inside
        /// Where you are, if known.
        var me: CLLocationCoordinate2D?
        /// Seconds since the server answered.
        var sinceUpdate: Double = 0
    }

    static func make(_ i: Input) -> CurfewPanel {
        let hunter = i.state.me?.role == .hunter
        if i.el < 0 { return hunter ? hunterWaiting(i) : runnerStarting(i) }
        if i.el >= i.durationS {
            return CurfewPanel(note: "Time's up", icon: "flag.checkered", title: "Head back to the start",
                               text: "The results are on their way.")
        }
        return hunter ? hunting(i) : running(i)
    }

    // MARK: Before play

    private static func runnerStarting(_ i: Input) -> CurfewPanel {
        let hold = i.state.light?.holdS ?? i.durationS * CurfewRules.lightHoldShare
        return CurfewPanel(note: i.config.headStart ? "Hunters are waiting" : "Get ready", icon: "figure.run",
                           title: i.config.headStart ? "Get away from the start" : "Hunters start when you do",
                           text: "Stay inside the light. It starts shrinking \(CurfewWords.span(hold)) after the hunters go.")
    }

    private static func hunterWaiting(_ i: Input) -> CurfewPanel {
        let every = i.config.hintEveryMin
        return CurfewPanel(note: i.config.headStart ? "Runners are getting away" : "Get ready", icon: "hand.raised.fill",
                           title: "Wait at the start",
                           text: "Once you're released, you get a hint every \(Walkthrough.minutes(every)). Tag with a light touch.")
    }

    // MARK: Runner

    private static func running(_ i: Input) -> CurfewPanel {
        let me = i.state.me
        if i.standing.outside {
            let back = i.standing.backM.flatMap { $0 >= 3 ? "The light is \(Dist.text($0)) away. " : nil } ?? ""
            if i.standing.exposed {
                return CurfewPanel(note: "Outside the light", aside: "Seen live", tone: .danger, icon: "eye.fill",
                                   title: "Hunters can see you now",
                                   text: "\(back)Get back in the light and you drop off their map.")
            }
            return CurfewPanel(note: "Outside the light",
                               aside: i.standing.graceS > 0 ? "\(PhaseHeader.clock(i.standing.graceS)) left" : nil,
                               tone: .danger, icon: "exclamationmark.triangle.fill",
                               title: "Get back in the light",
                               text: "\(back)After a minute outside, hunters see you live.",
                               progress: 1 - i.standing.graceS / CurfewRules.outsideLimitS)
        }
        if let until = me?.unseenUntilS, until > i.el {
            return CurfewPanel(note: "Lantern reached", aside: "\(PhaseHeader.clock(until - i.el)) left", tone: .good,
                               icon: "eye.slash.fill", title: "You're unseen",
                               text: "Hunters get no hints about you. Stay in the light, and they can still spot you in person.")
        }
        if let l = i.state.lantern, l.isLit(at: i.el) { return lantern(l, i) }
        return light(i)
    }

    private static func lantern(_ l: CurfewState.Lantern, _ i: Input) -> CurfewPanel {
        let spots = l.spotsLeft == 1 ? "1 spot left" : "\(l.spotsLeft) spots left"
        let unseen = CurfewWords.span(i.durationS * CurfewRules.unseenShare)
        let done = i.state.me?.lanternProgressS ?? 0
        if done > 0 {
            // Counts on between updates, but only the server can finish it.
            let now = min(done + min(max(0, i.sinceUpdate), 4), l.dwellS)
            let left = Int((l.dwellS - now).rounded(.up))
            return CurfewPanel(note: "At the lantern", aside: spots, tone: .hint, icon: "lightbulb.fill",
                               title: left > 0 ? "Stay here for \(CurfewWords.span(Double(left)))" : "Almost there",
                               text: "Then hunters get no hints about you for \(unseen).",
                               progress: l.dwellS > 0 ? now / l.dwellS : 1)
        }
        let away = i.me.map { Geo.distance($0, l.coordinate) - l.radiusM }
        let where_ = away.flatMap { $0 > 3 ? "It's \(Dist.text($0)) away. " : nil } ?? ""
        return CurfewPanel(note: "A lantern is lit for \(PhaseHeader.clock(l.endsAtS - i.el))", aside: spots, tone: .hint,
                           icon: "lightbulb.fill", title: "Reach it for \(unseen) unseen",
                           text: "\(where_)Stand by it for \(CurfewWords.span(l.dwellS)) and hunters get no hints about you. They can see the lantern too.")
    }

    private static func light(_ i: Input) -> CurfewPanel {
        let next = i.state.nextLanternS.flatMap { $0 > i.el ? "Next lantern in \(PhaseHeader.clock($0 - i.el))" : nil }
        guard let light = i.state.light else {
            return CurfewPanel(note: "Curfew", aside: next, icon: "figure.run", title: "Stay in the light",
                               text: "Keep away from the hunters until time runs out.")
        }
        let shrinks = light.end.radiusM < light.start.radiusM - 1
        switch light.stage(at: i.el) {
        case .full where shrinks:
            return CurfewPanel(note: "The light shrinks in \(PhaseHeader.clock(light.holdS - i.el))", aside: next,
                               icon: "circle.dashed", title: "Stay in the light",
                               text: "The dashed circle is where it ends up. Step outside for a minute and hunters see you live.")
        case .closing where shrinks:
            let safe = i.me.map { light.end.beyondEdge($0) <= 0 } ?? false
            return CurfewPanel(note: "The light is shrinking", aside: next, icon: "arrow.down.right.and.arrow.up.left",
                               title: safe ? "You're inside the last circle" : "Move toward the dashed circle",
                               text: "It keeps shrinking for \(PhaseHeader.clock(light.stillAtS - i.el)), then stays put until the end.")
        default:
            return CurfewPanel(note: shrinks ? "The light has stopped shrinking" : "The light is steady", aside: next, icon: "figure.run",
                               title: "Stay free until time runs out",
                               text: "This is all the light there is. Keep moving and watch for hunters.")
        }
    }

    // MARK: Hunter

    private static func hunting(_ i: Input) -> CurfewPanel {
        let next = i.state.nextHintS.flatMap { $0 > i.el && $0 < i.durationS ? "Next hint in \(PhaseHeader.clock($0 - i.el))" : nil }
        let extra = seenText(i.state.people, noLocation: i.state.noLocation)
        if let h = i.state.hint, h.isShowing(at: i.el) {
            return CurfewPanel(note: "Hint from \(CurfewWords.lasted(i.el - h.atS)) ago", aside: next, tone: .hint, icon: "eye.fill",
                               title: "Someone was in the gold circle",
                               text: extra ?? "They may have moved since. The hint never says who it was.")
        }
        let outside = i.state.people.filter { $0.group == "runner" && $0.outside && !$0.stale }.map(\.displayName)
        if !outside.isEmpty {
            return CurfewPanel(note: "Seen live", aside: next, tone: .danger, icon: "eye.fill",
                               title: "\(CurfewWords.names(outside, max: 2)) \(outside.count == 1 ? "is" : "are") outside the light",
                               text: extra ?? "")
        }
        if let l = i.state.lantern, l.isLit(at: i.el) {
            return CurfewPanel(note: "A lantern is lit for \(PhaseHeader.clock(l.endsAtS - i.el))", aside: next, tone: .hint, icon: "lightbulb.fill",
                               title: "Runners want that lantern",
                               text: extra ?? "They need \(CurfewWords.span(l.dwellS)) beside it to go unseen.")
        }
        return CurfewPanel(note: "Hunting", aside: next, icon: "binoculars.fill", title: "Search the light",
                           text: extra ?? "Hints show for a minute. Runners outside the light for too long show up live.")
    }

    /// Who hunters can see right now, and why.
    static func seenText(_ people: [CurfewState.Person], noLocation: [CurfewName] = []) -> String? {
        let runners = people.filter { $0.group == "runner" }
        let live = runners.filter { $0.outside && !$0.stale }.map(\.displayName)
        let quiet = runners.filter(\.stale).map(\.displayName)
        var parts: [String] = []
        if !live.isEmpty {
            parts.append("\(CurfewWords.names(live)) \(live.count == 1 ? "has" : "have") been outside the light too long, so you can see them live until they step back in.")
        }
        if quiet.count == 1 {
            parts.append("\(quiet[0])'s phone went quiet. The gray dot is their last known spot.")
        } else if !quiet.isEmpty {
            parts.append("\(quiet.count) phones went quiet. Gray dots are their last known spots.")
        }
        if !noLocation.isEmpty {
            parts.append("\(CurfewWords.names(noLocation.map(\.displayName))) \(noLocation.count == 1 ? "hasn't" : "haven't") sent a location, so there's no dot for them.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    // MARK: Your own phone

    /// Shown when your phone hasn't reported for a while. For runners that has a cost.
    /// `since` is when this phone began following the game, for when nothing was ever sent.
    static func silentText(last: Date?, since: Date? = nil, now: Date, hunter: Bool) -> String? {
        guard let last else {
            guard let since, now.timeIntervalSince(since) >= CurfewRules.silentWarnS else { return nil }
            return "Your location hasn't sent yet. Check your signal." + (hunter ? "" : " Hunters are told when a runner's phone is quiet.")
        }
        let quiet = now.timeIntervalSince(last)
        guard quiet >= CurfewRules.silentWarnS else { return nil }
        let base = "Your location hasn't sent for \(CurfewWords.lasted(quiet))."
        if hunter { return base + " Check your signal." }
        return base + (quiet >= CurfewRules.silentLimitS
                       ? " Hunters can see your last spot. Check your signal."
                       : " At \(CurfewWords.lasted(CurfewRules.silentLimitS)), hunters see your last spot.")
    }
}

/// Timer words for each side.
extension PhaseCopy {
    static func curfew(role: PlayerRole?, config c: GameConfig) -> PhaseCopy {
        let head = Walkthrough.count(c.headStartMin)
        switch role {
        case .hunter:
            return PhaseCopy(pill: "Hunter", tint: Theme.neon, countdownPill: "You're a hunter",
                             readyHelper: c.headStart ? "Stay at the start. Runners get a head start of \(head)." : "At 0:00, start hunting.",
                             headStartNote: "Runners are running", headStartTitle: "You're released in",
                             headStartHelper: "Stay at the start. Then you have \(Walkthrough.count(c.durationMin)) to tag everyone.")
        case .runner:
            return PhaseCopy(pill: "Runner", tint: Theme.cta, countdownPill: "You're a runner",
                             readyHelper: c.headStart ? "At 0:00, run. Hunters wait here for \(head)." : "At 0:00, run. Hunters start right away.",
                             headStartNote: "Hunters are waiting", headStartTitle: "Run! Hunters released in",
                             headStartHelper: "Then stay free for \(Walkthrough.count(c.durationMin)).")
        default:
            return PhaseCopy(pill: "Curfew", countdownPill: "Curfew", readyHelper: "Finding out your side…",
                             headStartNote: "Head start", headStartTitle: "Hunters released in")
        }
    }
}
