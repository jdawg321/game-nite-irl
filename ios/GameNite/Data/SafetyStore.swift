import Foundation
import Observation
import Supabase

/// What a player can report with the shield button. Raw values match the server.
enum IncidentKind: String, Codable, CaseIterable, Identifiable {
    case hurt, uncomfortable, unsafe, lost, other
    var id: String { rawValue }

    /// How it reads to the person reporting.
    var title: String {
        switch self {
        case .hurt: "Someone's hurt"
        case .uncomfortable: "Someone is making me uncomfortable"
        case .unsafe: "Unsafe spot or traffic"
        case .lost: "I'm lost or need a hand"
        case .other: "Something else"
        }
    }

    /// How it reads to the organizer.
    var organizerTitle: String {
        switch self {
        case .uncomfortable: "Someone is making them uncomfortable"
        case .lost: "Lost or needs a hand"
        default: title
        }
    }

    var icon: String {
        switch self {
        case .hurt: "cross.case.fill"
        case .uncomfortable: "person.fill.xmark"
        case .unsafe: "exclamationmark.triangle.fill"
        case .lost: "mappin.and.ellipse"
        case .other: "ellipsis.bubble.fill"
        }
    }
}

enum IncidentStatus: String, Codable {
    case open, responding, handled, cancelled
    var isActive: Bool { self == .open || self == .responding }
}

/// The reporter's view of their own report.
struct MyIncident: Codable, Equatable {
    let id: UUID
    let kind: IncidentKind
    var note: String?
    var status: IncidentStatus
    let createdAt: Date
    var alertedAt: Date
    var hasLocation: Bool
    var organizer: String

    enum CodingKeys: String, CodingKey {
        case id, kind, note, status, organizer
        case createdAt = "created_at"
        case alertedAt = "alerted_at"
        case hasLocation = "has_location"
    }

    /// The server alerts the organizer again at most once a minute.
    func canAlertAgain(now: Date = .now) -> Bool {
        status == .open && now.timeIntervalSince(alertedAt) >= 60
    }
}

/// The organizer's view of a report from one of their games.
struct Incident: Codable, Identifiable, Equatable {
    let id: UUID
    let gameId: UUID
    let reporterName: String
    let kind: IncidentKind
    var note: String?
    var status: IncidentStatus
    var lat: Double?
    var lng: Double?
    var accuracyM: Double?
    var locatedAt: Date?
    let createdAt: Date
    var respondedAt: Date?
    var closedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, kind, note, status, lat, lng
        case gameId = "game_id"
        case reporterName = "reporter_name"
        case accuracyM = "accuracy_m"
        case locatedAt = "located_at"
        case createdAt = "created_at"
        case respondedAt = "responded_at"
        case closedAt = "closed_at"
    }

    /// "Maya · 420 ft northeast of the start"
    func whereText(_ game: Game) -> String {
        guard let lat, let lng else { return "\(reporterName) · location unknown" }
        guard let sLat = game.startLat, let sLng = game.startLng else { return reporterName }
        let d = Geo.distance(.init(latitude: sLat, longitude: sLng), .init(latitude: lat, longitude: lng))
        if d < 15 { return "\(reporterName) · at the start point" }
        let word = PingOverlay.compassWord(Geo.bearing(.init(latitude: sLat, longitude: sLng), .init(latitude: lat, longitude: lng)))
        return "\(reporterName) · \(Dist.text(d)) \(word) of the start"
    }
}

/// A report about an organizer; only Game Nite admins can read these.
struct OrganizerReport: Codable, Identifiable, Equatable {
    let id: UUID
    let gameTitle: String
    let organizerName: String
    let reporterName: String
    let note: String
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, note
        case gameTitle = "game_title"
        case organizerName = "organizer_name"
        case reporterName = "reporter_name"
        case createdAt = "created_at"
    }
}

/// Incident reports, both sides: sending and following your own, and the
/// organizer's list. Works in every phase of a game, including while it's paused.
@MainActor @Observable
final class SafetyStore {
    /// The game whose report sheet is open.
    var sheetGame: Game?
    /// Your report that's still being dealt with in the current game.
    var mine: MyIncident?
    var sending: IncidentKind?
    var sheetError: String?
    var canReportOrganizer = false

    /// Reports from games you organize, active ones first.
    var incidents: [Incident] = []
    /// Admins only: open reports about organizers.
    var organizerReports: [OrganizerReport] = []
    var busy = false
    var demo = false

    var report: (Error) -> Void = { _ in }

    private let location: LocationService
    private var loop: Task<Void, Never>?
    /// Goes up with every send or cancel.
    private var changes = 0

    init(location: LocationService) { self.location = location }

    static let sendFailed = "That didn't send. Check your signal and try again. If it's urgent, call 911."

    func active(in gameId: UUID) -> [Incident] {
        incidents.filter { $0.gameId == gameId && $0.status.isActive }
    }

    /// Reports nobody has responded to yet, oldest first.
    var unanswered: [Incident] { incidents.filter { $0.status == .open }.sorted { $0.createdAt < $1.createdAt } }

    // MARK: Refreshing

