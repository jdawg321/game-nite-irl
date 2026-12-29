import MapKit
import SwiftUI

/// The in-game screen: phase + timer, a map showing only what your role may see,
/// your clue, and the find flow (seekers) or find confirmations (hiding group).
struct LiveGameView: View {
    let game: Game
    @Environment(AppState.self) private var app
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var cameraSet = false
    @Namespace private var mapScope

    private var live: LiveGameStore { app.live }
    private var clue: Clue? { live.clue }
    /// Initial hiders, plus seekers who found the group (the server says so via the clue).
    private var hiding: Bool { app.myRole == .hider || clue?.mode == "hiding" }
    private var paused: Bool { game.status == .paused }

    var body: some View {
        ZStack {
            map
                .ignoresSafeArea(edges: .top)
            VStack(spacing: 10) {
                PhaseHeader(game: game, hiding: hiding)
                if !app.location.canTrack { LocationNeededCard() }
                if live.offline {
                    Banner(icon: "wifi.slash", text: "No connection. Reconnecting… The clock keeps running.", tint: Theme.warn)
                }
                if live.outOfBounds && !paused {
                    Banner(icon: "exclamationmark.triangle.fill", text: "You're outside the game area. Head back toward the start.", tint: Theme.warn)
                }
                if !paused { mapButtons }
                Spacer()
                if !paused { ShieldButton(game: game).frame(maxWidth: .infinity, alignment: .trailing) }
                bottomPanel
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            if !hiding, !paused, let p = live.ping, let fired = p.firedAt, let bearing = p.bearing {
                PingOverlay(firedAt: fired, bearing: bearing, heading: app.location.heading)
                    .task(id: fired) {
                        // Compass on while the arrow shows; buzz as it finishes shrinking.
                        app.location.startHeading()
                        let wait = fired.addingTimeInterval(PingInfo.showSeconds).timeIntervalSinceNow
                        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                        app.location.stopHeading()
                        guard !Task.isCancelled else { return }
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    }
            }

            if paused {
                PausedOverlay(game: game)
                // Help stays one tap away while the game is stopped.
                ShieldButton(game: game)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.horizontal, 14).padding(.bottom, 20)
            }
        }
        .background(Theme.bg)
        .mapScope(mapScope)
        .sensoryFeedback(.impact(weight: .heavy), trigger: seekersOut) { old, new in !old && new }
    }

    /// Flips once when seekers are released, so phones buzz together.
    private var seekersOut: Bool {
        ["proximity", "area", "periodic_hidden", "no_signal"].contains(clue?.mode ?? "")
    }

    // MARK: Map

