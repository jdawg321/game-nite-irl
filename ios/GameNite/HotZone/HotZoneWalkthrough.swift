import SwiftUI

extension Walkthrough {
    /// How Hot Zone works, from the organizer's settings. Stand-in until the real steps land.
    static func hotZone(_ c: GameConfig) -> Walkthrough {
        Walkthrough(gameName: GameMode.hotZone.name, beats: [
            Beat(title: "How Hot Zone works", text: "The organizer will explain the rules at the start."),
        ])
    }
}

/// The moving picture behind the steps. `t` is seconds since the first step began.
struct HotZoneWalkthroughScene: View {
    let t: Double
    let config: GameConfig

    var body: some View { Color.clear.allowsHitTesting(false) }
}