    /// Every 5 s: your own report, and reports from any game of yours that's running.
    func start(myGame: @escaping () -> UUID?, organizing: @escaping () -> Bool) {
        guard loop == nil, !demo else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let gid = myGame() { await self.loadMine(gid) } else { self.mine = nil }
                if organizing() || !self.unanswered.isEmpty { await self.loadIncidents(quiet: true) }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() {
        loop?.cancel(); loop = nil
        sheetGame = nil; mine = nil; sending = nil; sheetError = nil
        canReportOrganizer = false; incidents = []; organizerReports = []
    }

    func loadMine(_ gid: UUID) async {
        guard !demo, sending == nil else { return }
        let started = changes
        do {
            let fresh: MyIncident? = try await supabase.rpc("my_incident", params: ["gid": gid]).execute().value
            // Skip an answer that's older than something you just sent or cancelled.
            if started == changes, sending == nil { mine = fresh }
        } catch {
            // Keep the last known state when the signal drops.
        }
    }

    func loadIncidents(quiet: Bool = false) async {
        guard !demo else { return }
        do {
            incidents = try await supabase.rpc("organizer_incidents").execute().value
        } catch { if !quiet { report(error) } }
    }

    func loadOrganizerReports() async {
        guard !demo else { return }
        organizerReports = (try? await supabase.rpc("organizer_reports_open").execute().value) ?? organizerReports
    }

    // MARK: Reporting

    func openSheet(_ game: Game) {
        sheetError = nil
        sheetGame = game
        guard !demo else { return }
        canReportOrganizer = false
        Task {
            canReportOrganizer = (try? await supabase.rpc("can_report_organizer", params: ["gid": game.id]).execute().value) ?? false
        }
    }

    struct ReportParams: Encodable, Sendable {
        let gid: UUID
        let p_kind: IncidentKind
        var p_note: String?
        var p_lat: Double?
        var p_lng: Double?
        var p_accuracy_m: Double?
        var p_recorded_at: Date?
    }

    /// Sends right away with the newest location the phone has, so a slow GPS never
    /// delays the alert, then follows up with a fresh one. Repeating a report updates it.
    @discardableResult
    func send(_ kind: IncidentKind, note: String? = nil, game: Game) async -> Bool {
        guard sending == nil else { return false }
        sending = kind
        changes += 1
        sheetError = nil
        let recent = location.latest.flatMap { Date.now.timeIntervalSince($0.recordedAt) < 60 ? $0 : nil }
        defer { sending = nil }
        guard await submit(kind, note: note, game: game, at: recent) else { return false }
        if recent == nil, !demo, location.canTrack {
            Task {
                guard let fix = await location.freshFix(), mine?.kind == kind else { return }
                await submit(kind, note: nil, game: game, at: fix)
            }
        }
        return true
    }

    @discardableResult
    private func submit(_ kind: IncidentKind, note: String?, game: Game, at fix: LocationSample?) async -> Bool {
        if demo {
            mine = MyIncident(id: mine?.id ?? UUID(), kind: kind, note: note ?? mine?.note, status: .open, createdAt: .now,
                              alertedAt: .now, hasLocation: true, organizer: "Lucas")
            return true
        }
        let params = ReportParams(gid: game.id, p_kind: kind, p_note: note, p_lat: fix?.latitude, p_lng: fix?.longitude,
                                  p_accuracy_m: fix?.accuracy, p_recorded_at: fix?.recordedAt)
        changes += 1
        do {
            mine = try await Self.withTimeout(12) {
                try await supabase.rpc("report_incident", params: params).execute().value
            }
            return true
        } catch {
            sheetError = (error as? PostgrestError)?.message ?? Self.sendFailed
            return false
        }
    }

    func cancelMine() async {
        guard let m = mine else { return }
        changes += 1
        if demo { mine = nil; return }
        do {
            try await Self.withTimeout(12) { _ = try await supabase.rpc("cancel_incident", params: ["iid": m.id]).execute() }
            changes += 1
            mine = nil
        } catch { sheetError = "That didn't send. Check your signal and try again." }
    }

    func reportOrganizer(_ note: String, game: Game) async -> Bool {
        sheetError = nil
        if demo { return true }
        do {
            let params = ["gid": game.id.uuidString, "p_note": note]
            try await Self.withTimeout(12) { _ = try await supabase.rpc("report_organizer", params: params).execute() }
            return true
        } catch {
            sheetError = (error as? PostgrestError)?.message ?? "That didn't send. Check your signal and try again."
            return false
        }
    }

    // MARK: Organizer actions

    func respond(_ i: Incident) async { await act("respond_incident", ["iid": i.id]) { self.setDemo(i, .responding) } }
    func handle(_ i: Incident) async { await act("handle_incident", ["iid": i.id]) { self.setDemo(i, .handled) } }

    func close(_ r: OrganizerReport) async {
        await act("close_organizer_report", ["rid": r.id]) { self.organizerReports.removeAll { $0.id == r.id } }
        await loadOrganizerReports()
    }

    private func act(_ fn: String, _ params: [String: UUID], demo local: () -> Void) async {
        if demo { local(); return }
        busy = true
        defer { busy = false }
        do { try await supabase.rpc(fn, params: params).execute() } catch { report(error) }
        await loadIncidents()
    }

    private func setDemo(_ i: Incident, _ s: IncidentStatus) {
        guard let n = incidents.firstIndex(where: { $0.id == i.id }) else { return }
        incidents[n].status = s
    }

    struct TimedOut: Error {}

    /// With weak signal a request can hang for a minute; safety reports give up sooner so you can act.
    nonisolated static func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask { try await Task.sleep(for: .seconds(seconds)); throw TimedOut() }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw TimedOut() }
            return first
        }
    }
}
