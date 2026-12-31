import SwiftUI
import UserNotifications

/// Profile → Notifications: one switch per kind of game notification.
/// Find to confirm and safety reports are always on, so they show locked switches.
struct NotificationsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var systemOff = false

    struct Row: Identifiable {
        let id: String
        let title: String
        let detail: String
        var locked = false
    }

    static let rows: [Row] = [
        Row(id: "lobby", title: "Lobby open", detail: "When a game you joined opens its lobby"),
        Row(id: "reminder", title: "Start reminder", detail: "30 minutes before a scheduled game"),
        Row(id: "released", title: "Seekers released", detail: "When the hunt starts, or the zones open"),
        Row(id: "ping", title: "Direction pings", detail: "When a ping fires and your phone is locked"),
        Row(id: "moment", title: "Game moments", detail: "Things that happen during Curfew and Hot Zone, like getting out of jail, a new zone or a team vote"),
        Row(id: "five_min", title: "5 minutes left", detail: "Last call before time runs out"),
        Row(id: "game_over", title: "Game over", detail: "When the game ends, with the reveal"),
        Row(id: "find_confirm", title: "Find to confirm", detail: "Always on. A seeker is waiting on you.", locked: true),
        Row(id: "incident", title: "Safety reports", detail: "Always on. Replies to your reports, and players' reports if you organize.", locked: true),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if systemOff {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Notifications are off for Game Nite", systemImage: "bell.slash.fill")
                            .font(.gn(.subheadline, .semibold))
                            .foregroundStyle(Theme.warn)
                        Text("Turn them on in iOS Settings to get any of these.")
                            .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.gn(.subheadline, .semibold))
                        .foregroundStyle(Theme.neon)
                    }
                    .panel()
                }

                VStack(spacing: 0) {
                    ForEach(Array(Self.rows.enumerated()), id: \.element.id) { i, row in
                        if i > 0 { Divider().overlay(Theme.line) }
                        Toggle(isOn: binding(row)) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(row.title).font(.gn(.body, .semibold))
                                    if row.locked {
                                        Image(systemName: "lock.fill").font(.gn(.caption2)).foregroundStyle(Theme.muted)
                                    }
                                }
                                Text(row.detail).font(.gn(.footnote)).foregroundStyle(Theme.muted)
                            }
                        }
                        .tint(Theme.neon)
                        .disabled(row.locked)
                        .padding(.vertical, 10)
                        .accessibilityHint(row.locked ? "Always on" : "")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .opacity(systemOff ? 0.5 : 1)

                Text("Broadcasts from Game Nite always come through. To stop everything, use iOS Settings.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(Theme.bg)
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task { await app.loadNotificationPrefs() }
        .task(id: scenePhase) { await checkSystem() }
    }

    private func binding(_ row: Row) -> Binding<Bool> {
        Binding(
            get: { row.locked || app.notificationPrefs[row.id] ?? true },
            set: { on in Task { await app.setNotificationPref(row.id, on) } }
        )
    }

    private func checkSystem() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demoNotifsOff") { systemOff = true; return }
        #endif
        let s = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        systemOff = s == .denied
    }
}
