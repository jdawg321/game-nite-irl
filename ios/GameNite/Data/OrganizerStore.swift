import CoreLocation
import Foundation
import Observation
import Supabase

/// Organizer-only state and actions. Every change is a database function that
/// re-checks that the caller is this game's organizer.
@MainActor @Observable
final class OrganizerStore {
    var games: [Game] = []
    var selected: Game?
    var roster: [Player] = []
    /// Roles the organizer may see. Empty while the organizer is playing a started game.
    var roles: [UUID: PlayerRole] = [:]
    var audit: [AuditEntry] = []
    /// Finds waiting for the organizer's decision.
    var reviewQueue: [Find] = []
    /// Everyone's position (only filled when you're not playing this game).
    var positions: [VisiblePosition] = []
    /// Hot Zone's saved spots.
    var zones: [ZonePin] = []
    /// Where Curfew's jail is. nil when tagged runners join the hunters.
    var jail: JailSpot?
    /// The live state of a Curfew or Hot Zone game you're watching.
    var live: OrganizerLive?
    /// The last live update couldn't reach the server.
    var liveOffline = false
    private var liveProblemReported = false
    var busy = false
    /// Debug-only demo data with no network calls.
    var demo = false

    /// Set by AppState so errors show in the app's alert.
    var report: (Error) -> Void = { _ in }
    /// Set by AppState after joining, so the player side refreshes.
    var didJoin: () async -> Void = {}

    private var channel: RealtimeChannelV2?
    private var tasks: [Task<Void, Never>] = []

    var joined: [Player] { roster.filter { $0.status == .joined } }

    func reset() {
        games = []; selected = nil; roster = []; roles = [:]; audit = []; zones = []; jail = nil; clearLive()
        Task { await stopListening() }
    }

    // MARK: Loading

    func loadGames(organizerId: UUID) async {
        if demo { return }
        do {
            games = try await supabase.from("games").select()
                .eq("organizer_id", value: organizerId)
                .order("created_at", ascending: false)
                .execute().value
            if let sel = selected { selected = games.first { $0.id == sel.id } }
        } catch { report(error) }
    }

    func open(_ game: Game) async {
        if demo { selected = game; return }
        if selected?.id != game.id { await stopListening() }
        selected = game
        await loadDetail()
        await listen(game.id)
    }

    func close() async {
        if demo { return }
        await stopListening()
        selected = nil; roster = []; roles = [:]; audit = []; reviewQueue = []; positions = []; zones = []; jail = nil; clearLive()
    }

    func loadDetail() async {
        guard let game = selected, !demo else { return }
        do {
            async let g: Game = supabase.from("games").select().eq("id", value: game.id).single().execute().value
            async let r: [Player] = supabase.from("game_players")
                .select("game_id, user_id, status, ready, volunteer, rules, joined_at, profile:profiles(display_name)")
                .eq("game_id", value: game.id).order("joined_at", ascending: true).execute().value
            async let ro: [RoleRow] = supabase.from("game_roles").select().eq("game_id", value: game.id).execute().value
            async let a: [AuditEntry] = supabase.from("audit_log").select("id, action, detail, at")
                .eq("game_id", value: game.id).order("at", ascending: false).limit(50).execute().value
            async let f: [Find] = supabase.from("finds")
                .select("id, game_id, seeker_id, accuracy_m, distance_m, status, reason, created_at, seeker:profiles!finds_seeker_id_fkey(display_name)")
                .eq("game_id", value: game.id).eq("status", value: "review")
                .order("created_at", ascending: true).execute().value
            let (fresh, players, roleRows, log, queue) = try await (g, r, ro, a, f)
            reviewQueue = queue
            selected = fresh
            if let i = games.firstIndex(where: { $0.id == fresh.id }) { games[i] = fresh }
            roster = players
            roles = Dictionary(uniqueKeysWithValues: roleRows.map { ($0.userId, $0.role) })
            audit = log
            if fresh.mode == .hotZone { try await loadZones(fresh.id) }
            if fresh.mode == .curfew, fresh.config.hasJail { try await loadJail(fresh.id) } else { jail = nil }
        } catch { report(error) }
    }

    private struct SavedZone: Decodable { let name: String; let lat: Double; let lng: Double }

