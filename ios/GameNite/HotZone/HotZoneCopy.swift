import CoreLocation
import Foundation

/// What the panel says right now. Worked out from the server's state and the local clock,
/// away from the views so it can be tested.
struct HotZoneStatus: Equatable {
    struct Progress: Equatable {
        var team: HotZoneTeam
        /// 0…1 of the way to taking the zone.
        var fraction: Double
        var secondsLeft: Double
    }

    /// "Oak · Blue holds it", "closes in 1:48"
    struct Row: Equatable, Identifiable {
        let id: Int
        var text: String
        var closes: String
    }

    /// Which way to go.
    struct Way: Equatable {
        /// "260 ft west"
        var text: String
        /// Degrees from north.
        var bearing: Double
    }

    /// Small, above the title.
    var caption: String?
    var title: String
    /// On one line with the way there.
    var lead: String?
    var way: Way?
    var rows: [Row] = []
    var progress: Progress?
    var detail: String?
    /// One more thing worth knowing.
    var note: String?

    /// - elapsed: seconds of play now. updatedAt: seconds of play when the server answered.
    /// - duration: seconds of play in all.
    /// - fallbackTeam: your role, in case the state has no `me` yet.
    static func make(_ s: HotZoneState, config: GameConfig, elapsed: Double, updatedAt: Double, duration: Double,
                     fallbackTeam: HotZoneTeam? = nil, here: CLLocationCoordinate2D? = nil) -> HotZoneStatus {
        let take = takeS(s, config)
        let team = s.me?.team ?? fallbackTeam
        let rule = "Be the only team inside for \(Int(take)) seconds to take it."

        if elapsed < 0 {
            return HotZoneStatus(title: team.map { "You're on \($0.name)" } ?? "Get ready",
                                 detail: "Be the only team inside a zone for \(Int(take)) seconds to take it. "
                                    + (s.zones.isEmpty ? "The first zones show when play starts." : "The first zones are on the map."))
        }
        if let team, let zone = s.myZone {
            var status = inZone(zone, team: team, take: take, drift: max(0, elapsed - updatedAt), rule: rule)
            status.note = others(s, team: team, elapsed: elapsed) ?? moving(zone, elapsed: elapsed, duration: duration)
            return status
        }
        if let new = s.newZone(at: elapsed) {
            let closed = s.name(new.opened.closedZoneId).map { "\($0) closed · " } ?? ""
            return HotZoneStatus(caption: closed + (new.opened.calledBy.map { "\($0.name) called this one" } ?? "Picked at random"),
                                 title: "New zone: \(new.zone.name)" + (team == nil ? "" : ". Go!"),
                                 lead: holding(new.zone) ?? "Nobody holds it yet",
                                 way: team == nil ? nil : here.map { way(to: new.zone, from: $0) },
                                 detail: rule)
        }
        return overview(s, team: team, elapsed: elapsed, duration: duration, here: here)
    }

    static func takeS(_ s: HotZoneState, _ config: GameConfig) -> Double { max(s.takeS ?? Double(config.takeS), 1) }

    // MARK: In a zone

    private static func inZone(_ z: HotZoneState.Zone, team: HotZoneTeam, take: Double, drift: Double, rule: String) -> HotZoneStatus {
        let them = team.other
        if let taking = z.taking, taking != z.owner {
            // They have to stay alone for `take` seconds in a row; count on from the last update.
            let done = min(z.takingS + drift, take)
            let progress = Progress(team: taking, fraction: done / take, secondsLeft: take - done)
            return taking == team
                ? HotZoneStatus(title: "Taking \(z.name)", progress: progress, detail: "Stay inside. If \(them.name) steps in, it's a tap battle.")
                : HotZoneStatus(title: "\(taking.name) is taking \(z.name)", progress: progress, detail: "Stay inside to stop it.")
        }
        if z.owner == team {
            return HotZoneStatus(title: "\(team.name) holds \(z.name)",
                                 detail: "It scores a point every 5 seconds, even when you leave, until \(them.name) takes it or it closes.")
        }
        return HotZoneStatus(title: "You're in \(z.name)", detail: rule)
    }

    /// "Oak closes in 1:48. Then a new zone opens."
    private static func moving(_ z: HotZoneState.Zone, elapsed: Double, duration: Double) -> String? {
        guard let closes = z.closesS else { return nil }
        if closes >= duration - 0.5 { return "\(z.name) stays open to the end." }
        return closes > elapsed ? "\(z.name) closes in \(PhaseHeader.clock(closes - elapsed)). Then a new zone opens." : "\(z.name) is closing"
    }

    /// The other team is picking.
    private static func others(_ s: HotZoneState, team: HotZoneTeam?, elapsed: Double) -> String? {
        guard let vote = s.vote, vote.team != team else { return nil }
        let left = vote.closesAtS - elapsed
        let closing = s.name(vote.closingZoneId)
        guard left > 0 else { return "A new zone is about to open." }
        return "\(closing.map { "\($0) closes in" } ?? "A new zone opens in") \(PhaseHeader.clock(left)). \(vote.team.name) picks where the next one goes."
    }

    // MARK: Everywhere else

