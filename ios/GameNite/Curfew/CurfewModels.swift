import CoreLocation
import Foundation

/// Curfew's own part of mode_state. Every time ending in `_s` is seconds of play, so
/// pauses never count. Missing keys are fine: during the countdown most aren't there yet.
struct CurfewState: Codable, Equatable {
    /// nil for an organizer who is watching.
    var me: Me?
    var light: CurfewLight?
    var lantern: Lantern?
    var nextLanternS: Double?
    var counts: Counts?
    /// Hunters and a watching organizer only.
    var hint: Hint?
    var nextHintS: Double?
    /// Runners only: the current hunters, for "Who tagged you?".
    var taggers: [CurfewName] = []
    var people: [Person] = []
    /// Hunters only: runners whose phone never sent a location, so they have no dot.
    var noLocation: [CurfewName] = []
    /// What the organizer turned on. nil from a server that doesn't say; `CurfewSetup` fills the gaps.
    var rules: Rules?
    /// Only in games with a jail. Hunters get the place, but not who's in it.
    var jail: Jail?

    /// Everyone this phone already shows as a hunter: runners get the list for "Who tagged
    /// you?", hunters see each other, and you know your own side.
    func knownHunters(me id: UUID?) -> Set<UUID> {
        var ids = Set(taggers.map(\.userId) + people.filter { $0.group == "hunter" }.map(\.userId))
        if let id, me?.role == .hunter { ids.insert(id) }
        return ids
    }

    enum CodingKeys: String, CodingKey {
        case me, light, lantern, counts, hint, taggers, people, rules, jail
        case noLocation = "no_location"
        case nextLanternS = "next_lantern_s"
        case nextHintS = "next_hint_s"
    }

    struct Me: Codable, Equatable {
        var role: PlayerRole
        var startedAs: PlayerRole?
        var tags = 0
        var taggedAtS: Double?
        var unseenUntilS: Double?
        var outside = false
        var outsideS: Double = 0
        /// Outside too long: hunters see you live.
        var exposed = false
        var lanternProgressS: Double = 0
        var jailedAtS: Double?
        /// The server has a fresh location for you at the jail, so you can be freed.
        var atJail = false
        /// Just broken out: nobody can tag you before this second of play.
        var safeUntilS: Double?
        /// A hunter who has been standing by the jail.
        var tooClose = false
        /// How many people you've broken out.
        var rescues = 0
        /// Only while you're a free runner in the jail circle.
        var rescue: Rescue?

        enum CodingKeys: String, CodingKey {
            case role, tags, outside, exposed
            case startedAs = "started_as"
            case taggedAtS = "tagged_at_s"
            case unseenUntilS = "unseen_until_s"
            case outsideS = "outside_s"
            case lanternProgressS = "lantern_progress_s"
            case rescues, rescue
            case jailedAtS = "jailed_at_s"
            case atJail = "at_jail"
            case safeUntilS = "safe_until_s"
            case tooClose = "too_close"
        }

        /// Seconds until you can be tagged again, or nil when you already can.
        func safeLeft(at el: Double) -> Double? { safeUntilS.flatMap { $0 > el ? $0 - el : nil } }
    }

    struct Rules: Codable, Equatable {
        var onTag: String?
        var lightShrinks: Bool?
        var hints: Bool?
        var lanterns: Bool?
        enum CodingKeys: String, CodingKey {
            case hints, lanterns
            case onTag = "on_tag"
            case lightShrinks = "light_shrinks"
        }
    }

    struct Rescue: Codable, Equatable {
        /// Who you picked. nil means whoever has been in jail longest.
        var target: UUID?
        var progressS: Double = 0
        var needS: Double = CurfewRules.rescueS
        /// You just freed someone: step out before you can free another.
        var mustLeave = false

        enum CodingKeys: String, CodingKey {
            case target
            case progressS = "progress_s"
            case needS = "need_s"
            case mustLeave = "must_leave"
        }

        /// Counts on between updates, but only the server can finish it.
        func progress(sinceUpdate: Double) -> Double { min(progressS + min(max(0, sinceUpdate), 4), needS) }
    }