    /// Below the timer, clear of the status bar.
    private var mapButtons: some View {
        VStack(spacing: 8) {
            MapUserLocationButton(scope: mapScope)
            MapPitchToggle(scope: mapScope)
            MapCompass(scope: mapScope)
        }
        .buttonBorderShape(.circle)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var map: some View {
        Map(position: $camera, scope: mapScope) {
            if let lat = game.startLat, let lng = game.startLng {
                let start = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                MapCircle(center: start, radius: CLLocationDistance(game.boundaryM ?? 600))
                    .foregroundStyle(Theme.neon.opacity(0.05))
                    .stroke(Theme.neon.opacity(0.7), lineWidth: 2)
                Annotation("Start", coordinate: start) {
                    Image(systemName: "flag.fill")
                        .font(.text(12, .bold))
                        .foregroundStyle(Theme.ctaInk)
                        .padding(6)
                        .background(Theme.neon, in: Circle())
                }
            }
            if let c = clue, c.mode == "area", let lat = c.lat, let lng = c.lng {
                MapCircle(center: .init(latitude: lat, longitude: lng), radius: c.radiusM ?? 60)
                    .foregroundStyle(Color.white.opacity(0.16))
                    .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
            ForEach(live.positions.filter { $0.grp != "me" }) { p in
                Annotation(p.displayName ?? "", coordinate: .init(latitude: p.lat, longitude: p.lng)) {
                    PlayerDot(group: p.grp, stale: p.stale)
                }
            }
            UserAnnotation()
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .overlay { MapTreatmentLayer() }
        .onAppear {
            // Tilted 3D view over the game area so buildings read in depth.
            guard !cameraSet, let lat = game.startLat, let lng = game.startLng else { return }
            cameraSet = true
            camera = .camera(MapCamera(centerCoordinate: .init(latitude: lat, longitude: lng),
                                       distance: 750, heading: 20, pitch: 58))
        }
    }

    // MARK: Bottom panel

    @ViewBuilder
    private var bottomPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hiding {
                hidingPanel
            } else {
                seekerPanel
            }
            if let last = live.lastReportAt {
                TimelineView(.periodic(from: .now, by: 5)) { ctx in
                    if LiveGameStore.isStale(last, now: ctx.date), !paused {
                        Label("Your location hasn't sent since \(last.formatted(date: .omitted, time: .shortened)). Check your signal.",
                              systemImage: "wifi.exclamationmark")
                            .font(.gn(.caption, .bold)).foregroundStyle(Theme.warn)
                    } else {
                        Text("Location shared \(last.formatted(.relative(presentation: .numeric)))")
                            .font(.gn(.caption2)).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    @ViewBuilder
    private var hidingPanel: some View {
        if live.toConfirm.isEmpty {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.myRole == .hider ? "You're hiding" : "You're in the hiding group")
                        .font(.gn(.headline))
                    Text("Stay together and keep quiet. When a seeker reaches you, they tap \u{201C}I found them\u{201D} and you confirm here.")
                        .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                }
            } icon: {
                Image(systemName: "fish.fill").foregroundStyle(Theme.neon)
            }
        }
        ForEach(live.toConfirm) { f in
            VStack(alignment: .leading, spacing: 10) {
                Text("\(f.seekerName) says they found you.")
                    .font(.gn(.headline))
                Text("Are they here with the group?")
                    .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                HStack(spacing: 10) {
                    Button("Not here") { Task { await live.confirm(f, here: false) } }
                        .buttonStyle(.secondary)
                    Button("Yes, they're here") { Task { await live.confirm(f, here: true) } }
                        .buttonStyle(.cta)
                }
            }
        }
    }

    @ViewBuilder
    private var seekerPanel: some View {
        let seeking = ["proximity", "area", "periodic_hidden", "no_signal"].contains(clue?.mode ?? "")
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionLabel(text: "Your clue")
                Spacer()
                if let p = live.ping, p.enabled, let next = p.nextAt, seeking {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Label("Next ping in \(PhaseHeader.clock(next.timeIntervalSince(ctx.date)))", systemImage: "location.north.line.fill")
                            .font(.gn(.caption, .bold).monospacedDigit())
                            .foregroundStyle(Theme.neon)
                    }
                }
            }
            Text(clueText).font(.gn(.headline))
        }
        if let find = live.myFind, find.status == .confirming || find.status == .review {
            Label(find.status == .confirming ? "Waiting for the hiding group to confirm…" : "The organizer is checking your find.",
                  systemImage: "hourglass")
                .font(.gn(.footnote)).foregroundStyle(Theme.neon)
        } else if let msg = live.findMessage {
            Text(msg).font(.gn(.footnote)).foregroundStyle(Theme.muted)
        }
        Button(live.findBusy ? "Checking…" : "I found them") { Task { await live.requestFind() } }
            .buttonStyle(.cta)
            .disabled(!seeking || live.findBusy || [.confirming, .review].contains(live.myFind?.status ?? .verified))
    }

    private var clueText: String {
        guard let c = clue else { return "Loading…" }
        switch c.mode {
        case "countdown": return "Get ready. The game is about to start."
        case "head_start": return "Unlocks when seeking starts"
        case "proximity": return c.bandText
        case "area": return "The hiding group is somewhere in the shaded circle."
        case "periodic_hidden": return "Hiding area shows again in \(c.nextInS ?? 0) s."
        case "no_signal": return "No recent location from the hiding group yet."
        default: return "…"
        }
    }
}

// MARK: - Pieces

/// The words on the timer, for whichever game and role is looking at it.
struct PhaseCopy: Equatable {
    /// Your side during play, like "Hiding".
    var pill: String
    var tint: Color = Theme.neon
    /// Your side during the countdown, like "You're hiding".
    var countdownPill: String
    /// Under the 10 s countdown.
    var readyHelper = "Stay at the start point."
    /// The head start: small label at the top right, title over the clock, and what to do.
    var headStartNote = "Head start"
    var headStartTitle = "Play starts in"
    var headStartHelper = ""

