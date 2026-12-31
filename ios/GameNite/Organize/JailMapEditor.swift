import CoreLocation
import MapKit
import SwiftUI

/// The jail before the game: what game_jail returns.
struct JailSpot: Codable, Equatable {
    var lat: Double
    var lng: Double
    var radiusM: Double
    /// The organizer put it there. Otherwise it follows the start point.
    var moved: Bool

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

    enum CodingKeys: String, CodingKey {
        case lat, lng, moved
        case radiusM = "radius_m"
    }
}

extension JailSpot {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(lat: try c.decode(Double.self, forKey: .lat), lng: try c.decode(Double.self, forKey: .lng),
                  radiusM: try c.decodeIfPresent(Double.self, forKey: .radiusM) ?? JailLayout.radiusM,
                  moved: try c.decodeIfPresent(Bool.self, forKey: .moved) ?? false)
    }
}

/// Where the jail may go: inside the light until the end of the game, with room to spare.
/// The server checks the same rule again when it's saved and when the game starts.
struct JailLayout: Equatable {
    var centerLat: Double
    var centerLng: Double
    /// The light at the start.
    var areaM: Double
    /// The light at its smallest.
    var lastLightM: Double

    static let radiusM = 15.0
    static let spareM = 20.0
    /// How far the light moves at most while it shrinks. It goes toward a jail that's far out.
    static let driftM = 49.0
    /// Keeps rounding from pushing a jail at the limit over it.
    private static let margin = 0.5

    init(center: CLLocationCoordinate2D, areaM: Double, lastLightM: Double) {
        centerLat = center.latitude
        centerLng = center.longitude
        self.areaM = areaM
        self.lastLightM = min(areaM, lastLightM)
    }

    /// nil unless tagged runners go to jail and the game has a start point.
    init?(game: Game) {
        guard game.mode == .curfew, game.config.hasJail, let lat = game.startLat, let lng = game.startLng else { return nil }
        let area = game.boundaryM ?? GameSetup.radiusM(for: .curfew)
        self.init(center: .init(latitude: lat, longitude: lng), areaM: Double(area),
                  lastLightM: game.config.lightShrinks ? GameSetup.lightEndM(radiusM: area, pct: game.config.lightEndPct) : Double(area))
    }

    var center: CLLocationCoordinate2D { .init(latitude: centerLat, longitude: centerLng) }
    /// How far from the start point the middle of the jail can be. Same as curfew_jail_reach on the server.
    var reachM: Double { max(0, lastLightM - Self.radiusM - Self.spareM + min(Self.driftM, areaM - lastLightM)) }

    func contains(_ spot: CLLocationCoordinate2D) -> Bool { Geo.distance(center, spot) <= reachM }

    /// Pulls a place back to the closest one that works.
    func clamped(_ spot: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let limit = max(0, reachM - Self.margin)
        guard Geo.distance(center, spot) > limit else { return spot }
        return ZoneLayout.move(center, meters: limit, bearing: Geo.bearing(center, spot))
    }

    /// Only a jail the organizer moved can be wrong: the start point always works.
    func problem(_ jail: JailSpot) -> String? {
        jail.moved && !contains(jail.coordinate)
            ? "The light won't cover the jail until the end. Move it closer to the start point." : nil
    }

    func placeText(_ spot: CLLocationCoordinate2D) -> String {
        let meters = Geo.distance(center, spot)
        return meters < 1 ? "At the start point"
            : "\(GameSetup.feet(meters)) \(ZoneLayout.direction(from: center, to: spot)) of the start point"
    }
}

/// Full-screen map for moving the jail: drag it, tap a place, or walk there and tap Move here.
struct JailMapEditor: View {
    let layout: JailLayout
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var spot: CLLocationCoordinate2D
    @State private var moved: Bool
    @State private var camera: MapCameraPosition
    /// Goes up as the map moves, so the handle on top of it follows.
    @State private var cameraMoves = 0
    /// Where the drag in progress began, told apart by where the finger went down (see ZoneMapEditor).
    @State private var drag: (finger: CGPoint, from: CLLocationCoordinate2D)?
    @State private var locating = false
    @State private var note: (text: String, good: Bool)?
    @State private var confirmDiscard = false
    @State private var panelHeight: CGFloat = 260
    private let original: JailSpot

