import Foundation
import Observation
import Supabase

let supabase = SupabaseClient(
    supabaseURL: AppConfig.supabaseURL,
    supabaseKey: AppConfig.supabasePublishableKey
)

/// Single source of app state. The server owns every game decision; this only
/// reads rows, calls database functions and listens for live changes.
@MainActor @Observable
final class AppState {
    enum Phase: Equatable { case loading, signedOut, needsProfile, ready }

    var phase: Phase = .loading
    var profile: Profile?
    var games: [Game] = []
    var current: Game?
    var roster: [Player] = []
    /// Your own role in the current game (roles are private to each player).
    var myRole: PlayerRole?
    var errorMessage: String?
    /// A code from a QR scan or a gamenite:// link, waiting to be shown.
    var pendingCode: String?
    var selectedTab: Tab = .events
    /// Organizer tools; only used when the profile is an organizer.
    let organizer = OrganizerStore()
    /// The one location manager for games and the GPS test.
    let location = LocationService()
    /// Kept here so a GPS test keeps recording when you leave its screen.
    let gpsTest = GPSTestLog()
    /// The live game engine (GPS, map, clues, finds, results).
    let live: LiveGameStore
    /// The new games (Curfew, Hot Zone): what mode_state says about the game you're in.
    let mode = ModeStore()
    /// The same for a game you organize but aren't playing. The organizer's map calls
    /// `watch.sync(game:follow:)` when it opens and `watch.stop()` when it closes.
    let watch = ModeStore()
    /// Incident reports (the shield button) for players and organizers.
    let safety: SafetyStore
    /// A game to open on the Organize tab (from an incident alert or notification).
    var organizerGameToOpen: UUID?

    enum Tab: Hashable { case events, game, organize, profile }

    var isOrganizer: Bool { profile?.isOrganizer == true }
    /// The Game Nite admin (Jordan) can broadcast notifications to everyone.
    var isAdmin = false
    /// Opens the Broadcast screen (used by the demo launch argument).
    var openBroadcast = false
    /// Opens Profile → Notifications (used by the demo launch argument).
    var openNotifications = false
    /// Per-kind game notification switches; a missing key means on.
    var notificationPrefs: [String: Bool] = [:]
    var myUserId: UUID? { userId }

    private var userId: UUID?
    private var gameChannel: RealtimeChannelV2?
    private var listChannel: RealtimeChannelV2?
    private var gameTasks: [Task<Void, Never>] = []
    private var listTask: Task<Void, Never>?

    init() {
        live = LiveGameStore(location: location)
        safety = SafetyStore(location: location)
        safety.report = { [weak self] error in self?.report(error) }
        live.report = { [weak self] error in self?.report(error) }
        mode.report = { [weak self] error in self?.report(error) }
        watch.report = { [weak self] error in self?.report(error) }
        mode.phaseChanged = { [weak self] in
            guard let self, let id = self.current?.id else { return }
            await self.reloadCurrentGame(id, quiet: true)
        }
        watch.phaseChanged = { [weak self] in await self?.organizer.loadDetail() }
        Push.onToken = { [weak self] token in Task { await self?.registerDevice(token) } }
        // Tapping a game notification opens the Game tab (Game over lands on the reveal there).
        Push.onOpen = { [weak self] kind, gameId in
            guard let self, kind != "broadcast" else { return }
            if kind == "organizer_report" {
                self.selectedTab = .organize
                Task { await self.safety.loadOrganizerReports() }
                return
            }
            if kind == "incident", let gameId { self.openOrganizerGame(gameId); return }
            self.selectedTab = .game
            Task { await self.loadCurrent() }
        }
        organizer.report = { [weak self] error in self?.report(error) }
        organizer.didJoin = { [weak self] in
            await self?.loadGames()
            await self?.loadCurrent()
        }
    }

    /// Jumps to a game's controls on the Organize tab, with its newest reports.
    func openOrganizerGame(_ id: UUID) {
        organizerGameToOpen = id
        selectedTab = .organize
        Task { await safety.loadIncidents() }
    }

