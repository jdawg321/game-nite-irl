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
    /// "hunter", "runner", "jailed", "blue" or "gold".
    var group: String
    var stale: Bool?
    var outside: Bool?
    /// Off for people whose name would cover something on the map. Not from the server.
    var showsName = true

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

    struct Counts: Codable, Equatable {
        /// Runners who are free.
        var runners: Int
        var hunters: Int
        /// Only in games with a jail.
        var jailed: Int?
    }

    /// The settings this game is played with. Missing means the way version 1 games worked.
    struct Rules: Codable, Equatable {
        var onTag: String?
        var lightShrinks: Bool?

        enum CodingKeys: String, CodingKey {
            case onTag = "on_tag"
            case lightShrinks = "light_shrinks"
        }
    }

    struct Jail: Codable, Equatable {
        struct Person: Codable, Equatable, Identifiable {
            let userId: UUID
            var name: String?
            var sinceS: Double?
            /// Has reached the jail, so they can be freed.
            var arrived: Bool?

            var id: UUID { userId }

            enum CodingKeys: String, CodingKey {
                case name, arrived
                case userId = "user_id"
                case sinceS = "since_s"
            }

            func text(_ elapsed: Double) -> String {
                let time = sinceS.map { " · \(GameSetup.clock(max(0, elapsed - $0)))" } ?? ""
                return (arrived == true ? "In jail" : "On the way") + time
            }
        }

        var lat: Double
        var lng: Double
        var radiusM: Double?
        var people: [Person]?

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

        enum CodingKeys: String, CodingKey {
            case lat, lng, people
            case radiusM = "radius_m"
        }
    }

    var rules: Rules?
    var jail: Jail?
    var light: Light?
    var lantern: Lantern?
    var nextLanternS: Double?
    var counts: Counts?
    var hint: Hint?
    var nextHintS: Double?
    var people: [OrganizerPerson]?
    /// Players whose phone never sent a location, so they aren't on the map.
    var noLocation: [CurfewName]?
    /// People in jail whose tag can be taken back. Only sent to an organizer who's playing as a
    /// hunter, because hunters don't get the jail's list.
    var undo: [UUID]?

    enum CodingKeys: String, CodingKey {
        case rules, jail, light, lantern, counts, hint, people, undo
        case noLocation = "no_location"
        case nextLanternS = "next_lantern_s"
        case nextHintS = "next_hint_s"
    }

    var everyone: [OrganizerPerson] { people ?? [] }
    var hasJail: Bool { rules?.onTag == "jail" || jail != nil }
    /// Longest in jail first.
    var jailed: [Jail.Person] { (jail?.people ?? []).sorted { ($0.sinceS ?? 0) < ($1.sinceS ?? 0) } }
    func canUndo(_ player: UUID) -> Bool { jailed.contains { $0.userId == player } || undo?.contains(player) == true }
    var lightShrinks: Bool { rules?.lightShrinks ?? true }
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

    /// Both teams are inside and tapping for it. -100 is Gold's end, 100 is Blue's.
    struct Battle: Codable, Equatable {
        var meter: Double

        /// Blue's part of the bar.
        var blueShare: Double { min(1, max(0, (meter + 100) / 200)) }
        var leader: String? { meter > 0 ? "blue" : meter < 0 ? "gold" : nil }
    }

    /// A zone that's live now.
    struct Zone: Codable, Equatable, Identifiable {
        let id: Int
        var name: String
        var lat: Double
        var lng: Double
        var radiusM: Double
        var owner: String?
        var taking: String?
        var takingS: Double?
        var openedS: Double?
        var closesS: Double?
        var battle: Battle?
        var blue: Int?
        var gold: Int?

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

        enum CodingKeys: String, CodingKey {
            case id, name, lat, lng, owner, taking, battle, blue, gold
            case radiusM = "radius_m"
            case takingS = "taking_s"
            case openedS = "opened_s"
            case closesS = "closes_s"
        }

        /// Who has it and what's happening there, in words.
        var statusText: String {
            var parts = [owner.map { "\(OrganizerHotZone.teamName($0)) has it" } ?? "Nobody has it"]
            if let battle {
                parts.append("tap battle, " + (battle.leader.map { "\(OrganizerHotZone.teamName($0)) is ahead" } ?? "even"))
            } else if let taking, taking != owner {
                parts.append("\(OrganizerHotZone.teamName(taking)) is taking it")
            }
            return parts.joined(separator: " · ")
        }

        /// Time until it closes, or nil when it stays open to the end of the game.
        func closesIn(_ elapsed: Double, duration: Double) -> Double? {
            guard let closesS, closesS < duration else { return nil }
            return max(0, closesS - elapsed)
        }
    }

    /// A place on the map that isn't live now.
    struct Spot: Codable, Equatable, Identifiable {
        let id: Int
        var name: String
        var lat: Double
        var lng: Double

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    }

    struct Vote: Codable, Equatable {
        struct Tally: Codable, Equatable {
            var zoneId: Int
            var votes: Int

            enum CodingKeys: String, CodingKey {
                case votes
                case zoneId = "zone_id"
            }
        }

        var team: String
        var closesAtS: Double
        var closingZoneId: Int?
        var tally: [Tally]?
        var voted: Int?
        var voters: Int?

        enum CodingKeys: String, CodingKey {
            case team, tally, voted, voters
            case closesAtS = "closes_at_s"
            case closingZoneId = "closing_zone_id"
        }
    }

    struct Opened: Codable, Equatable {
        var zoneId: Int
        var calledBy: String?
        var openedS: Double?

        enum CodingKeys: String, CodingKey {
            case zoneId = "zone_id"
            case calledBy = "called_by"
            case openedS = "opened_s"
        }
    }

    var score: Pair?
    var teams: Pair?
    var zones: [Zone]?
    var spots: [Spot]?
    var vote: Vote?
    var nextVoteS: Double?
    var lastOpened: Opened?
    var people: [OrganizerPerson]?

    enum CodingKeys: String, CodingKey {
        case score, teams, zones, spots, vote, people
        case nextVoteS = "next_vote_s"
        case lastOpened = "last_opened"
    }

    static func teamName(_ team: String) -> String { team == "gold" ? "Gold" : "Blue" }

    func name(_ id: Int?) -> String? {
        guard let id else { return nil }
        return zones?.first { $0.id == id }?.name ?? spots?.first { $0.id == id }?.name
    }

    func openVote(at elapsed: Double) -> Vote? { vote.flatMap { elapsed < $0.closesAtS ? $0 : nil } }

    /// The next move, in a few words.
    func moment(at elapsed: Double) -> String {
        if let vote = openVote(at: elapsed) {
            return "\(Self.teamName(vote.team)) is picking the next zone: \(GameSetup.clock(vote.closesAtS - elapsed))"
        }
        if let nextVoteS, nextVoteS > elapsed { return "Next vote in \(GameSetup.clock(nextVoteS - elapsed))" }
        return "No more votes. These zones stay open to the end."
    }

    /// "Bridge 3 · Slide 1", most votes first.
    func tallyText(_ vote: Vote) -> String? {
        let rows = (vote.tally ?? []).filter { $0.votes > 0 }.sorted { $0.votes > $1.votes }
            .compactMap { t in name(t.zoneId).map { "\($0) \(t.votes)" } }
        return rows.isEmpty ? nil : rows.joined(separator: " · ")
    }

    static let openedShowsS = 60.0

    /// "Blue called Bridge", for a minute after it opened.
    func openedText(at elapsed: Double) -> String? {
        guard let o = lastOpened, let zone = name(o.zoneId), elapsed < (o.openedS ?? -.infinity) + Self.openedShowsS else { return nil }
        return o.calledBy.map { "\(Self.teamName($0)) called \(zone)" } ?? "\(zone) just opened"
    }
}
