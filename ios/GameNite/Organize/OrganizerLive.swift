import CoreLocation
import Foundation
import Supabase

/// What the organizer's map needs from mode_state when they aren't playing. Only the fields
/// shown on that map, all optional where the server may leave them out.
struct OrganizerLive: Equatable {
    var common: ModeCommon
    var receivedAt: Date
    var curfew: OrganizerCurfew?
    var hotZone: OrganizerHotZone?

    /// nil when the game hasn't started.
    static func decode(_ data: Data, at date: Date = .now) throws -> OrganizerLive? {
        let decoder = PostgrestClient.Configuration.jsonDecoder
        guard let c = try decoder.decode(ModeCommon?.self, from: data) else { return nil }
        let bare = c.phase == .paused || c.phase == .over
        return OrganizerLive(
            common: c, receivedAt: date,
            curfew: c.mode == .curfew && !bare ? try decoder.decode(OrganizerCurfew.self, from: data) : nil,
            hotZone: c.mode == .hotZone && !bare ? try decoder.decode(OrganizerHotZone.self, from: data) : nil)
    }

    func elapsed(at date: Date) -> Double { ModeStore.elapsed(common, receivedAt: receivedAt, at: date) }
    func remaining(at date: Date) -> Double { max(0, common.durationS - max(0, elapsed(at: date))) }
}

struct OrganizerPerson: Codable, Identifiable, Equatable {
    let userId: UUID
    var name: String?
    var lat: Double
    var lng: Double
    /// "hunter", "runner", "blue" or "gold".
    var group: String
    var stale: Bool?
    var outside: Bool?

    var id: UUID { userId }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    var isStale: Bool { stale ?? false }

    enum CodingKeys: String, CodingKey {
        case name, lat, lng, group, stale, outside
        case userId = "user_id"
    }
}

struct OrganizerCircle: Codable, Equatable {
    var lat: Double
    var lng: Double
    var radiusM: Double

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

    enum CodingKeys: String, CodingKey {
        case lat, lng
        case radiusM = "radius_m"
    }
}

struct OrganizerCurfew: Codable, Equatable {
    struct Light: Codable, Equatable {
        var start: OrganizerCircle
        var end: OrganizerCircle
        var holdS: Double
        var shrinkS: Double

        enum CodingKeys: String, CodingKey {
            case start, end
            case holdS = "hold_s"
            case shrinkS = "shrink_s"
        }

        /// 0 while the light is full, 1 once it has stopped shrinking.
        func progress(_ elapsed: Double) -> Double {
            guard shrinkS > 0 else { return elapsed >= holdS ? 1 : 0 }
            return min(1, max(0, (elapsed - holdS) / shrinkS))
        }

        func circle(_ elapsed: Double) -> OrganizerCircle {
            let t = progress(elapsed)
            return OrganizerCircle(lat: start.lat + (end.lat - start.lat) * t,
                                   lng: start.lng + (end.lng - start.lng) * t,
                                   radiusM: start.radiusM + (end.radiusM - start.radiusM) * t)
        }

        func text(_ elapsed: Double) -> String {
            if elapsed < holdS { return "The light shrinks in \(GameSetup.clock(holdS - max(0, elapsed)))" }
            if elapsed < holdS + shrinkS { return "The light stops shrinking in \(GameSetup.clock(holdS + shrinkS - elapsed))" }
            return "The light has stopped shrinking"
        }
    }

    struct Lantern: Codable, Equatable {
        var lat: Double
        var lng: Double
        var spotsLeft: Int?
        var endsAtS: Double?

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

        enum CodingKeys: String, CodingKey {
            case lat, lng
            case spotsLeft = "spots_left"
            case endsAtS = "ends_at_s"
        }
    }

    struct Hint: Codable, Equatable {
        var lat: Double
        var lng: Double
        var radiusM: Double
        var atS: Double?

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

        enum CodingKeys: String, CodingKey {
            case lat, lng
            case radiusM = "radius_m"
            case atS = "at_s"
        }
    }

