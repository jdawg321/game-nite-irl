import MapKit
import SwiftUI

/// Organizer tab: your games → a game's control screen (layout A:
/// glowing game card, Players / Rules / Log sections, fixed action bar).
struct OrganizeView: View {
    @Environment(AppState.self) private var app
    @State private var path: [UUID] = []
    @State private var creating = false
    @State private var deleting: Game?
    /// A Hot Zone game that was just created and goes straight to placing its spots.
    @State private var placingSpots: UUID?

    private var store: OrganizerStore { app.organizer }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "Organizer")
                        Text("Your games")
                            .font(.display(30, .black))
                    }
                    .padding(.top, 8)

                    Button { creating = true } label: { Label("New game", systemImage: "plus") }
                        .buttonStyle(.cta)

                    if app.isAdmin {
                        NavigationLink { BroadcastView() } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "megaphone.fill").foregroundStyle(Theme.neon)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Broadcast").font(.gn(.headline))
                                    Text("Send a notification to everyone with Game Nite")
                                        .font(.gn(.caption)).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Theme.muted)
                            }
                            .panel()
                        }
                        .buttonStyle(.plain)
                    }

                    ForEach(app.safety.organizerReports) { OrganizerReportCard(item: $0) }

                    if store.games.isEmpty {
                        Text("No games yet. Create one to get a join code and QR.")
                            .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                            .panel()
                    }
                    ForEach(store.games) { game in
                        NavigationLink(value: game.id) { OrganizerGameRow(game: game) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if game.canDelete {
                                    Button("Delete game", systemImage: "trash", role: .destructive) { deleting = game }
                                }
                            }
                    }
                    if store.games.contains(where: \.canDelete) {
                        Text("Tip: press and hold a finished game to delete it.")
                            .font(.gn(.caption)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .background(Theme.bg)
            .refreshable { await reload() }
            .navigationDestination(for: UUID.self) { id in
                OrganizerGameView(gameId: id, placeSpots: $placingSpots)
            }
            .navigationDestination(isPresented: Binding(get: { app.openBroadcast }, set: { app.openBroadcast = $0 })) {
                BroadcastView()
            }
            .sheet(isPresented: $creating) {
                NewGameView { newId, placeSpots in
                    creating = false
                    placingSpots = placeSpots ? newId : nil
                    path = [newId]
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .confirmationDialog("Delete \(deleting?.title ?? "game")?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete game", role: .destructive) {
                    if let g = deleting, let me = app.myUserId { Task { await store.delete(g, organizerId: me) } }
                }
            } message: {
                Text("This removes the game, its players, results and log for everyone. It can't be undone.")
            }
        }
        .task {
            await reload()
            #if DEBUG
            if OrganizerDemo.opensNewGame(ProcessInfo.processInfo.arguments) { creating = true }
            #endif
        }
        .task(id: app.organizerGameToOpen) {
            guard let id = app.organizerGameToOpen else { return }
            if !store.games.contains(where: { $0.id == id }) { await reload() }
            guard !Task.isCancelled else { return }
            creating = false
            if store.games.contains(where: { $0.id == id }) { path = [id] }
            app.organizerGameToOpen = nil
        }
    }

    private func reload() async {
        if let id = app.myUserId { await store.loadGames(organizerId: id) }
        if app.isAdmin { await app.safety.loadOrganizerReports() }
    }
}

struct OrganizerGameRow: View {
    let game: Game

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(game.title).font(.gn(.headline)).foregroundStyle(Theme.ink)
                Group {
                    Text("\(game.mode.name) · \(game.joinCode)")
                    Text(game.whenText)
                }
                .font(.gn(.footnote).monospacedDigit()).foregroundStyle(Theme.muted)
            }
            Spacer()
            Pill(text: game.status.label, tint: game.status.tint)
            Image(systemName: "chevron.right").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
        }
        .panel()
    }
}

extension GameStatus {
    var tint: Color {
        switch self {
        case .lobby: Theme.ok
        case .preparing, .paused: Theme.warn
        case .active: Theme.neon
        case .terminated: Theme.crit
        default: Theme.muted
        }
    }
}

// MARK: - Game control screen (layout A)

struct OrganizerGameView: View {
    let gameId: UUID
    @Binding var placeSpots: UUID?
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var section: Section = .players
    @State private var draft = GameConfig()
    @State private var showQR = false
    @State private var confirmStart = false
    @State private var terminating = false
    @State private var terminateReason = ""
    @State private var removing: Player?
    @State private var removeReason = ""
    @State private var pausing: Bool?          // nil = closed, true = emergency
    @State private var pauseReason = ""
    @State private var reviewing: (find: Find, approve: Bool)?
    @State private var reviewReason = ""
    @State private var radius = 600
    @State private var areaBusy = false
    @State private var confirmDelete = false
    @State private var areaPin: CLLocationCoordinate2D?

