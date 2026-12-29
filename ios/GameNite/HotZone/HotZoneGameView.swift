import MapKit
import SwiftUI

/// The live Hot Zone screen: every zone on the map, the score, and what's happening where you
/// stand. When your team gets to call the hot zone, the vote opens over it.
struct HotZoneGameView: View {
    let game: Game
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    /// The vote you went back to the map from.
    @State private var closedRound: Int?
    /// The vote you opened again to change your mind.
    @State private var openedRound: Int?
    @Namespace private var mapScope

    private var mode: ModeStore { app.mode }
    private var state: HotZoneState? { mode.hotZone }
    private var paused: Bool { game.status == .paused }
    private var watching: Bool { mode.common?.organizerView == true }
    private var team: HotZoneTeam? { state?.me?.team ?? HotZoneTeam(role: app.myRole) }

    /// The open vote, if it's your team's to make.
    private var myVote: HotZoneState.Vote? {
        guard let v = state?.vote, let mine = state?.me?.team, v.team == mine else { return nil }
        return v
    }

    /// Opens by itself until you've voted or gone back to the map.
    private var voteShown: Bool {
        guard let v = myVote else { return false }
        return openedRound == v.round || (v.myVote == nil && closedRound != v.round)
    }

    var body: some View {
        ZStack {
            map.ignoresSafeArea(edges: .top)
            VStack(spacing: 10) {
                PhaseHeader(game: game, copy: Self.phaseCopy(team: team, watching: watching))
                banners
                if !paused { mapButtons }
                Spacer(minLength: 0)
                if !paused { ShieldButton(game: game).frame(maxWidth: .infinity, alignment: .trailing) }
                panel
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            if !paused, let state, let vote = myVote, voteShown {
                HotZoneVoteView(game: game, state: state, vote: vote) { openedRound = nil; closedRound = vote.round }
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
        .animation(.smooth(duration: 0.3), value: voteShown)
        .animation(.smooth(duration: 0.3), value: moment)
        .onChange(of: state) { old, new in changed(old, new) }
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
        .sensoryFeedback(trigger: moment) { _, new in
            guard let new else { return nil }
            switch new.kind {
            case .hot: return .impact(weight: .heavy)
            case .took: return new.mine ? .success : nil
            case .lost: return new.mine ? .error : .warning
            }
        }
        .sensoryFeedback(trigger: state?.me?.zoneId) { _, new in new == nil ? nil : .impact(weight: .medium) }
        .sensoryFeedback(trigger: myVote?.round) { _, new in new == nil ? nil : .warning }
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

    private var nextChange: Double? {
        guard !paused, let common = mode.common, let state else { return nil }
        if common.elapsedS < 0 { return 0 }
        return state.nextChange(after: mode.elapsed(), takeS: Double(game.config.takeS), updatedAt: common.elapsedS)
    }

    private func changed(_ old: HotZoneState?, _ new: HotZoneState?) {
        if let m = HotZoneMoment.between(old, new, multiplier: game.config.multiplier) {
            moment = m
            AccessibilityNotification.Announcement(m.text).post()
        }
        if let vote = new?.vote, vote.round != old?.vote?.round, new?.me != nil {
            let text = vote.team == new?.me?.team ? "Your team calls the hot zone. Vote now." : "\(vote.team.name) is picking the hot zone."
            AccessibilityNotification.Announcement(text).post()
        }
        if !cameraSet, new?.zones.isEmpty == false { frameMap() }
    }

    // MARK: Banners

    @ViewBuilder
    private var banners: some View {
        if !app.location.canTrack, !watching { LocationNeededCard() }
        if mode.offline || app.live.offline {
            Banner(icon: "wifi.slash", text: "No connection. Reconnecting… The clock keeps running.", tint: Theme.warn)
        }
        if app.live.outOfBounds && !paused {
            Banner(icon: "exclamationmark.triangle.fill", text: "You're outside the game area. Head back toward the start.", tint: Theme.warn)
        }
        if let moment, !paused {
            HotZoneMomentBanner(moment: moment)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
        }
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

    /// Fits every zone, or the whole game area when there are none yet.
    private func frameMap() {
        let zones = state?.zones ?? []
        var rect = MKMapRect.null
        for z in zones { rect = rect.union(Self.square(z.coordinate, z.radiusM * 2.2)) }
        if rect.isNull, let lat = game.startLat, let lng = game.startLng {
            rect = Self.square(.init(latitude: lat, longitude: lng), Double(game.boundaryM ?? 230))
        }
        guard !rect.isNull else { return }
        cameraSet = !zones.isEmpty
        // Room under the lowest zone for its label and Apple's map credit.
        rect.size.height *= 1.16
        if contentHeight > 0 { mapInset = min(contentHeight, Self.maxPanel) + 16 }
        topInset = mode.elapsed() < 0 ? 320 : 130
        camera = .rect(rect)
    }

    private static func square(_ c: CLLocationCoordinate2D, _ meters: Double) -> MKMapRect {
        let d = meters * MKMapPointsPerMeterAtLatitude(c.latitude), p = MKMapPoint(c)
        return MKMapRect(x: p.x - d, y: p.y - d, width: d * 2, height: d * 2)
    }

    /// A point due north (or south, if negative) of the middle.
    private static func north(_ c: CLLocationCoordinate2D, _ meters: Double) -> CLLocationCoordinate2D {
        .init(latitude: c.latitude + meters / 111_320, longitude: c.longitude)
    }

    private var map: some View {
        let zones = state?.zones ?? []
        let hotId = state?.hot?.zoneId
        return Map(position: $camera, scope: mapScope) {
            if let lat = game.startLat, let lng = game.startLng {
                MapCircle(center: .init(latitude: lat, longitude: lng), radius: CLLocationDistance(game.boundaryM ?? 230))
                    .foregroundStyle(Color.white.opacity(0.03))
                    .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [2, 5]))
            }
            ForEach(zones) { z in
                let tint = z.owner?.tint ?? .white
                MapCircle(center: z.coordinate, radius: z.radiusM)
                    .foregroundStyle(tint.opacity(z.owner == nil ? 0.14 : 0.34))
                    .stroke(tint, lineWidth: z.id == state?.me?.zoneId ? 5 : 3)
                if z.id == hotId {
                    MapCircle(center: z.coordinate, radius: z.radiusM * 1.4)
                        .foregroundStyle(.clear)
                        .stroke(.white, style: StrokeStyle(lineWidth: 2.5, dash: [5, 4]))
                }
            }
            ForEach(zones) { z in
                Annotation("", coordinate: Self.north(z.coordinate, -z.radiusM * (z.id == hotId ? 1.4 : 1)), anchor: .top) {
                    label(z, hot: z.id == hotId)
                }
                .annotationTitles(.hidden)
                if z.id == hotId {
                    Annotation("", coordinate: Self.north(z.coordinate, z.radiusM * 1.4), anchor: .bottom) {
                        Label("Hot zone x\(game.config.multiplier)", systemImage: "flame.fill")
                            .font(HotZoneLabel.font(12))
                            .foregroundStyle(Theme.ctaInk)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(.white, in: Capsule())
                            .fixedSize()
                            .padding(.bottom, 4)
                            .accessibilityHidden(true)
                    }
                    .annotationTitles(.hidden)
                }
            }
            ForEach((state?.people ?? []).filter { $0.group != "me" }) { p in
                Annotation(p.stale ? "\(p.name) · old spot" : p.name, coordinate: p.coordinate) {
                    HotZoneDot(team: HotZoneTeam(rawValue: p.group), stale: p.stale)
                }
            }
            if !watching {
                UserAnnotation { _ in HotZoneDot(team: team, me: true) }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .safeAreaPadding(.top, topInset)
        .safeAreaPadding(.trailing, 44)
        .safeAreaPadding(.bottom, mapInset)
        .overlay { MapTreatmentLayer() }
    }

    @ViewBuilder
    private func label(_ z: HotZoneState.Zone, hot: Bool) -> some View {
        if z.taking != nil {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let done = z.takingS + max(0, mode.elapsed(at: ctx.date) - (mode.common?.elapsedS ?? 0))
                HotZoneLabel(zone: z, hot: hot, progress: min(done / Double(max(game.config.takeS, 1)), 1))
            }
        } else {
            HotZoneLabel(zone: z, hot: hot)
        }
    }

    // MARK: Panel

    private var panel: some View {
        // At very large text sizes the panel scrolls instead of pushing the map away.
        ScrollView {
            panelContent.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight, Self.maxPanel))
        .background(Theme.bg.opacity(0.93), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .onChange(of: contentHeight) { old, _ in if old == 0 || !cameraSet { frameMap() } }
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    if mode.elapsed(at: ctx.date) >= 0 { HotZoneScoreBar(score: state.score, mine: team) }
                }
                if let vote = myVote { voteCard(vote, state: state) }
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    status(.make(state, config: game.config, elapsed: mode.elapsed(at: ctx.date),
                                 updatedAt: mode.common?.elapsedS ?? 0, fallbackTeam: team, here: here), now: ctx.date)
                }
            } else {
                Text(paused ? "Paused" : "Finding the zones…").font(.gn(.headline))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var here: CLLocationCoordinate2D? {
        app.location.latest?.coordinate ?? state?.people.first { $0.group == "me" }?.coordinate
    }

    private func status(_ s: HotZoneStatus, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.title).font(.display(20, .bold, relativeTo: .title1))
                Text(s.detail).font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.8))
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if let p = s.progress { HotZoneTakeBar(progress: p) }
            if let inside = s.inside {
                ViewThatFits(in: .horizontal) {
                    HStack { Text("In the zone now"); Spacer(); Text(inside).font(.gn(.subheadline, .bold)) }
                    VStack(alignment: .leading) { Text("In the zone now"); Text(inside).font(.gn(.subheadline, .bold)) }
                }
                .font(.gn(.subheadline))
                .accessibilityElement(children: .combine)
            }
            if !watching { locationNote(now) }
            if let note = s.note {
                Text(note).font(.gn(.footnote, .semibold).monospacedDigit()).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Back on the map while your team's vote is still open.
    private func voteCard(_ vote: HotZoneState.Vote, state: HotZoneState) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = vote.closesAtS - mode.elapsed(at: ctx.date)
            Button { openedRound = vote.round } label: {
                HStack(spacing: 10) {
                    Image(systemName: "flame.fill")
                    Text(left <= 0 ? "Counting votes"
                         : state.zone(vote.myVote).map { "You voted for \($0.name). Change" } ?? "Vote for the hot zone")
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if left > 0 { Text(PhaseHeader.clock(left)).monospacedDigit() }
                }
                .font(.gn(.callout, .bold))
                .foregroundStyle(vote.team.tint)
                .padding(.horizontal, 14).padding(.vertical, 10)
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
