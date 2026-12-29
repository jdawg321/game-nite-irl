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

    var title: String
    var detail: String
    var progress: Progress?
    /// "3 blue · 2 gold", for the zone you're in.
    var inside: String?
    /// One more thing worth knowing: the hot zone, or when the next vote is.
    var note: String?

    /// - elapsed: seconds of play now. updatedAt: seconds of play when the server answered.
    /// - fallbackTeam: your role, in case the state has no `me` yet.
    static func make(_ s: HotZoneState, config: GameConfig, elapsed: Double, updatedAt: Double,
                     fallbackTeam: HotZoneTeam? = nil, here: CLLocationCoordinate2D? = nil) -> HotZoneStatus {
        let take = Double(max(config.takeS, 1))
        let hot = s.hot(at: elapsed)
        let hotZone = s.zone(hot?.zoneId)
        let team = s.me?.team ?? fallbackTeam

        var status: HotZoneStatus
        if elapsed < 0 {
            return HotZoneStatus(title: team.map { "You're on \($0.name)" } ?? "Get ready",
                                 detail: "To take a zone, get more of your team inside than the other team for \(config.takeS) seconds.")
        } else if let team, let zone = s.myZone {
            status = inZone(zone, team: team, take: take, drift: max(0, elapsed - updatedAt))
            if let hot, hotZone?.id != zone.id, let name = hotZone?.name {
                status.note = "\(name) is hot: \(Words.score(config.multiplier)) for \(PhaseHeader.clock(hot.untilS - elapsed))"
            } else if let hot {
                status.note = "This is the hot zone: \(Words.score(config.multiplier)) for \(PhaseHeader.clock(hot.untilS - elapsed))"
            } else if let vote = s.vote, vote.team != team {
                status.note = waiting(vote, elapsed: elapsed)
            }
            if status.note == nil { status.note = nextVote(s, elapsed: elapsed) }
            return status
        } else if let vote = s.vote, vote.team != team {
            let left = vote.closesAtS - elapsed
            status = left > 0
                ? HotZoneStatus(title: "\(vote.team.name) is picking the hot zone",
                                detail: "The team behind gets to choose. \(PhaseHeader.clock(left)) left. The zone they pick scores \(Words.score(config.multiplier)).")
                : HotZoneStatus(title: "Counting votes", detail: "The hot zone is about to show on the map.")
        } else if let hot, let hotZone {
            var who = hot.calledBy.map { "\($0.name) called it. " } ?? ""
            if let owner = hotZone.owner {
                who = owner == hot.calledBy ? "\(owner.name) called it and holds it. " : who + "\(owner.name) holds it. "
            }
            let away = here.map { "It's \(distance(to: hotZone, from: $0)) and scores" } ?? "It scores"
            status = HotZoneStatus(title: "\(hotZone.name) is the hot zone",
                                   detail: "\(who)\(away) \(Words.score(config.multiplier)) for \(PhaseHeader.clock(hot.untilS - elapsed)).")
        } else if team == nil {
            let open = s.zones.filter { $0.owner == nil }.count
            status = HotZoneStatus(title: "You're watching",
                                   detail: "\(open == 0 ? "Every zone is held." : "\(Words.zones(open)) still open.") You can see both teams. Players only see their own.")
        } else {
            status = heading(s, team: team!, config: config, here: here)
        }
        if hot == nil { status.note = nextVote(s, elapsed: elapsed) }
        return status
    }

    private static func inZone(_ z: HotZoneState.Zone, team: HotZoneTeam, take: Double, drift: Double) -> HotZoneStatus {
        let them = team.other
        let mine = z.count(team), theirs = z.count(them)
        var s = HotZoneStatus(title: "", detail: "")
        if let b = z.blue, let g = z.gold { s.inside = "\(b) blue · \(g) gold" }
        if let taking = z.taking {
            // The lead has to hold for `take` seconds in a row; count on from the last update.
            let done = min(z.takingS + drift, take)
            s.progress = Progress(team: taking, fraction: done / take, secondsLeft: take - done)
            if taking == team {
                s.title = "Taking \(z.name)"
                s.detail = "Stay inside. If \(them.name) evens it up, the timer starts over."
            } else {
                s.title = "\(taking.name) is taking \(z.name)"
                s.detail = "Get more \(team.name) players in here to stop it."
            }
        } else if z.owner == team {
            s.title = "\(team.name) holds \(z.name)"
            s.detail = mine != nil && mine == theirs
                ? "It's even in here, so it stays yours for now."
                : "It keeps scoring when you leave, until \(them.name) takes it."
        } else if let mine, let theirs, mine > 0, mine == theirs {
            s.title = "\(z.name) is even"
            s.detail = "One more \(team.name) player starts the timer."
        } else if let mine, let theirs, theirs > mine {
            let more = theirs - mine + 1
            s.title = "\(them.name) holds \(z.name)"
            s.detail = "You need \(more) more \(team.name) players in here to start taking it."
        } else {
            s.title = "You're in \(z.name)"
            s.detail = "Stay inside to take it for \(team.name)."
        }
        return s
    }

    /// Not in a zone and nothing special going on: point to the closest one that isn't yours.
    private static func heading(_ s: HotZoneState, team: HotZoneTeam, config: GameConfig, here: CLLocationCoordinate2D?) -> HotZoneStatus {
        let targets = s.zones.filter { $0.owner != team }
        if targets.isEmpty, !s.zones.isEmpty {
            return HotZoneStatus(title: "\(team.name) holds every zone", detail: "Spread out and defend them.")
        }
        let held = s.zones.count - targets.count
        let title = held == 0 ? "Take a zone" : "\(team.name) holds \(held) of \(s.zones.count) zones"
        guard let here, let near = targets.min(by: { Geo.distance(here, $0.coordinate) < Geo.distance(here, $1.coordinate) }) else {
            return HotZoneStatus(title: title, detail: "Get more of \(team.name) inside a zone than \(team.other.name) for \(config.takeS) seconds.")
        }
        let who = near.owner.map { "\($0.name) holds it." } ?? "Nobody holds it."
        return HotZoneStatus(title: title, detail: "Closest to take: \(near.name), \(distance(to: near, from: here)). \(who)")
    }

    /// To the edge, since that's where you start to count.
    static func distance(to z: HotZoneState.Zone, from here: CLLocationCoordinate2D) -> String {
        "\(Dist.text(max(0, Geo.distance(here, z.coordinate) - z.radiusM))) away"
    }

    private static func waiting(_ v: HotZoneState.Vote, elapsed: Double) -> String {
        let left = v.closesAtS - elapsed
        return left > 0 ? "\(v.team.name) is picking the hot zone: \(PhaseHeader.clock(left)) left" : "Counting votes"
    }

    private static func nextVote(_ s: HotZoneState, elapsed: Double) -> String? {
        guard s.vote == nil, let next = s.nextVoteS, next > elapsed else { return nil }
        return "Next hot zone vote in \(PhaseHeader.clock(next - elapsed))"
    }

    enum Words {
        /// "triple", or "5 times the" points for anything unusual.
        static func score(_ multiplier: Int) -> String {
            switch multiplier {
            case 2: "double"
            case 3: "triple"
            default: "\(multiplier) times"
            }
        }

        static func zones(_ n: Int) -> String { n == 1 ? "1 zone is" : "\(n) zones are" }

        /// "3 minutes", or "2:15" when it isn't a whole number.
        static func length(_ seconds: Double) -> String {
            let s = Int(seconds.rounded())
            return s % 60 == 0 && s > 0 ? Walkthrough.count(s / 60) : PhaseHeader.clock(Double(s))
        }
    }

    /// The hot zone lasts 15% of play, or until the end if that comes first.
    static func hotSeconds(duration: Double, calledAt: Double = 0) -> Double {
        max(0, min(duration * 0.15, duration - calledAt))
    }
}