    @State private var editingZones = false
    @State private var movingJail = false
    @State private var undoing: Player?

    enum Section: Hashable { case players, teams, map, finds, rules, log }

    private var store: OrganizerStore { app.organizer }
    private var game: Game? { store.selected?.id == gameId ? store.selected : nil }
    private var playing: Bool { store.isPlaying(app.myUserId) }
    private var started: Bool { !(game?.status.isJoinable ?? true) }
    /// Fair play: once a game you're playing has started, roles stay hidden here.
    private var rolesHidden: Bool { playing && started }

    var body: some View {
        Group {
            if let game {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(app.safety.active(in: gameId)) { i in
                                IncidentCard(incident: i, game: game) {
                                    // Shown to every player, so it never says who or why.
                                    pauseReason = "Safety check. Stay where you are."
                                    pausing = true
                                }
                            }
                            gameCard(game)
                            if playing { fairPlayNote }
                            Picker("Section", selection: $section) {
                                Text("Players").tag(Section.players)
                                if game.mode == .hotZone { Text("Teams").tag(Section.teams) }
                                Text("Map").tag(Section.map)
                                if !game.mode.usesModeState {
                                    Text(store.reviewQueue.isEmpty ? "Finds" : "Finds \(store.reviewQueue.count)").tag(Section.finds)
                                }
                                Text("Rules").tag(Section.rules)
                                Text("Log").tag(Section.log)
                            }
                            .pickerStyle(.segmented)

                            switch section {
                            case .players: playersSection(game)
                            case .teams: TeamsSection(game: game, hidden: rolesHidden)
                            case .map: mapSection(game)
                            case .finds: findsSection
                            case .rules: rulesSection(game)
                            case .log: logSection
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    }
                    #if DEBUG
                    .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-demoModesBottom") ? .bottom : .top)
                    .modifier(DemoScroll())
                    #endif
                    .refreshable { await store.loadDetail(); await app.safety.loadIncidents() }
                    actionBar(game)
                }
            } else {
                ProgressView().tint(Theme.neon).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .modifier(ModeControls(game: game, editingZones: $editingZones, movingJail: $movingJail,
                               undoing: $undoing, switched: showSwitchedGame))
        .background(Theme.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let g = store.games.first(where: { $0.id == gameId }) { await store.open(g) }
            if let g = game { draft = g.config; radius = savedRadius(g) }
            if placeSpots == gameId {
                placeSpots = nil
                section = .rules
                // The New game sheet has to be gone before the map can open.
                try? await Task.sleep(for: .seconds(0.7))
                editingZones = game?.startLat != nil
            }
            #if DEBUG
            openDemoScreen()
            #endif
            await app.safety.loadIncidents()
        }
        .onChange(of: game?.config) { old, new in configChanged(old, new) }
        .onDisappear { Task { await store.close() } }
        .toolbar {
            if let game, game.canDelete {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { confirmDelete = true } label: { Image(systemName: "trash") }
                        .tint(Theme.crit)
                        .accessibilityLabel("Delete game")
                }
            }
        }
        .confirmationDialog("Delete this game?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete game", role: .destructive) {
                guard let game, let me = app.myUserId else { return }
                Task { if await store.delete(game, organizerId: me) { dismiss() } }
            }
        } message: {
            Text("This removes the game, its players, results and log for everyone. It can't be undone.")
        }
        .sheet(isPresented: $showQR) { if let game { InviteSheet(game: game) } }
        .confirmationDialog("Start the game now?", isPresented: $confirmStart, titleVisibility: .visible) {
            Button("Start game") { Task { await store.start() } }
        } message: {
            Text(startMessage)
        }
        .alert("Terminate this game?", isPresented: $terminating) {
            TextField("Reason (required, logged)", text: $terminateReason)
            Button("Terminate", role: .destructive) {
                let r = terminateReason.trimmingCharacters(in: .whitespaces)
                terminateReason = ""
                if !r.isEmpty { Task { await store.terminate(reason: r) } }
            }
            Button("Cancel", role: .cancel) { terminateReason = "" }
        } message: {
            Text("Everyone's game ends immediately.")
        }
        .alert(pausing == true ? "Emergency pause" : "Pause the game?", isPresented: Binding(
            get: { pausing != nil }, set: { if !$0 { pausing = nil } })) {
            TextField("Reason (required, shown to players)", text: $pauseReason)
            Button(pausing == true ? "Emergency pause" : "Pause", role: pausing == true ? .destructive : nil) {
                let r = pauseReason.trimmingCharacters(in: .whitespaces)
                let emergency = pausing == true
                pauseReason = ""
                if !r.isEmpty { Task { await store.pause(reason: r, emergency: emergency) } }
            }
            Button("Cancel", role: .cancel) { pauseReason = "" }
        } message: {
            Text(pausing == true
                 ? "Every player sees a red stop screen. The clock stops and locations are hidden."
                 : "The clock stops and player locations are hidden until you resume.")
        }
        .alert(reviewing?.approve == true ? "Approve this find?" : "Reject this find?", isPresented: Binding(
            get: { reviewing != nil }, set: { if !$0 { reviewing = nil } })) {
            TextField(reviewing?.approve == true ? "Reason (required, logged)" : "Reason (optional)", text: $reviewReason)
            Button(reviewing?.approve == true ? "Approve" : "Reject", role: reviewing?.approve == true ? nil : .destructive) {
                let r = reviewReason.trimmingCharacters(in: .whitespaces)
                let item = reviewing
                reviewReason = ""
                if let item, !(item.approve && r.isEmpty) { Task { await store.review(item.find, approve: item.approve, reason: r) } }
            }
            Button("Cancel", role: .cancel) { reviewReason = "" }
        }
        .alert("Remove \(removing?.name ?? "player")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            TextField("Reason (required, logged)", text: $removeReason)
            Button("Remove", role: .destructive) {
                let r = removeReason.trimmingCharacters(in: .whitespaces)
                let p = removing
                removeReason = ""
                if let p, !r.isEmpty { Task { await store.remove(p, reason: r) } }
            }
            Button("Cancel", role: .cancel) { removeReason = "" }
        } message: {
            Text("They can't rejoin this game.")
        }
    }

    private func configChanged(_ old: GameConfig?, _ new: GameConfig?) {
        guard let new else { return }
        // Saving zones only changes how many there are; keep other rule edits in progress.
        if var same = old, same.zones != new.zones {
            same.zones = new.zones
            if same == new { draft.zones = new.zones; return }
        }
        draft = new
    }

    /// Switched to another game: its own rules and area size.
    private func showSwitchedGame(_ setup: GameSetup) {
        section = .rules
        draft = setup.config
        radius = setup.radiusM
    }

    private var startMessage: String {
        switch game?.mode {
        case .curfew: "Rules lock and hunters are chosen. Players see their role right away."
        case .hotZone: "Rules, spots and teams lock. Players see their team right away."
        default: "Rules lock and roles are assigned. Players see their role right away."
        }
    }

    /// The area size to show: what's saved, or the game's usual size until there's a start point.
    private func savedRadius(_ g: Game) -> Int {
        if g.mode.usesModeState, g.startLat == nil { return GameSetup.radiusM(for: g.mode) }
        return g.boundaryM ?? 600
    }

    // MARK: Card

    private func gameCard(_ game: Game) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if game.mode == .sardines {
                        Pill(text: game.status.label, tint: game.status.tint)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) { modePills(game) }
                            VStack(alignment: .leading, spacing: 4) { modePills(game) }
                        }
                    }
                    Text(game.title)
                        .font(.display(22, .black))
                        .foregroundStyle(Theme.ink)
                    Text("\(game.whenText)\(game.locationName.isEmpty ? "" : " · \(game.locationName)")")
                        .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("CODE").font(.text(10, .semibold)).tracking(0.8).foregroundStyle(Theme.muted)
                    Text(game.joinCode)
                        .font(.display(18, .bold).monospacedDigit())
                        .foregroundStyle(Theme.neon)
                    Button("Show QR") { showQR = true }
                        .font(.gn(.footnote, .semibold))
                        .foregroundStyle(Theme.neon)
                }
            }
            StateStrip(status: game.status)
            if !playing && game.status.isJoinable {
                Button {
                    Task { await store.joinAsPlayer() }
                } label: {
                    Label("Join as player", systemImage: "figure.walk")
                }
                .buttonStyle(.secondary)
                .disabled(store.busy)
            }
        }
        .padding(14)
        .glowCard()
    }

    @ViewBuilder
    private func modePills(_ game: Game) -> some View {
        Pill(text: game.mode.name, tint: Theme.ink)
        Pill(text: game.status.label, tint: game.status.tint)
    }

    private var fairPlayNote: some View {
        Label {
            Text(started
                 ? "You're playing this game, so roles are hidden here. Safety controls still work."
                 : "You're playing this game. Once it starts, roles and locations are hidden here so it stays fair.")
        } icon: {
            Image(systemName: "eye.slash").foregroundStyle(Theme.neon)
        }
        .font(.gn(.footnote))
        .foregroundStyle(Theme.ink)
        .panel()
    }

    // MARK: Players

    private func playersSection(_ game: Game) -> some View {
        let ready = store.joined.filter(\.ready).count
        let manualPicking = game.config.method == "manual" && game.status.isJoinable
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(ready) ready · need \(game.config.minPlayers)")
                Spacer()
                Text("\(store.joined.count)/\(game.config.capacity)").font(.gn(.footnote).monospacedDigit())
            }
            .font(.gn(.footnote)).foregroundStyle(Theme.muted)
            .padding(.bottom, 6)
            if game.status == .lobby, ready > 0 { rulesSummary(RulesCount(store.roster)) }

            if store.roster.isEmpty {
                Text("Nobody has joined yet. Show the QR at the start point or share the code.")
                    .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                    .padding(.vertical, 12)
            }
            ForEach(store.roster) { p in
                HStack(spacing: 10) {
                    Avatar(name: p.name, highlighted: p.userId == app.myUserId)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.userId == app.myUserId ? "\(p.name) (you)" : p.name).font(.gn(.subheadline))
                        if p.status != .joined {
                            Text(p.status == .removed ? "Removed" : "Left").font(.gn(.caption)).foregroundStyle(Theme.muted)
                        } else if game.status == .lobby, p.ready, let r = p.rules, r != .done {
                            Text(r == .watching ? "Watching the rules" : "Skipped the rules")
                                .font(.gn(.caption)).foregroundStyle(r == .watching ? Theme.warn : Theme.muted)
                        }
                    }
                    Spacer()
                    if p.volunteer && game.config.method == "volunteer" { Pill(text: "Volunteer", tint: Theme.neon) }
                    if p.status == .joined { roleBadge(for: p, manualPicking: manualPicking) }
                    Circle().fill(p.ready ? Theme.ok : Theme.line).frame(width: 9, height: 9)
                        .accessibilityLabel(p.ready ? "Ready" : "Not ready")
                    if p.status == .joined && !game.status.isOver {
                        Menu {
                            if canUndoTag(p) {
                                Button("Undo tag", systemImage: "arrow.uturn.backward") { undoing = p }
                            }
                            Button("Remove from game", role: .destructive) { removing = p }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 32, height: 32)
                                .foregroundStyle(Theme.muted)
                        }
                        .accessibilityLabel("More for \(p.name)")
                    }
                }
                .padding(.vertical, 8)
                .opacity(p.status == .joined ? 1 : 0.5)
                Divider().overlay(Theme.surface2)
            }
        }
        .task(id: needsJailList) {
            while needsJailList, !Task.isCancelled {
                await store.loadLive()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// Tells the organizer whether anyone still needs the rules before starting.
    private func rulesSummary(_ c: RulesCount) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Theme.ok.frame(width: geo.size.width * Double(c.done) / Double(c.here))
                    Theme.warn.frame(width: geo.size.width * Double(c.watching) / Double(c.here))
                    Theme.surface2
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())
            .accessibilityHidden(true)
            HStack {
                Text("\(c.done) of \(c.here) here know the rules")
                Spacer()
                if c.watching > 0 { Text("\(c.watching) still watching").foregroundStyle(Theme.warn) }
            }
            .font(.gn(.footnote, .semibold))
            if c.watching > 0 {
                Text("You can start any time. Anyone still watching goes straight into the game.")
                    .font(.gn(.caption)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 8)
    }

    private func canUndoTag(_ p: Player) -> Bool {
        let known = app.current?.id == gameId ? app.mode.curfew?.knownHunters(me: app.myUserId) ?? [] : []
        return store.canUndoTag(p.userId, playing: rolesHidden, knownHunters: known)
    }

    /// Playing your own jail game, the list of who's in jail comes from your own view of the game.
    private var needsJailList: Bool {
        rolesHidden && section == .players && game?.mode == .curfew && game?.config.hasJail == true && game?.status == .active
    }

    @ViewBuilder
    private func roleBadge(for p: Player, manualPicking: Bool) -> some View {
        let role = store.roles[p.userId]
        if game?.mode == .hotZone {
            if rolesHidden {
                Pill(text: "Hidden")
            } else if let team = role?.teamName {
                Pill(text: team, tint: role?.teamTint ?? Theme.muted)
            }
        } else if game?.mode == .curfew {
            if manualPicking {
                Button(role == .hunter ? "Hunter ✓" : "Make hunter") {
                    Task { await store.setRole(p, role == .hunter ? .pending : .hunter) }
                }
                .font(.gn(.caption, .semibold))
                .foregroundStyle(role == .hunter ? Theme.ctaInk : Theme.neon)
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .background(role == .hunter ? Theme.neon : Theme.neonSoft, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .disabled(store.busy)
                .accessibilityLabel(role == .hunter ? "\(p.name) starts as a hunter" : "Make \(p.name) a hunter")
            } else if rolesHidden {
                Pill(text: "Hidden")
            } else if role == .hunter {
                Pill(text: "Hunter", tint: Theme.neon)
            } else if role == .jailed {
                Pill(text: "In jail", tint: Theme.warn)
            } else if role == .runner {
                Pill(text: "Runner", tint: Theme.cta)
            }
        } else if manualPicking {
            Button(role == .hider ? "Hider ✓" : "Make hider") {
                Task { await store.setHider(p, role != .hider) }
            }
            .font(.gn(.caption, .semibold))
            .foregroundStyle(role == .hider ? Theme.ctaInk : Theme.neon)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(role == .hider ? Theme.neon : Theme.neonSoft, in: Capsule())
            .disabled(store.busy)
        } else if rolesHidden {
            Pill(text: "Hidden")
        } else if let role, role != .pending {
            Pill(text: role.rawValue, tint: role == .hider ? Theme.neon : Theme.muted)
        }
    }

    // MARK: Map

    @ViewBuilder
    private func mapSection(_ game: Game) -> some View {
        if playing && started {
            Label("You're playing this game, so the live map is hidden here. Use the Game tab to see what your role allows.",
                  systemImage: "eye.slash")
                .font(.gn(.footnote)).panel()
        } else if game.mode.usesModeState, game.status == .active || game.status == .preparing {
            OrganizerModeMap(game: game)
        } else if game.status != .active {
            Text(game.status == .paused
                 ? "Locations are hidden while the game is paused."
                 : "The live map shows everyone once the game is running.")
                .font(.gn(.footnote)).foregroundStyle(Theme.muted).panel()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                OrganizerMap(game: game, positions: store.positions)
                    .frame(height: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                HStack(spacing: 14) {
                    legend(Theme.neon, "Seekers")
                    legend(Theme.cta, "Hiding group")
                    legend(Theme.muted, "Older than 90 s")
                }
                let oob = store.positions.filter(\.outOfBounds)
                if !oob.isEmpty {
                    Banner(icon: "exclamationmark.triangle.fill",
                           text: "Out of bounds: " + oob.compactMap(\.displayName).joined(separator: ", "))
                }
            }
            .task(id: game.id) {
                while !Task.isCancelled {
                    await store.loadPositions()
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text).font(.gn(.caption)).foregroundStyle(Theme.muted)
        }
    }

    // MARK: Finds

    @ViewBuilder
    private var findsSection: some View {
        if store.reviewQueue.isEmpty {
            Text("No finds need your review. Finds the GPS can't prove, or that the hiding group disputes, show up here.")
                .font(.gn(.footnote)).foregroundStyle(Theme.muted).panel()
        }
        ForEach(store.reviewQueue) { f in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(f.seekerName).font(.gn(.headline))
                    Spacer()
                    Text(f.createdAt.formatted(date: .omitted, time: .shortened)).font(.gn(.caption)).foregroundStyle(Theme.muted)
                }
                Text(f.reason ?? "Needs review").font(.gn(.footnote)).foregroundStyle(Theme.warn)
                Text("GPS ±\(Dist.text(f.accuracyM))" + (f.distanceM.map { " · \(Dist.text($0)) from the group" } ?? ""))
                    .font(.gn(.caption)).foregroundStyle(Theme.muted)
                HStack(spacing: 10) {
                    Button("Reject") { reviewing = (f, false) }.buttonStyle(SecondaryButtonStyle(tint: Theme.crit))
                    Button("Approve") { reviewing = (f, true) }.buttonStyle(.cta)
                }
            }
            .panel()
        }
    }

    // MARK: Rules

    private func rulesSection(_ game: Game) -> some View {
        let locked = !game.status.isJoinable
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(locked ? "Locked when the game started" : "Editable until the game starts")
                    .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                Spacer()
                Pill(text: "v\(game.configVersion ?? 1)", tint: locked ? Theme.warn : Theme.muted)
            }
            gameArea(game, locked: locked)
            if game.mode.usesModeState {
                if game.mode == .hotZone {
                    ZonesCard(game: game, zones: store.zones, locked: locked) { editingZones = true }
                        .id("spotsCard")
                }
                if game.mode == .curfew, draft.hasJail || (locked && game.config.hasJail) {
                    JailCard(game: game, jail: store.jail, locked: locked) { movingJail = true }
                        .id("jailCard")
                }
                ModeRulesEditor(config: $draft, radiusM: radius).disabled(locked)
            } else {
                RulesEditor(config: $draft).disabled(locked)
            }
            if !locked {
                Button("Save rules") { Task { await store.saveConfig(draft) } }
                    .buttonStyle(.secondary)
                    .disabled(draft == game.config || store.busy)
            }
        }
    }

    private func gameArea(_ game: Game, locked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Start point & game area")
            if locked {
                Text(game.startLat == nil
                     ? "No start point was set, so out-of-bounds warnings are off."
                     : "Locked at \(AreaSize.for(game.mode).text(game.boundaryM ?? 600)) around the start point.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.muted)
            } else {
                if game.startLat == nil {
                    Text(game.mode.usesModeState
                         ? "No start point yet. \(game.mode.name) can't start without one."
                         : "No start point yet. Without one, out-of-bounds warnings and the Here check are off.")
                        .font(.gn(.footnote)).foregroundStyle(Theme.warn)
                }
                StartPinPicker(pin: $areaPin, radius: $radius, area: .for(game.mode))
                Button(areaBusy ? "Saving…" : "Save start point") {
                    guard let pin = areaPin else { return }
                    Task {
                        areaBusy = true
                        defer { areaBusy = false }
                        _ = await store.setArea(lat: pin.latitude, lng: pin.longitude, radius: radius)
                    }
                }
                .buttonStyle(.cta)
                .disabled(areaPin == nil || areaBusy || store.busy || !areaChanged(game))
            }
        }
        .panel()
        .onAppear {
            if areaPin == nil, let lat = game.startLat, let lng = game.startLng {
                areaPin = .init(latitude: lat, longitude: lng)
            }
        }
    }

    private func areaChanged(_ game: Game) -> Bool {
        guard let pin = areaPin else { return false }
        guard let lat = game.startLat, let lng = game.startLng else { return true }
        return abs(pin.latitude - lat) > 0.000_01 || abs(pin.longitude - lng) > 0.000_01 || radius != (game.boundaryM ?? 600)
    }

    // MARK: Log

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            let closed = app.safety.incidents.filter { $0.gameId == gameId && !$0.status.isActive }
            if !closed.isEmpty {
                SectionLabel(text: "Reports")
                ForEach(closed) { ClosedIncidentRow(incident: $0); Divider().overlay(Theme.surface2) }
                SectionLabel(text: "Actions").padding(.top, 16)
            }
            if store.audit.isEmpty {
                Text("No actions yet.").font(.gn(.subheadline)).foregroundStyle(Theme.muted).padding(.vertical, 12)
            }
            ForEach(store.audit) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(entry.title).font(.gn(.subheadline, .semibold))
                        Spacer()
                        Text(entry.at.formatted(date: .omitted, time: .shortened))
                            .font(.gn(.caption)).foregroundStyle(Theme.muted)
                    }
                    if let reason = entry.reason {
                        Text(reason).font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.vertical, 8)
                Divider().overlay(Theme.surface2)
            }
        }
    }

    // MARK: Action bar

    @ViewBuilder
    private func actionBar(_ game: Game) -> some View {
        if game.status.isOver {
            Button("Delete game") { confirmDelete = true }
                .buttonStyle(SecondaryButtonStyle(tint: Theme.crit))
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Theme.surface)
                .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        if !game.status.isOver {
            HStack(spacing: 10) {
                Button("Terminate") { terminating = true }
                    .buttonStyle(SecondaryButtonStyle(fullWidth: false, tint: Theme.crit))
                switch game.status {
                case .draft:
                    Button("Open lobby") { Task { await store.openLobby() } }
                        .buttonStyle(.cta).disabled(store.busy)
                case .lobby where game.mode.usesModeState:
                    let step = GameSetup.nextStep(game: game, zones: store.zones, jail: store.jail, joined: store.joined.count,
                                                  roles: store.joined.map { store.roles[$0.userId] ?? .pending })
                    // Until it's ready to start, the button takes you to what's missing.
                    if step.isWaiting {
                        Button(step?.button ?? "") {}
                            .buttonStyle(SecondaryButtonStyle(tint: Theme.muted))
                            .disabled(true)
                    } else {
                        Button(step?.button ?? "Start game") { take(step) }
                            .buttonStyle(.cta)
                            .disabled(store.busy)
                    }
                case .lobby:
                    Button(store.joined.count >= game.config.minPlayers
                           ? "Start game"
                           : "Need \(game.config.minPlayers - store.joined.count) more") { confirmStart = true }
                        .buttonStyle(.cta)
                        .disabled(store.busy || store.joined.count < game.config.minPlayers)
                case .preparing, .active:
                    Button("Pause") { pausing = false }
                        .buttonStyle(SecondaryButtonStyle(fullWidth: false))
                    Button("Emergency") { pausing = true }
                        .buttonStyle(SecondaryButtonStyle(tint: Theme.crit))
                case .paused:
                    Button("Resume game") { Task { await store.resume() } }
                        .buttonStyle(.cta).disabled(store.busy)
                default:
                    EmptyView()
                }
            }
            // Large text shrinks to fit instead of breaking in the middle of a word.
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .background(Theme.surface)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }
}

