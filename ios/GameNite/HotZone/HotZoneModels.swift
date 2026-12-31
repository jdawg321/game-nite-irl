import CoreLocation
import Foundation
import SwiftUI

enum HotZoneTeam: String, Codable, CaseIterable {
    case blue, gold

    init?(role: PlayerRole?) {
        switch role {
        case .blue: self = .blue
        case .gold: self = .gold
        default: return nil
        }
    }

    var other: HotZoneTeam { self == .blue ? .gold : .blue }
    var name: String { self == .blue ? "Blue" : "Gold" }
    var tint: Color { self == .blue ? Theme.neon : Theme.warn }
}

struct HotZoneScore: Codable, Equatable {
    var blue = 0
    var gold = 0

    subscript(team: HotZoneTeam) -> Int { team == .blue ? blue : gold }

    var leader: HotZoneTeam? { blue == gold ? nil : blue > gold ? .blue : .gold }

    /// Blue's part of the score bar. Even at 0 to 0, and a team with no points still shows a sliver.
    var blueShare: Double {
        guard blue + gold > 0 else { return 0.5 }
        return min(max(Double(blue) / Double(blue + gold), 0.04), 0.96)
    }

    /// "Down 26", "Up 12" or "Tied", from one team's side.
    func standing(for team: HotZoneTeam) -> String {
        let d = self[team] - self[team.other]
        return d == 0 ? "Tied" : d > 0 ? "Up \(d)" : "Down \(-d)"
    }
}

/// Hot Zone's own part of mode_state. Every field may be missing (before play the server
/// holds things back), so a gap never stops the screen from loading.
///
/// A "spot" is a place the organizer put on the map. A "zone" is a spot that is live now.
struct HotZoneState: Codable, Equatable {
    struct Me: Codable, Equatable {
        var team: HotZoneTeam
        var zoneId: Int?
        var zonesTaken = 0
        var zoneTimeS: Double = 0
        /// Taps that counted in tap battles.
        var taps = 0

        enum CodingKeys: String, CodingKey {
            case team, taps
            case zoneId = "zone_id"
            case zonesTaken = "zones_taken"
            case zoneTimeS = "zone_time_s"
        }
    }

    /// Both teams are inside. The bar runs from -100 (Gold) to 100 (Blue).
    struct Battle: Codable, Equatable {
        var meter: Double = 0
    }

    struct Zone: Codable, Equatable, Identifiable {
        let id: Int
        var name: String
        var lat: Double
        var lng: Double
        var radiusM: Double
        var owner: HotZoneTeam?
        /// The team that's alone inside, on its way to taking it.
        var taking: HotZoneTeam?
        /// Seconds they have been alone for, when the server answered.
        var takingS: Double = 0
        /// Seconds of play when it opened, and when it closes.
        var openedS: Double?
        var closesS: Double?
        var battle: Battle?
        /// Players inside. Only for the zone you stand in, or a watching organizer.
        var blue: Int?
        var gold: Int?

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

        func count(_ team: HotZoneTeam) -> Int? { team == .blue ? blue : gold }

        /// The bar is kept for a few seconds after one team leaves, in case a phone's location
        /// jumped. Taps only count while both are inside.
        var bothInside: Bool { battle != nil && blue != 0 && gold != 0 }

        enum CodingKeys: String, CodingKey {
            case id, name, lat, lng, owner, taking, battle, blue, gold
            case radiusM = "radius_m"
            case takingS = "taking_s"
            case openedS = "opened_s"
            case closesS = "closes_s"
        }
    }

    /// Somewhere a zone can open, but not live now.
    struct Spot: Codable, Equatable, Identifiable {
        let id: Int
        var name: String
        var lat: Double
        var lng: Double

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    }

    struct Tally: Codable, Equatable {
        var zoneId: Int
        var votes: Int
        enum CodingKeys: String, CodingKey { case votes; case zoneId = "zone_id" }
    }

    /// The team behind picks where the next zone opens.
    struct Vote: Codable, Equatable {
        var round: Int
        var team: HotZoneTeam
        /// The zone that closes when the vote does.
        var closingZoneId: Int?
        var closesAtS: Double
        /// The rest only comes to the voting team.
        var tally: [Tally]?
        var voted: Int?
        var voters: Int?
        var myVote: Int?

        func votes(for zone: Int) -> Int { tally?.first { $0.zoneId == zone }?.votes ?? 0 }

        enum CodingKeys: String, CodingKey {
            case round, team, tally, voted, voters
            case closingZoneId = "closing_zone_id"
            case closesAtS = "closes_at_s"
            case myVote = "my_vote"
        }
    }