    struct Jail: Codable, Equatable {
        var lat: Double
        var lng: Double
        var radiusM: Double = 15
        var people: [Inmate] = []

        enum CodingKeys: String, CodingKey { case lat, lng, people; case radiusM = "radius_m" }

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
        /// Who can be freed right now, longest in jail first.
        var arrived: [Inmate] { people.filter(\.arrived).sorted { $0.sinceS < $1.sinceS } }
        var onTheWay: [Inmate] { people.filter { !$0.arrived }.sorted { $0.sinceS < $1.sinceS } }
        /// Who goes free next: your pick if they're here, or else whoever has waited longest.
        func next(_ target: UUID?) -> Inmate? { arrived.first { $0.userId == target } ?? arrived.first }
    }

    struct Inmate: Codable, Equatable, Identifiable {
        var userId: UUID
        var name: String?
        var sinceS: Double = 0
        var arrived = false
        enum CodingKeys: String, CodingKey { case name, arrived; case userId = "user_id"; case sinceS = "since_s" }
        var id: UUID { userId }
        var displayName: String { name ?? "Player" }
    }

    struct Lantern: Codable, Equatable {
        var n: Int
        var lat: Double
        var lng: Double
        var radiusM: Double
        var dwellS: Double
        var spotsLeft: Int
        var litAtS: Double
        var endsAtS: Double

        enum CodingKeys: String, CodingKey {
            case n, lat, lng
            case radiusM = "radius_m"
            case dwellS = "dwell_s"
            case spotsLeft = "spots_left"
            case litAtS = "lit_at_s"
            case endsAtS = "ends_at_s"
        }

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
        /// Still burning. Phones work this out themselves so it goes out on time.
        func isLit(at el: Double) -> Bool { spotsLeft > 0 && el >= litAtS && el < endsAtS }
    }

    struct Counts: Codable, Equatable {
        /// Free runners only.
        var runners: Int
        var hunters: Int
        var jailed = 0
    }

    /// Somewhere in this circle was a runner. Never says who.
    struct Hint: Codable, Equatable {
        var lat: Double
        var lng: Double
        var radiusM: Double
        var atS: Double

        enum CodingKeys: String, CodingKey {
            case lat, lng
            case radiusM = "radius_m"
            case atS = "at_s"
        }

        static let showSeconds: Double = 60
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
        func isShowing(at el: Double) -> Bool { el >= atS && el < atS + Self.showSeconds }
    }

    struct Person: Codable, Equatable, Identifiable {
        var userId: UUID
        var name: String?
        var lat: Double
        var lng: Double
        /// "me", "hunter" or "runner"
        var group: String
        /// Their phone went quiet: this is the last known spot.
        var stale = false
        var outside = false
        var recordedAt: Date?

        enum CodingKeys: String, CodingKey {
            case name, lat, lng, group, stale, outside
            case userId = "user_id"
            case recordedAt = "recorded_at"
        }

        var id: UUID { userId }
        var displayName: String { name ?? "Player" }
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    }
}

struct CurfewName: Codable, Equatable, Identifiable {
    var userId: UUID
    var name: String?
    enum CodingKeys: String, CodingKey { case name; case userId = "user_id" }
    var id: UUID { userId }
    var displayName: String { name ?? "Player" }
}

// Written out so a missing key falls back instead of failing the whole update.
extension CurfewState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(me: try c.decodeIfPresent(Me.self, forKey: .me),
                  light: try c.decodeIfPresent(CurfewLight.self, forKey: .light),
                  lantern: try c.decodeIfPresent(Lantern.self, forKey: .lantern),
                  nextLanternS: try c.decodeIfPresent(Double.self, forKey: .nextLanternS),
                  counts: try c.decodeIfPresent(Counts.self, forKey: .counts),
                  hint: try c.decodeIfPresent(Hint.self, forKey: .hint),
                  nextHintS: try c.decodeIfPresent(Double.self, forKey: .nextHintS),
                  taggers: try c.decodeIfPresent([CurfewName].self, forKey: .taggers) ?? [],
                  people: try c.decodeIfPresent([Person].self, forKey: .people) ?? [],
                  noLocation: try c.decodeIfPresent([CurfewName].self, forKey: .noLocation) ?? [],
                  rules: try c.decodeIfPresent(Rules.self, forKey: .rules),
                  jail: try c.decodeIfPresent(Jail.self, forKey: .jail))
    }
}

