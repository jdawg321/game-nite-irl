import SwiftUI

@main
struct GameNiteApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var app = AppState()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(Theme.surface)
        let tabFont = GNType.uiFont(.text, size: 11, weight: .semibold)
        for layout in [tab.stackedLayoutAppearance, tab.inlineLayoutAppearance, tab.compactInlineLayoutAppearance] {
            layout.normal.titleTextAttributes = [.font: tabFont]
            layout.selected.titleTextAttributes = [.font: tabFont]
            // "You're in a game" is good news, not an error.
            for state in [layout.normal, layout.selected] {
                state.badgeBackgroundColor = UIColor(Theme.neon)
                state.badgeTextAttributes = [.foregroundColor: UIColor(Theme.neon)]
            }
        }
        UITabBarItem.appearance().badgeColor = UIColor(Theme.neon)
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab

        let nav = UINavigationBarAppearance()
        nav.configureWithTransparentBackground()
        nav.titleTextAttributes = [.font: GNType.uiFont(.display, size: 17, weight: .bold), .foregroundColor: UIColor(Theme.ink)]
        nav.largeTitleTextAttributes = [.font: GNType.uiFont(.display, size: 32, weight: .heavy), .foregroundColor: UIColor(Theme.ink)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UIBarButtonItem.appearance().setTitleTextAttributes([.font: GNType.uiFont(.text, size: 17, weight: .semibold)], for: .normal)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .font(.gn(.body))
                .tint(Theme.neon)
                .preferredColorScheme(.dark)
                .task { await app.start() }
                .onOpenURL { url in
                    // gamenite://join/GN-ABCD
                    guard url.scheme == "gamenite", url.host == "join" else { return }
                    app.pendingCode = url.lastPathComponent
                    app.selectedTab = .events
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await app.resume() } }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        ZStack {
            Theme.bg.ignoresSafeArea()
            switch app.phase {
            case .loading:
                ProgressView().tint(Theme.neon)
            case .signedOut:
                SignInView()
            case .needsProfile:
                ProfileSetupView()
            case .ready:
                VStack(spacing: 0) {
                    IncidentAlertBar()
                    TabView(selection: $app.selectedTab) {
                        EventsView()
                            .tabItem { Label("Events", systemImage: "calendar") }
                            .tag(AppState.Tab.events)
                        GameView()
                            .tabItem { Label("Game", systemImage: "location.north.circle") }
                            .tag(AppState.Tab.game)
                            // Points you to a game in progress, so not while you're already looking at it.
                            .badge(app.selectedTab != .game && app.current != nil && !(app.current?.status.isOver ?? true) ? "•" : nil)
                        if app.isOrganizer {
                            OrganizeView()
                                .tabItem { Label("Organize", systemImage: "slider.horizontal.3") }
                                .tag(AppState.Tab.organize)
                        }
                        ProfileView()
                            .tabItem { Label("Profile", systemImage: "person.crop.circle") }
                            .tag(AppState.Tab.profile)
                    }
                }
                .animation(.snappy, value: app.incidentToShow?.id)
                .sheet(item: Binding(get: { app.safety.sheetGame }, set: { app.safety.sheetGame = $0 })) { game in IncidentSheet(game: game) }
            }
        }
        .foregroundStyle(Theme.ink)
        .alert("Something went wrong", isPresented: Binding(
            get: { app.errorMessage != nil },
            set: { if !$0 { app.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.errorMessage ?? "")
        }
    }
}
