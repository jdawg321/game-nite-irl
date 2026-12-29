import CoreLocation
import SwiftUI

/// The live Curfew screen. A map of the light, and one card that says what matters most
/// for your side right now.
struct CurfewGameView: View {
    let game: Game
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var topHeight: CGFloat = 60
    @State private var bottomHeight: CGFloat = 260
    @State private var askingWho = false
    /// Picked in the sheet, sent once it has closed so an error can show.
    @State private var tag: TagChoice?
    @State private var moment: Moment?
    /// Your side the last time the server said. Pausing clears the state, but not this.
    @State private var knownRole: PlayerRole?

    private var store: ModeStore { app.mode }
    private var state: CurfewState? { store.curfew }
    private var paused: Bool { game.status == .paused }
    private var role: PlayerRole? {
        if let r = state?.me?.role, r != .unknown { return r }
        return knownRole ?? app.myRole
    }

    var body: some View {
        // The light moves less than a point a second, so half-second steps look continuous.
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            content(Moment.Now(date: ctx.date, el: store.elapsed(at: ctx.date),
                               sinceUpdate: store.receivedAt.map { max(0, ctx.date.timeIntervalSince($0)) } ?? 0))
        }
        .background(Theme.bg)
        .sheet(isPresented: $askingWho, onDismiss: sendTag) {
            WhoTaggedSheet(hunters: state?.taggers ?? [], lastRunner: state?.counts?.runners == 1) { tag = $0; askingWho = false }
        }
        .onChange(of: state?.me?.role, initial: true) { _, new in
            guard let new, new != .unknown else { return }
            if knownRole == .runner, new == .hunter { show(.caught) }
            if knownRole == .hunter, new == .runner { show(.backIn) }
            knownRole = new
        }
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-demoCurfewTag") { askingWho = true }
            if args.contains("-demoCurfewTagged") { show(.caught) }
        }
        #endif
    }

    // MARK: Layout

    @ViewBuilder
    private func content(_ now: Moment.Now) -> some View {
        let circle = state?.light?.circle(at: now.el)
        let standing = standing(circle, now)
        let playing = store.isPlaying(at: now.date) && now.el < store.common?.durationS ?? 0
        ZStack {
            map(circle, standing: standing, el: now.el).accessibilityHidden(paused)
            VStack(spacing: 10) {
                top(now).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topHeight = $0 }
                Spacer(minLength: 0)
                if !paused {
                    VStack(spacing: 10) {
                        ShieldButton(game: game).frame(maxWidth: .infinity, alignment: .trailing)
                        card(now, standing: standing, playing: playing)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomHeight = $0 }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .accessibilityHidden(paused)

            if let moment, !paused {
                MomentCard(moment: moment) { self.moment = nil }
                    .padding(.horizontal, 28)
                    // Up by the timer, clear of the shield.
                    .padding(.top, topHeight + 16)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
                    .task(id: moment) {
                        try? await Task.sleep(for: .seconds(6))
                        if !Task.isCancelled { withAnimation { self.moment = nil } }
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
        .modifier(CurfewHaptics(role: role, playing: playing, outside: standing.outside, exposed: standing.exposed,
                                hintAt: state?.hint?.atS, lantern: state?.lantern?.n,
                                unseen: isUnseen(now.el)))
    }

    /// The timer, and anything that needs saying above the map.
    private func top(_ now: Moment.Now) -> some View {
        VStack(spacing: 10) {
            PhaseHeader(game: game, copy: .curfew(role: role, config: game.config))
            if !app.location.canTrack { LocationNeededCard() }
            if !paused, store.offline || app.live.offline {
                Banner(icon: "wifi.slash", text: "No connection. Reconnecting… The clock keeps running.", tint: Theme.warn)
            } else if !paused, now.el >= 0,
                      let quiet = CurfewPanel.silentText(last: app.live.lastReportAt, since: app.location.canTrack ? app.live.trackingSince : nil,
                                                                now: now.date, hunter: role == .hunter) {
                Banner(icon: "wifi.exclamationmark", text: quiet, tint: Theme.warn)
            }
        }
    }

    // MARK: Where things are

    /// Your own GPS when it's fresh, so you move on the map right away, or else what the server has.
    private func myFix(_ now: Date) -> LocationSample? {
        app.location.latest.flatMap { now.timeIntervalSince($0.recordedAt) <= 60 && $0.accuracy >= 0 ? $0 : nil }
    }

    private func myCoordinate(_ now: Date) -> CLLocationCoordinate2D? {
        myFix(now)?.coordinate ?? state?.people.first { $0.group == "me" }?.coordinate
    }

    private func isUnseen(_ el: Double) -> Bool { state?.me?.unseenUntilS.map { $0 > el } ?? false }

    private func standing(_ circle: CurfewLight.Circle?, _ now: Moment.Now) -> CurfewStanding {
        guard role == .runner, now.el >= 0, let circle, let me = state?.me else { return .inside }
        var s = CurfewStanding(me: me, circle: circle, fix: myFix(now.date), sinceUpdate: now.sinceUpdate, now: now.date)
        if s.outside, s.backM == nil, let c = myCoordinate(now.date) { s.backM = max(0, circle.beyondEdge(c)) }
        return s
    }

    @ViewBuilder
    private func map(_ circle: CurfewLight.Circle?, standing: CurfewStanding, el: Double) -> some View {
        if let lat = game.startLat, let lng = game.startLng {
            let area = CurfewLight.Circle(lat: lat, lng: lng, radiusM: Double(game.boundaryM ?? 220))
            let light = state?.light
            let me = paused ? nil : myCoordinate(.now).map {
                CurfewMap.Me(lat: $0.latitude, lng: $0.longitude, hunter: role == .hunter, outside: standing.outside,
                             unseen: isUnseen(el))
            }
            CurfewMap(area: area, light: circle,
                      last: light.flatMap { $0.stage(at: el) == .still || $0.end == $0.start ? nil : $0.end },
                      lantern: state?.lantern.flatMap { $0.isLit(at: el) ? $0 : nil },
                      hint: role == .hunter ? state?.hint.flatMap { $0.isShowing(at: el) ? $0 : nil } : nil,
                      people: state?.people ?? [], me: me,
                      insets: EdgeInsets(top: topHeight + 6, leading: 8, bottom: bottomHeight + 20, trailing: 8))
                .equatable()
        } else {
            Theme.bg.ignoresSafeArea()
        }
    }

    // MARK: The card

    private func card(_ now: Moment.Now, standing: CurfewStanding, playing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state, let common = store.common {
                let panel = CurfewPanel.make(.init(state: state, config: game.config, el: now.el, durationS: common.durationS,
                                                   standing: standing, me: myCoordinate(now.date), sinceUpdate: now.sinceUpdate))
                // At the largest text sizes the words scroll, so the map and the button stay put.
                ViewThatFits(in: .vertical) {
                    CurfewPanelBody(panel: panel, state: state, role: role, playing: playing)
                    ScrollView { CurfewPanelBody(panel: panel, state: state, role: role, playing: playing) }
                }
                .frame(maxHeight: typeSize.isAccessibilitySize ? 230 : nil)
            } else {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.neon)
                    Text("Loading the game…").font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                }
            }
            if role == .runner, playing {
                Button(tag != nil || store.busy ? "Telling the game…" : "I was tagged") { askingWho = true }
                    .buttonStyle(.secondary)
                    .disabled(tag != nil || store.busy)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg.opacity(0.93), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(standing.outside ? Theme.outside : Theme.line, lineWidth: standing.outside ? 2 : 1))
    }

    // MARK: Being tagged

    private struct TagParams: Encodable { let gid: UUID; let by_user: UUID? }

    private func sendTag() {
        guard let choice = tag else { return }
        Task {
            await store.call("curfew_tagged", params: TagParams(gid: game.id, by_user: choice.hunter))
            #if DEBUG
            if store.demo {
                store.curfew?.me = .init(role: .hunter, startedAs: .runner)
                store.curfew?.counts?.runners -= 1
                store.curfew?.counts?.hunters += 1
            }
            #endif
            tag = nil
        }
    }

    private func show(_ m: Moment) {
        askingWho = false
        withAnimation(reduceMotion ? nil : .bouncy(duration: 0.4)) { moment = m }
        AccessibilityNotification.Announcement("\(m.title). \(m.text)").post()
    }
}

/// Who tagged you, or nil when you didn't see.
struct TagChoice: Equatable { var hunter: UUID? }

/// Your side changed. Worth covering part of the map for.
enum Moment: Equatable {
    case caught, backIn

    struct Now { var date: Date; var el: Double; var sinceUpdate: Double }

    var icon: String { self == .caught ? "binoculars.fill" : "figure.run" }
    var title: String { self == .caught ? "You're a hunter now" : "You're a runner again" }
    var text: String {
        self == .caught
            ? "Go catch the rest. Use a light touch, and no grabbing."
            : "The organizer took back your tag. Get away from the hunters."
    }
}

// MARK: - Pieces

private struct MomentCard: View {
    let moment: Moment
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Large text drops the extras: the shield below always has to stay in reach.
    private var short: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        VStack(spacing: 12) {
            if !short {
                Image(systemName: moment.icon).font(.system(size: 34, weight: .bold)).foregroundStyle(Theme.warn)
                    .accessibilityHidden(true)
            }
            Text(moment.title).font(.display(24, .bold)).multilineTextAlignment(.center)
            if !short {
                Text(moment.text).font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.85)).multilineTextAlignment(.center)
            }
            Button("Got it", action: close).buttonStyle(.cta)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .glowCard()
    }
}