    private func loadZones(_ gid: UUID) async throws {
        let saved: [SavedZone] = try await supabase.rpc("game_zones", params: GameParam(gid: gid)).execute().value
        guard selected?.id == gid else { return }
        // Keep the same ids while nothing changed, so the map doesn't redraw on every update.
        if saved.count == zones.count, zip(saved, zones).allSatisfy({ $0.name == $1.name && $0.lat == $1.lat && $0.lng == $1.lng }) { return }
        zones = saved.map { ZonePin(name: $0.name, lat: $0.lat, lng: $0.lng) }
    }

    private func loadJail(_ gid: UUID) async throws {
        let saved: JailSpot? = try await supabase.rpc("game_jail", params: GameParam(gid: gid)).execute().value
        guard selected?.id == gid else { return }
        jail = saved
    }

    /// True when you've joined this game as a player. Once it starts, roles
    /// (and in Stage 2, locations) are hidden from your organizer view.
    func isPlaying(_ userId: UUID?) -> Bool {
        guard let userId else { return false }
        return joined.contains { $0.userId == userId }
    }

    // MARK: Actions

    struct CreateParams: Encodable {
        let p_title: String
        let p_kind: String
        let p_starts_at: Date?
        let p_location: String
        let p_config: GameConfig
        let p_mode: GameMode
    }

    func create(title: String, kind: String, startsAt: Date?, location: String, config: GameConfig, organizerId: UUID) async -> Bool {
        await run {
            let id: UUID = try await supabase.rpc("create_game", params: CreateParams(
                p_title: title, p_kind: kind, p_starts_at: startsAt, p_location: location, p_config: config, p_mode: config.mode)).execute().value
            await self.loadGames(organizerId: organizerId)
            if let g = self.games.first(where: { $0.id == id }) { await self.open(g) }
        }
    }

    struct ConfigParams: Encodable { let gid: UUID; let p_config: GameConfig }
    struct GameParam: Encodable { let gid: UUID }
    struct ReasonParams: Encodable { let gid: UUID; let reason: String }
    struct PlayerReasonParams: Encodable { let gid: UUID; let uid: UUID; let reason: String }
    struct RoleParams: Encodable { let gid: UUID; let uid: UUID; let p_role: PlayerRole }

    func saveConfig(_ config: GameConfig) async -> Bool {
        guard let g = selected else { return false }
        return await run { try await supabase.rpc("update_game_config", params: ConfigParams(gid: g.id, p_config: config)).execute() }
    }

    func openLobby() async -> Bool {
        guard let g = selected else { return false }
        return await run { try await supabase.rpc("open_lobby", params: GameParam(gid: g.id)).execute() }
    }

    func start() async -> Bool {
        guard let g = selected else { return false }
        return await run { try await supabase.rpc("start_game", params: GameParam(gid: g.id)).execute() }
    }

    func terminate(reason: String) async -> Bool {
        guard let g = selected else { return false }
        return await run { try await supabase.rpc("terminate_game", params: ReasonParams(gid: g.id, reason: reason)).execute() }
    }

    func remove(_ player: Player, reason: String) async -> Bool {
        guard let g = selected else { return false }
        return await run {
            try await supabase.rpc("remove_player", params: PlayerReasonParams(gid: g.id, uid: player.userId, reason: reason)).execute()
        }
    }

    func setHider(_ player: Player, _ on: Bool) async -> Bool {
        guard let g = selected else { return false }
        return await run {
            try await supabase.rpc("set_player_role", params: RoleParams(gid: g.id, uid: player.userId, p_role: on ? .hider : .pending)).execute()
        }
    }

    /// Puts a player on a side before the game starts.
    func setRole(_ player: Player, _ role: PlayerRole) async -> Bool {
        guard let g = selected else { return false }
        if demo { roles[player.userId] = role; return true }
        return await run {
            try await supabase.rpc("set_player_role", params: RoleParams(gid: g.id, uid: player.userId, p_role: role)).execute()
        }
    }

    // MARK: Curfew and Hot Zone

    struct ModeParams: Encodable { let gid: UUID; let p_mode: GameMode; let p_config: GameConfig }
    struct PlayerParams: Encodable { let gid: UUID; let uid: UUID }
    struct ZoneParam: Encodable, Equatable { let name: String; let lat: Double; let lng: Double }
    struct ZonesParams: Encodable { let gid: UUID; let p_zones: [ZoneParam] }

