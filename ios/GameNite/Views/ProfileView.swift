import SwiftUI

struct ProfileView: View {
    @Environment(AppState.self) private var app
    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    @State private var deleting = false

    var body: some View {
        NavigationStack {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Text(String((app.profile?.displayName ?? "?").prefix(1)).uppercased())
                        .font(.display(26, .black))
                        .foregroundStyle(Theme.ctaInk)
                        .frame(width: 60, height: 60)
                        .background(Theme.neon, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.profile?.displayName ?? "Player")
                            .font(.display(24, .black))
                        HStack(spacing: 6) {
                            Pill(text: "13+ confirmed", tint: Theme.ok)
                            if app.profile?.isOrganizer == true { Pill(text: "Organizer", tint: Theme.neon) }
                        }
                    }
                }
                .padding(.top, 12)

                Toggle(isOn: Binding(get: { app.profile?.replayConsent ?? false },
                                     set: { v in Task { await app.setReplayConsent(v) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include me in replays").font(.gn(.body, .semibold))
                        Text("Organizers can replay your path for 7 days after a game.")
                            .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    }
                }
                .tint(Theme.neon)
                .panel()

                if app.profile?.isOrganizer == true {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Organizer tools").font(.gn(.headline))
                        Text("Create games, open lobbies and run live games from the Organize tab.")
                            .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                        Button {
                            app.selectedTab = .organize
                        } label: {
                            Label("Go to Organize", systemImage: "slider.horizontal.3")
                                .font(.gn(.subheadline, .semibold))
                                .foregroundStyle(Theme.neon)
                        }
                    }
                    .panel()
                }

                NavigationLink {
                    NotificationsView()
                } label: {
                    HStack {
                        Label("Notifications", systemImage: "bell.badge")
                        Spacer()
                        Image(systemName: "chevron.right").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
                    }
                    .font(.gn(.subheadline, .semibold))
                    .foregroundStyle(Theme.ink)
                    .panel()
                }

                NavigationLink {
                    GPSTestView()
                } label: {
                    HStack {
                        Label("GPS test", systemImage: "location.viewfinder")
                        Spacer()
                        if app.gpsTest.running { Pill(text: "Recording", tint: Theme.ok) }
                        Image(systemName: "chevron.right").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
                    }
                    .font(.gn(.subheadline, .semibold))
                    .foregroundStyle(Theme.ink)
                    .panel()
                }

                VStack(alignment: .leading, spacing: 10) {
                    Link("Privacy policy", destination: AppConfig.privacyURL)
                    Link("Help & support", destination: AppConfig.supportURL)
                    Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                        .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                }
                .font(.gn(.subheadline, .semibold))
                .tint(Theme.neon)
                .panel()

                Button("Sign out") { confirmSignOut = true }
                    .buttonStyle(.secondary)

                Button(deleting ? "Deleting…" : "Delete account") { confirmDelete = true }
                    .buttonStyle(SecondaryButtonStyle(tint: Theme.crit))
                    .disabled(deleting)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: Binding(get: { app.openNotifications },
                                                    set: { app.openNotifications = $0 })) {
            NotificationsView()
        }
        }
        .confirmationDialog("Sign out of Game Nite?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await app.signOut() } }
        }
        .confirmationDialog("Delete your Game Nite account?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete account permanently", role: .destructive) {
                Task {
                    deleting = true
                    _ = await app.deleteAccount()
                    deleting = false
                }
            }
        } message: {
            Text("This permanently deletes your profile, game history, locations and replays. Games you organize are deleted too. This can't be undone.")
        }
    }
}
