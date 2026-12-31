import Foundation

/// How to play, one beat at a time. Built from the organizer's settings, so what
/// players are told always matches the game they're about to play.
struct Walkthrough: Equatable {
    struct Beat: Equatable {
        let title: String
        let text: String
    }

    let gameName: String
    let beats: [Beat]

    /// What "seen" is saved under. A game whose rules changed gets a new key, so everyone sees
    /// the new walkthrough once. Sardines keeps the key it has always had.
    var memoryKey: String {
        let version = GameMode.playable.first { $0.name == gameName }?.rulesVersion ?? 1
        return version == 1 ? gameName : "\(gameName) \(version)"
    }

    static let beatSeconds: Double = 6
    var duration: Double { Double(beats.count) * Self.beatSeconds }

    static func sardines(_ c: GameConfig) -> Walkthrough {
        let several = c.hiders > 1
        let hide = Beat(
            title: several ? "\(c.hiders) people hide" : "One person hides",
            text: c.headStart
                ? "Everyone else waits at the start for \(count(c.headStartMin)). No peeking."
                : "There's no head start, so everyone else starts looking right away.")

        var clue = c.reveal == "periodic"
            ? "Every \(minutes(c.revealEveryMin)), the map shades the area they're in."
            : "Your phone tells you if you're getting warmer."
        if c.pingEnabled { clue += " Every \(minutes(c.pingEveryMin)), an arrow points the way." }
        let seek = Beat(title: "Go find them", text: "You have \(count(c.durationMin)). \(clue)")

        let join = Beat(title: "Found them? Join them",
                        text: "Tap \"I found them\". Once they confirm, squeeze in and stay quiet.")
        let end = Beat(title: "Don't be the last one looking",
                       text: "First to find them wins. Stay in the game area, and tap the shield if you need help.")
        return Walkthrough(gameName: "Sardines", beats: [hide, seek, join, end])
    }

    static func count(_ n: Int) -> String { n == 1 ? "1 minute" : "\(n) minutes" }
    /// After "every": "every minute", "every 3 minutes".
    static func minutes(_ n: Int) -> String { n == 1 ? "minute" : "\(n) minutes" }
}

/// Saved on the player's row so the organizer can see who's still learning.
enum RulesState: String, Codable {
    case watching, done, skipped
}

/// Remembers which games' walkthroughs this person has finished or skipped on this
/// phone, so it only opens by itself the first time. Pass `Walkthrough.memoryKey`.
struct WalkthroughMemory {
    var defaults: UserDefaults = .standard

    private func key(_ user: UUID, _ game: String) -> String { "walkthrough.\(game).\(user.uuidString)" }

    func seen(_ game: String, by user: UUID) -> RulesState? {
        defaults.string(forKey: key(user, game)).flatMap(RulesState.init)
    }

    /// Finishing it later replaces a skip, but skipping a replay doesn't undo a finish.
    func save(_ state: RulesState, _ game: String, by user: UUID) {
        guard state != .watching, seen(game, by: user) != .done else { return }
        defaults.set(state.rawValue, forKey: key(user, game))
    }
}

/// How ready the crowd is, counting only players who are here.
struct RulesCount: Equatable {
    let here: Int
    let done: Int
    let watching: Int
    var other: Int { here - done - watching }

    init(_ players: [Player]) {
        let p = players.filter { $0.status == .joined && $0.ready }
        here = p.count
        done = p.filter { $0.rules == .done }.count
        watching = p.filter { $0.rules == .watching }.count
    }
}
