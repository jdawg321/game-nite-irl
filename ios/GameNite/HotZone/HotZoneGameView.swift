import MapKit
import SwiftUI

/// The live Hot Zone screen: live zones and the empty spots on the map, the score, and what's
/// happening where you stand. A tap battle takes over the panel while both teams are in your
/// zone, and the vote takes it over when your team picks where the next zone goes.
struct HotZoneGameView: View {
    let game: Game
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var camera: MapCameraPosition = .automatic
    @State private var cameraSet = false
    @State private var contentHeight: CGFloat = 0
    private static let maxPanel: CGFloat = 380
    /// What the map keeps clear at the bottom. Only follows the panel when the map is framed,
    /// so it doesn't slide around as the words change.
    @State private var mapInset: CGFloat = 300
    /// And at the top: the countdown card is much taller than the timer.
    @State private var topInset: CGFloat = 130
    @State private var moment: HotZoneMoment?
    @State private var battle = HotZoneBattle()
    /// The name of the zone you're fighting over, for when it's gone from the map.
    @State private var battleName = ""
    /// The spot you've picked in the open vote, sent or not.
    @State private var picked: Int?
    /// You voted, and want to change it.
    @State private var changing = false
    @State private var listShown = false
    /// The vote the three above belong to.
    @State private var voteRound: Int?
    @Namespace private var mapScope

    private var mode: ModeStore { app.mode }
    private var state: HotZoneState? { mode.hotZone }
    private var paused: Bool { game.status == .paused }
    private var watching: Bool { mode.common?.organizerView == true }
    private var team: HotZoneTeam? { state?.me?.team ?? HotZoneTeam(role: app.myRole) }
    private var duration: Double { mode.common?.durationS ?? Double(game.config.durationMin * 60) }

    /// The open vote, if it's your team's to make.
    private var myVote: HotZoneState.Vote? { paused ? nil : state?.myTeamsVote }
    /// The vote has the panel, and spots on the map can be tapped.
    private var voting: Bool { !battle.active && myVote.map { $0.myVote == nil || changing } == true }

    // In three parts because the compiler can't take it all at once.
    var body: some View {
        following
            .sensoryFeedback(trigger: moment) { _, new in Self.feel(new) }
            .sensoryFeedback(trigger: state?.me?.zoneId) { (_: Int?, new: Int?) -> SensoryFeedback? in
                new == nil ? nil : .impact(weight: .medium)
            }
            .sensoryFeedback(trigger: myVote?.round) { (_: Int?, new: Int?) -> SensoryFeedback? in new == nil ? nil : .warning }
            .sensoryFeedback(trigger: battle.zoneId) { (_: Int?, new: Int?) -> SensoryFeedback? in new == nil ? nil : .warning }
            .sensoryFeedback(.selection, trigger: picked)
    }

    private static func feel(_ moment: HotZoneMoment?) -> SensoryFeedback? {
        guard let moment else { return nil }
        switch moment.kind {
        case .opened: return .impact(weight: .heavy)
        case .took: return moment.mine ? .success : nil
        case .lost: return moment.mine ? .error : .warning
        }
    }

