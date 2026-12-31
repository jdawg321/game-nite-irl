import MapKit
import SwiftUI

/// The light, what's in it, and whoever you're allowed to see. Only redraws when one of its
/// values changes, so a steady light costs nothing between updates.
struct CurfewMap: View, Equatable {
    let area: CurfewLight.Circle
    let light: CurfewLight.Circle?
    /// Where the light ends up. nil once it's there.
    let last: CurfewLight.Circle?
    let lantern: CurfewState.Lantern?
    let hint: CurfewState.Hint?
    var jail: Jail?
    let people: [CurfewState.Person]
    let me: Me?
    let insets: EdgeInsets
    /// Height divided by width of the space between the timer and the shield.
    var room: Double = 1

    struct Me: Equatable {
        var lat: Double
        var lng: Double
        var hunter: Bool
        var outside: Bool
        var unseen: Bool
        /// Just broken out, so nobody can tag you yet.
        var safe = false
        /// Tagged and waiting for a rescue, or on the way there.
        var jailed = false
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    }

    struct Jail: Equatable {
        var lat: Double
        var lng: Double
        var radiusM: Double
        /// How many are in it, or on their way.
        var count: Int
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
        var word: String { count > 0 ? "Jail · \(count)" : "Jail" }
    }

    @State private var camera: MapCameraPosition = .automatic
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var scope

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.area == b.area && a.light == b.light && a.last == b.last && a.lantern == b.lantern && a.hint == b.hint && a.jail == b.jail
            && a.people == b.people && a.me == b.me && a.insets == b.insets && a.room == b.room
    }

    private var shown: CurfewLight.Circle { light ?? area }

    var body: some View {
        Map(position: $camera, interactionModes: [.pan, .zoom, .rotate], scope: scope) {
            // Everything outside the light goes dark.
            MapPolygon(Self.dark(around: shown)).foregroundStyle(Color(hex: 0x0B0D10, opacity: 0.62))
                .mapOverlayLevel(level: .aboveRoads)
            MapCircle(center: shown.coordinate, radius: shown.radiusM)
                .foregroundStyle(Theme.neon.opacity(0.06))
                .stroke(Theme.neon, lineWidth: 3)
                .mapOverlayLevel(level: .aboveLabels)
            if let last {
                MapCircle(center: last.coordinate, radius: last.radiusM)
                    .foregroundStyle(.clear)
                    .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [7, 7]))
            }
            if let hint {
                MapCircle(center: hint.coordinate, radius: hint.radiusM)
                    .foregroundStyle(Theme.warn.opacity(0.32))
                    .stroke(Theme.warn, style: StrokeStyle(lineWidth: 3, dash: [5, 5]))
                Annotation("", coordinate: hint.coordinate, anchor: .center) {
                    MapWord(text: "Seen here", tint: Theme.warn)
                        .accessibilityLabel("Hint: a runner was somewhere in this circle")
                }
            }
            if let lantern {
                MapCircle(center: lantern.coordinate, radius: lantern.radiusM)
                    .foregroundStyle(Theme.warn.opacity(0.3))
                    .stroke(Theme.warn, lineWidth: 1.5)
                Annotation("", coordinate: lantern.coordinate, anchor: .center) { LanternMark() }
            }
            if let jail {
                let tint = me?.jailed == true ? Theme.warn : Theme.neon
                MapCircle(center: jail.coordinate, radius: jail.radiusM)
                    .foregroundStyle(tint.opacity(0.3))
                    .stroke(tint.opacity(0.6), lineWidth: 1.5)
                Annotation("", coordinate: jail.coordinate, anchor: .center) {
                    JailMark(word: jail.word, tint: tint, occupied: crowded, above: !youAbove && nearJail)
                }
                if let me, me.jailed, !atJail {
                    MapPolyline(coordinates: [me.coordinate, jail.coordinate])
                        .stroke(Theme.warn, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [3, 7]))
                }
            }
            if let me, me.outside {
                MapPolyline(coordinates: [me.coordinate, Self.wayBack(from: me.coordinate, to: shown)])
                    .stroke(Theme.outside, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [3, 7]))
            }
            ForEach(people.filter { $0.group != "me" }) { p in
                Annotation("", coordinate: p.coordinate, anchor: .center) { CurfewDot(person: p) }
            }
            if let me {
                Annotation("", coordinate: me.coordinate, anchor: .center) { MeDot(me: me, above: youAbove) }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .safeAreaPadding(insets)
        .overlay { MapTreatmentLayer().ignoresSafeArea() }
        .ignoresSafeArea(edges: .top)
        .overlay(alignment: .topTrailing) { buttons }
        .mapScope(scope)
        .onAppear { frame(animated: false) }
        .onChange(of: framing) { _, _ in
            // Once you've moved the map yourself, it stays where you put it.
            if !camera.positionedByUser { frame(animated: true) }
        }
    }

    // MARK: Names that would overlap

    private var toJail: Double? {
        guard let me, let jail else { return nil }
        return Geo.distance(me.coordinate, jail.coordinate)
    }
    private var atJail: Bool { toJail.map { $0 <= CurfewRules.arrivedM } ?? false }
    /// So close that the jail's mark would cover your dot.
    private var crowded: Bool { toJail.map { $0 < 45 } ?? false }
    private var nearJail: Bool { toJail.map { $0 < 60 } ?? false }
    /// Close to the jail, your name and the jail's go on opposite sides.
    private var youAbove: Bool {
        guard nearJail, let me, let jail else { return false }
        // A few meters of slack, so standing in the middle doesn't make the names swap.
        return me.lat > jail.lat - 4 / 111_195
    }

    // MARK: Camera

    /// Changes only when the view should be framed again: the light got a good deal smaller,
    /// you went out or came back, or the cards around the map changed size.
    private var framing: [Int] {
        [Int((log(max(shown.radiusM, 1)) / log(1.25)).rounded()), outside.count,
         Int(insets.top / 24), Int(insets.bottom / 24), Int(room * 12)]
    }

    /// Everyone you can see beyond the edge, so they stay in the picture.
    private var outside: [CLLocationCoordinate2D] {
        let runners = people.filter { $0.group == "runner" && shown.beyondEdge($0.coordinate) > 0 }.map(\.coordinate)
        return me.map { $0.outside ? [$0.coordinate] + runners : runners } ?? runners
    }

    private func frame(animated: Bool) {
        let next = MapCameraPosition.rect(Self.rect(shown, including: outside, room: room))
        if animated && !reduceMotion { withAnimation(.smooth(duration: 0.8)) { camera = next } } else { camera = next }
    }

    private var buttons: some View {
        // Large text leaves the map less height, so the buttons sit side by side.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
        return layout {
            button("viewfinder", "Show the whole game") { frame(animated: true) }
            if let me {
                button("location.fill", "Show where I am") {
                    let near = MapCameraPosition.camera(MapCamera(centerCoordinate: me.coordinate, distance: 420))
                    if reduceMotion { camera = near } else { withAnimation(.smooth) { camera = near } }
                }
            }
            MapCompass(scope: scope)
        }
        .padding(.top, insets.top + 10)
        .padding(.trailing, 14)
    }

    private func button(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.neon)
                .frame(width: 44, height: 44)
                .background(Theme.bg.opacity(0.9), in: Circle())
                .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Shapes

    /// A wide sheet with the light cut out of it.
    static func dark(around c: CurfewLight.Circle) -> MKPolygon {
        let far = 12_000.0
        let corners = [45.0, 135, 225, 315].map { c.point($0, meters: far) }
        let hole = c.outline()
        return MKPolygon(coordinates: corners, count: corners.count,
                         interiorPolygons: [MKPolygon(coordinates: hole, count: hole.count)])
    }

    /// Just inside the edge of the light, the shortest way in.
    static func wayBack(from me: CLLocationCoordinate2D, to c: CurfewLight.Circle) -> CLLocationCoordinate2D {
        c.point(Geo.bearing(c.coordinate, me), meters: c.radiusM)
    }

    static func rect(_ c: CurfewLight.Circle, including outside: [CLLocationCoordinate2D], room: Double = 1) -> MKMapRect {
        let r = c.radiusM * 1.08
        // Someone who wandered off to another town shouldn't shrink the light to a speck.
        let pts = [0.0, 90, 180, 270].map { c.point($0, meters: r) }
            + outside.map { Geo.distance(c.coordinate, $0) > r * 2.5 ? c.point(Geo.bearing(c.coordinate, $0), meters: r * 2.5) : $0 }
        let rects = pts.map { MKMapRect(origin: MKMapPoint($0), size: MKMapSize(width: 1, height: 1)) }
        let all = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        // Room for "You · outside" next to the dot.
        let fit = outside.isEmpty ? all : all.insetBy(dx: -all.width * 0.18, dy: -all.height * 0.06)
        // The map fits this to its width alone, so a tall card would push the top under the timer.
        let tight = min(max(fit.height / max(fit.width * room, 1), 1), 2) - 1
        return fit.insetBy(dx: -fit.width * tight / 2, dy: -fit.height * tight / 2)
    }
}

