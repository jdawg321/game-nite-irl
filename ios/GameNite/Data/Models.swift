import Foundation

enum GameStatus: String, Codable, CaseIterable {
    case draft = "DRAFT", lobby = "LOBBY", preparing = "PREPARING", active = "ACTIVE"
    case paused = "PAUSED", finished = "FINISHED", terminated = "TERMINATED"

    var label: String {
        switch self {
        case .draft: "Upcoming"
        case .lobby: "Lobby open"
        case .preparing: "Starting"
        case .active: "Live now"
        case .paused: "Paused"
        case .finished: "Finished"
        case .terminated: "Stopped"
        }
    }

    var isJoinable: Bool { self == .draft || self == .lobby }
    var isOver: Bool { self == .finished || self == .terminated }
}

enum PlayerRole: String, Codable {
    case pending
    case seeker, hider      // Sardines
    case runner, hunter     // Curfew
    case jailed             // Curfew, when tagged runners go to jail
    case blue, gold         // Hot Zone
    /// A role from a newer version of the game.
    case unknown

    init(from decoder: Decoder) throws {
        self = PlayerRole(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
enum PlayerStatus: String, Codable { case joined, left, removed }

struct Profile: Codable, Equatable {
    let id: UUID
    var displayName: String?
    /// Confirmed 13 or older.
    var ageOk: Bool
    /// Confirmed 18 or older, back when the app was adults-only. No longer asked.
    var isAdult = false
    var rulesAckAt: Date?
    var replayConsent: Bool
    var isOrganizer: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case ageOk = "age_ok"
        case isAdult = "is_adult"
        case rulesAckAt = "rules_ack_at"
        case replayConsent = "replay_consent"
        case isOrganizer = "is_organizer"
    }

    var isComplete: Bool { (ageOk || isAdult) && rulesAckAt != nil && !(displayName ?? "").isEmpty }
}

/// Organizer-set rules (PRD §5). Unknown or missing keys fall back to defaults.
/// One type for every game; `mode` decides the defaults and which keys are sent.
struct GameConfig: Codable, Equatable {
    /// Not part of the saved settings: it comes from the game they belong to.
    private(set) var mode: GameMode = .sardines

    var method = "random"
    var headStart = true
    var headStartMin = 3
    var durationMin = 20
    var accuracyMax = 20
    var capacity = 50
    var minPlayers = 4

    // Sardines
    var hiders = 1
    var reveal = "proximity"
    var revealEveryMin = 2
    var threshold = 15
    var startMode = "manual"
    var seekersSeeSeekers = false
    var hidersSeeSeekers = true
    var distRef = "origin"
    var hiderRank = "separate"
    /// Direction pings: an add-on to any clue type.
    var pingEnabled = false
    var pingEveryMin = 3

    // Curfew
    var hunters = 2
    /// What a tag does: "join" the hunters, or go to "jail" until a runner frees you.
    var onTag = "join"
    /// Off: the light is the whole game area all game long.
    var lightShrinks = true
    /// The last circle's radius, as a percent of the game area's.
    var lightEndPct = 59
    /// Can't be off while lanterns are on: a lantern keeps you out of the hints.
    var hints = false { didSet { if lanterns, !hints { hints = true } } }
    var hintEveryMin = 2
    var lanterns = false { didSet { if lanterns, !hints { hints = true } } }
    var lanternSpots = 2

    // Hot Zone
    /// Spots on the map where a zone can open.
    var zones = 6
    /// Zones open at the same time.
    var zonesLive = 2
    /// Minutes a zone stays open before it moves.
    var zoneOpenMin = 4
    var zoneRadiusM = 20
    /// Seconds a team has to be alone in a zone to take it.
    var takeS = 10

    init(mode: GameMode = .sardines) {
        self.mode = mode
        switch mode {
        case .curfew: headStartMin = 2
        case .hotZone: headStart = false
        case .sardines, .unknown: break
        }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case method, headStart, headStartMin, durationMin, accuracyMax, capacity, minPlayers
        case hiders, reveal, revealEveryMin, threshold, startMode, seekersSeeSeekers, hidersSeeSeekers
        case distRef, hiderRank, pingEnabled, pingEveryMin
        case rules
        case hunters, onTag, lightShrinks, lightEndPct, hints, hintEveryMin, lanterns, lanternSpots
        case zones, zonesLive, zoneOpenMin, zoneRadiusM, takeS
    }

    /// The settings that belong to a game. Only these are sent to the server.
    static func keys(for mode: GameMode) -> [CodingKeys] {
        switch mode {
        case .sardines, .unknown:
            [.hiders, .method, .headStart, .headStartMin, .durationMin, .reveal, .revealEveryMin, .threshold,
             .accuracyMax, .capacity, .minPlayers, .startMode, .seekersSeeSeekers, .hidersSeeSeekers,
             .distRef, .hiderRank, .pingEnabled, .pingEveryMin]
        case .curfew:
            [.rules, .hunters, .method, .headStart, .headStartMin, .durationMin, .onTag, .lightShrinks, .lightEndPct,
             .hints, .hintEveryMin, .lanterns, .lanternSpots, .minPlayers, .capacity, .accuracyMax]
        case .hotZone:
            [.rules, .headStart, .headStartMin, .durationMin, .zones, .zonesLive, .zoneOpenMin, .zoneRadiusM, .takeS, .minPlayers, .capacity, .accuracyMax]
        }
    }

    init(from decoder: Decoder) throws { try self.init(from: decoder, mode: .sardines) }

    /// `Game` decodes its settings with this, since the mode sits next to them.
    init(from decoder: Decoder, mode: GameMode) throws {
        self.init(mode: mode)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let v = try? c.decode(T.self, forKey: key) { value = v }
        }
        read(.hiders, &hiders)
        read(.method, &method)
        read(.headStart, &headStart)
        read(.headStartMin, &headStartMin)
        read(.durationMin, &durationMin)
        read(.reveal, &reveal)
        read(.revealEveryMin, &revealEveryMin)
        read(.threshold, &threshold)
        read(.accuracyMax, &accuracyMax)
        read(.capacity, &capacity)
        read(.minPlayers, &minPlayers)
        read(.startMode, &startMode)
        read(.seekersSeeSeekers, &seekersSeeSeekers)
        read(.hidersSeeSeekers, &hidersSeeSeekers)
        read(.distRef, &distRef)
        read(.hiderRank, &hiderRank)
        read(.pingEnabled, &pingEnabled)
        read(.pingEveryMin, &pingEveryMin)
        read(.hunters, &hunters)
        read(.onTag, &onTag)
        if onTag != "jail" { onTag = "join" }
        read(.lightShrinks, &lightShrinks)
        read(.lightEndPct, &lightEndPct)
        read(.hints, &hints)
        read(.hintEveryMin, &hintEveryMin)
        read(.lanterns, &lanterns)
        read(.lanternSpots, &lanternSpots)
        read(.zones, &zones)
        read(.zonesLive, &zonesLive)
        read(.zoneOpenMin, &zoneOpenMin)
        read(.zoneRadiusM, &zoneRadiusM)
        read(.takeS, &takeS)
        if lanterns { hints = true }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        for key in Self.keys(for: mode) {
            switch key {
            case .hiders: try c.encode(hiders, forKey: key)
            case .method: try c.encode(method, forKey: key)
            case .headStart: try c.encode(headStart, forKey: key)
            case .headStartMin: try c.encode(headStartMin, forKey: key)
            case .durationMin: try c.encode(durationMin, forKey: key)
            case .reveal: try c.encode(reveal, forKey: key)
            case .revealEveryMin: try c.encode(revealEveryMin, forKey: key)
            case .threshold: try c.encode(threshold, forKey: key)
            case .accuracyMax: try c.encode(accuracyMax, forKey: key)
            case .capacity: try c.encode(capacity, forKey: key)
            case .minPlayers: try c.encode(minPlayers, forKey: key)
            case .startMode: try c.encode(startMode, forKey: key)
            case .seekersSeeSeekers: try c.encode(seekersSeeSeekers, forKey: key)
            case .hidersSeeSeekers: try c.encode(hidersSeeSeekers, forKey: key)
            case .distRef: try c.encode(distRef, forKey: key)
            case .hiderRank: try c.encode(hiderRank, forKey: key)
            case .pingEnabled: try c.encode(pingEnabled, forKey: key)
            case .pingEveryMin: try c.encode(pingEveryMin, forKey: key)
            // Always this app's version, whatever the settings were read from.
            case .rules: try c.encode(mode.rulesVersion, forKey: key)
            case .hunters: try c.encode(hunters, forKey: key)
            case .onTag: try c.encode(onTag, forKey: key)
            case .lightShrinks: try c.encode(lightShrinks, forKey: key)
            case .lightEndPct: try c.encode(lightEndPct, forKey: key)
            case .hints: try c.encode(hints, forKey: key)
            case .lanterns: try c.encode(lanterns, forKey: key)
            case .hintEveryMin: try c.encode(hintEveryMin, forKey: key)
            case .lanternSpots: try c.encode(lanternSpots, forKey: key)
            case .zones: try c.encode(zones, forKey: key)
            case .zonesLive: try c.encode(zonesLive, forKey: key)
            case .zoneOpenMin: try c.encode(zoneOpenMin, forKey: key)
            case .zoneRadiusM: try c.encode(zoneRadiusM, forKey: key)
            case .takeS: try c.encode(takeS, forKey: key)
            }
        }
    }

    /// Curfew: tagged runners go to jail instead of joining the hunters.
    var hasJail: Bool { mode == .curfew && onTag == "jail" }

    var hiderMethodText: String {
        switch method {
        case "manual": "picked by the organizer"
        case "volunteer": "volunteers, approved by the organizer"
        default: "chosen at random"
        }
    }

    var revealText: String {
        switch reveal {
        case "continuous": "Shaded hiding area, updates every 30 s"
        case "periodic": "Hiding area shown for 45 s every \(revealEveryMin) min"
        default: "Distance clues (no map pin)"
        }
    }
}

struct Game: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var kind: String
    var startsAt: Date?
    var locationName: String
    var joinCode: String
    var status: GameStatus
    var config: GameConfig
    var startedAt: Date?
    var endedAt: Date?
    var endReason: String?
    var configVersion: Int?
    var startLat: Double?
    var startLng: Double?
    var boundaryM: Int?
    var seekStartsAt: Date?
    var endsAt: Date?
    var pausedAt: Date?
    var pauseReason: String?
    var emergency: Bool?
    var organizerId: UUID?
    var mode: GameMode = .sardines