    private var store: OrganizerStore { app.organizer }
    private var current: JailSpot { JailSpot(lat: spot.latitude, lng: spot.longitude, radiusM: JailLayout.radiusM, moved: moved) }
    private var changed: Bool {
        moved != original.moved || (moved && (spot.latitude != original.lat || spot.longitude != original.lng))
    }
    private var problem: String? { layout.problem(current) }

    init(layout: JailLayout, saved: JailSpot?) {
        self.layout = layout
        let start = saved ?? JailSpot(lat: layout.centerLat, lng: layout.centerLng, radiusM: JailLayout.radiusM, moved: false)
        original = start
        _spot = State(initialValue: start.moved ? start.coordinate : layout.center)
        _moved = State(initialValue: start.moved)
        let span = layout.areaM * 2.25
        _camera = State(initialValue: .region(MKCoordinateRegion(center: layout.center, latitudinalMeters: span, longitudinalMeters: span)))
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 8) {
                map
                    .safeAreaPadding(.top, 56)
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous))
                    .ignoresSafeArea(edges: .top)
                    .overlay(alignment: .top) { topBar }
                ScrollView {
                    panel.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(panelHeight, geo.size.height * 0.6))
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .interactiveDismissDisabled()
        .confirmationDialog("Leave without saving?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("The jail stays where it was.")
        }
        // Errors from the server show in the app's alert, which sits under this screen.
        .alert("Something went wrong", isPresented: Binding(
            get: { app.errorMessage != nil }, set: { if !$0 { app.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(app.errorMessage ?? "") }
    }

    // MARK: Map

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera, interactionModes: [.pan, .zoom]) {
                MapCircle(center: layout.center, radius: layout.areaM)
                    .foregroundStyle(Theme.neon.opacity(0.06))
                    .stroke(Theme.neon, lineWidth: 2)
                MapCircle(center: layout.center, radius: max(1, layout.reachM + JailLayout.radiusM))
                    .foregroundStyle(.white.opacity(0.06))
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
                Annotation("Start", coordinate: layout.center) {
                    Circle().fill(.white).frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 3))
                        .accessibilityLabel("Start point")
                }
                .annotationTitles(moved ? .automatic : .hidden)
                let tint = problem == nil ? Theme.warn : Theme.crit
                MapCircle(center: spot, radius: JailLayout.radiusM)
                    .foregroundStyle(tint.opacity(0.35))
                    .stroke(tint, lineWidth: 3)
                UserAnnotation()
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .mapControlVisibility(.hidden)
            .onTapGesture(coordinateSpace: .global) { point in
                if let c = proxy.convert(point, from: .global) { withAnimation(.snappy) { move(to: c) } }
            }
            .onMapCameraChange(frequency: .continuous) { _ in cameraMoves += 1 }
            // On top of the map, not in it, so the map can't take over the drag (see ZoneMapEditor).
            .overlay {
                let _ = cameraMoves
                GeometryReader { geo in
                    let origin = geo.frame(in: .global).origin
                    if let point = proxy.convert(spot, to: .global) {
                        handle(proxy).position(x: point.x - origin.x, y: point.y - origin.y)
                    }
                }
            }
        }
    }

    private func handle(_ proxy: MapProxy) -> some View {
        ZoneMapLabel(name: "Jail", detail: problem == nil ? nil : "Move this", tint: Theme.crit)
            .offset(y: ZoneMapLabel.belowRing)
            .frame(minWidth: 64, minHeight: 64)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .onChanged { value in
                        if drag?.finger != value.startLocation { drag = (value.startLocation, spot) }
                        // Moves by how far the finger went, so the jail doesn't jump under it.
                        guard let from = drag?.from, let start = proxy.convert(from, to: .global),
                              let place = proxy.convert(CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height),
                                                        from: .global) else { return }
                        move(to: place)
                    }
                    .onEnded { _ in drag = nil }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Jail, \(layout.placeText(spot))")
            .accessibilityValue(problem ?? "")
            .accessibilityActions {
                ForEach(["north", "east", "south", "west"].indices, id: \.self) { i in
                    Button("Move 30 feet \(["north", "east", "south", "west"][i])") {
                        move(to: ZoneLayout.move(spot, meters: 9.14, bearing: Double(i) * 90))
                    }
                }
            }
    }

    private var topBar: some View {
        HStack {
            MapPill(title: "Rules", icon: "chevron.left", tint: Theme.ink) {
                if changed { confirmDiscard = true } else { dismiss() }
            }
            Spacer()
            if moved {
                MapPill(title: "Back to the start", tint: Theme.neon) {
                    withAnimation(.snappy) { spot = layout.center; moved = false }
                    note = nil
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    // MARK: Panel

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Jail").font(.display(18, .bold)).accessibilityAddTraits(.isHeader)
                Text(layout.placeText(spot)).font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.warn)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.gn(.footnote, .semibold)).foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Drag the jail or tap the map. It stays inside the dashed circle, so the light covers it all game.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.ink.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { Task { await moveHere() } } label: {
                Label(locating ? "Finding you…" : "Move here", systemImage: "location.fill").lineLimit(1)
            }
            .buttonStyle(SecondaryButtonStyle(tint: Theme.neon))
            .disabled(locating)
            if let note {
                Label(note.text, systemImage: note.good ? "checkmark.circle.fill" : "location.slash")
                    .font(.gn(.footnote, .semibold))
                    .foregroundStyle(note.good ? Theme.ok : Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                PlacingNote(text: "People run to the jail in the dark. Pick open, flat ground away from roads and water.")
            }
            if problem != nil {
                Button("Save jail") {}
                    .buttonStyle(SecondaryButtonStyle(tint: Theme.muted))
                    .disabled(true)
            } else if !changed {
                Button("Done") { dismiss() }.buttonStyle(.cta)
            } else {
                Button(store.busy ? "Saving…" : "Save jail") {
                    Task { if await store.setJail(moved ? spot : nil) { dismiss() } }
                }
                .buttonStyle(.cta)
                .disabled(store.busy)
            }
        }
        .padding(16)
    }

    // MARK: Actions

    private func move(to place: CLLocationCoordinate2D) {
        note = nil
        spot = layout.clamped(place)
        moved = true
    }

    private func moveHere() async {
        guard app.location.canTrack else {
            if app.location.isDenied {
                note = ("Allow location for Game Nite in Settings to use Move here.", false)
            } else {
                app.location.requestPermission()
                note = ("Allow location, then tap Move here again.", false)
            }
            return
        }
        locating = true
        let fix = await app.location.freshFix()
        locating = false
        switch MoveHere.check(fix, layout: layout) {
        case .move(let place, let accuracy):
            withAnimation(.snappy) { spot = place; moved = true }
            note = ("Moved. GPS good to \(Dist.text(accuracy)).", true)
        case .refuse(let why):
            note = (why, false)
        }
    }
}