    /// Only before the lobby opens and while nobody has joined.
    var canSwitchGame: Bool { selected?.status == .draft && joined.isEmpty }

    /// Turns this game into another one with that game's own rules and area size.
    func switchGame(_ setup: GameSetup) async -> Bool {
        guard let g = selected else { return false }
        if demo {
            var new = g
            new.mode = setup.mode; new.config = setup.config; new.boundaryM = setup.radiusM
            zones = []; jail = nil
            selected = new
            return true
        }
        return await run {
            try await supabase.rpc("set_game_mode", params: ModeParams(gid: g.id, p_mode: setup.mode, p_config: setup.config)).execute()
            // The size is saved together with the start point; without one the game's usual size shows.
            if let lat = g.startLat, let lng = g.startLng {
                try await supabase.rpc("set_start_point", params: AreaParams(gid: g.id, lat: lat, lng: lng, radius_m: setup.radiusM)).execute()
            }
        }
    }

    func saveZones(_ pins: [ZonePin]) async -> Bool {
        guard let g = selected else { return false }
        var config = g.config
        config.zones = pins.count
        if demo { zones = pins; selected?.config = config; return true }
        return await run {
            if config != g.config {
                try await supabase.rpc("update_game_config", params: ConfigParams(gid: g.id, p_config: config)).execute()
            }
            try await supabase.rpc("set_zones", params: ZonesParams(gid: g.id, p_zones: Self.zoneParams(pins))).execute()
        }
    }

    nonisolated static func zoneParams(_ pins: [ZonePin]) -> [ZoneParam] {
        pins.map { ZoneParam(name: $0.trimmedName, lat: $0.lat, lng: $0.lng) }
    }

    struct JailParams: Encodable {
        let gid: UUID
        let spot: CLLocationCoordinate2D?

        enum CodingKeys: String, CodingKey { case gid, p_lat, p_lng }