    /// The newest zone. Not sent for the ones that opened at the start.
    struct Opened: Codable, Equatable {
        var zoneId: Int
        /// nil when nobody voted.
        var calledBy: HotZoneTeam?
        var openedS: Double
        var closedZoneId: Int?

        enum CodingKeys: String, CodingKey {
            case zoneId = "zone_id"
            case calledBy = "called_by"
            case openedS = "opened_s"
            case closedZoneId = "closed_zone_id"
        }
    }

    struct Person: Codable, Equatable, Identifiable {
        let userId: UUID
        var name: String
        var lat: Double
        var lng: Double
        /// "me", "blue" or "gold"
        var group: String
        var stale = false
        var recordedAt: Date?

        var id: UUID { userId }
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

        enum CodingKeys: String, CodingKey {
            case name, lat, lng, group, stale
            case userId = "user_id"
            case recordedAt = "recorded_at"
        }
    }

    /// nil for an organizer who isn't playing.
    var me: Me?
    var score = HotZoneScore()
    /// Players per team.
    var teams = HotZoneScore()
    /// Live now.
    var zones: [Zone] = []
    var spots: [Spot] = []
    var vote: Vote?
    var nextVoteS: Double?
    var lastOpened: Opened?
    /// Seconds a team has to be alone in a zone to take it.
    var takeS: Double?
    var people: [Person] = []

    enum CodingKeys: String, CodingKey {
        case me, score, teams, zones, spots, vote, people
        case nextVoteS = "next_vote_s"
        case lastOpened = "last_opened"
        case takeS = "take_s"
    }

    func zone(_ id: Int?) -> Zone? { id.flatMap { id in zones.first { $0.id == id } } }
    func spot(_ id: Int?) -> Spot? { id.flatMap { id in spots.first { $0.id == id } } }
    /// Live or not.
    func name(_ id: Int?) -> String? { zone(id)?.name ?? spot(id)?.name }
    /// The zone you're standing in.
    var myZone: Zone? { zone(me?.zoneId) }

    /// The open vote, if it's your team's to make.
    var myTeamsVote: Vote? { vote.flatMap { $0.team == me?.team ? $0 : nil } }

    /// How long a new zone is news.
    static let newZoneS = 20.0

    /// The zone that just opened, while it's still news.
    func newZone(at elapsed: Double) -> (zone: Zone, opened: Opened)? {
        guard let o = lastOpened, elapsed < o.openedS + Self.newZoneS, let z = zone(o.zoneId) else { return nil }
        return (z, o)
    }

    // Between updates the phone counts on by itself, so anything past its time is ignored
    // until the server catches up.

    /// When something is due to change by itself, in seconds of play, so the phone can ask
    /// right then instead of up to 3 s late.
    func nextChange(after elapsed: Double, takeS: Double, updatedAt: Double) -> Double? {
        let takes = zones.filter { $0.taking != nil && $0.taking != $0.owner }.map { updatedAt + takeS - $0.takingS }
        return ([vote?.closesAtS, nextVoteS].compactMap { $0 } + zones.compactMap(\.closesS) + takes).filter { $0 > elapsed }.min()
    }
}

extension KeyedDecodingContainer {
    /// Missing, null or something unreadable all give the fallback.
    fileprivate func read<T: Decodable>(_ key: Key, or fallback: T) -> T { ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
    fileprivate func read<T: Decodable>(_ key: Key) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }
}

extension HotZoneState.Me {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(team: try c.decode(HotZoneTeam.self, forKey: .team), zoneId: c.read(.zoneId),
                  zonesTaken: c.read(.zonesTaken, or: 0), zoneTimeS: c.read(.zoneTimeS, or: 0), taps: c.read(.taps, or: 0))
    }
}

extension HotZoneState.Battle {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(meter: c.read(.meter, or: 0))
    }
}

extension HotZoneState.Zone {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(Int.self, forKey: .id),
                  name: try c.decode(String.self, forKey: .name),
                  lat: try c.decode(Double.self, forKey: .lat),
                  lng: try c.decode(Double.self, forKey: .lng),
                  radiusM: c.read(.radiusM, or: 20),
                  owner: c.read(.owner), taking: c.read(.taking), takingS: c.read(.takingS, or: 0),
                  openedS: c.read(.openedS), closesS: c.read(.closesS), battle: c.read(.battle),
                  blue: c.read(.blue), gold: c.read(.gold))
    }
}

