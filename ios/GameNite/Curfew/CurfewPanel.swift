import CoreLocation
import Foundation

/// The words on the card at the bottom of the live screen. Worked out from the state and
/// the clock alone, so every moment of the game can be tested without a screen.
struct CurfewPanel: Equatable {
    enum Tone: Equatable { case normal, hint, danger, good, rescue }

    /// Small line at the top left, and on the right.
    var note: String
    var aside: String?
    var tone: Tone = .normal
    var icon: String
    var title: String
    var text: String
    /// 0…1, when something is filling up.
    var progress: Double?
    /// People in jail to choose between, longest in jail first.
    var picks: [Pick] = []
    /// Extra lines with a label on the left.
    var rows: [Row] = []

    struct Pick: Equatable, Identifiable {
        var id: UUID
        var name: String
        /// "for 4:10", or "On the way".
        var detail: String
        var selected: Bool
        /// Only people who have reached the jail can be freed.
        var ready: Bool
    }

    struct Row: Equatable { var label: String; var value: String }

    struct Input {
        var state: CurfewState
        var config: GameConfig
        /// Seconds of play. Negative before play begins.
        var el: Double
        var durationS: Double
        var standing: CurfewStanding = .inside
        var myId: UUID?
        /// The name you just tapped, until the server agrees.
        var picked: UUID?
        /// Where you are, if known.
        var me: CLLocationCoordinate2D?
        /// Seconds since the server answered.
        var sinceUpdate: Double = 0
        /// Your own GPS is good enough to go by, rather than waiting for the server.
        var goodFix = false

        var setup: CurfewSetup { CurfewSetup(config, state.rules) }
        var place: String { setup.place }

        /// At the jail, for someone who has to get there. Your phone knows before the server does.
        var atJail: Bool {
            guard goodFix, let me, let jail = state.jail else { return state.me?.atJail ?? false }
            return Geo.distance(me, jail.coordinate) <= CurfewRules.arrivedM
        }

        /// The rescue under way. Starts from your own GPS, since the server can be a few seconds behind.
        var rescue: CurfewState.Rescue? {
            guard state.me?.role == .runner, let jail = state.jail, el >= 0 else { return nil }
            if let r = state.me?.rescue { return r.mustLeave || !jail.people.isEmpty ? r : nil }
            guard goodFix, !jail.people.isEmpty, let me, Geo.distance(me, jail.coordinate) <= jail.radiusM else { return nil }
            return CurfewState.Rescue()
        }
    }

    static func make(_ i: Input) -> CurfewPanel {
        let hunter = i.state.me?.role == .hunter
        if i.el < 0 { return hunter ? hunterWaiting(i) : runnerStarting(i) }
        if i.el >= i.durationS {
            return CurfewPanel(note: "Time's up", icon: "flag.checkered", title: "Head back to the start",
                               text: "The results are on their way.")
        }
        if i.state.me?.role == .jailed { return jailed(i) }
        return hunter ? hunting(i) : running(i)
    }

    /// The bottom line: how many are left, and on the right how you or the other side are doing.
    static func counts(_ i: Input) -> (left: String, right: String)? {
        guard let c = i.state.counts, i.state.me?.role != .jailed else { return nil }
        let hunter = i.state.me?.role == .hunter, playing = i.el >= 0 && i.el < i.durationS
        guard playing else { return (CurfewWords.runners(c.runners), CurfewWords.hunters(c.hunters)) }
        let tags = "You tagged \(i.state.me?.tags ?? 0)"
        guard i.setup.jail else { return (CurfewWords.runnersLeft(c.runners), hunter ? tags : CurfewWords.hunters(c.hunters)) }
        let inJail = "\(c.jailed) in jail"
        return hunter ? ("\(CurfewWords.runnersFree(c.runners)) · \(inJail)", tags) : (CurfewWords.runnersFree(c.runners), inJail)
    }

    static func touchNote(jail: Bool) -> String {
        "Light touch only. They tap \u{201C}I was tagged\u{201D} on their phone\(jail ? ", then walk to the jail" : "")."
    }
    static let stayBackNote = "Hunters have to stay about 50 ft back unless they're chasing someone."

