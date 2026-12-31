import SwiftUI

/// What the server says after a batch of taps.
struct HotZoneTapReply: Decodable, Equatable, Sendable {
    var meter: Double
    var counted = 0
    /// Both teams are still inside.
    var battle = true
    var owner: String?

    enum CodingKeys: String, CodingKey { case meter, counted, battle, owner }

    init(meter: Double, counted: Int = 0, battle: Bool = true, owner: String? = nil) {
        self.meter = meter; self.counted = counted; self.battle = battle; self.owner = owner
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // No meter means no news about the bar (the zone just closed, say).
        meter = try c.decode(Double.self, forKey: .meter)
        counted = (try? c.decodeIfPresent(Int.self, forKey: .counted)) ?? 0
        battle = (try? c.decodeIfPresent(Bool.self, forKey: .battle)) ?? true
        owner = (try? c.decodeIfPresent(String.self, forKey: .owner)) ?? nil
    }
}

/// The bar as this phone sees it: the server's last word plus your own taps it hasn't counted yet.
/// Times are seconds on any clock that only goes forward.
struct TapMeter: Equatable {
    static let end = 100.0
    /// The server counts at most this many a second from one person, so the bar doesn't
    /// promise more than that.
    static let tapsPerSecond = 6.0
    /// An answer to your own taps is newer than an update that was asked for before it.
    static let answerWins = 1.0
    /// An answer that takes longer than this no longer holds updates back.
    static let answerWait = 2.0

    let team: HotZoneTeam
    private(set) var server: Double
    /// Taps not sent yet, and how many of them moved the bar here.
    private(set) var waiting = 0
    private var waitingMoves = 0
    /// Taps on their way.
    private(set) var sent = 0
    private var sentMoves = 0
    private var sentAt = -Double.infinity
    private var answeredAt = -Double.infinity
    private var credit = TapMeter.tapsPerSecond
    private var creditAt: Double

    init(team: HotZoneTeam, meter: Double, at now: Double) {
        self.team = team
        server = Self.clamp(meter)
        creditAt = now
    }

    private static func clamp(_ v: Double) -> Double { min(max(v, -end), end) }
    static func sign(_ team: HotZoneTeam) -> Double { team == .blue ? 1 : -1 }

    /// Where the bar stands, from -100 (Gold) to 100 (Blue).
    var shown: Double { Self.clamp(server + Self.sign(team) * Double(waitingMoves + sentMoves)) }

    mutating func tap(_ n: Int = 1, at now: Double) {
        credit = min(Self.tapsPerSecond, credit + max(0, now - creditAt) * Self.tapsPerSecond)
        creditAt = now
        let moves = min(n, Int(credit))
        credit -= Double(moves)
        waiting += n
        waitingMoves += moves
    }

    /// The next batch, or nil when there's nothing to send or one is still on its way.
    mutating func take(at now: Double) -> Int? {
        guard sent == 0, waiting > 0 else { return nil }
        sent = waiting; sentMoves = waitingMoves; sentAt = now
        waiting = 0; waitingMoves = 0
        return sent
    }

    /// The batch came back. nil means it was lost: those taps are gone and never sent again.
    mutating func answered(_ meter: Double?, at now: Double) {
        sent = 0; sentMoves = 0
        guard let meter else { return }
        server = Self.clamp(meter)
        answeredAt = now
    }

    /// The regular update said where the bar is.
    mutating func heard(_ meter: Double, at now: Double) {
        if sent > 0, now - sentAt < Self.answerWait { return }
        if now - answeredAt < Self.answerWins { return }
        server = Self.clamp(meter)
    }

    /// Taps don't count right now, so nothing may be sent or shown.
    mutating func drop() { waiting = 0; waitingMoves = 0 }

    /// Blue's part of the bar, 0…1.
    static func blueShare(_ meter: Double) -> Double { (clamp(meter) + end) / (2 * end) }

    static func leader(_ meter: Double) -> HotZoneTeam? { abs(meter) < 0.5 ? nil : meter > 0 ? .blue : .gold }

    /// The team whose end the bar has reached.
    static func holder(_ meter: Double) -> HotZoneTeam? { abs(meter) >= end - 0.5 ? leader(meter) : nil }
}

/// The tap battle you're standing in: counts taps, sends them in batches and moves the bar.
@MainActor @Observable
final class HotZoneBattle {
    /// Where the bar is drawn. Jumps on your own taps, slides to what the server says.
    private(set) var shown: Double = 0
    /// The zone you're fighting over, kept a moment after it ends so quick fingers don't land
    /// on whatever shows up next.
    private(set) var zoneId: Int?
    private(set) var over = false
    /// Both teams are inside, so taps count.
    private(set) var open = false
    private(set) var pressed = false

    /// Sends a batch. nil when it was lost.
    @ObservationIgnored var send: (_ zone: Int, _ taps: Int) async -> HotZoneTapReply? = { _, _ in nil }
    /// The answer says something the screen doesn't show yet.
    @ObservationIgnored var changed: () async -> Void = {}
    /// How the bar slides. nil jumps.
    @ObservationIgnored var settle: Animation? = .smooth(duration: 0.6)