extension CurfewState.Counts {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(runners: try c.decodeIfPresent(Int.self, forKey: .runners) ?? 0,
                  hunters: try c.decodeIfPresent(Int.self, forKey: .hunters) ?? 0,
                  jailed: try c.decodeIfPresent(Int.self, forKey: .jailed) ?? 0)
    }
}

extension CurfewState.Rescue {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(target: try c.decodeIfPresent(UUID.self, forKey: .target),
                  progressS: try c.decodeIfPresent(Double.self, forKey: .progressS) ?? 0,
                  needS: try c.decodeIfPresent(Double.self, forKey: .needS) ?? CurfewRules.rescueS,
                  mustLeave: try c.decodeIfPresent(Bool.self, forKey: .mustLeave) ?? false)
    }
}

extension CurfewState.Jail {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(lat: try c.decode(Double.self, forKey: .lat),
                  lng: try c.decode(Double.self, forKey: .lng),
                  radiusM: try c.decodeIfPresent(Double.self, forKey: .radiusM) ?? 15,
                  people: try c.decodeIfPresent([CurfewState.Inmate].self, forKey: .people) ?? [])
    }
}

extension CurfewState.Inmate {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(userId: try c.decode(UUID.self, forKey: .userId),
                  name: try c.decodeIfPresent(String.self, forKey: .name),
                  sinceS: try c.decodeIfPresent(Double.self, forKey: .sinceS) ?? 0,
                  arrived: try c.decodeIfPresent(Bool.self, forKey: .arrived) ?? false)
    }
}

extension CurfewState.Me {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(role: try c.decodeIfPresent(PlayerRole.self, forKey: .role) ?? .unknown,
                  startedAs: try c.decodeIfPresent(PlayerRole.self, forKey: .startedAs),
                  tags: try c.decodeIfPresent(Int.self, forKey: .tags) ?? 0,
                  taggedAtS: try c.decodeIfPresent(Double.self, forKey: .taggedAtS),
                  unseenUntilS: try c.decodeIfPresent(Double.self, forKey: .unseenUntilS),
                  outside: try c.decodeIfPresent(Bool.self, forKey: .outside) ?? false,
                  outsideS: try c.decodeIfPresent(Double.self, forKey: .outsideS) ?? 0,
                  exposed: try c.decodeIfPresent(Bool.self, forKey: .exposed) ?? false,
                  lanternProgressS: try c.decodeIfPresent(Double.self, forKey: .lanternProgressS) ?? 0,
                  jailedAtS: try c.decodeIfPresent(Double.self, forKey: .jailedAtS),
                  atJail: try c.decodeIfPresent(Bool.self, forKey: .atJail) ?? false,
                  safeUntilS: try c.decodeIfPresent(Double.self, forKey: .safeUntilS),
                  tooClose: try c.decodeIfPresent(Bool.self, forKey: .tooClose) ?? false,
                  rescues: try c.decodeIfPresent(Int.self, forKey: .rescues) ?? 0,
                  rescue: try c.decodeIfPresent(CurfewState.Rescue.self, forKey: .rescue))
    }
}

extension CurfewState.Person {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(userId: try c.decode(UUID.self, forKey: .userId),
                  name: try c.decodeIfPresent(String.self, forKey: .name),
                  lat: try c.decode(Double.self, forKey: .lat),
                  lng: try c.decode(Double.self, forKey: .lng),
                  group: try c.decode(String.self, forKey: .group),
                  stale: try c.decodeIfPresent(Bool.self, forKey: .stale) ?? false,
                  outside: try c.decodeIfPresent(Bool.self, forKey: .outside) ?? false,
                  recordedAt: try c.decodeIfPresent(Date.self, forKey: .recordedAt))
    }
}

// MARK: - The light

/// The light holds still, then shrinks and drifts in a straight line to its last circle.
/// The server sends both ends once, so every phone can draw it for any second of play.
struct CurfewLight: Codable, Equatable {
    struct Circle: Codable, Equatable {
        var lat: Double
        var lng: Double
        var radiusM: Double
        enum CodingKeys: String, CodingKey { case lat, lng; case radiusM = "radius_m" }

        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