    // MARK: Before play

    private static func runnerStarting(_ i: Input) -> CurfewPanel {
        let hold = i.state.light?.holdS ?? i.durationS * CurfewRules.lightHoldShare
        let jail = i.setup.jail ? " If you're tagged, you wait in jail until a runner frees you." : ""
        return CurfewPanel(note: i.config.headStart ? "Hunters are waiting" : "Get ready", icon: "figure.run",
                           title: i.config.headStart ? "Get away from the start" : "Hunters start when you do",
                           text: (i.setup.shrinks ? "Stay inside the light. It starts shrinking \(CurfewWords.span(hold)) after the hunters go."
                                  : "Stay inside the game area.") + jail)
    }

    private static func hunterWaiting(_ i: Input) -> CurfewPanel {
        let hints = i.setup.hints ? "Once you're released, you get a hint every \(Walkthrough.minutes(i.config.hintEveryMin))."
            : "There are no hints, so listen for which way they run."
        return CurfewPanel(note: i.config.headStart ? "Runners are getting away" : "Get ready", icon: "hand.raised.fill",
                           title: "Wait at the start",
                           text: "\(hints) Tag with a light touch.\(i.setup.jail ? " Tagged runners go to jail." : "")")
    }

    // MARK: Runner

    private static func running(_ i: Input) -> CurfewPanel {
        let me = i.state.me, place = i.place
        let away = "Outside the \(place)"
        if i.standing.outside {
            let back = i.standing.backM.flatMap { $0 >= 3 ? "The \(i.setup.shrinks ? "light" : "edge") is \(Dist.text($0)) away. " : nil } ?? ""
            if i.standing.exposed {
                return CurfewPanel(note: away, aside: "Seen live", tone: .danger, icon: "eye.fill",
                                   title: "Hunters can see you now",
                                   text: "\(back)Get back in the \(place) and you drop off their map.")
            }
            return CurfewPanel(note: away,
                               aside: i.standing.graceS > 0 ? "\(PhaseHeader.clock(i.standing.graceS)) left" : nil,
                               tone: .danger, icon: "exclamationmark.triangle.fill",
                               title: "Get back in the \(place)",
                               text: "\(back)After a minute outside, hunters see you live.",
                               progress: 1 - i.standing.graceS / CurfewRules.outsideLimitS)
        }
        let safe = me?.safeLeft(at: i.el)
        if let r = i.rescue, let jail = i.state.jail {
            // Someone who was just freed is still standing in the jail. Tell them to run, unless
            // they're clearly staying to free the next person.
            if safe == nil || (!r.mustLeave && r.progress(sinceUpdate: i.sinceUpdate) >= 4) { return rescuing(r, jail, i, safe: safe) }
        }
        if let safe {
            return CurfewPanel(note: "You're free", aside: "\(PhaseHeader.clock(safe)) left", tone: .good, icon: "lock.open.fill",
                               title: "Run. You can't be tagged yet",
                               text: "Get away from the jail before the time is up. After that, hunters can tag you again.",
                               progress: safe / CurfewRules.safeS)
        }
        var panel = roaming(i)
        if let jail = i.state.jail, !jail.people.isEmpty {
            let far = i.me.map { Geo.distance($0, jail.coordinate) - jail.radiusM }
            let where_ = far.flatMap { $0 > 3 ? " It's \(Dist.text($0)) away." : nil } ?? ""
            if panel.tone == .normal {
                panel.text = "Stay in the jail circle for \(CurfewWords.span(CurfewRules.rescueS)) to free one person.\(where_)"
            }
            panel.rows = [Row(label: "In jail", value: CurfewWords.names(jail.people.sorted { $0.sinceS < $1.sinceS }.map(\.displayName)))]
        }
        return panel
    }