/// The jail at a glance on the Rules tab, with the way into the map.
struct JailCard: View {
    let game: Game
    let jail: JailSpot?
    let locked: Bool
    var edit: () -> Void

    var body: some View {
        let layout = JailLayout(game: game)
        let problem = jail.flatMap { layout?.problem($0) }
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Jail")
            if !game.config.hasJail {
                Text("Save the rules to add the jail. It starts at the start point.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.muted)
            } else if let layout {
                let spot = jail?.moved == true ? jail?.coordinate ?? layout.center : layout.center
                Map(initialPosition: OrganizerModeMap.camera(game), interactionModes: []) {
                    MapCircle(center: layout.center, radius: layout.areaM)
                        .foregroundStyle(Theme.neon.opacity(0.06)).stroke(Theme.neon, lineWidth: 2)
                    let tint = problem == nil ? Theme.warn : Theme.crit
                    MapCircle(center: spot, radius: JailLayout.radiusM)
                        .foregroundStyle(tint.opacity(0.35)).stroke(tint, lineWidth: 3)
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                // Redraw when the area or the jail changes.
                .id("\(layout)\(spot.latitude),\(spot.longitude)")
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                Text(layout.placeText(spot)).font(.gn(.subheadline, .semibold))
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.gn(.footnote, .semibold)).foregroundStyle(Theme.warn)
                }
                if !locked {
                    Button(action: edit) { Label("Move the jail", systemImage: "mappin.and.ellipse") }
                        .buttonStyle(.secondary)
                    Text("Optional. Pick open, flat ground away from roads and water.")
                        .font(.gn(.caption)).foregroundStyle(Theme.muted)
                }
            } else {
                Text(locked ? "No start point was set." : "The jail goes at the start point. Save that first, then you can move it.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.muted)
            }
        }
        .panel()
    }
}
