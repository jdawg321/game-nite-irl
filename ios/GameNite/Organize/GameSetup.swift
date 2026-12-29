import Foundation

/// What we suggest for a game when the organizer says about how many people are coming.
/// Everything can be changed afterwards.
struct GameSetup: Equatable {
    var mode: GameMode = .sardines
    var players = GameSetup.defaultPlayers
    var config = GameConfig()
    /// Size of the game area, in meters from the start point.
    var radiusM = GameSetup.sardinesRadiusM

    static let defaultPlayers = 16
    static let playerRange = 4...50
    static let sardinesRadiusM = 600
    /// Curfew's last circle never gets smaller than this, whatever the percentage says.
    static let minLightEndM = 40.0

    static func suggested(_ mode: GameMode, players: Int) -> GameSetup {
        var c = GameConfig(mode: mode)
        var radius = sardinesRadiusM
        switch mode {
        case .curfew:
            let t = curfewTier(players)
            c.hunters = t.hunters
            c.lightEndPct = t.endPct
            radius = t.radiusM
        case .hotZone:
            let t = hotZoneTier(players)
            c.zones = t.zones
            c.durationMin = t.minutes
            c.zoneRadiusM = t.zoneRadiusM
            radius = t.radiusM
        case .sardines, .unknown:
            break
        }
        return GameSetup(mode: mode, players: players, config: c, radiusM: radius)
    }

    static func curfewTier(_ players: Int) -> (hunters: Int, radiusM: Int, endPct: Int) {
        switch players {
        case ..<9: (1, 160, 60)
        case ...17: (2, 220, 59)
        case ...30: (4, 300, 53)
        case ...42: (4, 340, 47)
        default: (5, 380, 47)
        }
    }

    static func hotZoneTier(_ players: Int) -> (zones: Int, minutes: Int, zoneRadiusM: Int, radiusM: Int) {
        switch players {
        case ...17: (3, 15, 20, 230)
        case ...31: (5, 20, 20, 230)
        default: (7, 20, 25, 280)
        }
    }

    /// The area to start from for a game that has no start point yet. The size is only saved
    /// together with the start point, so it's worked out again from the settings.
    static func radiusM(for config: GameConfig) -> Int {
        let sizes = [6, 16, 24, 36, 48].map { suggested(config.mode, players: $0) }
        let match = sizes.first {
            switch config.mode {
            case .curfew: $0.config.hunters == config.hunters && $0.config.lightEndPct == config.lightEndPct
            case .hotZone: $0.config.zones == config.zones
            default: true
            }
        }
        return (match ?? suggested(config.mode, players: defaultPlayers)).radiusM
    }

    static func lightEndM(radiusM: Int, pct: Int) -> Double {
        max(minLightEndM, Double(radiusM * pct) / 100)
    }

    /// One plain sentence about what the player count changes.
    var summary: String? {
        switch mode {
        case .curfew:
            let hunters = config.hunters == 1 ? "1 hunter" : "\(config.hunters) hunters"
            let end = Self.feet(Self.lightEndM(radiusM: radiusM, pct: config.lightEndPct))
            return "Sets \(hunters) and a light that starts \(Self.feet(Double(radiusM))) from the center and shrinks to \(end). You can change it later."
        case .hotZone:
            return "Sets \(config.zones) zones, \(config.durationMin) minutes and a game area that reaches \(Self.feet(Double(radiusM))) from the center. You can change it later."
        case .sardines, .unknown:
            return nil
        }
    }

    /// Feet all the way to 2,000 ft. These areas are small, and "0.2 mi" would hide the
    /// difference between two sizes.
    static func feet(_ meters: Double) -> String {
        let ft = Dist.feet(meters)
        guard ft >= 995, ft < 2000 else { return Dist.text(meters) }
        return "\((Int((ft / 10).rounded()) * 10).formatted(.number.grouping(.automatic))) ft"
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "Friday Night Sardines" follows the game until the organizer writes their own title.
    static func title(_ current: String, from old: GameMode, to new: GameMode) -> String {
        current == defaultTitle(old) ? defaultTitle(new) : current
    }

    static func defaultTitle(_ mode: GameMode) -> String { "Friday Night \(mode.name)" }

    /// What still has to happen before a new game can start, in the order to do it.
    enum Step: Equatable {
        case startPoint, zones, fixZones, players(Int), teams

        var button: String {
            switch self {
            case .startPoint: "Set the start point"
            case .zones: "Place the zones"
            case .fixZones: "Fix the zones"
            case .players(let n): "Need \(n) more"
            case .teams: "Even out the teams"
            }
        }
    }

    static func nextStep(game: Game, zones: [ZonePin], joined: Int, roles: [PlayerRole]) -> Step? {
        guard game.mode.usesModeState else {
            return joined < game.config.minPlayers ? .players(game.config.minPlayers - joined) : nil
        }
        if game.startLat == nil || game.startLng == nil { return .startPoint }
        if game.mode == .hotZone {
            if zones.isEmpty { return .zones }
            if ZoneLayout(game: game)?.problem(zones) != nil { return .fixZones }
        }
        if joined < game.config.minPlayers { return .players(game.config.minPlayers - joined) }
        // Anyone without a team is placed on the smaller one at the start.
        if game.mode == .hotZone, !roles.contains(where: { $0 != .blue && $0 != .gold }),
           !roles.isEmpty, !roles.contains(.blue) || !roles.contains(.gold) { return .teams }
        return nil
    }
}

extension GameMode {
    /// One line for the picker.
    var pitch: String {
        switch self {
        case .sardines: "One hides. Everyone who finds them squeezes in."
        case .curfew: "Stay in the light, away from the hunters, as it closes in."
        case .hotZone: "Two teams fight over zones. One is worth triple."
        case .unknown: GameMode.updateText
        }
    }

    var bestWith: String { self == .sardines ? "4 to 50" : "8 to 50" }
}
