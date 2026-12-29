#if DEBUG
import Foundation

/// Sample data for screenshots: launch with -demoOrganizer and an argument starting with
/// -demoHotZone. No network.
@MainActor
enum HotZoneDemo {
    static func load(app: AppState, args: [String]) {
        if args.contains("-demoHotZoneLive") { app.showDemoGame(.hotZone, title: "Friday Night Hot Zone") }
        if args.contains("-demoHotZonePaused") { app.showDemoGame(.hotZone, title: "Friday Night Hot Zone", status: .paused) }
        if args.contains("-demoHotZoneResults") { app.showDemoGame(.hotZone, title: "Friday Night Hot Zone", status: .finished, endReason: "Blue wins 702 to 655") }
        if args.contains("-demoHotZoneWalkthrough") {
            app.showDemoGame(.hotZone, title: "Friday Night Hot Zone", status: .lobby)
            app.showWalkthrough = true
        }
    }
}
#endif