        /// Meters past the edge. Negative inside.
        func beyondEdge(_ c: CLLocationCoordinate2D) -> Double { Geo.distance(coordinate, c) - radiusM }

        /// The same test the server uses: a rough GPS reading gets up to 15 m of slack.
        func isOutside(_ c: CLLocationCoordinate2D, accuracy: Double) -> Bool {
            beyondEdge(c) > min(max(accuracy, 0), 15)
        }

        /// The point `meters` from the center in a compass direction.
        func point(_ degrees: Double, meters: Double) -> CLLocationCoordinate2D {
            let a = degrees * .pi / 180
            return .init(latitude: lat + meters * cos(a) / 111_195,
                         longitude: lng + meters * sin(a) / (111_195 * max(cos(lat * .pi / 180), 0.01)))
        }

        /// The outline as points, for shading everything around it.
        func outline(_ n: Int = 120) -> [CLLocationCoordinate2D] {
            (0..<n).map { point(Double($0) * 360 / Double(n), meters: radiusM) }
        }
    }

    enum Stage: Equatable { case full, closing, still }

    var start: Circle
    var end: Circle
    /// Seconds of play before it starts to close, then how long closing takes.
    var holdS: Double
    var shrinkS: Double

    enum CodingKeys: String, CodingKey {
        case start, end
        case holdS = "hold_s"
        case shrinkS = "shrink_s"
    }

    /// 0 while full, 1 once it has stopped.
    func progress(at el: Double) -> Double {
        guard shrinkS > 0 else { return el >= holdS ? 1 : 0 }
        return min(max((el - holdS) / shrinkS, 0), 1)
    }

    func circle(at el: Double) -> Circle {
        let p = progress(at: el)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * p }
        return Circle(lat: mix(start.lat, end.lat), lng: mix(start.lng, end.lng), radiusM: mix(start.radiusM, end.radiusM))
    }

    func stage(at el: Double) -> Stage {
        if el < holdS { return .full }
        return el < holdS + shrinkS ? .closing : .still
    }

    var stillAtS: Double { holdS + shrinkS }
}

// MARK: - What it means for you right now

/// Runners get a minute outside the light before hunters see them.
enum CurfewRules {
    static let outsideLimitS: Double = 60
    /// Being unseen lasts this share of the game.
    static let unseenShare = 0.2
    static let lightHoldShare = 0.25
    static let lanternDwellS = 10
    /// Hunters see a runner's last spot after this much silence.
    static let silentLimitS: Double = 90
    /// Warn well before that. Phones report about every 5 s in this game.
    static let silentWarnS: Double = 30
    /// Staying in the jail circle this long frees one person.
    static let rescueS: Double = 10
    /// Someone just freed can't be tagged for this long.
    static let safeS: Double = 20
    /// A jailed player this close to the jail has arrived.
    static let arrivedM: Double = 20
}

/// Which parts of Curfew are on in this game. The server's word comes first, then the settings.
struct CurfewSetup: Equatable {
    var jail: Bool
    var shrinks: Bool
    var hints: Bool
    var lanterns: Bool

    init(_ c: GameConfig, _ r: CurfewState.Rules? = nil) {
        jail = r?.onTag.map { $0 == "jail" } ?? c.hasJail
        shrinks = r?.lightShrinks ?? c.lightShrinks
        hints = r?.hints ?? c.hints
        lanterns = r?.lanterns ?? c.lanterns
    }

    /// Without shrinking there's no "light" to explain, just the game area.
    var place: String { shrinks ? "light" : "game area" }
}

/// Whether you're outside the light, from your own GPS when it's good and the server when it isn't.
/// Your phone knows first, so the warning doesn't wait for the next update.
struct CurfewStanding: Equatable {
    var outside: Bool
    /// Meters back to the edge, if we know where you are.
    var backM: Double?
    /// Hunters see you live.
    var exposed: Bool
    /// Seconds until they do.
    var graceS: Double

    static let inside = CurfewStanding(outside: false, backM: nil, exposed: false, graceS: CurfewRules.outsideLimitS)

