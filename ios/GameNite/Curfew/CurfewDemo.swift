#if DEBUG
import Foundation

/// Sample data for screenshots: launch with -demoOrganizer and an argument starting with
/// -demoCurfew. No network.
@MainActor
enum CurfewDemo {
    static func load(app: AppState, args: [String]) {
        if args.contains("-demoCurfewLive") { app.showDemoGame(.curfew, title: "Friday Night Curfew") }
        if args.contains("-demoCurfewPaused") { app.showDemoGame(.curfew, title: "Friday Night Curfew", status: .paused) }
        if args.contains("-demoCurfewResults") { app.showDemoGame(.curfew, title: "Friday Night Curfew", status: .finished, endReason: "3 runners made it") }
        if args.contains("-demoCurfewWalkthrough") {
            app.showDemoGame(.curfew, title: "Friday Night Curfew", status: .lobby)
            app.showWalkthrough = true
        }
    }
}
#endif
