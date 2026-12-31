import MapKit
import SwiftUI

/// The organizer's live view of a Curfew or Hot Zone game they aren't playing.
struct OrganizerModeMap: View {
    let game: Game
    @Environment(AppState.self) private var app

    private var store: OrganizerStore { app.organizer }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.liveOffline {
                Banner(icon: "wifi.slash", text: "No connection. The map may be out of date.")
            }
            if let live = store.live, live.curfew != nil || live.hotZone != nil {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let t = live.elapsed(at: ctx.date)
                    VStack(alignment: .leading, spacing: 12) {
                        header(live, elapsed: t, now: ctx.date)
                        map(live, elapsed: t)
                            .frame(height: 380)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        if let c = live.curfew { curfew(c, elapsed: t) }
                        if let h = live.hotZone { hotZone(h, elapsed: t, duration: live.common.durationS) }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.neon)
                    Text("Loading the live map").font(.gn(.footnote)).foregroundStyle(Theme.muted)
                }
                .panel()
            }
        }
        .task(id: game.id) {
            while !Task.isCancelled {
                await store.loadLive()
                try? await Task.sleep(for: .seconds(ModeStore.pollSeconds))
            }
        }
    }

    // MARK: Header

    @ViewBuilder
    private func header(_ live: OrganizerLive, elapsed t: Double, now: Date) -> some View {
        let clock = t < 0 ? GameSetup.clock(-t) : GameSetup.clock(live.remaining(at: now))
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(t < 0 ? (live.common.phase == .countdown ? "Starting" : "Head start") : "Time left").font(.gn(.subheadline, .semibold))
                Spacer()
                Text(clock).font(.display(22, .heavy).monospacedDigit()).foregroundStyle(Theme.neon)
            }
            .accessibilityElement(children: .combine)
            if let c = live.curfew?.counts {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { counts(c, jail: live.curfew?.hasJail == true, spread: true) }
                    VStack(alignment: .leading, spacing: 6) { counts(c, jail: live.curfew?.hasJail == true, spread: false) }
                }
                .font(.gn(.subheadline, .semibold))
            }
            if let s = live.hotZone?.score { score(s) }
        }
        .panel()
    }

    @ViewBuilder
    private func counts(_ c: OrganizerCurfew.Counts, jail: Bool, spread: Bool) -> some View {
        Label(jail ? "\(c.runners) free" : "\(c.runners) \(c.runners == 1 ? "runner" : "runners") left", systemImage: "figure.run")
            .foregroundStyle(Theme.cta).fixedSize()
            .accessibilityLabel("\(c.runners) \(c.runners == 1 ? "runner" : "runners") \(jail ? "free" : "left")")
        if spread { Spacer(minLength: 0) }
        if jail {
            Label("\(c.jailed ?? 0) in jail", systemImage: "lock.fill").foregroundStyle(Theme.warn).fixedSize()
            if spread { Spacer(minLength: 0) }
        }
        Label("\(c.hunters) \(c.hunters == 1 ? "hunter" : "hunters")", systemImage: "binoculars.fill")
            .foregroundStyle(Theme.neon).fixedSize()
    }

    private func score(_ s: OrganizerHotZone.Pair) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text("Blue \(s.blue)").foregroundStyle(Theme.neon)
                Spacer()
                Text("Gold \(s.gold)").foregroundStyle(Theme.warn)
            }
            .font(.display(22, .heavy).monospacedDigit())
            GeometryReader { geo in
                let total = Double(s.blue + s.gold)
                let share = total > 0 ? Double(s.blue) / total : 0.5
                HStack(spacing: 4) {
                    Capsule().fill(Theme.neon).frame(width: max(8, (geo.size.width - 4) * share))
                    Capsule().fill(Theme.warn)
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Map

    private func map(_ live: OrganizerLive, elapsed t: Double) -> some View {
        Map(initialPosition: Self.camera(game)) {
            if let c = live.curfew { curfewMap(c, elapsed: t) }
            if let h = live.hotZone { hotZoneMap(h, elapsed: t, duration: live.common.durationS) }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .overlay { MapTreatmentLayer() }
    }

    static func camera(_ game: Game) -> MapCameraPosition {
        guard let lat = game.startLat, let lng = game.startLng else { return .automatic }
        let span = Double(game.boundaryM ?? 600) * 2.3
        return .region(MKCoordinateRegion(center: .init(latitude: lat, longitude: lng), latitudinalMeters: span, longitudinalMeters: span))
    }

    @MapContentBuilder
    private func curfewMap(_ c: OrganizerCurfew, elapsed t: Double) -> some MapContent {
        if let light = c.light {
            let now = light.circle(t)
            MapCircle(center: now.coordinate, radius: now.radiusM)
                .foregroundStyle(Theme.neon.opacity(0.10))
                .stroke(Theme.neon, lineWidth: 3)
            if c.lightShrinks, light.progress(t) < 1 {
                MapCircle(center: light.end.coordinate, radius: light.end.radiusM)
                    .foregroundStyle(.clear)
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
            }
        }
        if let jail = c.jail {
            MapCircle(center: jail.coordinate, radius: jail.radiusM ?? JailLayout.radiusM)
                .foregroundStyle(Theme.warn.opacity(0.3))
                .stroke(Theme.warn, lineWidth: 3)
            Annotation("", coordinate: jail.coordinate) {
                ZoneMapLabel(name: "Jail", tint: Theme.warn).offset(y: ZoneMapLabel.belowRing)
            }
        }
        if let hint = c.hint(at: t) {
            MapCircle(center: hint.coordinate, radius: hint.radiusM)
                .foregroundStyle(Theme.warn.opacity(0.25))
                .stroke(Theme.warn, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
        }
        if let lantern = c.lantern(at: t) {
            Annotation("Lantern", coordinate: lantern.coordinate) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.ctaInk)
                    .frame(width: 30, height: 30)
                    .background(Theme.warn, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 2))
                    .accessibilityLabel("Lantern")
            }
        }
        // The jail has its own label and the names are listed below the map.
        people(c.everyone.map { p in
            var p = p
            if p.group == "jailed", let jail = c.jail, Geo.distance(p.coordinate, jail.coordinate) <= 20 { p.showsName = false }
            return p
        })
    }

    @MapContentBuilder
    private func hotZoneMap(_ h: OrganizerHotZone, elapsed t: Double, duration: Double) -> some MapContent {
        if let lat = game.startLat, let lng = game.startLng {
            MapCircle(center: .init(latitude: lat, longitude: lng), radius: CLLocationDistance(game.boundaryM ?? 600))
                .foregroundStyle(Theme.neon.opacity(0.04))
                .stroke(Theme.neon.opacity(0.6), lineWidth: 2)
        }
        ForEach(h.spots ?? []) { s in
            MapCircle(center: s.coordinate, radius: CLLocationDistance(game.config.zoneRadiusM))
                .foregroundStyle(.white.opacity(0.06))
                .stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
            Annotation("", coordinate: s.coordinate) {
                ZoneMapLabel(name: s.name).opacity(0.75).offset(y: ZoneMapLabel.belowRing)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(s.name), not live")
            }
        }
        ForEach(h.zones ?? []) { z in
            let tint = Self.tint(z.owner)
            MapCircle(center: z.coordinate, radius: z.radiusM)
                .foregroundStyle(tint.opacity(z.owner == nil ? 0.15 : 0.35))
                .stroke(tint, lineWidth: z.battle == nil ? 3 : 5)
            Annotation("", coordinate: z.coordinate) {
                ZoneMapLabel(name: z.name, detail: (z.owner.map(OrganizerHotZone.teamName) ?? "Open")
                             + (z.closesIn(t, duration: duration).map { " · \(GameSetup.clock($0))" } ?? ""), tint: tint)
                    .offset(y: ZoneMapLabel.belowRing)
            }
        }
        people(h.people ?? [])
    }

    private func people(_ list: [OrganizerPerson]) -> some MapContent {
        ForEach(list) { p in
            Annotation(p.showsName ? p.name ?? "" : "", coordinate: p.coordinate) { OrganizerDot(person: p) }
        }
    }

    static func tint(_ owner: String?) -> Color {
        switch owner {
        case "blue": Theme.neon
        case "gold": Theme.warn
        default: .white
        }
    }

    // MARK: Below the map

    @ViewBuilder
    private func curfew(_ c: OrganizerCurfew, elapsed t: Double) -> some View {
        OrganizerLegend(items: [("figure.run", Theme.cta, "Runner"), ("binoculars.fill", Theme.neon, "Hunter")]
                        + (c.hasJail ? [("lock.fill", Theme.warn, "In jail")] : [])
                        + [("exclamationmark", Theme.outside, "Outside the light"), ("clock", Theme.muted, "Old location")])
        if !c.outside.isEmpty {
            Banner(icon: "exclamationmark.triangle.fill",
                   text: "Outside the light: " + c.outside.map { $0.name ?? "Player" }.joined(separator: ", "), tint: Theme.outside)
        }
        if let missing = c.noLocation, !missing.isEmpty {
            Banner(icon: "location.slash", text: "No location from: " + missing.map(\.displayName).joined(separator: ", ")
                   + ". Ask them to check their location settings.", tint: Theme.warn)
        }
        VStack(alignment: .leading, spacing: 10) {
            if !c.lightShrinks {
                line("sun.max.fill", "The light stays the same all game")
            } else if let light = c.light {
                line("sun.max.fill", light.text(t))
            }
            if c.hint(at: t) != nil {
                line("scope", "Hunters can see a hint right now")
            } else if let next = c.nextHintS, next > t {
                line("scope", "Next hint in \(GameSetup.clock(next - t))")
            }
            if let l = c.lantern(at: t) {
                line("lightbulb.fill", "A lantern is lit" + (l.spotsLeft.map { $0 == 1 ? " with 1 spot left" : " with \($0) spots left" } ?? ""))
            } else if let next = c.nextLanternS, next > t {
                line("lightbulb.fill", "Next lantern in \(GameSetup.clock(next - t))")
            }
        }
        .panel()
        if c.hasJail { jail(c, elapsed: t) }
        Text("Someone tagged by mistake? Open Players and choose Undo tag.")
            .font(.gn(.footnote)).foregroundStyle(Theme.muted)
    }

    /// Who is in jail and whether they've reached it.
    private func jail(_ c: OrganizerCurfew, elapsed t: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Jail")
            if c.jailed.isEmpty {
                Text("Nobody is in jail.").font(.gn(.subheadline)).foregroundStyle(Theme.muted)
            }
            ForEach(c.jailed) { p in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(p.name ?? "Player").font(.gn(.subheadline, .semibold))
                    Spacer(minLength: 0)
                    Text(p.text(t)).font(.gn(.footnote, .semibold).monospacedDigit())
                        .foregroundStyle(p.arrived == true ? Theme.warn : Theme.muted)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .panel()
    }

    @ViewBuilder
    private func hotZone(_ h: OrganizerHotZone, elapsed t: Double, duration: Double) -> some View {
        OrganizerLegend(items: [("b.circle.fill", Theme.neon, "Blue"), ("g.circle.fill", Theme.warn, "Gold"), ("clock", Theme.muted, "Old location")])
        VStack(alignment: .leading, spacing: 8) {
            line(h.openVote(at: t) == nil ? "clock" : "hand.raised.fill", h.moment(at: t))
            if let vote = h.openVote(at: t) {
                if let closing = h.name(vote.closingZoneId) {
                    Text("\(closing) closes when the vote ends.").font(.gn(.footnote)).foregroundStyle(Theme.muted)
                }
                if let voted = vote.voted, let voters = vote.voters {
                    Text("\(voted) of \(voters) voted" + (h.tallyText(vote).map { ": \($0)" } ?? ""))
                        .font(.gn(.footnote, .semibold)).foregroundStyle(Self.tint(vote.team))
                }
            } else if let opened = h.openedText(at: t) {
                Text(opened).font(.gn(.footnote, .semibold)).foregroundStyle(Theme.ink)
            }
        }
        .panel()
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array((h.zones ?? []).enumerated()), id: \.element.id) { i, z in
                if i > 0 { Divider().overlay(Theme.line) }
                zoneRow(z, elapsed: t, duration: duration)
            }
        }
        .padding(.vertical, -6)
        .panel()
    }

    private func zoneRow(_ z: OrganizerHotZone.Zone, elapsed t: Double, duration: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(z.name).font(.gn(.subheadline, .bold))
                Spacer(minLength: 0)
                Text(z.closesIn(t, duration: duration).map { "closes in \(GameSetup.clock($0))" } ?? "open to the end")
                    .font(.gn(.footnote, .semibold).monospacedDigit()).foregroundStyle(Theme.ink.opacity(0.8))
            }
            Text(z.statusText).font(.gn(.footnote)).foregroundStyle(Self.tint(z.owner ?? z.taking))
                .fixedSize(horizontal: false, vertical: true)
            if let battle = z.battle {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        Theme.neon.frame(width: geo.size.width * battle.blueShare)
                        Theme.warn
                    }
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.white).frame(width: 3).offset(x: geo.size.width * battle.blueShare - 1.5)
                    }
                }
                .frame(height: 10)
                .clipShape(Capsule())
                .padding(.vertical, 2)
                .accessibilityHidden(true)
            }
            if let b = z.blue, let g = z.gold {
                Text("\(b) Blue · \(g) Gold inside").font(.gn(.caption).monospacedDigit()).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func line(_ icon: String, _ text: String) -> some View {
        Label { Text(text).monospacedDigit() } icon: { Image(systemName: icon).foregroundStyle(Theme.warn) }
            .font(.gn(.subheadline))
    }
}