    /// The oldest unanswered report, unless you're already looking at that game's controls.
    var incidentToShow: Incident? {
        guard isOrganizer else { return nil }
        return safety.unanswered.first { !(selectedTab == .organize && organizer.selected?.id == $0.gameId) }
    }

    private var organizingLiveGame: Bool {
        isOrganizer && games.contains { $0.organizerId == userId && !$0.status.isJoinable && !$0.status.isOver }
    }

    var me: Player? { roster.first { $0.userId == userId } }
    var joinedRoster: [Player] { roster.filter { $0.status == .joined } }

    // MARK: Auth

    func start() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demoOrganizer") { loadDemo(); return }
        #endif
        guard AppConfig.isConfigured else { phase = .signedOut; return }
        for await (event, session) in supabase.auth.authStateChanges {
            switch event {
            case .initialSession, .signedIn, .tokenRefreshed, .userUpdated:
                if let session, !session.isExpired {
                    if userId != session.user.id { await signedIn(session.user.id) }
                } else if event == .initialSession {
                    signedOutCleanup()
                }
            case .signedOut, .userDeleted:
                signedOutCleanup()
            default:
                break
            }
        }
    }

    private func signedIn(_ id: UUID) async {
        userId = id
        await loadProfile()
        if phase == .ready { await refreshAll() }
    }

    private func signedOutCleanup() {
        userId = nil
        profile = nil
        isAdmin = false
        games = []
        current = nil
        roster = []
        myRole = nil
        organizer.reset()
        safety.stop()
        mode.stop()
        watch.stop()
        organizerGameToOpen = nil
        stopPolling()
        phase = .signedOut
        Task {
            await stopListening()
            await live.stop()
        }
    }

    func signOut() async {
        // This phone stops getting broadcasts once you sign out.
        if let token = Push.token {
            _ = try? await supabase.rpc("unregister_device", params: ["device_token": token]).execute()
        }
        try? await supabase.auth.signOut()
    }

    /// Permanently deletes your account and everything tied to it.
    func deleteAccount() async -> Bool {
        do {
            await live.stop()
            try await supabase.rpc("delete_account").execute()
            try? await supabase.auth.signOut()
            signedOutCleanup()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// For Apple's beta reviewers only: they can't receive Sign in with Apple
    /// on a shared device, so the review account signs in with a password.
    func reviewerSignIn(email: String, password: String) async {
        do {
            _ = try await supabase.auth.signIn(email: email, password: password)
        } catch { report(error) }
    }

    // MARK: Profile

    func loadProfile() async {
        guard let userId else { return }
        do {
            let p: Profile = try await supabase.from("profiles").select().eq("id", value: userId).single().execute().value
            profile = p
            phase = p.isComplete ? .ready : .needsProfile
            isAdmin = (try? await supabase.rpc("am_admin").execute().value as Bool) ?? false
            // Right after sign-in: ask to allow notifications and register this phone.
            await Push.enable()
            if let token = Push.token { await registerDevice(token) }
        } catch {
            report(error)
            phase = .needsProfile
        }
    }

    struct ProfileUpdate: Encodable {
        let display_name: String
        let age_ok: Bool
        let rules_ack_at: Date
        let replay_consent: Bool
    }

    func saveProfile(name: String, ageOk: Bool, replayConsent: Bool) async -> Bool {
        guard let userId else { return false }
        do {
            try await supabase.from("profiles")
                .update(ProfileUpdate(display_name: name, age_ok: ageOk,
                                      rules_ack_at: profile?.rulesAckAt ?? Date(), replay_consent: replayConsent))
                .eq("id", value: userId).execute()
            await loadProfile()
            if phase == .ready { await refreshAll() }
            return true
        } catch {
            report(error)
            return false
        }
    }

    // MARK: Notification settings

    func loadNotificationPrefs() async {
        if organizer.demo { return }
        do {
            notificationPrefs = try await supabase.rpc("my_notification_prefs").execute().value
        } catch { report(error) }
    }

    func setNotificationPref(_ kind: String, _ on: Bool) async {
        let before = notificationPrefs[kind]
        notificationPrefs[kind] = on
        if organizer.demo { return }
        struct Params: Encodable { let k: String; let enabled: Bool }
        do {
            try await supabase.rpc("set_notification_pref", params: Params(k: kind, enabled: on)).execute()
        } catch {
            notificationPrefs[kind] = before
            report(error)
        }
    }

    func setReplayConsent(_ on: Bool) async {
        guard let userId else { return }
        do {
            try await supabase.from("profiles").update(["replay_consent": on]).eq("id", value: userId).execute()
            profile?.replayConsent = on
        } catch { report(error) }
    }

    // MARK: Games

    func refreshAll() async {
        await loadGames()
        await loadCurrent()
        safety.start(
            myGame: { [weak self] in
                guard let g = self?.current, !g.status.isJoinable, !g.status.isOver else { return nil }
                return g.id
            },
            organizing: { [weak self] in self?.organizingLiveGame ?? false })
        if isOrganizer { await safety.loadIncidents(quiet: true) }
        if isAdmin { await safety.loadOrganizerReports() }
        await listenToList()
    }

    func loadGames() async {
        do {
            let rows: [Game] = try await supabase.from("games").select()
                .not("status", operator: .in, value: "(FINISHED,TERMINATED)")
                .order("starts_at", ascending: true, nullsFirst: false)
                .execute().value
            games = rows
        } catch { report(error) }
    }

    /// The most recent game you've joined that hasn't been over for more than 12 hours.
    func loadCurrent() async {
        guard let userId else { return }
        do {
            let rows: [Membership] = try await supabase.from("game_players")
                .select("game_id, status, joined_at, game:games(*)")
                .eq("user_id", value: userId)
                .eq("status", value: "joined")
                .order("joined_at", ascending: false)
                .limit(5)
                .execute().value
            let cutoff = Date().addingTimeInterval(-12 * 3600)
            let pick = rows.first {
                !dismissed.contains($0.game.id)
                    && (!$0.game.status.isOver || ($0.game.endedAt ?? .distantPast) > cutoff)
            }
            if pick?.game.id != current?.id { await stopGameListening() }
            current = pick?.game
            if let game = current {
                await loadRoster(game.id)
                if !Self.realtimeDisabled { await listen(to: game.id) }
                startPolling(game.id)
            } else {
                roster = []
                myRole = nil
                stopPolling()
            }
            await syncLive()
        } catch { report(error) }
    }

    func loadRoster(_ gameId: UUID) async {
        do {
            roster = try await supabase.from("game_players")
                .select("game_id, user_id, status, ready, volunteer, rules, joined_at, profile:profiles(display_name)")
                .eq("game_id", value: gameId)
                .order("joined_at", ascending: true)
                .execute().value
        } catch { report(error) }
        await loadMyRole(gameId)
    }

    func loadMyRole(_ gameId: UUID) async {
        guard let userId else { return }
        do {
            let rows: [RoleRow] = try await supabase.from("game_roles").select()
                .eq("game_id", value: gameId).eq("user_id", value: userId).limit(1).execute().value
            myRole = rows.first?.role
        } catch { report(error) }
    }

    func game(withCode code: String) async -> Game? {
        do {
            let rows: [Game] = try await supabase.from("games").select()
                .eq("join_code", value: Self.normalize(code)).limit(1).execute().value
            return rows.first
        } catch {
            report(error)
            return nil
        }
    }

    func join(code: String) async -> Bool {
        do {
            let _: UUID = try await supabase.rpc("join_game", params: JoinParams(code: Self.normalize(code))).execute().value
            await loadCurrent()
            selectedTab = .game
            return true
        } catch {
            report(error)
            return false
        }
    }

    func leave() async {
        guard let game = current else { return }
        await call("leave_game", ["gid": game.id.uuidString])
        await stopGameListening()
        current = nil
        roster = []
        mode.stop()
        await live.stop()
        await loadGames()
    }

    struct ReadyParams: Encodable {
        let gid: UUID
        let is_ready: Bool
        var lat: Double? = nil
        var lng: Double? = nil
        var accuracy_m: Double? = nil
    }

    /// Ready up ("Here"). The server re-checks the reading against the start point.
    func setReady(_ ready: Bool, fix: LocationSample? = nil) async {
        guard let game = current else { return }
        await call("set_ready", ReadyParams(gid: game.id, is_ready: ready,
                                            lat: fix?.latitude, lng: fix?.longitude, accuracy_m: fix?.accuracy))
        await loadRoster(game.id)
    }

    // MARK: How to play

    /// The walkthrough is on screen.
    var showWalkthrough = false
    var walkthroughMemory = WalkthroughMemory()

    /// Only while you're waiting in the lobby: a started game always wins.
    var walkthroughVisible: Bool { showWalkthrough && (current?.status.isJoinable ?? false) }

    var walkthrough: Walkthrough? {
        guard let current else { return nil }
        return switch current.mode {
        case .sardines: .sardines(current.config)
        case .curfew: .curfew(current.config)
        case .hotZone: .hotZone(current.config)
        case .unknown: nil
        }
    }

    /// After you tap Here: opens by itself the first time you play this kind of game.
    func offerWalkthrough() {
        guard let userId, let walkthrough, current?.status.isJoinable == true, me?.ready == true else { return }
        if let seen = walkthroughMemory.seen(walkthrough.gameName, by: userId) {
            sendRules(seen)
        } else {
            openWalkthrough()
        }
    }

    func openWalkthrough() {
        guard walkthrough != nil else { return }
        showWalkthrough = true
        sendRules(.watching)
    }

    func finishWalkthrough(_ state: RulesState) {
        showWalkthrough = false
        guard let userId, let walkthrough else { return }
        walkthroughMemory.save(state, walkthrough.gameName, by: userId)
        sendRules(walkthroughMemory.seen(walkthrough.gameName, by: userId) ?? state)
    }

    private struct RulesParams: Encodable { let gid: UUID; let state: String }

    /// Only the organizer's headcount depends on this, so a failure stays quiet.
    private func sendRules(_ state: RulesState) {
        guard let game = current else { return }
        #if DEBUG
        if organizer.demo { return }
        #endif
        Task { _ = try? await supabase.rpc("set_rules_seen", params: RulesParams(gid: game.id, state: state.rawValue)).execute() }
    }

    func setVolunteer(_ on: Bool) async {
        guard let game = current else { return }
        await call("set_volunteer", GameFlag(gid: game.id, is_volunteer: on))
    }

    private struct GameFlag: Encodable {
        let gid: UUID
        var is_ready: Bool? = nil
        var is_volunteer: Bool? = nil
    }

    private func call(_ fn: String, _ params: some Encodable) async {
        do {
            try await supabase.rpc(fn, params: params).execute()
        } catch { report(error) }
    }

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let url = URL(string: raw), url.scheme == "gamenite" {
            s = url.lastPathComponent.uppercased()
        }
        if !s.hasPrefix("GN-"), s.count == 4 { s = "GN-" + s }
        return s
    }

    /// Starts or stops GPS and live polling to match the current game.
    func syncLive() async {
        if let g = current, [.preparing, .active, .paused].contains(g.status), gpsTest.running {
            location.stop()
            gpsTest.end()
        }
        await live.sync(game: current, isMember: me?.status == .joined)
        await mode.sync(game: current, follow: me?.status == .joined)
    }

    // MARK: Live updates

    private func listen(to gameId: UUID) async {
        guard gameChannel == nil else { return }
        let channel = supabase.channel("game-\(gameId.uuidString.lowercased())")
        let gameChanges = channel.postgresChange(AnyAction.self, table: "games",
                                                 filter: .eq("id", value: gameId.uuidString.lowercased()))
        let playerChanges = channel.postgresChange(AnyAction.self, table: "game_players",
                                                   filter: .eq("game_id", value: gameId.uuidString.lowercased()))
        let roleChanges = channel.postgresChange(AnyAction.self, table: "game_roles",
                                                 filter: .eq("game_id", value: gameId.uuidString.lowercased()))
        do { try await channel.subscribeWithError() } catch { report(error) }
        gameChannel = channel

        gameTasks = [
            Task { [weak self] in
                for await _ in gameChanges { await self?.reloadCurrentGame(gameId) }
            },
            Task { [weak self] in
                for await _ in playerChanges { await self?.loadRoster(gameId) }
            },
            Task { [weak self] in
                for await _ in roleChanges { await self?.loadMyRole(gameId) }
            },
        ]
    }

    private func reloadCurrentGame(_ gameId: UUID, quiet: Bool = false) async {
        do {
            let g: Game = try await supabase.from("games").select().eq("id", value: gameId).single().execute().value
            if current?.id == gameId {
                let changed = current != g
                current = g
                if changed { await syncLive() }
            }
            if let i = games.firstIndex(where: { $0.id == gameId }) { games[i] = g }
        } catch {
            if !quiet { report(error) }
        }
    }

    // MARK: Backup polling
    // Realtime can miss a message (locked phone, weak signal). So the current game
    // is also re-read every 5 s: a phone can never sit on the lobby after Start.

    private var pollTask: Task<Void, Never>?
    private var pollingGameId: UUID?

    private func startPolling(_ gameId: UUID) {
        guard pollingGameId != gameId else { return }
        stopPolling()
        pollingGameId = gameId
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled, self.current?.id == gameId else { return }
                if self.current?.status.isOver == true { continue }
                await self.reloadCurrentGame(gameId, quiet: true)
                if self.current?.status.isJoinable == true { await self.loadRoster(gameId) }
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        pollingGameId = nil
    }

    /// Debug-only: `-noRealtime` turns off live updates to prove polling alone keeps phones in sync.
    static var realtimeDisabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-noRealtime")
        #else
        false
        #endif
    }

    // MARK: Finished games

    private static let dismissedKey = "dismissedGameIDs"
    /// Finished games the player tapped Done on; they stop showing on the Game tab.
    private(set) var dismissed: Set<UUID> = Set(
        (UserDefaults.standard.stringArray(forKey: AppState.dismissedKey) ?? []).compactMap(UUID.init(uuidString:)))

    private static let revealedKey = "revealedGameIDs"
    /// Games whose end-of-game reveal you've already moved past.
    private(set) var revealed: Set<UUID> = Set(
        (UserDefaults.standard.stringArray(forKey: AppState.revealedKey) ?? []).compactMap(UUID.init(uuidString:)))

    func finishReveal(_ gameId: UUID) {
        revealed.insert(gameId)
        UserDefaults.standard.set(revealed.map(\.uuidString), forKey: Self.revealedKey)
    }

    func dismissCurrent() async {
        guard let game = current else { return }
        dismissed.insert(game.id)
        UserDefaults.standard.set(dismissed.map(\.uuidString), forKey: Self.dismissedKey)
        await stopGameListening()
        stopPolling()
        current = nil
        roster = []
        myRole = nil
        mode.stop()
        await live.stop()
        await loadCurrent()
        selectedTab = .events
    }

    private func listenToList() async {
        guard listChannel == nil else { return }
        let channel = supabase.channel("games-list")
        let changes = channel.postgresChange(AnyAction.self, table: "games")
        do { try await channel.subscribeWithError() } catch { report(error) }
        listChannel = channel
        listTask = Task { [weak self] in
            for await _ in changes { await self?.loadGames() }
        }
    }

    private func stopGameListening() async {
        gameTasks.forEach { $0.cancel() }
        gameTasks = []
        if let gameChannel { await supabase.removeChannel(gameChannel) }
        gameChannel = nil
    }

    private func stopListening() async {
        await stopGameListening()
        listTask?.cancel()
        listTask = nil
        if let listChannel { await supabase.removeChannel(listChannel) }
        listChannel = nil
    }

    /// Catch up after the app returns to the foreground (sockets may have dropped).
    func resume() async {
        guard phase == .ready, !organizer.demo else { return }
        await loadGames()
        if let game = current { await reloadCurrentGame(game.id); await loadRoster(game.id) }
        await mode.refresh()
        await watch.refresh()
    }

    // MARK: Push

    func registerDevice(_ token: String) async {
        guard userId != nil, !organizer.demo else { return }
        struct Params: Encodable { let device_token: String; let device_env: String }
        do {
            try await supabase.rpc("register_device", params: Params(device_token: token, device_env: Push.environment)).execute()
        } catch { print("register_device failed: \(error)") }
    }

    // MARK: Errors

    func report(_ error: Error) {
        if error is CancellationError { return }
        if let pg = error as? PostgrestError {
            errorMessage = pg.message
        } else if let auth = error as? AuthError {
            errorMessage = auth.message
        } else {
            errorMessage = error.localizedDescription
        }
    }

    #if DEBUG
    /// Simulator-only demo: an organizer with one lobby, no network.
    private func loadDemo() {
        let me = UUID()
        userId = me
        profile = Profile(id: me, displayName: "Jordan", ageOk: true, rulesAckAt: .now, replayConsent: true, isOrganizer: true)
        isAdmin = true
        var cfg = GameConfig()
        cfg.minPlayers = 4
        let game = Game(id: UUID(), title: "Friday Night Sardines", kind: "scheduled",
                        startsAt: .now.addingTimeInterval(86400), locationName: "Downtown Provo",
                        joinCode: "GN-7K4Q", status: .lobby, config: cfg, configVersion: 2)
        let names: [(String, Bool)] = [("Lucas", true), ("Maya", true), ("Theo", false), ("Ava", true), ("Sam", false)]
        var players = names.map { Player(gameId: game.id, userId: UUID(), status: .joined, ready: $0.1, volunteer: false,
                                         joinedAt: .now, profile: PlayerName(displayName: $0.0)) }
        players.insert(Player(gameId: game.id, userId: me, status: .joined, ready: true, volunteer: false,
                              joinedAt: .now, profile: PlayerName(displayName: "Jordan")), at: 0)
        let rules: [RulesState?] = [.done, .done, .watching, nil, .skipped, nil]
        for i in players.indices { players[i].rules = rules[i] }
        organizer.demo = true
        safety.demo = true
        mode.demo = true
        watch.demo = true
        organizer.games = [game]
        organizer.roster = players
        organizer.audit = [AuditEntry(id: 2, action: "open_lobby", detail: nil, at: .now),
                           AuditEntry(id: 1, action: "create_game", detail: nil, at: .now.addingTimeInterval(-600))]
        games = [game]
        current = game
        roster = players
        phase = .ready
        selectedTab = .organize
        if ProcessInfo.processInfo.arguments.contains("-demoBroadcast") { openBroadcast = true }
        if ProcessInfo.processInfo.arguments.contains("-demoSetup") { profile = nil; phase = .needsProfile; return }
        if ProcessInfo.processInfo.arguments.contains("-demoNotifications") {
            selectedTab = .profile; openNotifications = true
            notificationPrefs = ["five_min": false]
        }

        let args = ProcessInfo.processInfo.arguments
        if args.contains("-demoLobby") {
            var lobby = game
            lobby.startLat = 40.2338; lobby.startLng = -111.6585
            current = lobby
            roster[0].ready = false
            selectedTab = .game
            // -demoWalkthrough plays it; add -demoWalkStart to start the game 5 s in.
            if args.contains("-demoWalkthrough") {
                roster[0].ready = true
                showWalkthrough = true
                if args.contains("-demoWalkStart") {
                    Task {
                        try? await Task.sleep(for: .seconds(5))
                        current?.status = .preparing
                        current?.startedAt = .now
                        current?.seekStartsAt = .now.addingTimeInterval(180)
                        current?.endsAt = .now.addingTimeInterval(1380)
                        live.clue = Clue(mode: "head_start")
                        myRole = .seeker
                    }
                }
            }
        }
        if args.contains("-demoCountdown") {
            var g = game
            g.status = .preparing
            g.startLat = 40.2338; g.startLng = -111.6585; g.boundaryM = 500
            g.startedAt = .now.addingTimeInterval(-29)
            g.seekStartsAt = .now.addingTimeInterval(161)
            g.endsAt = g.seekStartsAt!.addingTimeInterval(20 * 60)
            current = g
            let hider = args.contains("-demoHider")
            myRole = hider ? .hider : .seeker
            self.live.clue = Clue(mode: hider ? "hiding" : "head_start")
            selectedTab = .game
        }
        if args.contains("-demoResults") {
            var g = game
            g.status = .finished
            g.endReason = "Everyone found the hiding group"
            current = g
            let ids = roster.map(\.userId)
            self.live.results = [
                ResultRow(userId: ids[1], displayName: "Lucas", category: "hider", place: nil, shared: false, foundAt: nil, bestDistanceM: nil),
                ResultRow(userId: ids[0], displayName: "Jordan", category: "found", place: 1, shared: false, foundAt: .now.addingTimeInterval(-600), bestDistanceM: nil),
                ResultRow(userId: ids[2], displayName: "Maya", category: "found", place: 2, shared: false, foundAt: .now.addingTimeInterval(-420), bestDistanceM: nil),
                ResultRow(userId: ids[3], displayName: "Theo", category: "unfinished", place: 3, shared: true, foundAt: nil, bestDistanceM: 31),
                ResultRow(userId: ids[4], displayName: "Ava", category: "unfinished", place: 3, shared: true, foundAt: nil, bestDistanceM: 33),
            ]
            if args.contains("-demoReveal") {
                self.live.reveal = RevealInfo(
                    hiders: [RevealPoint(name: "Lucas", lat: 40.2347, lng: -111.6566)],
                    me: RevealPoint(name: nil, lat: 40.2334, lng: -111.6588),
                    distanceM: 142, bestDistanceM: 31, found: false, wasHider: false, nearestSeekerM: nil)
                self.live.revealLoaded = true
                self.live.results[1] = ResultRow(userId: ids[0], displayName: "Jordan", category: "unfinished", place: 3,
                                                 shared: false, foundAt: nil, bestDistanceM: 31)
            } else {
                revealed.insert(g.id)
            }
            selectedTab = .game
        }

        if args.contains("-demoEvents") || args.contains("-demoEventsEmpty") {
            var lobby = game
            lobby.startLat = 40.2338; lobby.startLng = -111.6585
            var sat = game
            sat = Game(id: UUID(), title: "Saturday Night Sardines", kind: "scheduled",
                       startsAt: .now.addingTimeInterval(86_400 + 4 * 3600), locationName: "BYU Campus",
                       joinCode: "GN-BY9Q", status: .draft, config: cfg, startLat: 40.2518, startLng: -111.6493)
            let sun = Game(id: UUID(), title: "Sunday Sunset Run", kind: "scheduled",
                           startsAt: .now.addingTimeInterval(2 * 86_400 + 2 * 3600), locationName: "Riverwoods",
                           joinCode: "GN-RW4K", status: .draft, config: cfg)
            games = args.contains("-demoEventsEmpty") ? [] : [sat, lobby, sun]
            current = nil
            roster = []
            selectedTab = .events
        }

        if args.contains("-demoLive") {
            var live = game
            live.status = .active
            live.startLat = 40.2338; live.startLng = -111.6585; live.boundaryM = 500
            live.startedAt = .now.addingTimeInterval(-300)
            live.seekStartsAt = .now.addingTimeInterval(-120)
            live.endsAt = .now.addingTimeInterval(14 * 60 + 32)
            current = live
            myRole = .seeker
            self.live.clue = Clue(mode: "proximity", band: "warm")
            self.live.positions = [
                VisiblePosition(userId: UUID(), displayName: "Lucas", lat: 40.2346, lng: -111.6592, accuracyM: 6,
                                recordedAt: .now, stale: false, grp: "seeker", outOfBounds: false),
                VisiblePosition(userId: UUID(), displayName: "Maya", lat: 40.2329, lng: -111.6571, accuracyM: 9,
                                recordedAt: .now.addingTimeInterval(-140), stale: true, grp: "seeker", outOfBounds: false),
            ]
            self.live.lastReportAt = .now.addingTimeInterval(args.contains("-demoOffline") ? -140 : -12)
            self.live.offline = args.contains("-demoOffline")
            if args.contains("-demoPing") {
                self.live.ping = PingInfo(enabled: true, firedAt: .now.addingTimeInterval(-3),
                                          activeUntil: .now.addingTimeInterval(12),
                                          nextAt: .now.addingTimeInterval(177), bearing: 40)
            } else {
                self.live.ping = PingInfo(enabled: true, nextAt: .now.addingTimeInterval(134))
            }
            selectedTab = .game

            // -demoReport opens the sheet, -demoReportSent / -demoOnTheWay show a sent report,
            // -demoPaused / -demoEmergency pause it, -demoIncident shows the organizer's side.
            if args.contains("-demoPaused") || args.contains("-demoEmergency") {
                current?.status = .paused
                current?.emergency = args.contains("-demoEmergency")
                current?.pauseReason = "Safety check. Stay where you are."
            }
            let coming = args.contains("-demoOnTheWay")
            if args.contains("-demoReportSent") || coming {
                safety.mine = MyIncident(id: UUID(), kind: .hurt, note: nil, status: coming ? .responding : .open,
                                         createdAt: .now.addingTimeInterval(-90), alertedAt: .now.addingTimeInterval(-90),
                                         hasLocation: true, organizer: "Lucas")
            }
            safety.canReportOrganizer = true
            if args.contains("-demoReport") { safety.openSheet(current!) }
            if args.contains("-demoIncident") {
                current?.organizerId = me
                organizer.games = [current!]
                safety.incidents = [
                    Incident(id: UUID(), gameId: game.id, reporterName: "Maya", kind: .hurt, note: "Twisted ankle, can't walk on it",
                             status: .open, lat: 40.2346, lng: -111.6574, accuracyM: 6, locatedAt: .now.addingTimeInterval(-8),
                             createdAt: .now.addingTimeInterval(-20)),
                    Incident(id: UUID(), gameId: game.id, reporterName: "Theo", kind: .unsafe, note: nil, status: .handled,
                             lat: nil, lng: nil, createdAt: .now.addingTimeInterval(-540), closedAt: .now.addingTimeInterval(-400)),
                ]
                if args.contains("-demoIncidentOpen") { openOrganizerGame(game.id) }
            }
        }

        // Each does nothing unless one of its own arguments is there.
        CurfewDemo.load(app: self, args: args)
        HotZoneDemo.load(app: self, args: args)
        OrganizerDemo.load(app: self, args: args)
    }

    /// For the demo loaders: puts you in a game of `newMode` on the Game tab, `elapsed`
    /// seconds into play (negative for the head start), and sets `mode`'s shared fields.
    /// Then fill in `mode.curfew` / `mode.hotZone` (or the results) and `roster`.
    func showDemoGame(_ newMode: GameMode, title: String, status: GameStatus = .active, elapsed: Double = 300,
                      role: PlayerRole? = nil, config: GameConfig? = nil, boundaryM: Int = 220, endReason: String? = nil) {
        guard let base = current ?? games.first else { return }
        let cfg = config ?? GameConfig(mode: newMode)
        let duration = Double(cfg.durationMin * 60)
        let release = Date.now.addingTimeInterval(-elapsed)
        let started = !status.isJoinable
        let game = Game(id: base.id, title: title, kind: "instant", startsAt: base.startsAt, locationName: base.locationName,
                        joinCode: base.joinCode, status: status, config: cfg,
                        startedAt: started ? release.addingTimeInterval(cfg.headStart ? -Double(cfg.headStartMin * 60) - 10 : -10) : nil,
                        endedAt: status.isOver ? .now : nil, endReason: endReason,
                        startLat: 40.2338, startLng: -111.6585, boundaryM: boundaryM,
                        seekStartsAt: started ? release : nil, endsAt: started ? release.addingTimeInterval(duration) : nil,
                        pauseReason: status == .paused ? "Safety check. Stay where you are." : nil, mode: newMode)
        current = game
        games = [game]
        myRole = role
        if started {
            let phase: ModeCommon.Phase = status.isOver ? .over : status == .paused ? .paused : elapsed < 0 ? .headStart : .live
            mode.loadDemo(newMode, phase: phase, elapsed: elapsed, duration: duration)
        }
        selectedTab = .game
    }
    #endif
}