    /// In the jail circle, breaking someone out.
    private static func rescuing(_ r: CurfewState.Rescue, _ jail: CurfewState.Jail, _ i: Input, safe: Double?) -> CurfewPanel {
        let first = safe.map { "You can't be tagged for \(CurfewWords.span($0.rounded(.up))). " } ?? ""
        if r.mustLeave {
            // True for the rescuer and for whoever was just freed: both have to step out first.
            return CurfewPanel(note: "Someone got out", tone: .good, icon: "lock.open.fill",
                               title: jail.people.isEmpty ? "The jail is empty" : "Step out to free someone else",
                               text: jail.people.isEmpty ? "Get away before the hunters come back."
                                   : "Leave the circle, then come back and stay \(CurfewWords.span(r.needS)) again.")
        }
        let done = r.progress(sinceUpdate: i.sinceUpdate)
        let arrived = jail.arrived
        var p = CurfewPanel(note: "Breaking someone out", aside: "\(Int(done)) of \(Int(r.needS)) seconds", tone: .rescue, icon: "lock.open.fill",
                            title: "", text: "", progress: r.needS > 0 ? done / r.needS : 1)
        guard let next = jail.next(i.picked ?? r.target) else {
            p.title = "Nobody has reached the jail yet"
            p.text = first + "Stay in the circle. The first one to get here goes free."
            p.rows = [Row(label: "On the way", value: CurfewWords.names(jail.onTheWay.map(\.displayName)))]
            return p
        }
        p.title = arrived.count == 1 ? "Stay here to free \(next.displayName)" : "Pick one person to free"
        p.text = first + "\(next.displayName) gets \(CurfewWords.span(CurfewRules.safeS)) to run before they can be tagged."
            + (jail.people.count > 1 ? " Come back for the others." : "")
        if jail.people.count > 1 {
            p.picks = arrived.map { Pick(id: $0.userId, name: $0.displayName, detail: "for \(CurfewWords.lasted(i.el - $0.sinceS))", selected: $0.id == next.id, ready: true) }
                + jail.onTheWay.map { Pick(id: $0.userId, name: $0.displayName, detail: "On the way", selected: false, ready: false) }
        }
        return p
    }

    /// Tagged in a game with a jail: get there, then wait.
    private static func jailed(_ i: Input) -> CurfewPanel {
        let others = (i.state.jail?.people ?? []).filter { $0.userId != i.myId }.sorted { $0.sinceS < $1.sinceS }.map(\.displayName)
        var rows = others.isEmpty ? [] : [Row(label: i.atJail ? "In jail with you" : "Also in jail", value: CurfewWords.names(others))]
        if let c = i.state.counts { rows.append(Row(label: "Still free", value: CurfewWords.runners(c.runners))) }
        if i.atJail {
            return CurfewPanel(note: "In jail", aside: i.state.me?.jailedAtS.map { "for \(CurfewWords.lasted(i.el - $0))" }, tone: .hint, icon: "lock.fill",
                               title: "You're in jail. Wait for a rescue",
                               text: "Stay in the gold circle. A free runner has to reach it and stay \(CurfewWords.span(CurfewRules.rescueS)).", rows: rows)
        }
        var text = "Nobody can free you until you get there."
        var aside: String?
        if let me = i.me, let jail = i.state.jail, Geo.distance(me, jail.coordinate) <= CurfewRules.arrivedM {
            return CurfewPanel(note: "You were tagged", tone: .hint, icon: "lock.fill", title: "Stay in the gold circle",
                               text: "Your phone hasn't told the game you're here yet. A free runner can break you out once it does.", rows: rows)
        }
        if let me = i.me, let jail = i.state.jail {
            let far = Dist.text(Geo.distance(me, jail.coordinate))
            aside = "\(far) away"
            text = "It's \(far) to the \(CurfewWords.compass(Geo.bearing(me, jail.coordinate))). " + text
        }
        return CurfewPanel(note: "You were tagged", aside: aside, tone: .hint, icon: "lock.fill", title: "Walk to the gold circle", text: text, rows: rows)
    }

