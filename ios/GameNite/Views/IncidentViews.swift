import MapKit
import SwiftUI

// MARK: - Player: shield button

/// Always on the game map, above the bottom panel. Shows your report's status once you've sent one.
struct ShieldButton: View {
    let game: Game
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            if let m = app.safety.mine {
                Button { app.safety.openSheet(game) } label: {
                    Text(m.status == .responding ? "\(m.organizer) is on the way" : "Report sent")
                        .font(.gn(.subheadline, .bold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 14).frame(height: 44)
                        .background(Theme.bg.opacity(0.93), in: Capsule())
                        .overlay(Capsule().strokeBorder(m.status == .responding ? Theme.ok : Theme.warn, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            Button { app.safety.openSheet(game) } label: {
                Image(systemName: "shield.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(Theme.bg.opacity(0.93), in: Circle())
                    .overlay(Circle().strokeBorder(Color(hex: 0x6B7480), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Get help or report a problem")
        }
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

// MARK: - Player: report sheet

struct IncidentSheet: View {
    let game: Game
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var writing: Writing?
    @State private var note = ""
    @State private var organizerReportSent = false
    @State private var cantCall = false
    @FocusState private var noteFocused: Bool

    enum Writing { case other, organizer }

    private var safety: SafetyStore { app.safety }
    private var isOrganizer: Bool { game.organizerId != nil && game.organizerId == app.myUserId }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if organizerReportSent {
                    organizerSent
                } else if let writing {
                    writeStep(writing)
                } else if isOrganizer {
                    organizerStep
                } else if let mine = safety.mine {
                    sentStep(mine)
                } else {
                    chooseStep
                }
            }
            .padding(20)
            .padding(.top, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Theme.ink)
        .background(Theme.bg)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.success, trigger: safety.mine?.id) { _, new in new != nil }
        .alert("This device can't make calls", isPresented: $cantCall) {
            Button("OK", role: .cancel) {}
        } message: { Text("Call 911 from another phone.") }
    }

    // MARK: Steps

    @ViewBuilder
    private var chooseStep: some View {
        header("What's wrong?", "Goes straight to the organizer with your location. Other players never see it.")
        call911
        errorText
        ForEach(IncidentKind.allCases) { kind in
            row(kind.icon, kind.title, detail: kind == .other ? "Type a short note" : nil, loading: safety.sending == kind) {
                if kind == .other { startWriting(.other) } else { Task { await safety.send(kind, game: game) } }
            }
        }
        if safety.canReportOrganizer {
            row("person.badge.shield.checkmark.fill", "Report the organizer", detail: "Goes to Game Nite, not to them", tint: Theme.warn) {
                startWriting(.organizer)
            }
        }
    }

    @ViewBuilder
    private func sentStep(_ m: MyIncident) -> some View {
        let coming = m.status == .responding
        Image(systemName: coming ? "figure.walk.circle.fill" : "checkmark.shield.fill")
            .font(.system(size: 44)).foregroundStyle(coming ? Theme.ok : Theme.neon)
        header(coming ? "\(m.organizer) is on the way" : "Sent to \(m.organizer)",
               coming ? "Stay where you are if it's safe. If it gets worse, call 911."
                      : "You'll see here when they respond. If anyone is in danger, call 911 now.")
        Label(m.kind.title, systemImage: m.kind.icon)
            .font(.gn(.subheadline, .semibold)).panel()
        if !m.hasLocation {
            Label("We couldn't get your location. Tell them where you are below.", systemImage: "location.slash")
                .font(.gn(.footnote, .semibold)).foregroundStyle(Theme.warn)
        }
        call911
        errorText
        TextField(m.note == nil ? "Add a detail (optional)" : "Change your note", text: $note, axis: .vertical)
            .lineLimit(1...4)
            .focused($noteFocused)
            .fieldStyle(focused: noteFocused)
            .onChange(of: note) { _, new in if new.count > 300 { note = String(new.prefix(300)) } }
        if let saved = m.note { Text("Your note: \(saved)").font(.gn(.footnote)).foregroundStyle(Theme.muted) }
        if !trimmed.isEmpty {
            Button(safety.sending == nil ? "Send detail" : "Sending…") {
                Task { if await safety.send(m.kind, note: trimmed, game: game) { note = ""; noteFocused = false } }
            }
            .buttonStyle(.cta).disabled(safety.sending != nil)
        }
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            if m.canAlertAgain(now: ctx.date) {
                Button(safety.sending == nil ? "No answer? Alert them again" : "Sending…") {
                    Task { await safety.send(m.kind, game: game) }
                }
                .buttonStyle(.secondary).disabled(safety.sending != nil)
            }
        }
        Button("I'm OK, cancel this report") { Task { await safety.cancelMine(); if safety.mine == nil { dismiss() } } }
            .buttonStyle(SecondaryButtonStyle(tint: Theme.muted))
    }

    @ViewBuilder
    private func writeStep(_ w: Writing) -> some View {
        let limit = w == .other ? 300 : 500
        Button("‹ Back") { writing = nil; note = ""; safety.sheetError = nil }
            .font(.gn(.body, .semibold)).foregroundStyle(Theme.neon)
        header(w == .other ? "What's going on?" : "Report the organizer",
               w == .other ? "The organizer gets this with your location."
                           : "This goes to Game Nite with your name. The organizer isn't told.")
        TextField("A few words is enough", text: $note, axis: .vertical)
            .lineLimit(3...8)
            .focused($noteFocused)
            .fieldStyle(focused: noteFocused)
            .onChange(of: note) { _, new in if new.count > limit { note = String(new.prefix(limit)) } }
        errorText
        Button(safety.sending == nil ? "Send" : "Sending…") {
            Task {
                if w == .other {
                    if await safety.send(.other, note: trimmed, game: game) { writing = nil; note = "" }
                } else if await safety.reportOrganizer(trimmed, game: game) {
                    writing = nil; note = ""; organizerReportSent = true
                }
            }
        }
        .buttonStyle(.cta)
        .disabled(trimmed.isEmpty || safety.sending != nil)
        call911
    }

    @ViewBuilder
    private var organizerSent: some View {
        Image(systemName: "checkmark.shield.fill").font(.system(size: 44)).foregroundStyle(Theme.neon)
        header("Sent to Game Nite", "The organizer can't see this report. If anyone is in danger, call 911.")
        call911
        Button("Done") { dismiss() }.buttonStyle(.cta)
    }

    /// You run this game, so a report would only come back to you.
    @ViewBuilder
    private var organizerStep: some View {
        header("You're the organizer", "Player reports come to you. To stop everyone, use Emergency in your game controls.")
        call911
        Button("Open game controls") {
            dismiss()
            app.openOrganizerGame(game.id)
        }
        .buttonStyle(.cta)
    }

    // MARK: Pieces

    private var trimmed: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func startWriting(_ w: Writing) {
        note = ""; safety.sheetError = nil; writing = w; noteFocused = true
    }

    private func header(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.display(24, .heavy)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.gn(.subheadline)).foregroundStyle(Theme.muted)
        }
    }

    private var call911: some View {
        Button {
            guard let url = URL(string: "tel://911") else { return }
            openURL(url) { ok in if !ok { cantCall = true } }
        } label: {
            Label("Call 911", systemImage: "phone.fill")
                .font(.display(17, .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color(hex: 0x3A2226), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.crit, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var errorText: some View {
        if let e = safety.sheetError {
            Label(e, systemImage: "wifi.exclamationmark")
                .font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.warn)
        }
    }

    private func row(_ icon: String, _ title: String, detail: String? = nil, tint: Color = Theme.neon,
                     loading: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 20)).foregroundStyle(tint).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.gn(.body, .bold)).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.gn(.footnote)).foregroundStyle(Theme.muted) }
                }
                Spacer(minLength: 0)
                if loading { ProgressView().tint(Theme.neon) }
                else { Image(systemName: "chevron.right").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(minHeight: 58)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(safety.sending != nil)
    }
}

// MARK: - Organizer: alert bar

/// Shows over every tab while a report is waiting for an answer.
struct IncidentAlertBar: View {
    @Environment(AppState.self) private var app