    private var screen: some View {
        ZStack {
            map.ignoresSafeArea(edges: .top)
            VStack(spacing: 10) {
                header
                banners
                if !paused, !battle.active { mapButtons }
                Spacer(minLength: 0)
                if !paused { ShieldButton(game: game).frame(maxWidth: .infinity, alignment: .trailing) }
                panel
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            if listShown, let state, let vote = myVote {
                HotZoneVoteView(game: game, state: state, vote: vote, picked: $picked, way: way(to:),
                                send: { Task { await sendVote() } }, close: { listShown = false })
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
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
        .animation(.smooth(duration: 0.3), value: listShown)
        .animation(.smooth(duration: 0.3), value: moment)
    }

    private var following: some View {
        screen
        .onAppear { connectBattle(); syncBattle() }
        .onDisappear { battle.stop(); mode.pollFast(false, for: "battle") }
        .onChange(of: state, initial: true) { old, new in changed(old, new) }
        .onChange(of: reduceMotion) { connectBattle() }
        .onChange(of: battle.active) { _, on in
            mode.pollFast(on, for: "battle")
            withAnimation(reduceMotion ? nil : .smooth) { frameMap() }
        }
        .onChange(of: state?.newZone(at: mode.elapsed())?.zone.id) { _, new in followCompass(new != nil) }
        // A finger that misses the button by a lot can land on a tab. Mid-battle, that's never on purpose.
        .onChange(of: app.selectedTab) { _, tab in
            if tab != .game, battle.active, battle.tapped(within: 0.6) { app.selectedTab = .game }
        }
        .task(id: moment) {
            guard moment != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { moment = nil }
        }
        .task(id: nextChange) {
            guard let nextChange else { return }
            // Just after it happens, so the server has already moved on.
            let wait = nextChange - mode.elapsed() + 0.5
            try? await Task.sleep(for: .seconds(max(0, wait)))
            guard !Task.isCancelled else { return }
            await mode.refresh()
            // Play just began and the big countdown card is gone, so the zones get its room.
            if topInset > 200, mode.isPlaying() { withAnimation(reduceMotion ? nil : .smooth) { frameMap() } }
        }
    }

    static func phaseCopy(team: HotZoneTeam?, watching: Bool) -> PhaseCopy {
        guard let team, !watching else {
            return PhaseCopy(pill: watching ? "Watching" : "Hot Zone", tint: Theme.cta, countdownPill: watching ? "You're watching" : "Hot Zone",
                             readyHelper: "Teams get ready at the start point.",
                             headStartNote: "Getting into position", headStartHelper: "Teams spread out. No points until then.")
        }
        return PhaseCopy(pill: "\(team.name) team", tint: team.tint, countdownPill: "You're on \(team.name)",
                         readyHelper: "Find the rest of \(team.name). Points start when play does.",
                         headStartNote: "Getting into position",
                         headStartHelper: "Head for a zone with your team. You can't take one until play starts.")
    }

    /// The zone whose clock goes at the top: the one you're fighting over, or the one your vote replaces.
    private var closing: (name: String, at: Double)? {
        guard !paused, let state else { return nil }
        if battle.active, let z = state.zone(battle.zoneId), let at = z.closesS, at < duration - 0.5 { return (z.name, at) }
        if voting, let vote = myVote, let name = state.name(vote.closingZoneId) { return (name, vote.closesAtS) }
        return nil
    }

    @ViewBuilder
    private var header: some View {
        if let closing, let team {
            HotZoneClosingHeader(team: team, zone: closing.name, closesS: closing.at)
        } else {
            PhaseHeader(game: game, copy: Self.phaseCopy(team: team, watching: watching))
        }
    }

    // MARK: Updates

    private var nextChange: Double? {
        guard !paused, let common = mode.common, let state else { return nil }
        if common.elapsedS < 0 { return 0 }
        return state.nextChange(after: mode.elapsed(), takeS: HotZoneStatus.takeS(state, game.config), updatedAt: common.elapsedS)
    }

    private func changed(_ old: HotZoneState?, _ new: HotZoneState?) {
        syncBattle()
        if let m = HotZoneMoment.between(old, new) {
            moment = m
            say(m.text)
        }
        let vote = new?.vote, mine = new?.myTeamsVote
        if vote?.round != voteRound {
            voteRound = vote?.round
            picked = mine?.myVote
            changing = false
            // Picking on a map is hard without seeing it or with very large text.
            listShown = mine != nil && mine?.myVote == nil && !battle.active && (voiceOver || typeSize.isAccessibilitySize)
            if let vote, new?.me != nil {
                say(mine != nil ? "Your team picks where the next zone goes. Vote now." : "\(vote.team.name) is picking the next zone.")
            }
        }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-demoHotZoneVotePicked") || args.contains("-demoHotZoneVoteList"), picked == nil, mine != nil { picked = 3 }
        if args.contains("-demoHotZoneVoteList"), mine != nil { listShown = true }
        #endif
        if let id = picked, new?.spot(id) == nil { picked = nil }
        if !cameraSet, new?.zones.isEmpty == false || new?.spots.isEmpty == false { frameMap() }
    }

    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    /// The arrow to a new zone turns with the phone.
    private func followCompass(_ on: Bool) {
        if on, !watching { app.location.startHeading() } else { app.location.stopHeading() }
    }

    // MARK: Battle

    private struct TapParams: Encodable, Sendable { let gid: UUID; let zone_id: Int; let n: Int }

    private func connectBattle() {
        let app = app, gid = game.id
        battle.settle = reduceMotion ? nil : .smooth(duration: 0.6)
        battle.send = { zone, n in
            #if DEBUG
            if app.mode.demo { return await HotZoneDemo.tap(app, zone: zone, n) }
            #endif
            return await app.mode.call("hot_zone_tap", params: TapParams(gid: gid, zone_id: zone, n: n), returning: HotZoneTapReply.self)
        }
        battle.changed = { await app.mode.refresh() }
    }

    private func syncBattle() {
        let was = battle.active
        battle.sync(paused ? nil : state?.myZone, team: state?.me?.team)
        guard battle.active, !battle.over, let z = state?.zone(battle.zoneId) else { return }
        battleName = z.name
        if !was { say("Both teams are at \(z.name). Tap as fast as you can.") }
    }

    // MARK: Voting

    private struct VoteParams: Encodable, Sendable { let gid: UUID; let zone_id: Int }

    private func sendVote() async {
        guard let picked, let vote = myVote else { return }
        // On a failure the app's alert says why, and the vote stays open to try again.
        guard await mode.call("hot_zone_vote", params: VoteParams(gid: game.id, zone_id: picked)) else { return }
        #if DEBUG
        if mode.demo { HotZoneDemo.vote(app, picked) }
        #endif
        guard myVote?.round == vote.round else { return }
        changing = false
        listShown = false
    }

    private func pick(_ id: Int) {
        picked = id
        changing = myVote?.myVote != nil && myVote?.myVote != id
    }

    private func way(to spot: HotZoneState.Spot) -> String? {
        here.map { HotZoneStatus.way(to: spot.coordinate, radiusM: Double(game.config.zoneRadiusM), from: $0).text }
    }

    // MARK: Banners

    @ViewBuilder
    private var banners: some View {
        if !app.location.canTrack, !watching { LocationNeededCard() }
        if mode.offline || app.live.offline {
            Banner(icon: "wifi.slash", text: battle.active ? "No connection. Your taps aren't getting through." : "No connection. Reconnecting… The clock keeps running.",
                   tint: Theme.warn)
        }
        if app.live.outOfBounds && !paused {
            Banner(icon: "exclamationmark.triangle.fill", text: "You're outside the game area. Head back toward the start.", tint: Theme.warn)
        }
        if let moment, !paused, !(moment.kind == .opened && newZoneShown) {
            HotZoneMomentBanner(moment: moment)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
        }
    }

    /// The panel already says it.
    private var newZoneShown: Bool {
        !battle.active && !voting && state?.myZone == nil && state?.newZone(at: mode.elapsed()) != nil
    }

    // MARK: Map

    private var mapButtons: some View {
        VStack(spacing: 8) {
            Button { withAnimation(reduceMotion ? nil : .smooth) { frameMap() } } label: {
                Image(systemName: "viewfinder").font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.neon)
                    .frame(width: 44, height: 44)
                    .background(Theme.bg.opacity(0.9), in: Circle())
                    .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show every zone")
            MapUserLocationButton(scope: mapScope)
            MapCompass(scope: mapScope)
        }
        .buttonBorderShape(.circle)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// Fits every zone and spot, so the map holds still while zones move. In a battle, fits the
    /// zone you're in. Before there are any, the whole game area.
    private func frameMap() {
        var rect = MKMapRect.null
        if battle.active, let z = state?.zone(battle.zoneId) {
            rect = Self.square(z.coordinate, z.radiusM * 1.7)
        } else {
            for z in state?.zones ?? [] { rect = rect.union(Self.square(z.coordinate, z.radiusM * 2.2)) }
            for s in state?.spots ?? [] { rect = rect.union(Self.square(s.coordinate, Double(game.config.zoneRadiusM) * 2.2)) }
        }
        cameraSet = !rect.isNull
        if rect.isNull, let lat = game.startLat, let lng = game.startLng {
            rect = Self.square(.init(latitude: lat, longitude: lng), Double(game.boundaryM ?? 230))
        }
        guard !rect.isNull else { return }
        // Room under the lowest zone for its label and Apple's map credit.
        rect.size.height *= 1.16
        if contentHeight > 0 { mapInset = (battle.active ? contentHeight : min(contentHeight, Self.maxPanel)) + 16 }
        topInset = mode.elapsed() < 0 ? 320 : battle.active ? 80 : 130
        camera = .rect(rect)
    }

    private static func square(_ c: CLLocationCoordinate2D, _ meters: Double) -> MKMapRect {
        let d = meters * MKMapPointsPerMeterAtLatitude(c.latitude), p = MKMapPoint(c)
        return MKMapRect(x: p.x - d, y: p.y - d, width: d * 2, height: d * 2)
    }

    /// Where a straight line from you meets the zone.
    private static func edge(of z: HotZoneState.Zone, from here: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let away = Geo.distance(here, z.coordinate)
        guard away > z.radiusM else { return here }
        let u = 1 - z.radiusM / away
        return .init(latitude: here.latitude + (z.lat - here.latitude) * u, longitude: here.longitude + (z.lng - here.longitude) * u)
    }

    /// A point due north (or south, if negative) of the middle.
    private static func north(_ c: CLLocationCoordinate2D, _ meters: Double) -> CLLocationCoordinate2D {
        .init(latitude: c.latitude + meters / 111_320, longitude: c.longitude)
    }

    private var map: some View {
        let zones = state?.zones ?? []
        let spots = state?.spots ?? []
        let vote = myVote
        // Once you've voted, other spots can still be tapped to change it.
        let pickable = vote != nil && !battle.active
        return Map(position: $camera, scope: mapScope) {
            if let lat = game.startLat, let lng = game.startLng {
                MapCircle(center: .init(latitude: lat, longitude: lng), radius: CLLocationDistance(game.boundaryM ?? 230))
                    .foregroundStyle(Color.white.opacity(0.03))
                    .stroke(Theme.neon.opacity(0.5), lineWidth: 2)
            }
            if !pickable {
                ForEach(spots) { s in
                    MapCircle(center: s.coordinate, radius: CLLocationDistance(game.config.zoneRadiusM))
                        .foregroundStyle(Color.white.opacity(0.04))
                        .stroke(.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                }
            }
            ForEach(zones) { z in
                let tint = z.owner?.tint ?? .white
                MapCircle(center: z.coordinate, radius: z.radiusM)
                    .foregroundStyle(tint.opacity(z.owner == nil ? 0.22 : 0.36))
                    .stroke(z.bothInside ? .white : tint, lineWidth: z.id == state?.me?.zoneId ? 5 : 3)
            }
            if newZoneShown, !watching, let here, let new = state?.newZone(at: mode.elapsed())?.zone {
                MapPolyline(coordinates: [here, Self.edge(of: new, from: here)])
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 7]))
            }
            if !pickable {
                ForEach(spots) { s in
                    Annotation("", coordinate: Self.north(s.coordinate, -Double(game.config.zoneRadiusM)), anchor: .top) {
                        Text(s.name).font(HotZoneLabel.font(11)).foregroundStyle(Theme.ink.opacity(0.75))
                            .fixedSize()
                            .shadow(color: Theme.bg, radius: 2).shadow(color: Theme.bg, radius: 2)
                            .padding(.top, 2)
                            .accessibilityLabel("\(s.name), not open")
                    }
                    .annotationTitles(.hidden)
                }
            }
            ForEach(zones) { z in
                Annotation("", coordinate: Self.north(z.coordinate, -z.radiusM), anchor: .top) { label(z) }
                    .annotationTitles(.hidden)
            }
            ForEach((state?.people ?? []).filter { $0.group != "me" }) { p in
                Annotation(p.stale ? "\(p.name) · old spot" : p.name, coordinate: p.coordinate) {
                    HotZoneDot(team: HotZoneTeam(rawValue: p.group), stale: p.stale)
                }
            }
            if !watching {
                UserAnnotation { _ in HotZoneDot(team: team, me: true) }
            }
            if pickable, let vote {
                ForEach(spots) { s in
                    Annotation("", coordinate: s.coordinate) {
                        HotZoneSpotButton(spot: s, votes: vote.votes(for: s.id), picked: picked == s.id,
                                          voted: vote.myVote == s.id, team: vote.team) { pick(s.id) }
                    }
                    .annotationTitles(.hidden)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .safeAreaPadding(.top, topInset)
        .safeAreaPadding(.trailing, battle.active ? 0 : 44)
        .safeAreaPadding(.bottom, mapInset)
        .overlay { MapTreatmentLayer() }
    }

    private func label(_ z: HotZoneState.Zone) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let now = mode.elapsed(at: ctx.date)
            let clock = z.closesS.flatMap { now >= 0 && $0 < duration - 0.5 ? PhaseHeader.clock($0 - now) : nil }
            let taking = z.taking != nil && z.taking != z.owner && z.battle == nil
            let done = z.takingS + max(0, now - (mode.common?.elapsedS ?? 0))
            HotZoneLabel(zone: z, clock: clock,
                         progress: taking ? min(done / (state.map { HotZoneStatus.takeS($0, game.config) } ?? 10), 1) : nil)
        }
    }

    // MARK: Panel

    @ViewBuilder
    private var panel: some View {
        Group {
            if battle.active, let team {
                // Never scrolls: a scroll view would hold back and cancel quick touches.
                HotZoneBattlePanel(battle: battle, zoneName: battleName, zone: state?.zone(battle.zoneId), team: team) {
                    if let vote = myVote { voteCard(vote) }
                    TimelineView(.periodic(from: .now, by: 5)) { ctx in locationNote(ctx.date) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            } else {
                // At very large text sizes the panel scrolls instead of pushing the map away.
                ScrollView {
                    panelContent.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(contentHeight, Self.maxPanel))
            }
        }
        .background(Theme.bg.opacity(0.93), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .onChange(of: contentHeight) { old, _ in if old == 0 || !cameraSet { frameMap() } }
        // The panel's height is only known after it has changed.
        .onChange(of: battle.active) { _, _ in
            Task { try? await Task.sleep(for: .seconds(0.1)); withAnimation(reduceMotion ? nil : .smooth) { frameMap() } }
        }
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state {
                if voting, let vote = myVote {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        HotZoneVotePanel(state: state, vote: vote, picked: picked, way: state.spot(picked).flatMap(way(to:)),
                                         standing: standing(state, now: ctx.date), busy: mode.busy,
                                         list: { listShown = true }, send: { Task { await sendVote() } })
                    }
                } else {
                    if let vote = myVote { voteCard(vote) }
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let now = mode.elapsed(at: ctx.date)
                        status(.make(state, config: game.config, elapsed: now, updatedAt: mode.common?.elapsedS ?? 0, duration: duration,
                                     fallbackTeam: team, here: here), playing: now >= 0, score: state.score, now: ctx.date)
                    }
                }
            } else {
                Text(paused ? "Paused" : "Finding the zones…").font(.gn(.headline))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Taking Oak: 0:06", so voting doesn't hide what's happening under your feet.
    private func standing(_ s: HotZoneState, now: Date) -> String? {
        guard s.myZone != nil else { return nil }
        let st = HotZoneStatus.make(s, config: game.config, elapsed: mode.elapsed(at: now), updatedAt: mode.common?.elapsedS ?? 0, duration: duration)
        return st.title + (st.progress.map { ": \(PhaseHeader.clock($0.secondsLeft)) left. Stay inside." } ?? ".")
    }

    private var here: CLLocationCoordinate2D? {
        app.location.latest?.coordinate ?? state?.people.first { $0.group == "me" }?.coordinate
    }

    private func status(_ s: HotZoneStatus, playing: Bool, score: HotZoneScore, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                if let caption = s.caption {
                    Text(caption).font(.gn(.caption, .bold)).foregroundStyle(team?.tint ?? Theme.muted)
                }
                Text(s.title).font(.display(s.way == nil ? 20 : 24, .bold, relativeTo: .title1))
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if let lead = s.lead {
                ViewThatFits(in: .horizontal) {
                    HStack { Text(lead).font(.gn(.callout)); Spacer(minLength: 10); wayText(s.way) }
                    VStack(alignment: .leading, spacing: 4) { Text(lead).font(.gn(.callout)); wayText(s.way) }
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(s.rows) { row in
                ViewThatFits(in: .horizontal) {
                    HStack { Text(row.text); Spacer(minLength: 10); closes(row) }
                    VStack(alignment: .leading, spacing: 0) { Text(row.text); closes(row) }
                }
                .font(.gn(.callout))
                .accessibilityElement(children: .combine)
            }
            if let p = s.progress { HotZoneTakeBar(progress: p) }
            if playing { HotZoneScoreBar(score: score, mine: team, size: 22) }
            if let detail = s.detail {
                Text(detail).font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !watching { locationNote(now) }
            if let note = s.note {
                Text(note).font(.gn(.footnote, .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func closes(_ row: HotZoneStatus.Row) -> some View {
        Text(row.closes).font(.gn(.subheadline).monospacedDigit()).foregroundStyle(Theme.muted)
    }

    @ViewBuilder
    private func wayText(_ way: HotZoneStatus.Way?) -> some View {
        if let way {
            HStack(spacing: 8) {
                HotZoneWayArrow(bearing: way.bearing)
                Text(way.text).font(.display(20, .bold, relativeTo: .title1)).lineLimit(1)
            }
        }
    }

    /// Your team's vote is open but something else has the panel: you've voted, or you're in a battle.
    private func voteCard(_ vote: HotZoneState.Vote) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = vote.closesAtS - mode.elapsed(at: ctx.date)
            let mine = state?.name(vote.myVote)
            let big = typeSize.isAccessibilitySize
            let title = left <= 0 ? "Counting votes" : mine.map { "You voted for \($0)" } ?? "Vote for the next zone"
            // The whole sentence doesn't fit beside the clock at the largest text sizes.
            let short = left <= 0 ? "Counting" : mine.map { "Voted: \($0)" } ?? "Vote now"
            Button {
                if battle.active { listShown = true } else { changing = true }
            } label: {
                HStack(spacing: 10) {
                    if !big { Image(systemName: mine == nil ? "mappin.and.ellipse" : "checkmark.circle.fill") }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(big ? short : title).accessibilityLabel(title)
                        if !big, !battle.active, left > 0, let turnout = HotZoneVoteCopy.turnout(vote) {
                            Text("\(turnout). Tap to change.").font(.gn(.caption, .semibold)).foregroundStyle(Theme.muted)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if left > 0 { Text(PhaseHeader.clock(left)).monospacedDigit() }
                }
                .font(.gn(.callout, .bold))
                .lineLimit(battle.active ? 1 : nil).minimumScaleFactor(battle.active ? 0.6 : 1)
                .foregroundStyle(vote.team.tint)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(vote.team.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(vote.team.tint, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(left <= 0)
        }
    }

    /// Phones report every 5 s here, and a phone quiet for 60 s stops counting in zones.
    static let quietAfter: TimeInterval = 40
    /// The server ignores fixes worse than this.
    static let worstAccuracyM: Double = 35

    @ViewBuilder
    private func locationNote(_ now: Date) -> some View {
        if let last = app.live.lastReportAt, now.timeIntervalSince(last) > Self.quietAfter {
            warning("Your location hasn't sent since \(last.formatted(date: .omitted, time: .shortened)). You don't count in zones until it does.",
                    icon: "wifi.exclamationmark")
        } else if app.live.lastReportAt == nil, app.location.canTrack, let since = app.live.trackingSince,
                  now.timeIntervalSince(since) > Self.quietAfter {
            warning("Your location hasn't sent yet. You don't count in zones until it does.", icon: "wifi.exclamationmark")
        } else if let acc = app.location.latest?.accuracy, acc > Self.worstAccuracyM {
            warning("GPS is weak here, so you may not count in a zone. Step into the open.", icon: "location.slash")
        }
    }

    private func warning(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.gn(.caption, .bold)).foregroundStyle(Theme.warn)
            .fixedSize(horizontal: false, vertical: true)
    }
}
