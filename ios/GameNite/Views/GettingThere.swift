import EventKit
import EventKitUI
import SwiftUI

/// Directions to the start point, and a calendar entry for scheduled games.
struct GettingThereButtons: View {
    let game: Game
    @Environment(\.openURL) private var openURL
    @State private var addingToCalendar = false

    var body: some View {
        let url = Self.directionsURL(game)
        let canAdd = Self.canAddToCalendar(game)
        if url != nil || canAdd {
            HStack(spacing: 8) {
                if let url { PillButton(title: "Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill") { openURL(url) } }
                if canAdd { PillButton(title: "Add to calendar", systemImage: "calendar.badge.plus") { addingToCalendar = true } }
            }
            .sheet(isPresented: $addingToCalendar) { CalendarSheet(game: game).ignoresSafeArea() }
        }
    }

    static func directionsURL(_ game: Game) -> URL? {
        guard let lat = game.startLat, let lng = game.startLng, !game.status.isOver else { return nil }
        return URL(string: String(format: "https://maps.apple.com/?daddr=%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), lat, lng))
    }

    static func canAddToCalendar(_ game: Game, now: Date = .now) -> Bool {
        guard game.kind != "instant", game.status.isJoinable, let at = game.startsAt else { return false }
        return at > now
    }
}

/// Apple's own "new event" screen. It saves only what the player confirms, and the app never reads the calendar.
struct CalendarSheet: UIViewControllerRepresentable {
    let game: Game
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let vc = EKEventEditViewController()
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        let start = game.startsAt ?? .now
        let minutes = game.config.durationMin + (game.config.headStart ? game.config.headStartMin : 0)
        event.title = game.title
        event.startDate = start
        event.endDate = start.addingTimeInterval(TimeInterval(max(30, minutes) * 60))
        event.location = game.locationName.isEmpty ? nil : game.locationName
        event.notes = "Game Nite code: \(game.joinCode)"
        vc.eventStore = store
        vc.event = event
        vc.editViewDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: EKEventEditViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) { done() }
    }
}