    var body: some View {
        if let i = app.incidentToShow {
            Button { app.openOrganizerGame(i.gameId) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "shield.fill").font(.system(size: 22))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(i.reporterName) needs help").font(.display(16, .bold))
                        Text(app.safety.unanswered.count > 1 ? "\(app.safety.unanswered.count) reports waiting" : i.kind.organizerTitle)
                            .font(.gn(.footnote, .semibold))
                    }
                    Spacer(minLength: 0)
                    Text("Open").font(.gn(.subheadline, .bold))
                    Image(systemName: "chevron.right").font(.gn(.footnote, .bold))
                }
                .foregroundStyle(Color.white)
                .padding(14)
                .background(Color(hex: 0x3A2226), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.crit, lineWidth: 2))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(Theme.bg)
            .transition(.move(edge: .top).combined(with: .opacity))
            .sensoryFeedback(.warning, trigger: i.id, condition: { _, _ in true })
            .accessibilityHint("Opens the report")
        }
    }
}

// MARK: - Organizer: report card

struct IncidentCard: View {
    let incident: Incident
    let game: Game
    let onEmergencyPause: () -> Void
    @Environment(AppState.self) private var app
    @State private var confirmHandled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: incident.kind.icon).font(.system(size: 22)).foregroundStyle(Theme.crit)
                Text(incident.kind.organizerTitle).font(.display(20, .bold))
                Spacer(minLength: 0)
                Text(incident.createdAt, format: .relative(presentation: .named))
                    .font(.gn(.caption)).foregroundStyle(Theme.muted)
            }
            Text(incident.whereText(game)).font(.gn(.subheadline, .semibold))
            if let note = incident.note { Text("\u{201C}\(note)\u{201D}").font(.gn(.subheadline)) }
            if let lat = incident.lat, let lng = incident.lng {
                map(.init(latitude: lat, longitude: lng))
                if let at = incident.locatedAt {
                    Text("Location from \(at.formatted(.relative(presentation: .named)))" + (incident.accuracyM.map { " · accurate to \(Dist.text($0))" } ?? ""))
                        .font(.gn(.caption)).foregroundStyle(Theme.muted)
                }
            }
            if incident.status == .open {
                Button("I'm on my way") { Task { await app.safety.respond(incident) } }
                    .buttonStyle(.cta).disabled(app.safety.busy)
            } else {
                Label("\(incident.reporterName) knows you're on the way", systemImage: "checkmark.circle.fill")
                    .font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.ok)
            }
            HStack(spacing: 10) {
                if [.preparing, .active].contains(game.status) {
                    Button("Emergency pause", action: onEmergencyPause)
                        .buttonStyle(SecondaryButtonStyle(tint: Theme.crit))
                }
                Button("Mark handled") { confirmHandled = true }
                    .buttonStyle(.secondary).disabled(app.safety.busy)
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.crit, lineWidth: 2))
        .confirmationDialog("Is \(incident.reporterName) OK?", isPresented: $confirmHandled, titleVisibility: .visible) {
            Button("Mark handled") { Task { await app.safety.handle(incident) } }
        } message: { Text("This closes the report. It stays in the game's log.") }
    }

    private func map(_ c: CLLocationCoordinate2D) -> some View {
        Map(position: .constant(.region(MKCoordinateRegion(center: c, latitudinalMeters: 350, longitudinalMeters: 350)))) {
            if let lat = game.startLat, let lng = game.startLng {
                Annotation("Start", coordinate: .init(latitude: lat, longitude: lng)) {
                    Image(systemName: "flag.fill").font(.text(11, .bold)).foregroundStyle(Theme.ctaInk)
                        .padding(5).background(Theme.neon, in: Circle())
                }
            }
            Annotation(incident.reporterName, coordinate: c) {
                Circle().fill(Theme.crit).frame(width: 20, height: 20)
                    .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 3))
            }
            UserAnnotation()
        }
        .mapStyle(.standard(emphasis: .muted))
        .frame(height: 170)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityLabel("Map of \(incident.reporterName)'s location")
    }
}