    /// `sinceUpdate` is seconds since the server answered.
    init(me: CurfewState.Me, circle: CurfewLight.Circle, fix: LocationSample?, sinceUpdate: Double, now: Date) {
        let good = fix.flatMap { f in
            f.accuracy >= 0 && f.accuracy <= 35 && now.timeIntervalSince(f.recordedAt) <= 60 ? f : nil
        }
        outside = good.map { circle.isOutside($0.coordinate, accuracy: $0.accuracy) } ?? me.outside
        backM = good.map { max(0, circle.beyondEdge($0.coordinate)) }
        exposed = outside && me.exposed
        let out = me.outside ? me.outsideS + max(0, sinceUpdate) : 0
        graceS = max(0, CurfewRules.outsideLimitS - out)
    }

    init(outside: Bool, backM: Double?, exposed: Bool, graceS: Double) {
        self.outside = outside; self.backM = backM; self.exposed = exposed; self.graceS = graceS
    }
}

/// Plain words used on more than one screen.
enum CurfewWords {
    /// "4 minutes", "45 seconds", or "3:36" when it isn't a round number.
    static func span(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s >= 60, s % 60 == 0 { return Walkthrough.count(s / 60) }
        if s < 60 { return s == 1 ? "1 second" : "\(s) seconds" }
        return PhaseHeader.clock(Double(s))
    }

    /// Time played, rounded down: nobody lasted longer than they did.
    static func lasted(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func runnersLeft(_ n: Int) -> String { n == 1 ? "1 runner left" : "\(n) runners left" }
    static func runners(_ n: Int) -> String { n == 1 ? "1 runner" : "\(n) runners" }
    static func runnersFree(_ n: Int) -> String { n == 1 ? "1 runner free" : "\(n) runners free" }
    static func times(_ n: Int) -> String { n == 0 ? "Never" : n == 1 ? "Once" : "\(n) times" }
    static func people(_ n: Int) -> String { n == 1 ? "1 person" : "\(n) people" }

    /// "north", "southeast": the way to go when you can't see the map.
    static func compass(_ degrees: Double) -> String {
        let words = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        return words[(Int((degrees / 45).rounded()) % 8 + 8) % 8]
    }

    static func hunters(_ n: Int) -> String { n == 1 ? "1 hunter" : "\(n) hunters" }
    static func tags(_ n: Int) -> String { n == 1 ? "1 tag" : "\(n) tags" }

    /// "Maya", "Maya and Leo", "Maya, Leo and Priya", "Maya, Leo and 3 others".
    static func names(_ all: [String], max limit: Int = 3) -> String {
        guard all.count > 1 else { return all.first ?? "" }
        if all.count <= limit { return all.dropLast().joined(separator: ", ") + " and " + all.last! }
        let shown = all.prefix(limit - 1)
        return shown.joined(separator: ", ") + " and \(all.count - shown.count) others"
    }
}

// MARK: - Results

/// Curfew's own part of mode_results.
struct CurfewResults: Codable, Equatable {
    /// nil for an organizer who watched.
    var me: Me?
    var survivors: [CurfewName] = []
    var runners: [Runner] = []
    var hunters: [Hunter] = []
    var mostTags: MostTags?
    /// "join" or "jail". Missing from games played before there was a jail.
    var onTag: String?
    var mostRescues: MostRescues?

    var hasJail: Bool { onTag == "jail" }

    enum CodingKeys: String, CodingKey {
        case me, survivors, runners, hunters
        case mostTags = "most_tags"
        case onTag = "on_tag"
        case mostRescues = "most_rescues"
    }

    struct Me: Codable, Equatable {
        var role: PlayerRole?
        var startedAs: PlayerRole?
        var tags: Int?
        var taggedAtS: Double?
        var rescues: Int?
        var timesJailed: Int?
        enum CodingKeys: String, CodingKey {
            case role, tags, rescues
            case startedAs = "started_as"
            case taggedAtS = "tagged_at_s"
            case timesJailed = "times_jailed"
        }
    }

