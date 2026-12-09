import MapKit
import SwiftUI

/// End-of-game reveal for everyone: where the hiding group was and how far you
/// ended from them (big number), closest distance and place, then a map with a
/// dashed line from you to them. Moves on to results after 30 s or Next.
struct RevealView: View {
    let game: Game
    @Environment(AppState.self) private var app
    @State private var shownAt = Date()

    static let autoAdvance: TimeInterval = 30

    private var reveal: RevealInfo? { app.live.reveal }
    private var mine: ResultRow? { app.live.results.first { $0.userId == app.myUserId } }
    private var seekerCount: Int { app.live.results.filter { $0.category != "hider" }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headline
            tiles
            map
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = max(0, Self.autoAdvance - ctx.date.timeIntervalSince(shownAt))
                Button("Next · results in \(PhaseHeader.clock(left))") { app.finishReveal(game.id) }
                    .buttonStyle(.cta)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(Theme.bg)
        .task(id: game.id) {
            shownAt = .now
            if !app.live.revealLoaded { await app.live.loadReveal(game.id) }
            try? await Task.sleep(for: .seconds(Self.autoAdvance))
            if !Task.isCancelled { app.finishReveal(game.id) }
        }
    }

    // MARK: Headline (big number)

    @ViewBuilder
    private var headline: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(game.status == .terminated ? "GAME STOPPED" : (reveal?.wasHider == true ? "TIME'S UP · YOU HID" : "TIME'S UP · YOU ENDED"))
                .font(.text(12, .heavy)).tracking(1.6).foregroundStyle(Theme.ice)
            Group {
                if let r = reveal, r.wasHider {
                    Text(r.nearestSeekerM.map { "\(Int($0)) m" } ?? "Safe")
                } else if reveal?.found == true {
                    Text("Found!")
                } else if let d = reveal?.distanceM {
                    Text("\(Int(d)) m")
                } else {
                    Text("–")
                }
            }
            .font(.display(96, .heavy, relativeTo: .largeTitle).monospacedDigit())
            .kerning(-3)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(.clear)
            .overlay { FlowGradient(duration: 8).mask(headlineMask) }
            Text(subline).font(.gn(.callout)).foregroundStyle(Color(hex: 0xC9D1D9))
        }
    }

    private var headlineMask: some View {
        Group {
            if let r = reveal, r.wasHider {
                Text(r.nearestSeekerM.map { "\(Int($0)) m" } ?? "Safe")
            } else if reveal?.found == true {
                Text("Found!")
            } else if let d = reveal?.distanceM {
                Text("\(Int(d)) m")
            } else {
                Text("–")
            }
        }
        .font(.display(96, .heavy, relativeTo: .largeTitle).monospacedDigit())
        .kerning(-3)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }

    private var subline: String {
        guard let r = reveal else { return app.live.revealLoaded ? "No final locations were recorded." : "Loading the reveal…" }
        if r.wasHider { return r.nearestSeekerM == nil ? "No seeker got a valid fix near you." : "closest any seeker got to you" }
        if r.found { return "You found the hiding group" }
        return "from the hiding group"
    }

    // MARK: Tiles

    private var tiles: some View {
        HStack(spacing: 8) {
            tile(reveal?.bestDistanceM.map { "\(Int($0)) m" } ?? "–", "closest you got")
            tile(mine?.place.map { Ordinal.string($0) } ?? (reveal?.wasHider == true ? "Hider" : "–"),
                 seekerCount > 0 ? "of \(seekerCount) seekers" : "your place")
        }
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.display(24, .heavy).monospacedDigit()).foregroundStyle(Theme.neon)
            Text(label).font(.gn(.caption)).foregroundStyle(Theme.muted)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    // MARK: Map with the line

    private var meCoord: CLLocationCoordinate2D? { reveal?.me.map { .init(latitude: $0.lat, longitude: $0.lng) } }
    private var hiderCoords: [(String, CLLocationCoordinate2D)] {
        (reveal?.hiders ?? []).map { ($0.name ?? "Hider", .init(latitude: $0.lat, longitude: $0.lng)) }
    }
    private var nearestHider: CLLocationCoordinate2D? {
        guard let me = meCoord else { return hiderCoords.first?.1 }
        return hiderCoords.min { Geo.distance(me, $0.1) < Geo.distance(me, $1.1) }?.1
    }

    private var region: MapCameraPosition {
        let pts = hiderCoords.map(\.1) + (meCoord.map { [$0] } ?? [])
        guard let first = pts.first else { return .automatic }
        var rect = MKMapRect(origin: MKMapPoint(first), size: .init(width: 1, height: 1))
        for p in pts { rect = rect.union(MKMapRect(origin: MKMapPoint(p), size: .init(width: 1, height: 1))) }
        let pad = max(rect.width, rect.height) * 0.45 + 400
        return .rect(rect.insetBy(dx: -pad, dy: -pad))
    }

    private var map: some View {
        Map(initialPosition: region, interactionModes: [.pan, .zoom]) {
            if let me = meCoord, let h = nearestHider, reveal?.wasHider != true {
                MapPolyline(coordinates: [me, h])
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [8, 7]))
                if let d = reveal?.distanceM, reveal?.found != true {
                    Annotation("", coordinate: .init(latitude: (me.latitude + h.latitude) / 2,
                                                    longitude: (me.longitude + h.longitude) / 2)) {
                        Text("\(Int(d)) m")
                            .font(.display(16, .heavy).monospacedDigit())
                            .foregroundStyle(Theme.neon)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.neon, lineWidth: 1))
                    }
                }
            }
            ForEach(Array(hiderCoords.enumerated()), id: \.offset) { _, h in
                Annotation(h.0 + " hid here", coordinate: h.1) { HiderRevealDot() }
            }
            if let me = meCoord {
                Annotation("You", coordinate: me) {
                    Circle().fill(Theme.neon).frame(width: 20, height: 20)
                        .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 4))
                        .shadow(color: Theme.neon, radius: 8)
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .overlay { MapTreatmentLayer() }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .frame(maxHeight: .infinity)
    }
}

/// White pulsing marker where a hider ended.
struct HiderRevealDot: View {
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(pulse ? 0 : 0.7), lineWidth: 3)
                .frame(width: pulse ? 56 : 24, height: pulse ? 56 : 24)
            Circle().fill(.white).frame(width: 24, height: 24)
                .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 4))
        }
        .frame(width: 60, height: 60)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}