/// Closed reports, kept with the game's log.
struct ClosedIncidentRow: View {
    let incident: Incident

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Label(incident.kind.organizerTitle, systemImage: "shield.fill").font(.gn(.subheadline, .semibold))
                Spacer()
                Text(incident.createdAt.formatted(date: .omitted, time: .shortened)).font(.gn(.caption)).foregroundStyle(Theme.muted)
            }
            Text("\(incident.reporterName) · " + (incident.status == .cancelled ? "said they're OK" : "handled"))
                .font(.gn(.footnote)).foregroundStyle(Theme.muted)
            if let note = incident.note { Text("\u{201C}\(note)\u{201D}").font(.gn(.footnote)).foregroundStyle(Theme.muted) }
        }
        .padding(.vertical, 8)
    }
}

/// Admins only: reports about organizers, on the Organize tab.
struct OrganizerReportCard: View {
    let item: OrganizerReport
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Report about \(item.organizerName)", systemImage: "person.badge.shield.checkmark.fill")
                .font(.gn(.headline)).foregroundStyle(Theme.warn)
            Text(item.note).font(.gn(.subheadline))
            Text("From \(item.reporterName) · \(item.gameTitle) · \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.gn(.caption)).foregroundStyle(Theme.muted)
            Button("Mark handled") { Task { await app.safety.close(item) } }.buttonStyle(.secondary).disabled(app.safety.busy)
        }
        .panel()
    }
}