    /// Free, inside, and not at the jail.
    private static func roaming(_ i: Input) -> CurfewPanel {
        let me = i.state.me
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
            return CurfewPanel(note: "Curfew", aside: next, icon: "figure.run", title: "Stay in the \(i.place)",
                               text: "Keep away from the hunters until time runs out.")
        }
        guard i.setup.shrinks else {
            return CurfewPanel(note: "Running", aside: next, icon: "figure.run", title: "Stay free until time runs out",
                               text: "Stay in the game area. Step outside for a minute and hunters see you live.")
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
        let extra = seenText(i.state.people, noLocation: i.state.noLocation, place: i.place)
        if let h = i.state.hint, h.isShowing(at: i.el) {
            return CurfewPanel(note: "Hint from \(CurfewWords.lasted(i.el - h.atS)) ago", aside: next, tone: .hint, icon: "eye.fill",
                               title: "Someone was in the gold circle",
                               text: extra ?? "They may have moved since. The hint never says who it was.")
        }
        if !i.setup.hints { return huntingBlind(i) }
        let outside = i.state.people.filter { $0.group == "runner" && $0.outside && !$0.stale }.map(\.displayName)
        if !outside.isEmpty {
            return CurfewPanel(note: "Seen live", aside: next, tone: .danger, icon: "eye.fill",
                               title: "\(CurfewWords.names(outside, max: 2)) \(outside.count == 1 ? "is" : "are") outside the \(i.place)",
                               text: extra ?? "")
        }
        if let l = i.state.lantern, l.isLit(at: i.el) {
            return CurfewPanel(note: "A lantern is lit for \(PhaseHeader.clock(l.endsAtS - i.el))", aside: next, tone: .hint, icon: "lightbulb.fill",
                               title: "Runners want that lantern",
                               text: extra ?? "They need \(CurfewWords.span(l.dwellS)) beside it to go unseen.")
        }
        return CurfewPanel(note: "Hunting", aside: next, icon: "binoculars.fill", title: "Search the \(i.place)",
                           text: extra ?? "Hints show for a minute. Runners outside the \(i.place) for too long show up live.")
    }

    /// The standard game: no hints, so this only says who can be seen and why.
    private static func huntingBlind(_ i: Input) -> CurfewPanel {
        let live = i.state.people.filter { $0.group == "runner" && $0.outside && !$0.stale }.map(\.displayName)
        let now = live.isEmpty ? "" : " Right now that's \(CurfewWords.names(live))."
        let quiet = seenText(i.state.people.filter(\.stale), noLocation: i.state.noLocation).map { " " + $0 } ?? ""
        return CurfewPanel(note: "Hunting", aside: live.isEmpty ? nil : "\(live.count) seen live", icon: "binoculars.fill",
                           title: "No hints. Go find them",
                           text: "You only see a runner on the map if they stay outside the \(i.place) too long.\(now)\(quiet)")
    }

    /// Who hunters can see right now, and why.
    static func seenText(_ people: [CurfewState.Person], noLocation: [CurfewName] = [], place: String = "light") -> String? {
        let runners = people.filter { $0.group == "runner" }
        let live = runners.filter { $0.outside && !$0.stale }.map(\.displayName)
        let quiet = runners.filter(\.stale).map(\.displayName)
        var parts: [String] = []
        if !live.isEmpty {
            parts.append("\(CurfewWords.names(live)) \(live.count == 1 ? "has" : "have") been outside the \(place) too long, so you can see them live until they step back in.")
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
    static func silentText(last: Date?, since: Date? = nil, now: Date, hunter: Bool, jailed: Bool = false) -> String? {
        let cost = " You can't be freed until it sends."
        guard let last else {
            guard let since, now.timeIntervalSince(since) >= CurfewRules.silentWarnS else { return nil }
            return "Your location hasn't sent yet. Check your signal." + (jailed ? cost : hunter ? "" : " Hunters are told when a runner's phone is quiet.")
        }
        let quiet = now.timeIntervalSince(last)
        guard quiet >= CurfewRules.silentWarnS else { return nil }
        let base = "Your location hasn't sent for \(CurfewWords.lasted(quiet))."
        if jailed { return base + " Check your signal." + cost }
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
        case .jailed:
            return PhaseCopy(pill: "In jail", tint: Theme.warn, countdownPill: "You're in jail")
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