extension HotZoneState.Person {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(userId: try c.decode(UUID.self, forKey: .userId),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Player",
                  lat: try c.decode(Double.self, forKey: .lat),
                  lng: try c.decode(Double.self, forKey: .lng),
                  group: try c.decode(String.self, forKey: .group),
                  stale: try c.decodeIfPresent(Bool.self, forKey: .stale) ?? false,
                  recordedAt: try c.decodeIfPresent(Date.self, forKey: .recordedAt))
    }
}

extension HotZoneState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(me: try c.decodeIfPresent(Me.self, forKey: .me),
                  score: try c.decodeIfPresent(HotZoneScore.self, forKey: .score) ?? HotZoneScore(),
                  teams: c.read(.teams, or: HotZoneScore()),
                  zones: try c.decodeIfPresent([Zone].self, forKey: .zones) ?? [],
                  spots: c.read(.spots, or: []),
                  vote: c.read(.vote), nextVoteS: c.read(.nextVoteS), lastOpened: c.read(.lastOpened), takeS: c.read(.takeS),
                  people: try c.decodeIfPresent([Person].self, forKey: .people) ?? [])
    }
}

/// Hot Zone's own part of mode_results.
struct HotZoneResults: Codable, Equatable {
    enum Winner: String, Codable {
        case blue, gold, tie
        var team: HotZoneTeam? { HotZoneTeam(rawValue: rawValue) }
    }

    struct Me: Codable, Equatable {
        var team: HotZoneTeam
        var zonesTaken: Int
        var zoneTimeS: Double
        /// nil for games from before there were tap battles.
        var taps: Int?

        enum CodingKeys: String, CodingKey {
            case team, taps
            case zonesTaken = "zones_taken"
            case zoneTimeS = "zone_time_s"
        }
    }

    struct Player: Codable, Equatable, Identifiable {
        let userId: UUID
        var name: String
        var team: HotZoneTeam
        var zonesTaken: Int
        var zoneTimeS: Double
        var place: Int
        var taps: Int?

        var id: UUID { userId }

        enum CodingKeys: String, CodingKey {
            case name, team, place, taps
            case userId = "user_id"
            case zonesTaken = "zones_taken"
            case zoneTimeS = "zone_time_s"
        }
    }

    /// A zone a team called.
    struct HotCall: Codable, Equatable {
        var zone: String
        var calledBy: HotZoneTeam?
        var atS: Double

        enum CodingKeys: String, CodingKey {
            case zone
            case calledBy = "called_by"
            case atS = "at_s"
        }
    }

    var winner: Winner = .tie
    var score = HotZoneScore()
    var me: Me?
    var players: [Player] = []
    var hotZones: [HotCall] = []

    enum CodingKeys: String, CodingKey {
        case winner, score, me, players
        case hotZones = "hot_zones"
    }

    /// The big line. A game the organizer stopped has no winner, only who was ahead.
    func headline(stopped: Bool) -> String {
        guard let team = winner.team else { return "Tied at \(score.blue)" }
        return stopped ? "\(team.name) was ahead" : "\(team.name) wins"
    }

    /// The top few, plus you if you're further down.
    func shortList(_ user: UUID?, limit: Int = 5) -> [Player] {
        guard players.count > limit else { return players }
        let top = Array(players.prefix(limit))
        guard let mine = players.first(where: { $0.userId == user }), !top.contains(mine) else { return top }
        return top + [mine]
    }

    /// Whoever tapped the most, if anyone did.
    var mostTaps: Player? { players.filter { ($0.taps ?? 0) > 0 }.max { $0.taps ?? 0 < $1.taps ?? 0 } }

    /// Only your own result: no other names, no places on a map.
    func shareText(title: String, stopped: Bool) -> String {
        guard let me else { return "\(headline(stopped: stopped)) at \(title) on Game Nite." }
        let mine = score[me.team], theirs = score[me.team.other]
        let how = stopped ? "played" : mine == theirs ? "tied" : mine > theirs ? "won" : "lost"
        let zones = me.zonesTaken == 1 ? "1 zone" : "\(me.zonesTaken) zones"
        return "My team \(how) \(mine) to \(theirs) and I helped take \(zones) at \(title) on Game Nite."
    }
}

extension HotZoneResults {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let score = try c.decodeIfPresent(HotZoneScore.self, forKey: .score) ?? HotZoneScore()
        self.init(winner: try c.decodeIfPresent(Winner.self, forKey: .winner)
                    ?? score.leader.flatMap { Winner(rawValue: $0.rawValue) } ?? .tie,
                  score: score,
                  me: try c.decodeIfPresent(Me.self, forKey: .me),
                  players: try c.decodeIfPresent([Player].self, forKey: .players) ?? [],
                  hotZones: try c.decodeIfPresent([HotCall].self, forKey: .hotZones) ?? [])
    }
}