    static func sardines(hiding: Bool, minutes: Int) -> PhaseCopy {
        hiding
            ? PhaseCopy(pill: "Hiding", tint: Theme.cta, countdownPill: "You're hiding",
                        readyHelper: "You're hiding. At 0:00, head out and hide inside the game area.",
                        headStartNote: "Hiders are hiding", headStartTitle: "Hide! Seekers released in",
                        headStartHelper: "Find a spot inside the game area and stay quiet.")
            : PhaseCopy(pill: "Seeking", tint: Theme.neon, countdownPill: "You're seeking",
                        readyHelper: "You're seeking. Stay at the start point.",
                        headStartNote: "Hiders are hiding", headStartTitle: "Seekers released in",
                        headStartHelper: "Stay at the start point. Then \(minutes):00 to find them.")
    }
}

struct PhaseHeader: View {
    let game: Game
    let copy: PhaseCopy

    init(game: Game, copy: PhaseCopy) {
        self.game = game
        self.copy = copy
    }

    /// Sardines.
    init(game: Game, hiding: Bool) {
        self.init(game: game, copy: .sardines(hiding: hiding, minutes: game.config.durationMin))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let phase = GamePhase.at(ctx.date, game: game)
            if phase.isBeforeSeeking {
                CountdownCard(phase: phase, now: ctx.date, copy: copy)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                compact(phase, now: ctx.date)
                    .transition(.opacity)
            }
        }
        .animation(.smooth, value: GamePhase.at(.now, game: game).isBeforeSeeking)
    }

    private func compact(_ phase: GamePhase, now: Date) -> some View {
        // At large text sizes the label goes first: the side and the time always fit on one line.
        ViewThatFits(in: .horizontal) {
            row(phase, now: now, labeled: true)
            row(phase, now: now, labeled: phase.target == nil)
            row(phase, now: now, labeled: phase.target == nil).minimumScaleFactor(0.5)
        }
        .lineLimit(1)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
    }

    private func row(_ phase: GamePhase, now: Date, labeled: Bool) -> some View {
        HStack(spacing: 10) {
            Pill(text: copy.pill, tint: copy.tint, filled: true)
            if labeled { Text(Self.label(phase)).font(.gn(.subheadline, .semibold)) }
            Spacer(minLength: 0)
            if let target = phase.target {
                let time = Self.clock(target.timeIntervalSince(now))
                Text(time)
                    .font(.display(22, .heavy).monospacedDigit())
                    .foregroundStyle(isLastMinute(phase, target: target, now: now) ? Theme.warn : Theme.neon)
                    .contentTransition(.numericText())
                    .accessibilityLabel(labeled ? time : "\(Self.label(phase)) \(time)")
            }
        }
    }

    private func isLastMinute(_ phase: GamePhase, target: Date, now: Date) -> Bool {
        if case .seeking = phase { return target.timeIntervalSince(now) <= 60 }
        return false
    }

    static func label(_ phase: GamePhase) -> String {
        switch phase {
        case .seeking: "Time left"
        case .paused: "Paused"
        case .ending: "Wrapping up…"
        case .getReady: "Game starts in"
        case .headStart: "Seekers released in"
        case .notStarted: ""
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The big shared countdown everyone sees from the moment the organizer taps
/// Start until play begins.
struct CountdownCard: View {
    let phase: GamePhase
    let now: Date
    let copy: PhaseCopy

    private var title: String {
        switch phase {
        case .getReady: "Game starts in"
        default: copy.headStartTitle
        }
    }

    private var helper: String {
        switch phase {
        case .getReady: copy.readyHelper
        default: copy.headStartHelper
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Pill(text: copy.countdownPill, tint: copy.tint, filled: true)
                Spacer()
                Text(phase == .getReady(until: phase.target ?? now) ? "Get ready" : copy.headStartNote)
                    .font(.gn(.caption)).foregroundStyle(Theme.muted)
            }
            Text(title).font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.muted)
            Text(PhaseHeader.clock((phase.target ?? now).timeIntervalSince(now)))
                .font(.display(68, .heavy, relativeTo: .largeTitle).monospacedDigit())
                .foregroundStyle(.white)
                .contentTransition(.numericText(countsDown: true))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.surface2)
                    Capsule()
                        .fill(LinearGradient(colors: [Theme.neon, .white], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * phase.progress(at: now))
                }
            }
            .frame(height: 6)
            Text(helper).font(.gn(.footnote)).foregroundStyle(Theme.muted)
        }
        .padding(18)
        .background(Theme.bg.opacity(0.92), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(color: Theme.neon.opacity(0.45), radius: 22, y: 10)
        .accessibilityElement(children: .combine)
    }
}

struct PlayerDot: View {
    let group: String
    let stale: Bool