/// A person on the organizer's map. The icon says what the color says.
struct OrganizerDot: View {
    let person: OrganizerPerson

    private var look: (icon: String, tint: Color, word: String) {
        if person.isStale { return ("clock", Theme.muted, "old location") }
        switch person.group {
        case "hunter": return ("binoculars.fill", Theme.neon, "hunter")
        case "jailed": return ("lock.fill", Theme.warn, "in jail")
        case "blue": return ("b.circle.fill", Theme.neon, "Blue")
        case "gold": return ("g.circle.fill", Theme.warn, "Gold")
        default:
            return person.outside == true ? ("exclamationmark", Theme.outside, "runner, outside the light") : ("figure.run", Theme.cta, "runner")
        }
    }

    var body: some View {
        Image(systemName: look.icon)
            .font(.system(size: 11, weight: .black))
            .foregroundStyle(Theme.ctaInk)
            .frame(width: 22, height: 22)
            .background(look.tint, in: Circle())
            .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 2))
            .opacity(person.isStale ? 0.75 : 1)
            .accessibilityLabel("\(person.name ?? "Player"), \(look.word)")
    }
}

/// Zone name and owner in the middle of a zone, readable on any map.
struct ZoneMapLabel: View {
    /// Zones are small on the map, so the name goes under the ring instead of covering it.
    static let belowRing: CGFloat = 28

    let name: String
    var detail: String?
    var tint: Color = .white

    var body: some View {
        VStack(spacing: 0) {
            Text(name).font(Self.font(13)).foregroundStyle(.white)
            if let detail { Text(detail).font(Self.font(10)).foregroundStyle(tint) }
        }
        .lineLimit(1)
        .fixedSize()
        .shadow(color: Theme.bg, radius: 1)
        .shadow(color: Theme.bg, radius: 2)
        .shadow(color: Theme.bg, radius: 3)
    }

    /// Grows with the text size, but not so far that the names cover the map.
    private static func font(_ size: CGFloat) -> Font {
        Font(GNType.uiFont(.text, size: min(UIFontMetrics.default.scaledValue(for: size), size * 1.35), weight: .heavy))
    }
}

struct OrganizerLegend: View {
    let items: [(icon: String, tint: Color, text: String)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.text) { item in
                HStack(spacing: 5) {
                    Image(systemName: item.icon).font(.system(size: 9, weight: .black))
                        .foregroundStyle(Theme.ctaInk)
                        .frame(width: 18, height: 18)
                        .background(item.tint, in: Circle())
                    Text(item.text).font(.gn(.caption)).foregroundStyle(Theme.muted)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