    @ObservationIgnored private(set) var meter: TapMeter?
    @ObservationIgnored private var openedS: Double?
    @ObservationIgnored private var owner: HotZoneTeam?
    @ObservationIgnored private(set) var lastTapAt = -Double.infinity
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var ending: Task<Void, Never>?

    /// Every phone waits a slightly different time, so a big battle doesn't send all at once.
    nonisolated static var batchSeconds: Double { .random(in: 1.6...1.9) }
    nonisolated static var now: Double { ProcessInfo.processInfo.systemUptime }

    var active: Bool { zoneId != nil }
    func tapped(within seconds: Double) -> Bool { Self.now - lastTapAt < seconds }

    /// Call with every update: the zone you're in, if any.
    func sync(_ zone: HotZoneState.Zone?, team: HotZoneTeam?) {
        guard let zone, let team, let battle = zone.battle else { finish(); return }
        if zone.id != zoneId || zone.openedS != openedS || meter?.team != team || over {
            begin(zone, team: team, meter: battle.meter)
        } else {
            owner = zone.owner
            meter?.heard(battle.meter, at: Self.now)
            slide()
        }
        open = zone.bothInside
        if !open { meter?.drop(); slide() }
    }

    private func begin(_ zone: HotZoneState.Zone, team: HotZoneTeam, meter value: Double) {
        stop()
        zoneId = zone.id; openedS = zone.openedS; owner = zone.owner
        meter = TapMeter(team: team, meter: value, at: Self.now)
        shown = value
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.batchSeconds))
                guard !Task.isCancelled else { return }
                await self?.flush()
            }
        }
    }

    func tap(_ n: Int = 1) {
        lastTapAt = Self.now
        guard open, !over else { return }
        meter?.tap(n, at: lastTapAt)
        if let m = meter { shown = m.shown }
    }

    func press(_ down: Bool) { if pressed != down { pressed = down } }

    /// Sends what's waiting. One batch at a time: if the last one is slow, taps wait for it.
    func flush() async {
        guard open, let zone = zoneId, let n = meter?.take(at: Self.now) else { return }
        let opened = openedS
        let reply = await send(zone, n)
        guard zone == zoneId, opened == openedS, !over else { return }
        meter?.answered(reply?.meter, at: Self.now)
        slide()
        guard let reply else { return }
        if !reply.battle { open = false; meter?.drop(); slide() }
        if !reply.battle || reply.owner != owner?.rawValue { await changed() }
    }

    private func slide() {
        guard let m = meter, m.shown != shown else { return }
        withAnimation(settle) { shown = m.shown }
    }

    /// The battle is over. Stays up until your fingers have stopped, but never long.
    private func finish() {
        guard active, !over else { return }
        loop?.cancel(); loop = nil
        open = false
        guard tapped(within: 1.5) else { stop(); return }
        over = true
        ending = Task { [weak self] in
            for _ in 0..<16 {
                try? await Task.sleep(for: .seconds(0.25))
                guard !Task.isCancelled else { return }
                if self?.tapped(within: 1) != true { break }
            }
            self?.stop()
        }
    }

    func stop() {
        loop?.cancel(); loop = nil
        ending?.cancel(); ending = nil
        zoneId = nil; openedS = nil; meter = nil; owner = nil
        open = false; over = false; pressed = false
    }
}

/// What the battle panel says.
struct HotZoneBattleWords: Equatable {
    var title: String
    var left: String
    var right: String
    /// For VoiceOver.
    var bar: String

    static func make(zone: String, team: HotZoneTeam, owner: HotZoneTeam?, meter: Double, open: Bool, over: Bool) -> HotZoneBattleWords {
        let lead = TapMeter.leader(meter), end = TapMeter.holder(meter)
        let title = if over {
            owner == team ? "\(team.name) has \(zone)" : "The battle is over"
        } else if !open {
            "\(team.other.name) stepped out. Stay in"
        } else if end == team {
            "\(team.name) has \(zone). Keep tapping"
        } else if end == team.other {
            "\(team.other.name) has \(zone). Tap it back"
        } else {
            "Both teams are here. Tap!"
        }
        let share = Int((TapMeter.blueShare(meter) * 100).rounded())
        return HotZoneBattleWords(
            title: title,
            left: lead == .blue ? "Blue is ahead" : "Blue",
            right: lead == .gold ? "Gold is ahead" : "Gold",
            bar: lead.map { "\($0.name) is ahead at \(zone), \($0 == .blue ? share : 100 - share) percent" } ?? "\(zone) is even")
    }

    /// "3 on 2", your team first.
    static func sides(_ zone: HotZoneState.Zone?, team: HotZoneTeam) -> String? {
        guard let zone, let mine = zone.count(team), let theirs = zone.count(team.other), mine > 0, theirs > 0 else { return nil }
        return "\(mine) on \(theirs)"
    }
}