    enum CodingKeys: String, CodingKey {
        case mode
        case organizerId = "organizer_id"
        case id, title, kind, status, config, emergency
        case configVersion = "config_version"
        case startLat = "start_lat"
        case startLng = "start_lng"
        case boundaryM = "boundary_m"
        case seekStartsAt = "seek_starts_at"
        case endsAt = "ends_at"
        case pausedAt = "paused_at"
        case pauseReason = "pause_reason"
        case startsAt = "starts_at"
        case locationName = "location_name"
        case joinCode = "join_code"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case endReason = "end_reason"
    }

    var whenText: String {
        if kind == "instant" { return "Instant game · now" }
        guard let startsAt else { return "Time to be announced" }
        return Self.when(startsAt)
    }

    /// "Today at 8:00 PM", "Tomorrow at 8:00 PM", "Friday at 8:00 PM", then "Fri, Jan 15 at 8:00 PM".
    static func when(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "Today at \(time)"
        case 1: return "Tomorrow at \(time)"
        case 2...6: return "\(date.formatted(.dateTime.weekday(.wide))) at \(time)"
        default: return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        }
    }
}

extension Game {
    /// Written out because `mode` may be missing (Sardines, from before there were others)
    /// and the settings can't be read without it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let mode = try c.decodeIfPresent(GameMode.self, forKey: .mode) ?? .sardines
        self.init(
            id: try c.decode(UUID.self, forKey: .id),
            title: try c.decode(String.self, forKey: .title),
            kind: try c.decode(String.self, forKey: .kind),
            startsAt: try c.decodeIfPresent(Date.self, forKey: .startsAt),
            locationName: try c.decode(String.self, forKey: .locationName),
            joinCode: try c.decode(String.self, forKey: .joinCode),
            status: try c.decode(GameStatus.self, forKey: .status),
            config: try GameConfig(from: c.superDecoder(forKey: .config), mode: mode),
            startedAt: try c.decodeIfPresent(Date.self, forKey: .startedAt),
            endedAt: try c.decodeIfPresent(Date.self, forKey: .endedAt),
            endReason: try c.decodeIfPresent(String.self, forKey: .endReason),
            configVersion: try c.decodeIfPresent(Int.self, forKey: .configVersion),
            startLat: try c.decodeIfPresent(Double.self, forKey: .startLat),
            startLng: try c.decodeIfPresent(Double.self, forKey: .startLng),
            boundaryM: try c.decodeIfPresent(Int.self, forKey: .boundaryM),
            seekStartsAt: try c.decodeIfPresent(Date.self, forKey: .seekStartsAt),
            endsAt: try c.decodeIfPresent(Date.self, forKey: .endsAt),
            pausedAt: try c.decodeIfPresent(Date.self, forKey: .pausedAt),
            pauseReason: try c.decodeIfPresent(String.self, forKey: .pauseReason),
            emergency: try c.decodeIfPresent(Bool.self, forKey: .emergency),
            organizerId: try c.decodeIfPresent(UUID.self, forKey: .organizerId),
            mode: mode)
    }
}

