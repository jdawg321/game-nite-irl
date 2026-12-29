import Foundation
import Observation
import Supabase

/// Runs the player side of a live game: GPS on/off with the game, location
/// reports, what you may see on the map, your clue, finds and results.
/// Every decision (phase, visibility, find checks, ranking) is made by the server.
@MainActor @Observable
final class LiveGameStore {
    var positions: [VisiblePosition] = []
    var clue: Clue?
    /// Finds waiting for the hiding group (shown to hiders and found players).
    var toConfirm: [Find] = []
    /// Your own latest find request, if any.
    var myFind: Find?
    var results: [ResultRow] = []
    var outOfBounds = false
    var lastReportAt: Date?
    /// When this phone began following the game, for telling "nothing sent yet" from "just started".
    var trackingSince: Date?
    /// Phones report about every 25 s, so 90 s of silence means something's wrong.
    static func isStale(_ last: Date, now: Date = .now) -> Bool { now.timeIntervalSince(last) > 90 }
    var findBusy = false
    /// Short message after a find attempt ("Keep looking", "Waiting for…").
    var findMessage: String?
    /// Direction ping state (seekers, when the organizer turned pings on).
    var ping: PingInfo?
    /// End-of-game reveal: where the hiding group ended and how far you were.
    var reveal: RevealInfo?
    var revealLoaded = false

    var report: (Error) -> Void = { _ in }

    /// The last background update couldn't reach the server. Shown as a banner, never an alert.
    var offline = false

    nonisolated static func isConnectionProblem(_ error: Error) -> Bool {
        (error as NSError).domain == NSURLErrorDomain
    }

    /// For updates that repeat by themselves: a dropped signal shows the banner, anything else is reported.
    private func reportBackground(_ error: Error) {
        guard !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
        if Self.isConnectionProblem(error) { offline = true } else { report(error) }
    }

    private let location: LocationService
    private var gameId: UUID?
    private var pollTask: Task<Void, Never>?
    private var channel: RealtimeChannelV2?
    private var channelTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var pingScheduledFor: Date?

    init(location: LocationService) {
        self.location = location
    }

    // MARK: Lifecycle

    /// Called whenever the current game or its status changes.
    func sync(game: Game?, isMember: Bool) async {
        guard let game, isMember else { await stop(); return }
        switch game.status {
        case .preparing, .active, .paused:
            if gameId != game.id { await stop(); gameId = game.id }
            startTracking(game.id, every: game.mode.reportInterval)
            // The newer games get everything else from ModeStore.
            guard game.mode == .sardines else { return }
            startPolling(game.id)
            await listen(game.id)
        case .finished, .terminated:
            stopTracking()
            pollTask?.cancel(); pollTask = nil
            gameId = game.id
            guard game.mode == .sardines else { return }
            await refreshFinds(game.id)
            await loadResults(game.id)
            await loadReveal(game.id)
        default:
            await stop()
        }
    }

    func stop() async {
        stopTracking()
        pollTask?.cancel(); pollTask = nil
        channelTask?.cancel(); channelTask = nil
        if let channel { await supabase.removeChannel(channel) }
        channel = nil
        gameId = nil
        positions = []; clue = nil; toConfirm = []; myFind = nil; results = []
        outOfBounds = false; findMessage = nil; offline = false; lastReportAt = nil; trackingSince = nil
        ping = nil; reveal = nil; revealLoaded = false
        pingTask?.cancel(); pingTask = nil; pingScheduledFor = nil
    }

    private func startTracking(_ gid: UUID, every seconds: TimeInterval) {
        if trackingSince == nil { trackingSince = .now }
        location.interval = seconds
        location.onSample = { [weak self] sample in
            Task { await self?.send(sample, gid: gid) }
        }
        location.start()
    }

    private func stopTracking() {
        location.stop()
        location.onSample = nil
        location.interval = LocationService.sampleInterval
    }

