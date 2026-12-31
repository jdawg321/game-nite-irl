import Foundation

/// Which game this is.
enum GameMode: String, Codable, CaseIterable {
    case sardines, curfew
    case hotZone = "hot_zone"
    /// A game this version of the app doesn't know yet.
    case unknown

    /// Games this version can play, in picker order.
    static let playable: [GameMode] = [.sardines, .curfew, .hotZone]

    /// What this version tells the server it can play. "curfew2" and "hot_zone2" are the
    /// version 2 rules: build 8 only sends the plain names, so it's turned away from those games.
    static let appModes = ["sardines", "curfew", "hot_zone", "curfew2", "hot_zone2"]

    /// Which version of the rules this app plays. Goes up when the rules change so much that
    /// older apps can't play and people should see the walkthrough again.
    var rulesVersion: Int { usesModeState ? 2 : 1 }

    init(from decoder: Decoder) throws {
        self = GameMode(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    var name: String {
        switch self {
        case .sardines: "Sardines"
        case .curfew: "Curfew"
        case .hotZone: "Hot Zone"
        case .unknown: "New game"
        }
    }

    static let updateText = "Update to play this one"

    /// Runs on mode_state (ModeStore) instead of the Sardines clues, finds and positions.
    var usesModeState: Bool { self == .curfew || self == .hotZone }

    /// How often phones send their location during this game, in seconds.
    var reportInterval: TimeInterval { usesModeState ? 5 : LocationService.sampleInterval }
}

/// What every join call sends, so the server can turn away versions that can't play the game.
struct JoinParams: Encodable {
    let code: String
    var app_modes = GameMode.appModes
}