/// Something that just changed on the map, worth a banner and a buzz.
struct HotZoneMoment: Equatable {
    enum Kind: Equatable { case took, lost, hot }

    let kind: Kind
    let text: String
    let team: HotZoneTeam?
    /// You were standing in it.
    let mine: Bool

    /// The most important change between two updates, or nil. Yours beat the hot zone, which
    /// beats flips somewhere else.
    static func between(_ old: HotZoneState?, _ new: HotZoneState?, multiplier: Int) -> HotZoneMoment? {
        guard let old, let new else { return nil }
        let team = new.me?.team
        var found: [HotZoneMoment] = []
        for zone in new.zones {
            guard let owner = zone.owner, let before = old.zone(zone.id), before.owner != owner else { continue }
            let mine = team != nil && (new.me?.zoneId == zone.id || old.me?.zoneId == zone.id)
            let text = mine && owner == team ? "You took \(zone.name) for \(owner.name)" : "\(owner.name) took \(zone.name)"
            found.append(HotZoneMoment(kind: team == nil || owner == team ? .took : .lost, text: text, team: owner, mine: mine))
        }
        if let hot = new.hot, hot != old.hot, let zone = new.zone(hot.zoneId) {
            found.append(HotZoneMoment(kind: .hot, text: "\(zone.name) is hot. It scores \(HotZoneStatus.Words.score(multiplier)).",
                                       team: hot.calledBy, mine: false))
        }
        return found.first(where: \.mine) ?? found.first { $0.kind == .hot } ?? found.first
    }
}