struct PlayerName: Codable, Equatable {
    var displayName: String?
    enum CodingKeys: String, CodingKey { case displayName = "display_name" }
}

struct Player: Codable, Identifiable, Equatable {
    let gameId: UUID
    let userId: UUID
    var status: PlayerStatus
    var ready: Bool
    var volunteer: Bool
    /// How-to-play progress. nil until opened, or on an older app version.
    var rules: RulesState? = nil
    var joinedAt: Date
    var profile: PlayerName?

    var id: UUID { userId }
    var name: String { profile?.displayName ?? "Player" }

    enum CodingKeys: String, CodingKey {
        case status, ready, volunteer, rules, profile
        case gameId = "game_id"
        case userId = "user_id"
        case joinedAt = "joined_at"
    }
}

/// A membership row with its game embedded, used to find the game you're currently in.
struct Membership: Codable {
    let gameId: UUID
    let status: PlayerStatus
    let joinedAt: Date
    let game: Game

    enum CodingKeys: String, CodingKey {
        case status, game
        case gameId = "game_id"
        case joinedAt = "joined_at"
    }
}

struct RoleRow: Codable, Equatable {
    let gameId: UUID
    let userId: UUID
    var role: PlayerRole
    enum CodingKeys: String, CodingKey {
        case role
        case gameId = "game_id"
        case userId = "user_id"
    }
}