        /// Sends the nulls too: they mean "back to the start point".
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(gid, forKey: .gid)
            try c.encode(spot?.latitude, forKey: .p_lat)
            try c.encode(spot?.longitude, forKey: .p_lng)
        }
    }

    /// Moves the jail, or puts it back at the start point with nil.
    func setJail(_ spot: CLLocationCoordinate2D?) async -> Bool {
        guard let g = selected else { return false }
        if demo {
            guard let place = spot ?? JailLayout(game: g)?.center else { return false }
            jail = JailSpot(lat: place.latitude, lng: place.longitude, radiusM: JailLayout.radiusM, moved: spot != nil)
            return true
        }
        return await run { try await supabase.rpc("set_jail", params: JailParams(gid: g.id, spot: spot)).execute() }
    }

    func shuffleTeams() async -> Bool {
        guard let g = selected else { return false }
        if demo {
            for (i, p) in joined.shuffled().enumerated() { roles[p.userId] = i % 2 == 0 ? .blue : .gold }
            return true
        }
        return await run { try await supabase.rpc("shuffle_teams", params: GameParam(gid: g.id)).execute() }
    }

    /// Puts a runner back who was tagged by mistake.
    func undoTag(_ player: Player) async -> Bool {
        guard let g = selected else { return false }
        if demo { roles[player.userId] = .runner; return true }
        let ok = await run { try await supabase.rpc("curfew_undo_tag", params: PlayerParams(gid: g.id, uid: player.userId)).execute() }
        if ok, live != nil { await loadLive() }
        return ok
    }

    /// Who this organizer may undo a tag for. Watching, that's everyone who was tagged. Playing,
    /// it's only people their own game screen already shows as tagged: offering it for everyone
    /// would let them test who has been caught.
    func canUndoTag(_ player: UUID, playing: Bool, knownHunters: Set<UUID>) -> Bool {
        guard let g = selected, g.mode == .curfew, g.status == .active else { return false }
        if g.config.hasJail {
            // Hunters never change here, so only people in jail were tagged.
            return playing ? live?.curfew?.jailed.contains { $0.userId == player } == true : roles[player] == .jailed
        }
        return playing ? knownHunters.contains(player) : roles[player] == .hunter
    }

    /// Asks the server how the game is going. The organizer's map calls this every few seconds.
    func loadLive() async {
        guard let g = selected, !demo else { return }
        do {
            let data = try await supabase.rpc("mode_state", params: GameParam(gid: g.id)).execute().data
            guard selected?.id == g.id else { return }
            live = try OrganizerLive.decode(data)
            liveOffline = false
            liveProblemReported = false
            // The game was paused or ended before the game row caught up.
            if let phase = live?.common.phase, phase == .paused || phase == .over, selected?.status == .active { await loadDetail() }
        } catch {
            guard !(error is CancellationError), (error as? URLError)?.code != .cancelled, selected?.id == g.id else { return }
            if LiveGameStore.isConnectionProblem(error) { liveOffline = true; return }
            // This repeats by itself, so say it once instead of every few seconds.
            guard !liveProblemReported else { return }
            liveProblemReported = true
            report(error)
        }
    }

    private func clearLive() {
        live = nil; liveOffline = false; liveProblemReported = false
    }

    struct PauseParams: Encodable { let gid: UUID; let reason: String; let is_emergency: Bool }
    struct AreaParams: Encodable { let gid: UUID; let lat: Double; let lng: Double; let radius_m: Int }
    struct ReviewParams: Encodable { let fid: UUID; let approve: Bool; let reason: String }

    func pause(reason: String, emergency: Bool) async -> Bool {
        guard let g = selected else { return false }
        return await run {
            try await supabase.rpc("pause_game", params: PauseParams(gid: g.id, reason: reason, is_emergency: emergency)).execute()
        }
    }

    func resume() async -> Bool {
        guard let g = selected else { return false }
        return await run { try await supabase.rpc("resume_game", params: GameParam(gid: g.id)).execute() }
    }

    func setArea(lat: Double, lng: Double, radius: Int) async -> Bool {
        guard let g = selected else { return false }
        return await run {
            try await supabase.rpc("set_start_point", params: AreaParams(gid: g.id, lat: lat, lng: lng, radius_m: radius)).execute()
        }
    }

    func review(_ find: Find, approve: Bool, reason: String) async -> Bool {
        await run { try await supabase.rpc("review_find", params: ReviewParams(fid: find.id, approve: approve, reason: reason)).execute() }
    }

    /// Everyone's latest position; the server returns only what you may see.
    func loadPositions() async {
        guard let g = selected, !demo else { return }
        do {
            _ = try? await supabase.rpc("tick_game", params: ["gid": g.id]).execute()
            positions = try await supabase.rpc("visible_positions", params: ["gid": g.id]).execute().value
        } catch { report(error) }
    }

    /// Deletes a game that isn't live (not started, finished or stopped). Players,
    /// roles, locations, finds and the log go with it.
    func delete(_ game: Game, organizerId: UUID) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            if !demo { try await supabase.rpc("delete_game", params: GameParam(gid: game.id)).execute() }
            games.removeAll { $0.id == game.id }
            if selected?.id == game.id { await close() }
            if !demo { await loadGames(organizerId: organizerId) }
            return true
        } catch {
            report(error)
            return false
        }
    }

    func joinAsPlayer() async -> Bool {
        guard let g = selected else { return false }
        return await run {
            let _: UUID = try await supabase.rpc("join_game", params: JoinParams(code: g.joinCode)).execute().value
            await self.didJoin()
        }
    }

    /// Runs an action, then reloads the game so the screen matches the server.
    @discardableResult
    private func run(_ body: @escaping () async throws -> Void) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            try await body()
            await loadDetail()
            return true
        } catch {
            report(error)
            await loadDetail()
            return false
        }
    }

    // MARK: Live updates

    private func listen(_ gameId: UUID) async {
        guard channel == nil else { return }
        let id = gameId.uuidString.lowercased()
        let ch = supabase.channel("org-\(id)")
        let streams = [
            ch.postgresChange(AnyAction.self, table: "games", filter: .eq("id", value: id)),
            ch.postgresChange(AnyAction.self, table: "game_players", filter: .eq("game_id", value: id)),
            ch.postgresChange(AnyAction.self, table: "game_roles", filter: .eq("game_id", value: id)),
            ch.postgresChange(AnyAction.self, table: "finds", filter: .eq("game_id", value: id)),
        ]
        do { try await ch.subscribeWithError() } catch { report(error) }
        channel = ch
        tasks = streams.map { stream in
            Task { [weak self] in
                for await _ in stream { await self?.loadDetail() }
            }
        }
    }

    private func stopListening() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        if let channel { await supabase.removeChannel(channel) }
        channel = nil
    }
}
