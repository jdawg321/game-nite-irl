import SwiftUI

extension Walkthrough {
    /// How Curfew works, from the organizer's settings. Stand-in until the real steps land.
    static func curfew(_ c: GameConfig) -> Walkthrough {
        Walkthrough(gameName: GameMode.curfew.name, beats: [
            Beat(title: "How Curfew works", text: "The organizer will explain the rules at the start."),
        ])
    }
}

/// The moving picture behind the steps. `t` is seconds since the first step began.
struct CurfewWalkthroughScene: View {
    let t: Double
    let config: GameConfig

    var body: some View { Color.clear.allowsHitTesting(false) }
}