struct AuditEntry: Codable, Identifiable, Equatable {
    let id: Int
    let action: String
    let detail: [String: AnyJSONValue]?
    let at: Date

    var title: String { action.replacingOccurrences(of: "_", with: " ").capitalized }
    var reason: String? {
        if case .string(let r)? = detail?["reason"] { return r }
        return nil
    }
}

/// Minimal JSON value for reading audit details.
enum AnyJSONValue: Codable, Equatable {
    case string(String), number(Double), bool(Bool), other

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .string(s) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else { self = .other }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .other: try c.encodeNil()
        }
    }
}

// MARK: - Live game (Stage 2)

/// A position the server decided you may see.
struct VisiblePosition: Codable, Identifiable, Equatable {
    let userId: UUID
    let displayName: String?
    let lat: Double
    let lng: Double
    let accuracyM: Double
    let recordedAt: Date
    let stale: Bool
    /// "me", "hiding" or "seeker"
    let grp: String
    let outOfBounds: Bool

    var id: UUID { userId }

    enum CodingKeys: String, CodingKey {
        case lat, lng, stale, grp
        case userId = "user_id"
        case displayName = "display_name"
        case accuracyM = "accuracy_m"
        case recordedAt = "recorded_at"
        case outOfBounds = "out_of_bounds"
    }
}

