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
struct HotZoneState: Codable, Equatable {
    struct Me: Codable, Equatable {
        var team: HotZoneTeam
        var zoneId: Int?
        var zonesTaken = 0
        var zoneTimeS: Double = 0

        enum CodingKeys: String, CodingKey {
            case team
            case zoneId = "zone_id"
            case zonesTaken = "zones_taken"
            case zoneTimeS = "zone_time_s"
        }
    }

    struct Zone: Codable, Equatable, Identifiable {
        let id: Int
        var name: String
        var lat: Double
        var lng: Double
        var radiusM: Double
        var owner: HotZoneTeam?
        /// The team with more players inside right now, on its way to taking it.
        var taking: HotZoneTeam?
        /// Seconds they have led for, when the server answered.
        var takingS: Double = 0
        /// Both teams have someone inside.
        var contested = false
        var hot = false
        /// Players inside. Only for the zone you stand in, or a watching organizer.
        var blue: Int?
        var gold: Int?

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

        func count(_ team: HotZoneTeam) -> Int? { team == .blue ? blue : gold }

        enum CodingKeys: String, CodingKey {
            case id, name, lat, lng, owner, taking, contested, hot, blue, gold
            case radiusM = "radius_m"
            case takingS = "taking_s"
        }
    }

    struct Hot: Codable, Equatable {
        var zoneId: Int
        var calledBy: HotZoneTeam?
        /// Seconds of play when it cools down.
        var untilS: Double

        enum CodingKeys: String, CodingKey {
            case zoneId = "zone_id"
            case calledBy = "called_by"
            case untilS = "until_s"
        }
    }

    struct Tally: Codable, Equatable {
        var zoneId: Int
        var votes: Int
        enum CodingKeys: String, CodingKey { case votes; case zoneId = "zone_id" }
    }

    struct Vote: Codable, Equatable {
        var round: Int
        var team: HotZoneTeam
        var closesAtS: Double
        /// Both only come to the voting team.
        var myVote: Int?
        var tally: [Tally]?

        func votes(for zone: Int) -> Int { tally?.first { $0.zoneId == zone }?.votes ?? 0 }

        enum CodingKeys: String, CodingKey {
            case round, team, tally
            case closesAtS = "closes_at_s"
            case myVote = "my_vote"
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
    var zones: [Zone] = []
    var hot: Hot?
    var nextVoteS: Double?
    var vote: Vote?
    var people: [Person] = []

    enum CodingKeys: String, CodingKey {
        case me, score, teams, zones, hot, vote, people
        case nextVoteS = "next_vote_s"
    }

    func zone(_ id: Int?) -> Zone? { id.flatMap { id in zones.first { $0.id == id } } }
    /// The zone you're standing in.
    var myZone: Zone? { zone(me?.zoneId) }

    // Between updates the phone counts on by itself, so anything past its time is ignored
    // until the server catches up.

    func hot(at elapsed: Double) -> Hot? { hot.flatMap { $0.untilS > elapsed ? $0 : nil } }
    func isHot(_ zone: Zone, at elapsed: Double) -> Bool { hot(at: elapsed)?.zoneId == zone.id }

    /// When something is due to change by itself, in seconds of play, so the phone can ask
    /// right then instead of up to 3 s late.
    func nextChange(after elapsed: Double, takeS: Double, updatedAt: Double) -> Double? {
        let takes = zones.filter { $0.taking != nil }.map { updatedAt + takeS - $0.takingS }
        return ([hot?.untilS, vote?.closesAtS, nextVoteS].compactMap { $0 } + takes).filter { $0 > elapsed }.min()
    }
}

extension HotZoneState.Me {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(team: try c.decode(HotZoneTeam.self, forKey: .team),
                  zoneId: try c.decodeIfPresent(Int.self, forKey: .zoneId),
                  zonesTaken: try c.decodeIfPresent(Int.self, forKey: .zonesTaken) ?? 0,
                  zoneTimeS: try c.decodeIfPresent(Double.self, forKey: .zoneTimeS) ?? 0)
    }
}

extension HotZoneState.Zone {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(Int.self, forKey: .id),
                  name: try c.decode(String.self, forKey: .name),
                  lat: try c.decode(Double.self, forKey: .lat),
                  lng: try c.decode(Double.self, forKey: .lng),
                  radiusM: try c.decode(Double.self, forKey: .radiusM),
                  owner: try c.decodeIfPresent(HotZoneTeam.self, forKey: .owner),
                  taking: try c.decodeIfPresent(HotZoneTeam.self, forKey: .taking),
                  takingS: try c.decodeIfPresent(Double.self, forKey: .takingS) ?? 0,
                  contested: try c.decodeIfPresent(Bool.self, forKey: .contested) ?? false,
                  hot: try c.decodeIfPresent(Bool.self, forKey: .hot) ?? false,
                  blue: try c.decodeIfPresent(Int.self, forKey: .blue),
                  gold: try c.decodeIfPresent(Int.self, forKey: .gold))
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
                  teams: try c.decodeIfPresent(HotZoneScore.self, forKey: .teams) ?? HotZoneScore(),
                  zones: try c.decodeIfPresent([Zone].self, forKey: .zones) ?? [],
                  hot: try c.decodeIfPresent(Hot.self, forKey: .hot),
                  nextVoteS: try c.decodeIfPresent(Double.self, forKey: .nextVoteS),
                  vote: try c.decodeIfPresent(Vote.self, forKey: .vote),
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

        enum CodingKeys: String, CodingKey {
            case team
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

        var id: UUID { userId }

        enum CodingKeys: String, CodingKey {
            case name, team, place
            case userId = "user_id"
            case zonesTaken = "zones_taken"
            case zoneTimeS = "zone_time_s"
        }
    }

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