    struct Runner: Codable, Equatable, Identifiable {
        var userId: UUID
        var name: String?
        var place: Int?
        /// Time spent free. In games with a jail, time in jail doesn't count.
        var lastedS: Double
        var survived: Bool
        var shared: Bool
        var rescues: Int?
        enum CodingKeys: String, CodingKey {
            case name, place, survived, shared, rescues
            case userId = "user_id"
            case lastedS = "lasted_s"
        }
        var id: UUID { userId }
        var displayName: String { name ?? "Player" }
    }

    struct Hunter: Codable, Equatable, Identifiable {
        var userId: UUID
        var name: String?
        var tags: Int
        /// Hunted from the start, rather than after being caught.
        var started: Bool
        enum CodingKeys: String, CodingKey { case name, tags, started; case userId = "user_id" }
        var id: UUID { userId }
        var displayName: String { name ?? "Player" }
    }

    struct MostTags: Codable, Equatable {
        var name: String?
        var tags: Int
    }

    struct MostRescues: Codable, Equatable {
        var name: String?
        var rescues: Int
    }

    /// Everyone who broke someone out, most first.
    var rescuers: [Runner] {
        runners.filter { ($0.rescues ?? 0) > 0 }.sorted { ($0.rescues ?? 0) > ($1.rescues ?? 0) }
    }
}

extension CurfewResults {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(me: try c.decodeIfPresent(Me.self, forKey: .me),
                  survivors: try c.decodeIfPresent([CurfewName].self, forKey: .survivors) ?? [],
                  runners: try c.decodeIfPresent([Runner].self, forKey: .runners) ?? [],
                  hunters: try c.decodeIfPresent([Hunter].self, forKey: .hunters) ?? [],
                  mostTags: try c.decodeIfPresent(MostTags.self, forKey: .mostTags),
                  onTag: try c.decodeIfPresent(String.self, forKey: .onTag),
                  mostRescues: try c.decodeIfPresent(MostRescues.self, forKey: .mostRescues))
    }
}

/// The big headline for whoever is looking.
struct CurfewHeadline: Equatable {
    var kicker: String
    var big: String
    var detail: String

    init(_ r: CurfewResults?, myId: UUID?, stopped: Bool, endReason: String?) {
        let over = stopped ? "Curfew stopped" : "Curfew over"
        let mine = r?.runners.first { $0.userId == myId }
        let hunting = r?.hunters.first { $0.userId == myId }
        let count = r?.runners.count ?? 0
        let jail = r?.hasJail == true
        if let mine, mine.survived {
            kicker = stopped ? "\(over) · you were still free" : "\(over) · you made it"
            big = stopped ? "Still free" : "You made it"
            let others = (r?.survivors ?? []).filter { $0.userId != myId }.map(\.displayName)
            let lasted = CurfewWords.lasted(mine.lastedS)
            detail = stopped ? "You were free for \(lasted)."
                : others.isEmpty ? "The only runner \(jail ? "free at the end" : "never caught"). 1st of \(count)."
                : "Free \(jail ? "at" : "until") the end, sharing 1st with \(CurfewWords.names(others))."
        } else if let mine {
            kicker = jail ? "\(over) · you were in jail" : "\(over) · you were caught"
            big = CurfewWords.lasted(mine.lastedS)
            var text = jail ? "That's how long you stayed free." : "That's how long you lasted."
            if let p = mine.place {
                text += " \(mine.shared ? "Tied for " : "")\(Ordinal.string(p)) of \(count) \(count == 1 ? "runner" : "runners")."
            }
            if let n = hunting?.tags ?? r?.me?.tags, n > 0 { text += " Then you tagged \(n)." }
            detail = text
        } else if let hunting {
            kicker = "\(over) · you hunted"
            big = CurfewWords.tags(hunting.tags)
            let best = r?.hunters.map(\.tags).max() ?? 0
            let left = (r?.survivors ?? []).count
            detail = hunting.tags > 0 && hunting.tags == best ? "Nobody tagged more than you."
                : left == 0 && !stopped ? "Your side caught every runner."
                : "\(left == 1 ? "1 runner" : "\(left) runners") got away."
        } else {
            kicker = over
            big = stopped ? "Game stopped" : "Time's up"
            detail = endReason ?? ""
        }
    }
}
