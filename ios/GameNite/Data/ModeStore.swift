import Foundation
import Observation
import Supabase

/// The part of mode_state every new game shares.
struct ModeCommon: Codable, Equatable {
    enum Phase: String, Codable {
        case countdown, headStart = "head_start", live, paused, over
    }

    var mode: GameMode
    var phase: Phase
    /// Seconds of play when the server answered. Negative before play begins.
    var elapsedS: Double
    var durationS: Double
    var seekStartsAt: Date?
    var endsAt: Date?
    /// You organize this game and aren't playing in it.
    var organizerView: Bool

    enum CodingKeys: String, CodingKey {
        case mode, phase
        case elapsedS = "elapsed_s"
        case durationS = "duration_s"
        case seekStartsAt = "seek_starts_at"
        case endsAt = "ends_at"
        case organizerView = "organizer_view"
    }
}

/// Follows a live Curfew or Hot Zone game by asking the server for mode_state every 3 s,
/// or every 2 s while a screen asks for it with `pollFast`.
/// This is for the game you're in. An organizer who only watches uses `OrganizerStore.live`.
@MainActor @Observable
final class ModeStore {
    var common: ModeCommon?
    var curfew: CurfewState?
    var hotZone: HotZoneState?
    /// When `common` arrived. Clocks count on from here between updates.
    var receivedAt: Date?

    var curfewResults: CurfewResults?
    var hotZoneResults: HotZoneResults?
    /// The results call has finished, even if it found nothing.
    var resultsLoaded = false

    /// The last update couldn't reach the server. Show a banner, never an alert.
    var offline = false
    /// A `call` is on its way.
    var busy = false
    /// Debug-only sample data: nothing touches the network.
    var demo = false

    var report: (Error) -> Void = { _ in }
    /// The server says the game was paused, resumed or ended before the game row caught up.
    var phaseChanged: () async -> Void = {}
    /// Asks the server for mode_state or mode_results. Tests swap it out.
    var fetch: (_ fn: String, _ gid: UUID) async throws -> Data = { fn, gid in
        try await supabase.rpc(fn, params: GameParam(gid: gid)).execute().data
    }

    /// Runs one of the mode's own functions. Tests swap it out.
    var send: @Sendable (_ fn: String, _ params: any Encodable & Sendable) async throws -> Data = { fn, params in
        try await supabase.rpc(fn, params: params).execute().data
    }

    private(set) var gameId: UUID?
    private var pollTask: Task<Void, Never>?
    /// Replies can arrive out of order, so each request gets a number and older ones lose.
    private var asked = 0
    private var applied = 0
    private var reportedProblem = false

    static let pollSeconds: Double = 3
    static let fastPollSeconds: Double = 2
    private var fastReasons: Set<String> = []
    /// Seconds between updates right now.
    var pollInterval: Double { fastReasons.isEmpty ? Self.pollSeconds : Self.fastPollSeconds }

    /// Asks for quicker updates while something fast is going on, like a tap battle or a rescue.
    /// Each reason counts on its own, so turn off the same one you turned on. Leaving the game
    /// turns them all off.
    func pollFast(_ on: Bool, for reason: String) {
        if on { fastReasons.insert(reason) } else { fastReasons.remove(reason) }
    }

    // MARK: Time

    /// Seconds of play at `date`. Counts on by itself between updates, stands still while
    /// paused or over, and never passes the end.
    func elapsed(at date: Date = .now) -> Double {
        guard let common, let receivedAt else { return 0 }
        return Self.elapsed(common, receivedAt: receivedAt, at: date)
    }

    nonisolated static func elapsed(_ c: ModeCommon, receivedAt: Date, at date: Date) -> Double {
        guard c.phase != .paused, c.phase != .over else { return c.elapsedS }
        return min(c.elapsedS + max(0, date.timeIntervalSince(receivedAt)), c.durationS)
    }

    /// Seconds of play left at `date`.
    func remaining(at date: Date = .now) -> Double {
        guard let common else { return 0 }
        return max(0, common.durationS - max(0, elapsed(at: date)))
    }

    /// Play has begun and isn't paused or over.
    func isPlaying(at date: Date = .now) -> Bool {
        guard let common, common.phase != .paused, common.phase != .over else { return false }
        return elapsed(at: date) >= 0
    }

    // MARK: Lifecycle

    /// Called whenever the game or its status changes. `follow` is whether you may see it
    /// (a player, or the organizer watching).
    func sync(game: Game?, follow: Bool) async {
        guard let game, follow, game.mode.usesModeState else { stop(); return }
        if gameId != game.id { stop(); gameId = game.id }
        if demo { return }
        switch game.status {
        case .preparing, .active, .paused:
            startPolling(game.id)
        case .finished, .terminated:
            pollTask?.cancel(); pollTask = nil
            if !resultsLoaded { await loadResults() }
        case .draft, .lobby:
            stop()
        }
    }

    func stop() {
        pollTask?.cancel(); pollTask = nil
        gameId = nil
        common = nil; curfew = nil; hotZone = nil; receivedAt = nil
        curfewResults = nil; hotZoneResults = nil; resultsLoaded = false
        offline = false; busy = false; reportedProblem = false
        applied = asked
        fastReasons = []
    }

