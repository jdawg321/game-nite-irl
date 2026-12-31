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
    @State private var size = CGSize(width: 390, height: 720)
    @State private var askingWho = false
    /// Picked in the sheet, sent once it has closed so an error can show.
    @State private var tag: TagChoice?
    @State private var moment: Moment?
    /// Your side the last time the server said. Pausing clears the state, but not this.
    @State private var knownRole: PlayerRole?
    /// When you were last sent to jail, to tell a fresh rescue from anything older.
    @State private var knownJailedAtS: Double?
    /// Who you just tapped to free, until the server agrees.
    @State private var picked: UUID?

    private var store: ModeStore { app.mode }
    private var state: CurfewState? { store.curfew }
    private var setup: CurfewSetup { CurfewSetup(game.config, state?.rules) }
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
            WhoTaggedSheet(hunters: state?.taggers ?? [], lastRunner: state?.counts?.runners == 1, jail: setup.jail) { tag = $0; askingWho = false }
        }
        .onChange(of: state?.me?.role, initial: true) { _, new in
            guard let new, new != .unknown else { return }
            if let old = knownRole, let m = Moment.change(from: old, to: new, me: state?.me, jailedAtS: knownJailedAtS) { show(m) }
            knownRole = new
        }
        .onChange(of: state?.me?.jailedAtS, initial: true) { _, new in if let new { knownJailedAtS = new } }
        // Quicker updates while seconds count.
        .onChange(of: state?.me?.rescue != nil, initial: true) { _, on in store.pollFast(on, for: Self.rescuing) }
        .onDisappear { store.pollFast(false, for: Self.rescuing) }
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-demoCurfewTag") || args.contains("-demoCurfewJailTag") { askingWho = true }
            if args.contains("-demoCurfewJailCaught") { show(.jailed) }
            if args.contains("-demoCurfewJailFreed") { show(.freed) }
            if args.contains("-demoCurfewTagged") { show(.caught) }
        }
        #endif
    }

    private static let rescuing = "curfew rescue"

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
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .modifier(CurfewHaptics(role: role, playing: playing, outside: standing.outside, exposed: standing.exposed,
                                hintAt: state?.hint?.atS, lantern: state?.lantern?.n,
                                unseen: isUnseen(now.el), place: setup.place))
        .modifier(JailHaptics(role: role, atJail: role == .jailed && state?.me?.atJail == true, rescues: state?.me?.rescues,
                              safe: safeLeft(now.el) != nil, tooClose: state?.me?.tooClose == true))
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
                                                                now: now.date, hunter: role == .hunter, jailed: role == .jailed) {
                Banner(icon: "wifi.exclamationmark", text: quiet, tint: Theme.warn)
            }
            if !paused, role == .hunter, state?.me?.tooClose == true {
                Banner(icon: "arrow.uturn.backward", text: Self.stepBack, tint: Theme.warn)
            }
        }
    }

    static let stepBack = "Step back from the jail unless you're chasing someone."

    // MARK: Where things are

    /// Your own GPS when it's fresh, so you move on the map right away, or else what the server has.
    private func myFix(_ now: Date) -> LocationSample? {
        app.location.latest.flatMap { now.timeIntervalSince($0.recordedAt) <= 60 && $0.accuracy >= 0 ? $0 : nil }
    }

    private func myCoordinate(_ now: Date) -> CLLocationCoordinate2D? {
        myFix(now)?.coordinate ?? state?.people.first { $0.group == "me" }?.coordinate
    }

    private func isUnseen(_ el: Double) -> Bool { state?.me?.unseenUntilS.map { $0 > el } ?? false }

    private func safeLeft(_ el: Double) -> Double? { role == .runner ? state?.me?.safeLeft(at: el) : nil }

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
                             unseen: role == .runner && isUnseen(el), safe: safeLeft(el) != nil, jailed: role == .jailed)
            }
            CurfewMap(area: area, light: circle,
                      last: !setup.shrinks ? nil : light.flatMap { $0.stage(at: el) == .still || $0.end == $0.start ? nil : $0.end },
                      lantern: state?.lantern.flatMap { $0.isLit(at: el) ? $0 : nil },
                      hint: role == .hunter ? state?.hint.flatMap { $0.isShowing(at: el) ? $0 : nil } : nil,
                      jail: state?.jail.map { .init(lat: $0.lat, lng: $0.lng, radiusM: $0.radiusM,
                                                    count: max(state?.counts?.jailed ?? 0, $0.people.count)) },
                      people: state?.people ?? [], me: me,
                      insets: EdgeInsets(top: topHeight + 6, leading: 8, bottom: bottomHeight + 20, trailing: 8),
                      // Less the shield and the gaps around it. Rounded, so a pixel of change doesn't redraw the map.
                      room: (max(size.height - topHeight - bottomHeight - 76, 60) / max(size.width - 16, 1) * 20).rounded() / 20)
                .equatable()
        } else {
            Theme.bg.ignoresSafeArea()
        }
    }

    // MARK: The card

    private func card(_ now: Moment.Now, standing: CurfewStanding, playing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state, let common = store.common {
                let input = CurfewPanel.Input(state: state, config: game.config, el: now.el, durationS: common.durationS,
                                              standing: standing, myId: app.myUserId, picked: picked, me: myCoordinate(now.date),
                                              sinceUpdate: now.sinceUpdate, goodFix: myFix(now.date).map { $0.accuracy <= 35 } ?? false)
                let panel = CurfewPanel.make(input), counts = CurfewPanel.counts(input)
                let note = role == .hunter && playing ? CurfewPanel.touchNote(jail: setup.jail)
                    : role == .jailed && playing ? CurfewPanel.stayBackNote : nil
                // At the largest text sizes the words scroll, so the map and the button stay put.
                ViewThatFits(in: .vertical) {
                    CurfewPanelBody(panel: panel, counts: counts, footnote: note, pick: pick)
                    ScrollView { CurfewPanelBody(panel: panel, counts: counts, footnote: note, pick: pick) }
                }
                // A choice against the clock gets more room.
                .frame(maxHeight: typeSize.isAccessibilitySize ? (panel.picks.isEmpty ? 230 : 330) : nil)
            } else {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.neon)
                    Text("Loading the game…").font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                }
            }
            if role == .runner, playing {
                let safe = safeLeft(now.el)
                Button(tag != nil ? "Telling the game…" : safe.map { "\(typeSize.isAccessibilitySize ? "Safe" : "Can't be tagged") for \(PhaseHeader.clock($0))" } ?? "I was tagged") { askingWho = true }
                    .buttonStyle(.secondary)
                    .monospacedDigit()
                    .disabled(tag != nil || safe != nil)
                    .opacity(safe != nil ? 0.6 : 1)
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
                store.curfew?.me = .init(role: setup.jail ? .jailed : .hunter, startedAs: .runner, jailedAtS: setup.jail ? store.elapsed() : nil)
                store.curfew?.counts?.runners -= 1
                if setup.jail { store.curfew?.counts?.jailed += 1 } else { store.curfew?.counts?.hunters += 1 }
            }
            #endif
            tag = nil
        }
    }

    // MARK: Breaking someone out

    private struct PickParams: Encodable { let gid: UUID; let uid: UUID }

    /// Quiet when it fails because the moment has passed: that person may have just been freed.
    private func pick(_ id: UUID) {
        guard picked != id else { return }
        picked = id
        Task {
            #if DEBUG
            if store.demo { store.curfew?.me?.rescue?.target = id; picked = nil; return }
            #endif
            var problem: Error?
            do { _ = try await store.send("curfew_pick_rescue", PickParams(gid: game.id, uid: id)) } catch { problem = error }
            await store.refresh()
            guard picked == id else { return }
            picked = nil
            if let problem, !LiveGameStore.isConnectionProblem(problem), state?.me?.rescue?.mustLeave == false,
               state?.jail?.arrived.contains(where: { $0.userId == id }) == true { store.report(problem) }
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
    case caught, backIn, jailed, freed, out

    /// What to say when your side changes, if anything.
    static func change(from old: PlayerRole, to new: PlayerRole, me: CurfewState.Me?, jailedAtS: Double?) -> Moment? {
        switch (old, new) {
        case (.runner, .hunter): .caught
        case (.runner, .jailed): .jailed
        case (.hunter, .runner): .backIn
        // Without safe time left, it was either undone by the organizer or happened a while ago
        // with this phone in a pocket, so the words fit both.
        case (.jailed, .runner): me?.safeUntilS.map { $0 > jailedAtS ?? 0 } == true ? .freed : .out
        default: nil
        }
    }

    struct Now { var date: Date; var el: Double; var sinceUpdate: Double }

    var icon: String {
        switch self {
        case .caught: "binoculars.fill"
        case .backIn: "figure.run"
        case .jailed: "lock.fill"
        case .freed, .out: "lock.open.fill"
        }
    }
    var title: String {
        switch self {
        case .caught: "You're a hunter now"
        case .backIn: "You're a runner again"
        case .jailed: "You're going to jail"
        case .freed, .out: "You're free"
        }
    }
    var text: String {
        switch self {
        case .caught: "Go catch the rest. Use a light touch, and no grabbing."
        case .backIn: "The organizer took back your tag. Get away from the hunters."
        case .jailed: "Walk to the gold circle on your map. A free runner can break you out."
        case .freed: "A runner broke you out. Nobody can tag you for \(CurfewWords.span(CurfewRules.safeS)), so run."
        case .out: "You're out of jail. Hunters can tag you, so get away from them."
        }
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
                Image(systemName: moment.icon).font(.system(size: 34, weight: .bold)).foregroundStyle(moment == .freed || moment == .out ? Theme.ok : Theme.warn)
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
    let counts: (left: String, right: String)?
    let footnote: String?
    let pick: (UUID) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var tint: Color {
        switch panel.tone {
        case .normal: Theme.muted
        case .hint: Theme.warn
        case .danger: Theme.outside
        case .good: Theme.ok
        case .rescue: Theme.neon
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Group {
                if typeSize.isAccessibilitySize, !panel.picks.isEmpty, let aside = panel.aside {
                    // The names have to be in view right away, so the small line only keeps the count.
                    Text(aside).foregroundStyle(tint)
                } else {
                    pair {
                        Label(panel.note, systemImage: panel.icon).foregroundStyle(tint)
                    } trailing: {
                        if let aside = panel.aside { Text(aside).foregroundStyle(panel.tone == .danger ? tint : Theme.muted) }
                    }
                }
            }
            .font(.gn(.caption, .bold).monospacedDigit())
            Text(panel.title).font(.display(20, .bold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !panel.picks.isEmpty { picker }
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
            ForEach(panel.rows, id: \.label) { row in
                pair { Text(row.label).foregroundStyle(Theme.muted) } trailing: { Text(row.value).fontWeight(.semibold) }
                    .font(.gn(.subheadline))
                    .accessibilityElement(children: .combine)
            }
            if let counts {
                pair { Text(counts.left) } trailing: { Text(counts.right) }
                    .font(.gn(.subheadline, .semibold))
            }
            if let footnote {
                Text(footnote).font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Who to free

    /// Up to three fit side by side. More scroll sideways, and large text gets a list.
    @ViewBuilder
    private var picker: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 8) { ForEach(panel.picks) { chip($0) } }
        } else if panel.picks.count <= 3 {
            HStack(spacing: 8) { ForEach(panel.picks) { chip($0) } }
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 8) { ForEach(panel.picks) { chip($0).frame(width: 104) } }
            }
            .scrollIndicators(.hidden)
            // Runs to the edge of the card, so the cut-off name shows there's more.
            .padding(.trailing, -16)
        }
    }

    private func chip(_ p: CurfewPanel.Pick) -> some View {
        Button { pick(p.id) } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    if p.selected { Image(systemName: "checkmark").font(.gn(.caption, .heavy)).foregroundStyle(Theme.neon) }
                    Text(p.name).font(.gn(.subheadline, .bold)).lineLimit(1).minimumScaleFactor(0.75)
                }
                Text(p.detail).font(.gn(.caption, .semibold).monospacedDigit()).foregroundStyle(p.selected ? Theme.ink : Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(p.selected ? Theme.neonSoft : Theme.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(p.selected ? Theme.neon : Theme.line, lineWidth: p.selected ? 2 : 1))
            .contentShape(Rectangle())
            .opacity(p.ready ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .disabled(!p.ready)
        .sensoryFeedback(.selection, trigger: p.selected) { _, now in now }
        .accessibilityLabel(p.ready ? "Free \(p.name), in jail \(p.detail)" : "\(p.name), on the way to jail")
        .accessibilityAddTraits(p.selected ? .isSelected : [])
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
    /// "light" or "game area".
    let place: String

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
            .onChange(of: outside) { _, now in if now { say("You're outside the \(place). Get back in.") } }
            .onChange(of: exposed) { _, now in if now { say("Hunters can see you now.") } }
            .onChange(of: unseen) { _, now in if now { say("You're unseen.") } }
    }

    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }
}

/// The jail's own moments, for eyes that are up and for VoiceOver.
private struct JailHaptics: ViewModifier {
    let role: PlayerRole?
    let atJail: Bool
    let rescues: Int?
    let safe: Bool
    let tooClose: Bool

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.success, trigger: atJail) { old, new in !old && new }
            .sensoryFeedback(.success, trigger: rescues) { old, new in more(old, new) }
            // Safe time just ran out.
            .sensoryFeedback(.warning, trigger: safe) { old, new in old && !new && role == .runner }
            .sensoryFeedback(.warning, trigger: tooClose) { old, new in !old && new }
            .onChange(of: atJail) { _, now in if now { say("You're in jail. Wait here for a rescue.") } }
            .onChange(of: rescues) { old, new in if more(old, new) { say("You broke someone out.") } }
            .onChange(of: safe) { old, new in if old, !new, role == .runner { say("You can be tagged again.") } }
            .onChange(of: tooClose) { _, now in if now { say(CurfewGameView.stepBack) } }
    }

    /// nil is a pause, not a rescue.
    private func more(_ old: Int?, _ new: Int?) -> Bool { if let old, let new { new > old } else { false } }
    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }
}

/// One tap on a name and you've switched sides. Closing it changes nothing.
struct WhoTaggedSheet: View {
    let hunters: [CurfewName]
    /// Everyone else is caught, so this tag ends the game for good.
    var lastRunner = false
    /// Tagged runners wait in jail instead of hunting.
    var jail = false
    let choose: (TagChoice) -> Void

    static func effect(lastRunner: Bool, jail: Bool) -> String {
        if lastRunner { return "You're the last \(jail ? "free runner" : "runner"), so this ends the game. It can't be undone." }
        return jail ? "They get the tag, and you walk to the jail. Another runner can break you out."
            : "They get the tag, and you become a hunter right away."
    }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Who tagged you?").font(.display(24, .bold)).accessibilityAddTraits(.isHeader)
                Text(Self.effect(lastRunner: lastRunner, jail: jail))
                    .fixedSize(horizontal: false, vertical: true)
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