/// What the server tells you about where the hiding group is.
struct Clue: Codable, Equatable {
    /// countdown, head_start, hiding, proximity, area, periodic_hidden, no_signal, paused, over
    let mode: String
    var band: String?
    var lat: Double?
    var lng: Double?
    var radiusM: Double?
    var nextInS: Int?
    var seekStartsAt: Date?
    var endsAt: Date?
    var reason: String?
    var emergency: Bool?

    enum CodingKeys: String, CodingKey {
        case mode, band, lat, lng, reason, emergency
        case radiusM = "radius_m"
        case nextInS = "next_in_s"
        case seekStartsAt = "seek_starts_at"
        case endsAt = "ends_at"
    }

    var bandText: String {
        switch band {
        case "very_close": "Very close · under 80 ft"
        case "close": "Close · 80–250 ft"
        case "warm": "Getting warm · 250–650 ft"
        case "far": "Far · over 650 ft"
        default: "Waiting for your GPS"
        }
    }
}

enum FindStatus: String, Codable { case confirming, verified, review, rejected }

struct Find: Codable, Identifiable, Equatable {
    let id: UUID
    let gameId: UUID
    let seekerId: UUID
    let accuracyM: Double
    let distanceM: Double?
    var status: FindStatus
    var reason: String?
    let createdAt: Date
    var seeker: PlayerName?

    var seekerName: String { seeker?.displayName ?? "A seeker" }

    enum CodingKeys: String, CodingKey {
        case id, status, reason, seeker
        case gameId = "game_id"
        case seekerId = "seeker_id"
        case accuracyM = "accuracy_m"
        case distanceM = "distance_m"
        case createdAt = "created_at"
    }
}

struct FindResult: Codable, Equatable {
    /// confirming, review, too_far
    let result: String
    var findId: UUID?
    var distanceBand: String?
    enum CodingKeys: String, CodingKey {
        case result
        case findId = "find_id"
        case distanceBand = "distance_band"
    }
}

struct ResultRow: Codable, Identifiable, Equatable {
    let userId: UUID
    let displayName: String?
    /// hider, found, unfinished
    let category: String
    let place: Int?
    let shared: Bool
    let foundAt: Date?
    let bestDistanceM: Double?

    var id: UUID { userId }
    var name: String { displayName ?? "Player" }

    enum CodingKeys: String, CodingKey {
        case category, place, shared
        case userId = "user_id"
        case displayName = "display_name"
        case foundAt = "found_at"
        case bestDistanceM = "best_distance_m"
    }

    var placeText: String {
        guard let place else { return "–" }
        return shared ? "T-\(place)" : "\(place)"
    }
}

enum Ordinal {
    static func string(_ n: Int) -> String {
        let suffix: String
        switch (n % 100, n % 10) {
        case (11...13, _): suffix = "th"
        case (_, 1): suffix = "st"
        case (_, 2): suffix = "nd"
        case (_, 3): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }
}

// MARK: - Game phase (from timestamps, never from a missed status update)

/// Where a started game is right now, worked out from its start / seek / end
/// times so every phone shows the same countdown even if a status update is missed.
enum GamePhase: Equatable {
    /// The 10 s countdown right after the organizer taps Start.
    case getReady(until: Date)
    /// Hiders hide; seekers wait at the start point.
    case headStart(until: Date, from: Date)
    /// Seekers are looking.
    case seeking(until: Date)
    case paused
    /// Time's up; the server is wrapping the game up.
    case ending
    case notStarted

    static let countdownSeconds: TimeInterval = 10