extension Theme {
    /// Outside the light. Softer than an emergency, and always next to a word.
    static let outside = Color(hex: 0xFF8A9B)
}

// MARK: - Marks

/// Bold words with a dark edge, readable over any map.
struct MapWord: View {
    let text: String
    var tint: Color = .white

    /// Labels share a small map, so they grow less than the rest of the screen.
    private static var font: Font {
        let size = min(UIFontMetrics(forTextStyle: .body).scaledValue(for: 13), 16)
        return Font(GNType.uiFont(.text, size: size, weight: .heavy))
    }

    var body: some View {
        Text(text)
            .font(Self.font)
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize()
            .shadow(color: Theme.bg, radius: 1).shadow(color: Theme.bg, radius: 1).shadow(color: Theme.bg, radius: 2)
    }
}

/// A dot with its name hanging below (or above), so the dot itself stays on the exact spot.
private struct Named<Dot: View>: View {
    let name: String
    var above = false
    var tint: Color = .white
    @ViewBuilder let dot: Dot

    var body: some View {
        dot.overlay(alignment: above ? .top : .bottom) {
            MapWord(text: name, tint: tint)
                .alignmentGuide(.top) { $0.height + 3 }
                .alignmentGuide(.bottom) { _ in -3 }
        }
    }
}