private struct CurfewPanelBody: View {
    let panel: CurfewPanel
    let state: CurfewState
    let role: PlayerRole?
    let playing: Bool

    private var tint: Color {
        switch panel.tone {
        case .normal: Theme.muted
        case .hint: Theme.warn
        case .danger: Theme.outside
        case .good: Theme.ok
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            pair {
                Label(panel.note, systemImage: panel.icon).foregroundStyle(tint)
            } trailing: {
                if let aside = panel.aside { Text(aside).foregroundStyle(panel.tone == .danger ? tint : Theme.muted) }
            }
            .font(.gn(.caption, .bold).monospacedDigit())
            Text(panel.title).font(.display(20, .bold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let p = panel.progress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.surface2)
                        Capsule().fill(tint).frame(width: geo.size.width * min(max(p, 0), 1))
                    }
                }
                .frame(height: 6)
                .animation(.linear(duration: 0.5), value: p)
                .accessibilityHidden(true)
            }
            if !panel.text.isEmpty {
                Text(panel.text).font(.gn(.subheadline)).foregroundStyle(Color(hex: 0xB8C2CB))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let c = state.counts {
                pair {
                    Text(playing ? CurfewWords.runnersLeft(c.runners) : CurfewWords.runners(c.runners))
                } trailing: {
                    Text(role == .hunter && playing ? "You tagged \(state.me?.tags ?? 0)" : CurfewWords.hunters(c.hunters))
                }
                .font(.gn(.subheadline, .semibold))
            }
            if role == .hunter, playing {
                Text("Light touch only. They tap \u{201C}I was tagged\u{201D} on their phone.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Side by side, or stacked when the text is large.
    private func pair(@ViewBuilder _ leading: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        let a = leading(), b = trailing()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { a.lineLimit(1); Spacer(minLength: 10); b.lineLimit(1) }
            VStack(alignment: .leading, spacing: 4) { a; b }
        }
    }
}

/// Buzzes for the moments you'd miss with your phone in your hand but your eyes up.
private struct CurfewHaptics: ViewModifier {
    let role: PlayerRole?
    let playing: Bool
    let outside: Bool
    let exposed: Bool
    let hintAt: Double?
    let lantern: Int?
    let unseen: Bool

    private static func turnedOn(_ old: Bool, _ new: Bool) -> Bool { !old && new }

    func body(content: Content) -> some View { spoken(danger(news(content))) }

    private func news(_ content: some View) -> some View {
        content
            .sensoryFeedback(.impact(weight: .heavy), trigger: playing, condition: Self.turnedOn)
            .sensoryFeedback(.impact(weight: .heavy), trigger: role) { (old: PlayerRole?, new: PlayerRole?) -> Bool in old != nil && old != new }
            .sensoryFeedback(.impact(weight: .medium), trigger: hintAt) { (old: Double?, new: Double?) -> Bool in new != nil && old != new }
            .sensoryFeedback(.impact(weight: .medium), trigger: lantern) { (old: Int?, new: Int?) -> Bool in new != nil && old != new }
    }

    private func danger(_ content: some View) -> some View {
        content
            .sensoryFeedback(.warning, trigger: outside, condition: Self.turnedOn)
            .sensoryFeedback(.error, trigger: exposed, condition: Self.turnedOn)
            .sensoryFeedback(.success, trigger: unseen, condition: Self.turnedOn)
    }

    private func spoken(_ content: some View) -> some View {
        content
            .onChange(of: outside) { _, now in if now { say("You're outside the light. Get back in.") } }
            .onChange(of: exposed) { _, now in if now { say("Hunters can see you now.") } }
            .onChange(of: unseen) { _, now in if now { say("You're unseen.") } }
    }

    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }
}

/// One tap on a name and you've switched sides. Closing it changes nothing.
struct WhoTaggedSheet: View {
    let hunters: [CurfewName]
    /// Everyone else is caught, so this tag ends the game for good.
    var lastRunner = false
    let choose: (TagChoice) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Who tagged you?").font(.display(24, .bold)).accessibilityAddTraits(.isHeader)
                Text(lastRunner ? "You're the last runner, so this ends the game. It can't be undone."
                     : "They get the tag, and you become a hunter right away.")
                    .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                    .padding(.bottom, 6)
                ForEach(hunters) { h in
                    Button { choose(TagChoice(hunter: h.userId)) } label: {
                        HStack(spacing: 12) {
                            Avatar(name: h.displayName)
                            Text(h.displayName).font(.gn(.body, .semibold)).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .row()
                    }
                }
                Button { choose(TagChoice(hunter: nil)) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "questionmark").font(.system(size: 13, weight: .bold))
                            .frame(width: 30, height: 30).background(Theme.surface2, in: Circle())
                        Text("I'm not sure").font(.gn(.body, .semibold))
                        Spacer(minLength: 0)
                    }
                    .row()
                }
                Button("I wasn't tagged") { dismiss() }
                    .font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .padding(20)
        }
        .foregroundStyle(Theme.ink)
        .presentationDetents(hunters.count > 4 ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.bg)
    }
}

private extension View {
    func row() -> some View {
        padding(.horizontal, 14).padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
    }
}