    struct Counts: Codable, Equatable { var runners: Int; var hunters: Int }

    var light: Light?
    var lantern: Lantern?
    var nextLanternS: Double?
    var counts: Counts?
    var hint: Hint?
    var nextHintS: Double?
    var people: [OrganizerPerson]?
    /// Players whose phone never sent a location, so they aren't on the map.
    var noLocation: [CurfewName]?

    enum CodingKeys: String, CodingKey {
        case light, lantern, counts, hint, people
        case noLocation = "no_location"
        case nextLanternS = "next_lantern_s"
        case nextHintS = "next_hint_s"
    }

    var everyone: [OrganizerPerson] { people ?? [] }
    var outside: [OrganizerPerson] { everyone.filter { $0.outside == true && $0.group == "runner" } }

    /// A hint stays up for a minute, even if the next update is late.
    static let hintShowsS = 60.0

    func hint(at elapsed: Double) -> Hint? {
        guard let hint else { return nil }
        guard let at = hint.atS else { return hint }
        return elapsed < at + Self.hintShowsS ? hint : nil
    }

    func lantern(at elapsed: Double) -> Lantern? {
        guard let lantern, lantern.endsAtS.map({ elapsed < $0 }) ?? true else { return nil }
        return lantern
    }
}

struct OrganizerHotZone: Codable, Equatable {
    struct Pair: Codable, Equatable { var blue: Int; var gold: Int }

    struct Zone: Codable, Equatable, Identifiable {
        let id: Int
        var name: String
        var lat: Double
        var lng: Double
        var radiusM: Double
        var owner: String?
        var taking: String?
        var takingS: Double?
        var contested: Bool?
        var hot: Bool?
        var blue: Int?
        var gold: Int?

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
        var isHot: Bool { hot ?? false }

        enum CodingKeys: String, CodingKey {
            case id, name, lat, lng, owner, taking, contested, hot, blue, gold
            case radiusM = "radius_m"
            case takingS = "taking_s"
        }

        /// Who has it and what's happening there, in words.
        var statusText: String {
            var parts = [owner.map { "\(OrganizerHotZone.teamName($0)) has it" } ?? "Nobody has it"]
            // Contested means both teams have someone inside, so one can still be taking it.
            if let taking, taking != owner {
                parts.append("\(OrganizerHotZone.teamName(taking)) is taking it")
            } else if contested == true {
                parts.append("both teams are inside")
            }
            return parts.joined(separator: " · ")
        }
    }

    struct Vote: Codable, Equatable {
        var team: String
        var closesAtS: Double

        enum CodingKeys: String, CodingKey {
            case team
            case closesAtS = "closes_at_s"
        }
    }

    struct Hot: Codable, Equatable {
        var zoneId: Int
        var untilS: Double

        enum CodingKeys: String, CodingKey {
            case zoneId = "zone_id"
            case untilS = "until_s"
        }
    }

    var score: Pair?
    var teams: Pair?
    var zones: [Zone]?
    var hot: Hot?
    var vote: Vote?
    var nextVoteS: Double?
    var people: [OrganizerPerson]?

    enum CodingKeys: String, CodingKey {
        case score, teams, zones, hot, vote, people
        case nextVoteS = "next_vote_s"
    }

    static func teamName(_ team: String) -> String { team == "gold" ? "Gold" : "Blue" }

    /// What the hot zone is up to right now.
    func moment(at elapsed: Double) -> String {
        if let vote, elapsed < vote.closesAtS {
            return "\(Self.teamName(vote.team)) is picking the hot zone: \(GameSetup.clock(vote.closesAtS - elapsed))"
        }
        if let hot, elapsed < hot.untilS, let zone = zones?.first(where: { $0.id == hot.zoneId }) {
            return "\(zone.name) is hot for \(GameSetup.clock(hot.untilS - elapsed))"
        }
        if let nextVoteS, nextVoteS > elapsed { return "Next vote in \(GameSetup.clock(nextVoteS - elapsed))" }
        return "No more votes this game"
    }
}