private extension Optional where Wrapped == GameSetup.Step {
    /// Nothing to do but wait for more people.
    var isWaiting: Bool {
        if case .players = self { true } else { false }
    }
}

extension OrganizerGameView {
    fileprivate func take(_ step: GameSetup.Step?) {
        switch step {
        case nil: confirmStart = true
        case .startPoint: section = .rules
        case .spots, .fixSpots:
            section = .rules
            editingZones = true
        case .moveJail:
            section = .rules
            movingJail = true
        case .teams: section = .teams
        case .players: break
        }
    }

    #if DEBUG
    fileprivate func openDemoScreen() {
        guard let screen = OrganizerDemo.screen(ProcessInfo.processInfo.arguments) else { return }
        section = screen
        if ProcessInfo.processInfo.arguments.contains(where: { $0 == "-demoModesZones" || $0 == "-demoModesZoneEdit" }) { editingZones = true }
        if ProcessInfo.processInfo.arguments.contains("-demoModesJailEdit") { movingJail = true }
    }
    #endif
}

struct StateStrip: View {
    let status: GameStatus
    private let shown: [GameStatus] = [.draft, .lobby, .preparing, .active, .paused, .finished]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(shown + (status == .terminated ? [.terminated] : []), id: \.self) { s in
                Text(s.rawValue)
                    .font(.text(9, .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .foregroundStyle(s == status ? (s == .terminated ? Color.white : Theme.ctaInk) : Theme.muted)
                    .background(s == status ? (s == .terminated ? Theme.crit : Theme.neon) : Theme.surface2,
                                in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Game state: \(status.label)")
    }
}

// MARK: - New game

struct NewGameView: View {
    /// The new game, and whether to go straight to placing its spots.
    let onCreated: (UUID, Bool) -> Void
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var title = GameSetup.defaultTitle(.sardines)
    @State private var kind = "scheduled"
    @State private var startsAt = Calendar.current.date(bySettingHour: 20, minute: 0, second: 0, of: .now.addingTimeInterval(86400)) ?? .now
    @State private var location = ""
    @State private var config = GameConfig()
    @State private var startPin: CLLocationCoordinate2D?
    @State private var radius = 600
    @State private var picking = false

    private var valid: Bool { (3...60).contains(title.trimmingCharacters(in: .whitespaces).count) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Game") {
                    Button { picking = true } label: { gameRow }
                    TextField("Title", text: $title)
                    Picker("Type", selection: $kind) {
                        Text("Scheduled").tag("scheduled")
                        Text("Instant").tag("instant")
                    }
                    if kind == "scheduled" {
                        DatePicker("Starts", selection: $startsAt, in: Date()...)
                    }
                    TextField("Location (e.g. Downtown Provo)", text: $location)
                }
                Section {
                    StartPinPicker(pin: $startPin, radius: $radius, area: .for(config.mode))
                        .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                } header: {
                    SectionLabel(text: "Start point")
                } footer: {
                    Text(startFooter)
                }
                if config.mode.usesModeState {
                    ModeRulesEditor(config: $config, radiusM: radius, isNew: true)
                    if config.mode == .hotZone { placeSpotsButton }
                } else {
                    RulesEditor(config: $config)
                }
            }
            #if DEBUG
            .modifier(DemoScroll())
            #endif
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("New game")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $picking) {
                GamePickerView { mode in
                    // The same game keeps the rules you already set.
                    if mode != config.mode { use(.starting(mode)) }
                    picking = false
                }
            }
            #if DEBUG
            .onAppear {
                if let setup = OrganizerDemo.newGame(ProcessInfo.processInfo.arguments) { use(setup) }
                if ProcessInfo.processInfo.arguments.contains("-demoModesPick") { picking = true }
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await create() } }
                        .disabled(!valid || app.organizer.busy)
                }
            }
        }
    }

    private var gameRow: some View {
        HStack {
            Text(config.mode.name).font(.gn(.headline)).foregroundStyle(Theme.ink)
            Spacer()
            Text("Change").font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.neon)
            Image(systemName: "chevron.right").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Pick another game")
    }

    private var startFooter: String {
        let here = "Players tap Here within 330 ft of this pin to ready up. You can change it until the game starts."
        return switch config.mode {
        case .curfew: here + (config.lightShrinks ? " The circle is the light at the start" : " The circle is the light all game") + ", so keep it off busy roads."
        case .hotZone: here + " Every spot has to fit inside the circle."
        default: here
        }
    }

    private func use(_ setup: GameSetup) {
        title = GameSetup.title(title, from: config.mode, to: setup.mode)
        config = setup.config
        radius = setup.radiusM
    }

    /// Creates the game and opens the map for its spots.
    private var placeSpotsButton: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if startPin == nil {
                    Button("Next: place the spots") {}
                        .buttonStyle(SecondaryButtonStyle(tint: Theme.muted))
                        .disabled(true)
                    RuleNote("Set the start point above first. The spots go around it.")
                        .padding(.horizontal, 16)
                } else {
                    Button(app.organizer.busy ? "Creating…" : "Next: place the spots") { Task { await create(placeSpots: true) } }
                        .buttonStyle(.cta)
                        .disabled(!valid || app.organizer.busy)
                }
            }
            .id("placeSpots")
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private func create(placeSpots: Bool = false) async {
        guard let me = app.myUserId else { return }
        let ok = await app.organizer.create(
            title: title.trimmingCharacters(in: .whitespaces), kind: kind,
            startsAt: kind == "scheduled" ? startsAt : nil,
            location: location.trimmingCharacters(in: .whitespaces), config: config, organizerId: me)
        if ok, let id = app.organizer.selected?.id {
            if let pin = startPin {
                _ = await app.organizer.setArea(lat: pin.latitude, lng: pin.longitude, radius: radius)
            }
            onCreated(id, placeSpots)
        }
    }
}