    private func startPolling(_ gid: UUID) {
        guard pollTask == nil else { Task { await refresh() }; return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                // The last second is only waited out if nobody wants quicker updates by then.
                try? await Task.sleep(for: .seconds(Self.fastPollSeconds))
                if self?.pollInterval == Self.pollSeconds {
                    try? await Task.sleep(for: .seconds(Self.pollSeconds - Self.fastPollSeconds))
                }
            }
        }
    }

    // MARK: Server calls

    private struct GameParam: Encodable { let gid: UUID }

    func refresh() async {
        guard let gid = gameId, !demo else { return }
        asked += 1
        let mine = asked
        do {
            let data = try await fetch("mode_state", gid)
            guard gid == gameId, mine > applied else { return }
            applied = mine
            let before = common?.phase
            try apply(data)
            offline = false
            reportedProblem = false
            if let now = common?.phase, now != before, now == .over || now == .paused || before == .paused {
                await phaseChanged()
            }
        } catch { background(error) }
    }

    /// Takes one mode_state reply. Separate so tests and demos can feed it JSON.
    func apply(_ data: Data, at date: Date = .now) throws {
        let decoder = PostgrestClient.Configuration.jsonDecoder
        // null: the game hasn't started.
        guard let c = try decoder.decode(ModeCommon?.self, from: data) else { return }
        // Paused and over carry no people or places, so nothing old may stay on the map.
        let bare = c.phase == .paused || c.phase == .over
        let nextCurfew = c.mode == .curfew && !bare ? try decoder.decode(CurfewState.self, from: data) : nil
        let nextHotZone = c.mode == .hotZone && !bare ? try decoder.decode(HotZoneState.self, from: data) : nil
        common = c
        curfew = nextCurfew
        hotZone = nextHotZone
        receivedAt = date
    }

    /// Runs in its own task: the caller may be the poll that `sync` has just cancelled, or a
    /// pull to refresh that let go, and neither may take the results down with it.
    func loadResults() async {
        await Task { await fetchResults() }.value
    }

    private func fetchResults() async {
        guard let gid = gameId, !demo else { return }
        do {
            let data = try await fetch("mode_results", gid)
            guard gid == gameId else { return }
            try applyResults(data)
            offline = false
        } catch {
            guard gid == gameId else { return }
            background(error)
        }
        resultsLoaded = true
    }

    func applyResults(_ data: Data) throws {
        struct Head: Decodable { let mode: GameMode }
        let decoder = PostgrestClient.Configuration.jsonDecoder
        switch try decoder.decode(Head?.self, from: data)?.mode {
        case .curfew: curfewResults = try decoder.decode(CurfewResults.self, from: data)
        case .hotZone: hotZoneResults = try decoder.decode(HotZoneResults.self, from: data)
        default: break
        }
    }

    /// Runs one of the mode's own functions (a tag, a vote), then catches up with the server.
    /// `params` must include the game as `gid`. Errors show in the app's alert.
    @discardableResult
    func call(_ fn: String, params: some Encodable & Sendable) async -> Bool {
        if demo { return true }
        busy = true
        defer { busy = false }
        do {
            _ = try await send(fn, params)
            await refresh()
            return true
        } catch {
            report(error)
            await refresh()
            return false
        }
    }

    /// Runs a function many times over (a batch of taps) and returns its answer, or nil if it
    /// failed or took longer than `timeout`. It stays quiet: no alert, no `busy`, and no update
    /// afterwards. nil means drop it, never send it again. Also nil in a demo.
    func call<T: Decodable & Sendable>(_ fn: String, params: some Encodable & Sendable, returning: T.Type,
                                       timeout: Duration = .seconds(4)) async -> T? {
        guard !demo, let gid = gameId else { return nil }
        let send = send
        let data = await withTaskGroup(of: Data?.self) { group in
            group.addTask { try? await send(fn, params) }
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard gid == gameId, let data else { return nil }
        return try? PostgrestClient.Configuration.jsonDecoder.decode(T.self, from: data)
    }

    /// Updates repeat by themselves: a dropped signal shows the banner, and anything else is
    /// reported once instead of every 3 s.
    private func background(_ error: Error) {
        guard !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
        if LiveGameStore.isConnectionProblem(error) { offline = true; return }
        guard !reportedProblem else { return }
        reportedProblem = true
        report(error)
    }

    #if DEBUG
    /// Sets the shared fields for a demo screen. Set `curfew` or `hotZone` yourself.
    func loadDemo(_ mode: GameMode, phase: ModeCommon.Phase = .live, elapsed: Double, duration: Double = 1200, organizerView: Bool = false) {
        demo = true
        common = ModeCommon(mode: mode, phase: phase, elapsedS: elapsed, durationS: duration,
                            seekStartsAt: .now.addingTimeInterval(-elapsed),
                            endsAt: .now.addingTimeInterval(duration - elapsed), organizerView: organizerView)
        receivedAt = .now
        resultsLoaded = true
    }
    #endif
}