struct MeDot: View {
    let me: CurfewMap.Me
    var above = false

    private var tint: Color { me.outside ? Theme.outside : me.hunter ? Theme.neon : .white }
    private var word: String { me.outside ? "You · outside" : me.safe ? "You · safe" : me.unseen ? "You · unseen" : "You" }

    var body: some View {
        Named(name: word, above: above, tint: tint) {
            Circle().fill(tint)
                .frame(width: 24, height: 24)
                .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 3))
                .padding(4)
                .overlay {
                    if me.safe { Circle().strokeBorder(Theme.ok, lineWidth: 3) } else if me.unseen { Circle().strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [4, 3])) }
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(me.outside ? "You, outside" : me.safe ? "You, can't be tagged yet" : me.unseen ? "You, unseen" : "You")
    }
}

/// A fellow hunter, a runner who stayed outside too long, or the last spot of a quiet phone.
struct CurfewDot: View {
    let person: CurfewState.Person

    private var runner: Bool { person.group == "runner" }
    private var tint: Color { person.stale ? Theme.muted : runner ? Theme.outside : Theme.neon }
    private var word: String {
        if person.stale { return "\(person.displayName) · last spot" }
        return runner && person.outside ? "\(person.displayName) · outside" : person.displayName
    }

    var body: some View {
        Named(name: word, tint: person.stale ? Theme.ink : runner ? Theme.outside : .white) {
            ZStack {
                Circle().fill(tint).overlay(Circle().strokeBorder(Theme.bg, lineWidth: 3))
                if runner {
                    Image(systemName: person.stale ? "questionmark" : "figure.run")
                        .font(.system(size: 11, weight: .heavy)).foregroundStyle(Theme.ctaInk)
                }
            }
            .frame(width: runner ? 26 : 18, height: runner ? 26 : 18)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(runner ? "Runner \(word)" : "Hunter \(word)")
    }
}

struct LanternMark: View {
    var body: some View {
        Named(name: "Lantern", above: true, tint: Theme.warn) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.ctaInk)
                .frame(width: 28, height: 28)
                .background(Theme.warn, in: Circle())
                .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 3))
                .shadow(color: Theme.warn.opacity(0.8), radius: 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lantern")
    }
}

/// The jail. Big enough to spot when the circle itself is only a few points wide.
struct JailMark: View {
    let word: String
    let tint: Color
    /// You're standing in it, so your dot takes the middle.
    var occupied = false
    var above = false

    var body: some View {
        Named(name: word, above: above) {
            // Nothing over your dot when you're the one in it.
            Circle().fill(tint.opacity(occupied ? 0 : 0.35))
                .overlay(Circle().strokeBorder(tint, lineWidth: 2.5))
                .overlay {
                    if !occupied {
                        Image(systemName: "lock.fill").font(.system(size: 13, weight: .heavy)).foregroundStyle(.white)
                            .shadow(color: Theme.bg, radius: 2)
                    }
                }
                .frame(width: occupied ? 46 : 34, height: occupied ? 46 : 34)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(word.replacingOccurrences(of: " ·", with: ","))
    }
}