// MARK: - Rules editor (PRD §5)

struct RulesEditor: View {
    @Binding var config: GameConfig

    var body: some View {
        Group {
            Section {
                Stepper("Initial hiders: \(config.hiders)", value: $config.hiders, in: 1...5)
                LabeledPicker("Chosen by", selection: $config.method) {
                    Text("Random").tag("random")
                    Text("Organizer picks").tag("manual")
                    Text("Volunteers").tag("volunteer")
                }
                Toggle("Head start", isOn: $config.headStart)
                if config.headStart {
                    Stepper("Head start: \(config.headStartMin) min", value: $config.headStartMin, in: 1...15)
                }
            } header: {
                SectionLabel(text: "Hiders")
            }
            Section {
                Stepper("Game length: \(config.durationMin) min", value: $config.durationMin, in: 5...120, step: 5)
                LabeledPicker("Clues", selection: $config.reveal) {
                    Text("Distance clues").tag("proximity")
                    Text("Shaded area (live)").tag("continuous")
                    Text("Shaded area (periodic)").tag("periodic")
                }
                if config.reveal == "periodic" {
                    Stepper("Reveal every \(config.revealEveryMin) min", value: $config.revealEveryMin, in: 1...10)
                }
                Toggle("Direction pings", isOn: $config.pingEnabled)
                if config.pingEnabled {
                    Stepper("Ping every \(config.pingEveryMin) min", value: $config.pingEveryMin, in: 1...10)
                    Text("Seekers get a big arrow toward the hiding group for 15 s, on top of their clue.")
                        .font(.gn(.caption)).foregroundStyle(Theme.muted)
                }
            } header: {
                SectionLabel(text: "Timing & clues")
            }
            Section {
                Stepper("Find radius: \(Dist.text(config.threshold))", value: $config.threshold, in: 5...50)
                Stepper("Worst GPS accuracy: \(Dist.text(config.accuracyMax))", value: $config.accuracyMax, in: 5...50)
            } header: {
                SectionLabel(text: "Finds")
            }
            Section {
                Stepper("Capacity: \(config.capacity)", value: $config.capacity, in: 4...50)
                Stepper("Minimum players: \(config.minPlayers)", value: $config.minPlayers, in: 2...config.capacity)
                Toggle("Seekers see other seekers", isOn: $config.seekersSeeSeekers)
                Toggle("Hiding group sees seekers", isOn: $config.hidersSeeSeekers)
            } header: {
                SectionLabel(text: "Players & visibility")
            }
            Section {
                LabeledPicker("Unfinished seekers measured to", selection: $config.distRef) {
                    Text("Original hiding spot").tag("origin")
                    Text("Nearest hiding-group member").tag("nearest")
                }
                LabeledPicker("Initial hiders ranked", selection: $config.hiderRank) {
                    Text("Listed separately").tag("separate")
                    Text("Shared 1st place").tag("first")
                }
            } header: {
                SectionLabel(text: "Scoring (pilot settings)")
            }
        }
        .tint(Theme.neon)
    }
}

