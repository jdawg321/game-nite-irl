import Foundation

/// What a game starts with when it's picked. Everything can be changed afterwards.
struct GameSetup: Equatable {
    var mode: GameMode = .sardines
    var config = GameConfig()
    /// Size of the game area, in meters from the start point.
    var radiusM = 600

    /// Curfew's last circle never gets smaller than this, whatever the percentage says.
    static let minLightEndM = 40.0

    static func starting(_ mode: GameMode) -> GameSetup {
        GameSetup(mode: mode, config: GameConfig(mode: mode), radiusM: radiusM(for: mode))
    }

    static func radiusM(for mode: GameMode) -> Int {
        switch mode {
        case .curfew: 220
        case .hotZone: 230
        case .sardines, .unknown: 600
        }
    }

    static func lightEndM(radiusM: Int, pct: Int) -> Double {
        max(minLightEndM, Double(radiusM * pct) / 100)
    }

    /// Whether any zone closes before the end. The first one closes after its share of the open
    /// time, and nothing moves in the last minute.
    static func zonesMove(_ c: GameConfig) -> Bool {
        Double(c.zoneOpenMin * 60) / Double(max(1, c.zonesLive)) <= Double(c.durationMin * 60 - 60)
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
        case startPoint, spots, fixSpots, moveJail, players(Int), teams

        var button: String {
            switch self {
            case .startPoint: "Set the start point"
            case .spots: "Place the spots"
            case .fixSpots: "Fix the spots"
            case .moveJail: "Move the jail"
            case .players(let n): "Need \(n) more"
            case .teams: "Even out the teams"
            }
        }
    }

    static func nextStep(game: Game, zones: [ZonePin], jail: JailSpot? = nil, joined: Int, roles: [PlayerRole]) -> Step? {
        guard game.mode.usesModeState else {
            return joined < game.config.minPlayers ? .players(game.config.minPlayers - joined) : nil
        }
        if game.startLat == nil || game.startLng == nil { return .startPoint }
        if game.mode == .hotZone {
            if zones.isEmpty { return .spots }
            if ZoneLayout(game: game)?.problem(zones) != nil { return .fixSpots }
        }
        if let jail, JailLayout(game: game)?.problem(jail) != nil { return .moveJail }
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
        case .curfew: "Hunters chase runners while the light closes in."
        case .hotZone: "Two teams race to hold zones that keep moving."
        case .unknown: GameMode.updateText
        }
    }
}

extension GameConfig {
    /// The same line for one game, true to its settings.
    var pitch: String {
        mode == .curfew && !lightShrinks ? "Hunters chase runners until time runs out." : mode.pitch
    }
}