    private func startPolling(_ gid: UUID) {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh(gid)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func listen(_ gid: UUID) async {
        guard channel == nil else { return }
        let ch = supabase.channel("live-\(gid.uuidString.lowercased())")
        let changes = ch.postgresChange(AnyAction.self, table: "finds",
                                        filter: .eq("game_id", value: gid.uuidString.lowercased()))
        do { try await ch.subscribeWithError() } catch { reportBackground(error) }
        channel = ch
        channelTask = Task { [weak self] in
            for await _ in changes { await self?.refreshFinds(gid) }
        }
    }

    // MARK: Server calls

    struct ReportParams: Encodable {
        let gid: UUID
        let lat: Double
        let lng: Double
        let accuracy_m: Double
        let recorded_at: Date
        var on_demand: Bool = false
    }

    struct ReportReply: Decodable { let tracking: Bool; let out_of_bounds: Bool? }

    private func send(_ sample: LocationSample, gid: UUID) async {
        do {
            let reply: ReportReply = try await supabase.rpc("report_location", params: ReportParams(
                gid: gid, lat: sample.latitude, lng: sample.longitude,
                accuracy_m: sample.accuracy, recorded_at: sample.recordedAt)).execute().value
            lastReportAt = .now
            offline = false
            outOfBounds = reply.out_of_bounds ?? false
        } catch { reportBackground(error) }
    }

    func refresh(_ gid: UUID) async {
        do {
            _ = try? await supabase.rpc("tick_game", params: ["gid": gid]).execute()
            async let p: [VisiblePosition] = supabase.rpc("visible_positions", params: ["gid": gid]).execute().value
            async let c: Clue? = supabase.rpc("my_clue", params: ["gid": gid]).execute().value
            let (pos, clue) = try await (p, c)
            positions = pos
            self.clue = clue
            offline = false
            await loadPing(gid)
            if let me = pos.first(where: { $0.grp == "me" }) { outOfBounds = me.outOfBounds }
        } catch { reportBackground(error) }
        await refreshFinds(gid)
    }

    func refreshFinds(_ gid: UUID) async {
        do {
            let rows: [Find] = try await supabase.from("finds")
                .select("id, game_id, seeker_id, accuracy_m, distance_m, status, reason, created_at, seeker:profiles!finds_seeker_id_fkey(display_name)")
                .eq("game_id", value: gid)
                .order("created_at", ascending: false)
                .limit(30)
                .execute().value
            let me = try? await supabase.auth.session.user.id
            myFind = rows.first { $0.seekerId == me }
            toConfirm = rows.filter { $0.status == .confirming && $0.seekerId != me }
        } catch { reportBackground(error) }
    }

    /// Fetches the ping state and, if a ping is coming, wakes up exactly when it
    /// fires so the arrow appears on time (not up to one poll late).
    func loadPing(_ gid: UUID) async {
        do {
            let p: PingInfo? = try await supabase.rpc("my_ping", params: ["gid": gid]).execute().value
            ping = p
            if let next = p?.nextAt, next > .now, pingScheduledFor != next {
                pingScheduledFor = next
                pingTask?.cancel()
                pingTask = Task { [weak self] in
                    let wait = next.timeIntervalSinceNow + 0.4
                    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                    guard !Task.isCancelled else { return }
                    await self?.loadPing(gid)
                }
            }
        } catch { reportBackground(error) }
    }

    func loadReveal(_ gid: UUID) async {
        do {
            reveal = try await supabase.rpc("game_reveal", params: ["gid": gid]).execute().value
        } catch { report(error) }
        revealLoaded = true
    }

    func loadResults(_ gid: UUID) async {
        do {
            results = try await supabase.rpc("game_results", params: ["gid": gid]).execute().value
        } catch { report(error) }
    }

    struct FindParams: Encodable {
        let gid: UUID
        let lat: Double
        let lng: Double
        let accuracy_m: Double
        let recorded_at: Date
    }

    /// Takes a fresh GPS fix and asks the server to check the find.
    func requestFind() async {
        guard let gid = gameId else { return }
        findBusy = true
        findMessage = "Getting a fresh GPS fix…"
        defer { findBusy = false }
        guard let fix = await location.freshFix() else {
            findMessage = "Couldn't get a GPS fix. Step into the open and try again."
            return
        }
        do {
            let r: FindResult = try await supabase.rpc("request_find", params: FindParams(
                gid: gid, lat: fix.latitude, lng: fix.longitude,
                accuracy_m: fix.accuracy, recorded_at: fix.recordedAt)).execute().value
            switch r.result {
            case "confirming": findMessage = "Close enough! Waiting for the hiding group to confirm."
            case "review": findMessage = "Sent to the organizer to check (GPS wasn't precise enough)."
            default: findMessage = r.distanceBand == "close" ? "Not quite. You're close, keep looking." : "They're not here. Keep looking."
            }
            await refreshFinds(gid)
        } catch {
            findMessage = nil
            report(error)
        }
    }

    struct ConfirmParams: Encodable { let fid: UUID; let is_here: Bool }

    func confirm(_ find: Find, here: Bool) async {
        do {
            try await supabase.rpc("confirm_find", params: ConfirmParams(fid: find.id, is_here: here)).execute()
            toConfirm.removeAll { $0.id == find.id }
            if let gid = gameId { await refresh(gid) }
        } catch { report(error) }
    }
}