/// A menu picker with its label on the left, so it reads correctly inside or outside a Form.
struct LabeledPicker<Content: View>: View {
    let title: String
    @Binding var selection: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, selection: Binding<String>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self._selection = selection
        self.content = content
    }

    var body: some View {
        LabeledContent(title) {
            Picker(title, selection: $selection, content: content)
                .pickerStyle(.menu)
                .labelsHidden()
        }
    }
}

/// Organizer's live map: every player, with the game area.
struct OrganizerMap: View {
    let game: Game
    let positions: [VisiblePosition]

    private var initial: MapCameraPosition {
        guard let lat = game.startLat, let lng = game.startLng else { return .automatic }
        return .camera(MapCamera(centerCoordinate: .init(latitude: lat, longitude: lng),
                                 distance: Double(game.boundaryM ?? 600) * 3, heading: 20, pitch: 55))
    }

    var body: some View {
        Map(initialPosition: initial) {
            if let lat = game.startLat, let lng = game.startLng {
                MapCircle(center: .init(latitude: lat, longitude: lng), radius: CLLocationDistance(game.boundaryM ?? 600))
                    .foregroundStyle(Theme.neon.opacity(0.05))
                    .stroke(Theme.neon.opacity(0.7), lineWidth: 2)
            }
            ForEach(positions) { p in
                Annotation(p.displayName ?? "", coordinate: .init(latitude: p.lat, longitude: p.lng)) {
                    PlayerDot(group: p.grp == "me" ? "seeker" : p.grp, stale: p.stale)
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .overlay { MapTreatmentLayer() }
    }
}

extension Game {
    /// Organizers can delete a game unless it's live.
    var canDelete: Bool { [.draft, .lobby, .finished, .terminated].contains(status) }
}
