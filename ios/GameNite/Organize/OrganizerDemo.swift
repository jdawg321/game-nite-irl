#if DEBUG
import Foundation

/// Sample data for the organizer's new screens: launch with -demoOrganizer and an argument
/// starting with -demoModes. No network.
@MainActor
enum OrganizerDemo {
    static func load(app: AppState, args: [String]) {}
}
#endif