    static func at(_ now: Date, game: Game) -> GamePhase {
        if game.status == .paused { return .paused }
        guard let started = game.startedAt else { return .notStarted }
        let ready = started.addingTimeInterval(countdownSeconds)
        if now < ready { return .getReady(until: ready) }
        if let seek = game.seekStartsAt, now < seek { return .headStart(until: seek, from: ready) }
        if let end = game.endsAt, now < end { return .seeking(until: end) }
        return .ending
    }

    var isBeforeSeeking: Bool {
        switch self {
        case .getReady, .headStart: true
        default: false
        }
    }

    /// 0…1 progress through the current countdown (for the progress bar).
    func progress(at now: Date) -> Double {
        switch self {
        case .getReady(let until):
            return 1 - max(0, min(1, until.timeIntervalSince(now) / Self.countdownSeconds))
        case .headStart(let until, let from):
            let total = until.timeIntervalSince(from)
            guard total > 0 else { return 1 }
            return max(0, min(1, now.timeIntervalSince(from) / total))
        default:
            return 0
        }
    }

    var target: Date? {
        switch self {
        case .getReady(let d), .seeking(let d): d
        case .headStart(let d, _): d
        default: nil
        }
    }
}

// MARK: - Direction pings & end reveal

/// The server's ping state for a seeker: when the next ping fires and, while a
/// ping is showing (15 s), the compass bearing toward the hiding group.
struct PingInfo: Codable, Equatable {
    var enabled: Bool
    var firedAt: Date?
    var activeUntil: Date?
    var nextAt: Date?
    /// Degrees clockwise from true north.
    var bearing: Double?

    enum CodingKeys: String, CodingKey {
        case enabled, bearing
        case firedAt = "fired_at"
        case activeUntil = "active_until"
        case nextAt = "next_at"
    }

    static let showSeconds: TimeInterval = 15
}

enum PingMath {
    /// Scale of the arrow + circle: starts at full size and shrinks linearly to
    /// `minScale` over the 15 s a ping shows (the circle and arrow keep their ratio).
    static let minScale: Double = 0.18

    static func scale(firedAt: Date, now: Date) -> Double {
        let t = max(0, min(1, now.timeIntervalSince(firedAt) / PingInfo.showSeconds))
        return 1 - (1 - minScale) * t
    }

    /// Arrow rotation on screen: the bearing relative to where the phone points.
    /// Without a compass heading, the arrow is drawn relative to north.
    static func rotation(bearing: Double, heading: Double?) -> Double {
        let r = (bearing - (heading ?? 0)).truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }
}

struct RevealPoint: Codable, Equatable {
    var name: String?
    let lat: Double
    let lng: Double
}

/// Where the hiding group ended and how far you were, once the game is over.
struct RevealInfo: Codable, Equatable {
    var hiders: [RevealPoint]
    var me: RevealPoint?
    var distanceM: Double?
    var bestDistanceM: Double?
    var found: Bool
    var wasHider: Bool
    var nearestSeekerM: Double?

    enum CodingKeys: String, CodingKey {
        case hiders, me, found
        case distanceM = "distance_m"
        case bestDistanceM = "best_distance_m"
        case wasHider = "was_hider"
        case nearestSeekerM = "nearest_seeker_m"
    }
}

// MARK: - Units

/// Distances are stored in meters; everything on screen is feet or miles.
enum Dist {
    static func feet(_ meters: Double) -> Double { meters * 3.28084 }

    /// "15 ft", "470 ft", "0.4 mi", "1.9 mi". Under 1,000 ft shows feet
    /// (to the nearest 10 above 100 ft), otherwise miles to one decimal.
    static func text(_ meters: Double) -> String {
        let ft = feet(meters)
        if ft < 100 { return "\(Int(ft.rounded())) ft" }
        if ft < 1000 { return "\(Int((ft / 10).rounded()) * 10) ft" }
        return String(format: "%.1f mi", ft / 5280)
    }

    static func text(_ meters: Int) -> String { text(Double(meters)) }
}