    private static func overview(_ s: HotZoneState, team: HotZoneTeam?, elapsed: Double, duration: Double,
                                 here: CLLocationCoordinate2D?) -> HotZoneStatus {
        var status = HotZoneStatus(title: live(s.zones.count))
        status.rows = s.zones.map {
            Row(id: $0.id, text: "\($0.name) · \(holding($0) ?? "Nobody holds it")", closes: closing($0, elapsed: elapsed, duration: duration))
        }
        let targets = s.zones.filter { $0.owner != team }
        if team == nil {
            status.detail = "You're watching, so you can see both teams. Players only see their own."
        } else if targets.isEmpty, !s.zones.isEmpty {
            status.detail = "\(team!.name) holds \(s.zones.count == 2 ? "both" : "every zone"). Spread out and defend them."
        } else if let here, let near = targets.min(by: { Geo.distance(here, $0.coordinate) < Geo.distance(here, $1.coordinate) }) {
            status.detail = "Closest to take: \(near.name), \(way(to: near, from: here).text)."
        } else {
            status.detail = "Every 5 seconds your team holds a zone scores a point."
        }
        status.note = others(s, team: team, elapsed: elapsed)
        if status.note == nil, s.vote == nil, let next = s.nextVoteS, next > elapsed {
            status.note = "Next vote in \(PhaseHeader.clock(next - elapsed)). The team behind picks where."
        }
        return status
    }

    static func live(_ n: Int) -> String {
        switch n {
        case 0: "Zones are about to open"
        case 1: "One zone is live"
        default: "\(Words.number(n)) zones are live"
        }
    }

    /// "Blue holds it", or what's going on there. nil when it's empty and nobody's.
    static func holding(_ z: HotZoneState.Zone) -> String? {
        if z.bothInside { return "Both teams are there" }
        if let t = z.taking, t != z.owner { return "\(t.name) is taking it" }
        return z.owner.map { "\($0.name) holds it" }
    }

    static func closing(_ z: HotZoneState.Zone, elapsed: Double, duration: Double) -> String {
        guard let closes = z.closesS else { return "" }
        if closes >= duration - 0.5 { return "open to the end" }
        return closes > elapsed ? "closes in \(PhaseHeader.clock(closes - elapsed))" : "closing"
    }

    /// To the edge, since that's where you start to count.
    static func way(to z: HotZoneState.Zone, from here: CLLocationCoordinate2D) -> Way {
        way(to: z.coordinate, radiusM: z.radiusM, from: here)
    }

    static func way(to c: CLLocationCoordinate2D, radiusM: Double, from here: CLLocationCoordinate2D) -> Way {
        let bearing = Geo.bearing(here, c)
        return Way(text: "\(Dist.text(max(0, Geo.distance(here, c) - radiusM))) \(PingOverlay.compassWord(bearing))", bearing: bearing)
    }

    enum Words {
        static func number(_ n: Int) -> String {
            let words = ["Zero", "One", "Two", "Three", "Four"]
            return words.indices.contains(n) ? words[n] : "\(n)"
        }
        static func votes(_ n: Int) -> String { n == 0 ? "no votes" : n == 1 ? "1 vote" : "\(n) votes" }
        static func taps(_ n: Int) -> String { n == 1 ? "1 tap" : "\(n.formatted()) taps" }
    }
}

/// What the vote says.
enum HotZoneVoteCopy {
    /// "You're behind, so Blue calls it"
    static func caption(_ score: HotZoneScore, team: HotZoneTeam) -> String {
        switch score.leader {
        case team.other: "You're behind, so \(team.name) calls it"
        case nil: "It's tied, so \(team.name) got picked to call it"
        default: "\(team.name) calls this one"
        }
    }

    static func turnout(_ v: HotZoneState.Vote) -> String? {
        guard let voted = v.voted, let voters = v.voters, voters > 0 else { return nil }
        return "\(voted) of \(voters) voted"
    }

    static func secret(_ team: HotZoneTeam) -> String {
        "\(team.other.name) finds out when it opens, so start running early."
    }
}

/// Something that just changed on the map, worth a banner and a buzz.
struct HotZoneMoment: Equatable {
    enum Kind: Equatable { case took, lost, opened }

    let kind: Kind
    let text: String
    let team: HotZoneTeam?
    /// You were standing in it.
    let mine: Bool

    /// The most important change between two updates, or nil. Yours beat a new zone, which
    /// beats flips somewhere else.
    static func between(_ old: HotZoneState?, _ new: HotZoneState?) -> HotZoneMoment? {
        guard let old, let new else { return nil }
        let team = new.me?.team
        var found: [HotZoneMoment] = []
        for zone in new.zones {
            // The same zone, not one that has opened again on the same spot.
            guard let owner = zone.owner, let before = old.zone(zone.id), before.openedS == zone.openedS, before.owner != owner else { continue }
            let mine = team != nil && (new.me?.zoneId == zone.id || old.me?.zoneId == zone.id)
            let text = mine && owner == team ? "You took \(zone.name) for \(owner.name)" : "\(owner.name) took \(zone.name)"
            found.append(HotZoneMoment(kind: team == nil || owner == team ? .took : .lost, text: text, team: owner, mine: mine))
        }
        if let opened = new.lastOpened, opened != old.lastOpened, let zone = new.zone(opened.zoneId) {
            // If you were standing in the one that closed, that comes first.
            let closed = opened.closedZoneId.flatMap { $0 == old.me?.zoneId ? new.name($0) ?? old.name($0) : nil }
            found.append(HotZoneMoment(kind: .opened, text: (closed.map { "\($0) closed. " } ?? "") + "New zone: \(zone.name)",
                                       team: opened.calledBy, mine: false))
        }
        return found.first(where: \.mine) ?? found.first { $0.kind == .opened } ?? found.first
    }
}