    var body: some View {
        Circle()
            .fill(stale ? Theme.muted : (group == "hiding" ? Theme.cta : Theme.neon))
            .frame(width: 16, height: 16)
            .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 3))
            .shadow(color: (group == "hiding" ? Color.white : Theme.neon).opacity(stale ? 0 : 0.7), radius: 6)
            .opacity(stale ? 0.6 : 1)
            .accessibilityLabel(stale ? "Old location" : (group == "hiding" ? "Hiding group" : "Seeker"))
    }
}

struct Banner: View {
    let icon: String
    let text: String
    var tint: Color = Theme.warn

    var body: some View {
        Label(text, systemImage: icon)
            .font(.gn(.footnote, .semibold))
            .foregroundStyle(tint)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(0.6), lineWidth: 1))
    }
}

struct LocationNeededCard: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Location is off", systemImage: "location.slash").font(.gn(.headline))
            Text(app.current?.mode.usesModeState == true
                 ? "Game Nite needs your location to know where you are in the game."
                 : "Game Nite needs your location during the game to check finds and keep you inside the game area.")
                .font(.gn(.footnote)).foregroundStyle(Theme.muted)
            if app.location.isDenied {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.secondary)
            } else {
                Button("Allow location") { app.location.requestPermission() }
                    .buttonStyle(.cta)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct PausedOverlay: View {
    let game: Game

    var body: some View {
        let emergency = game.emergency == true
        VStack(spacing: 14) {
            Image(systemName: emergency ? "exclamationmark.octagon.fill" : "pause.circle.fill")
                .font(.system(size: 52))
            Text(emergency ? "Emergency pause" : "Game paused")
                .font(.display(30, .black))
            Text(emergency
                 ? "Stop where you are. Stay off the street and wait for the organizer's instructions."
                 : "Hold your position. The clock is stopped and player locations are hidden.")
                .multilineTextAlignment(.center)
            if let reason = game.pauseReason, !reason.isEmpty {
                Text(reason).font(.gn(.footnote)).opacity(0.85).multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(emergency ? Color.white : Theme.ink)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(emergency ? Theme.crit : Theme.bg.opacity(0.94))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Results

struct ResultsView: View {
    let game: Game
    @Environment(AppState.self) private var app

    private var rows: [ResultRow] { app.live.results }
    private var mine: ResultRow? { rows.first { $0.userId == app.myUserId } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel(text: game.status == .terminated ? "Game stopped" : "Game over")
                    Text(game.title).font(.display(26, .black))
                    if let reason = game.endReason { Text(reason).font(.gn(.subheadline)).foregroundStyle(Theme.muted) }
                }
                .padding(.top, 8)

                if let mine { yourResult(mine) }

                let hiders = rows.filter { $0.category == "hider" && $0.place == nil }
                if !hiders.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(text: "Hiders")
                        ForEach(hiders) { r in row(r) }
                    }
                    .panel()
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Standings")
                    if rows.isEmpty {
                        Text("Results aren't available for this game.").font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                    }
                    ForEach(rows.filter { $0.place != nil }) { r in row(r) }
                }
                .panel()

                if let mine {
                    ShareLink(item: Self.shareText(mine, game: game)) {
                        Label("Share my result", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.secondary)
                }
                Button("Done") { Task { await app.dismissCurrent() } }
                    .buttonStyle(.cta)
                Text("Clears this game from your Game tab.")
                    .font(.gn(.caption)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .refreshable { await app.live.loadResults(game.id) }
    }

    /// Only your own result: no other names, no places on a map.
    static func shareText(_ r: ResultRow, game: Game) -> String {
        let how: String
        switch r.category {
        case "hider": how = "I was the hider"
        case "found": how = "I found the hiders and came " + (r.place.map { (r.shared ? "tied for " : "") + Ordinal.string($0) } ?? "in")
        default: how = r.bestDistanceM.map { "I got within \(Dist.text($0)) of the hiders" } ?? "I played"
        }
        return "\(how) at \(game.title) on Game Nite."
    }

    private func yourResult(_ r: ResultRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "You")
            Text(r.place.map { (r.shared ? "Tied " : "") + Ordinal.string($0) } ?? "Hider")
                .font(.display(44, .black))
                .foregroundStyle(Theme.neon)
            Text(detail(r)).font(.gn(.subheadline)).foregroundStyle(Theme.muted)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glowCard()
    }

    private func row(_ r: ResultRow) -> some View {
        HStack(spacing: 10) {
            Text(r.placeText)
                .font(.gn(.subheadline, .bold).monospacedDigit())
                .frame(width: 38, alignment: .leading)
                .foregroundStyle(Theme.neon)
            Avatar(name: r.name, highlighted: r.userId == app.myUserId)
            Text(r.name).font(.gn(.subheadline))
            Spacer()
            Text(detail(r)).font(.gn(.caption)).foregroundStyle(Theme.muted)
        }
    }

    private func detail(_ r: ResultRow) -> String {
        switch r.category {
        case "hider": return "Initial hider"
        case "found": return r.foundAt.map { "Found at \($0.formatted(date: .omitted, time: .shortened))" } ?? "Found"
        default: return r.bestDistanceM.map { "Closest: \(Dist.text($0))" } ?? "No valid distance"
        }
    }
}

/// How the map is tinted under Game Nite's overlays.
/// Debug builds can preview treatments with the launch argument `-mapTreatment tint|dim|plain`.
enum MapTreatment: String {
    case plain, tint, dim

    static var current: MapTreatment {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-mapTreatment"), i + 1 < args.count,
           let t = MapTreatment(rawValue: args[i + 1]) { return t }
        #endif
        return .tint
    }
}

struct MapTreatmentLayer: View {
    var body: some View {
        Group {
            switch MapTreatment.current {
            case .plain: Color.clear
            case .tint: Theme.neon.opacity(0.10)
            case .dim:
                LinearGradient(colors: [Theme.bg.opacity(0.55), Theme.bg.opacity(0.25), Theme.bg.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Option A ping: a big neon arrow inside a ring, both shrinking together at the
/// same ratio over 15 s. The arrow turns with the phone's compass so it points
/// toward the hiding group in the real world.
struct PingOverlay: View {
    let firedAt: Date
    let bearing: Double
    let heading: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { ctx in
            let elapsed = ctx.date.timeIntervalSince(firedAt)
            if elapsed >= 0 && elapsed < PingInfo.showSeconds {
                let scale = reduceMotion ? 1 : PingMath.scale(firedAt: firedAt, now: ctx.date)
                VStack(spacing: 14) {
                    Text("PING · HIDING GROUP THIS WAY")
                        .font(.text(12, .heavy))
                        .tracking(1.6)
                        .foregroundStyle(Theme.ice)
                        .opacity(scale > 0.45 ? 1 : 0)
                    ZStack {
                        Circle()
                            .strokeBorder(Theme.neon.opacity(0.45), lineWidth: 3)
                            .background(Circle().fill(Theme.bg.opacity(0.55)))
                            .shadow(color: Theme.neon.opacity(0.5), radius: 30)
                        PingArrow()
                            .fill(LinearGradient(colors: [Theme.neon, .white], startPoint: .bottom, endPoint: .top))
                            .shadow(color: Theme.neon.opacity(0.9), radius: 12)
                            .padding(46)
                            .rotationEffect(.degrees(PingMath.rotation(bearing: bearing, heading: heading)))
                            .animation(.easeOut(duration: 0.25), value: heading)
                    }
                    .frame(width: 290, height: 290)
                    .scaleEffect(scale)
                    if heading == nil {
                        Text("Arrow points relative to north (N = up)")
                            .font(.gn(.caption)).foregroundStyle(Theme.muted)
                    } else {
                        Text("\(Int((PingInfo.showSeconds - elapsed).rounded(.up))) s")
                            .font(.display(15, .bold).monospacedDigit())
                            .foregroundStyle(Theme.ink)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bg.opacity(0.35 * scale))
                .allowsHitTesting(false)
                .transition(.opacity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Ping: the hiding group is \(Self.compassWord(bearing)) of you")
            }
        }
    }

    static func compassWord(_ b: Double) -> String {
        let words = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        return words[Int(((b + 22.5).truncatingRemainder(dividingBy: 360)) / 45) % 8]
    }
}

struct PingArrow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        p.move(to: .init(x: r.midX, y: r.minY))
        p.addLine(to: .init(x: r.minX + w * 0.80, y: r.minY + h * 0.58))
        p.addLine(to: .init(x: r.minX + w * 0.57, y: r.minY + h * 0.50))
        p.addLine(to: .init(x: r.minX + w * 0.57, y: r.maxY))
        p.addLine(to: .init(x: r.minX + w * 0.43, y: r.maxY))
        p.addLine(to: .init(x: r.minX + w * 0.43, y: r.minY + h * 0.50))
        p.addLine(to: .init(x: r.minX + w * 0.20, y: r.minY + h * 0.58))
        p.closeSubpath()
        return p
    }
}
