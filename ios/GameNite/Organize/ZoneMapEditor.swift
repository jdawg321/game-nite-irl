import MapKit
import SwiftUI

/// Full-screen map for placing Hot Zone's zones: drag them, rename them, add, remove, or
/// walk to a spot and tap Move here.
struct ZoneMapEditor: View {
    let game: Game
    let layout: ZoneLayout
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var pins: [ZonePin]
    @State private var selected: UUID?
    @State private var camera: MapCameraPosition
    /// Where a zone was when the finger went down on it.
    @State private var dragFrom: CLLocationCoordinate2D?
    @State private var locating = false
    @State private var note: (text: String, good: Bool)?
    @State private var confirmDiscard = false
    @State private var panelHeight: CGFloat = 300
    @FocusState private var naming: Bool
    private let original: [ZonePin]
    private let isNew: Bool

    private var store: OrganizerStore { app.organizer }
    private var problem: ZoneLayout.Problem? { layout.problem(pins) }
    private var changed: Bool { isNew || pins != original }

    init(game: Game, layout: ZoneLayout, saved: [ZonePin], selectFirst: Bool = false) {
        self.game = game
        self.layout = layout
        let start = saved.isEmpty ? layout.spreadPins(min(max(game.config.zones, 3), 7)) : saved
        original = start
        isNew = saved.isEmpty
        _pins = State(initialValue: start)
        _selected = State(initialValue: selectFirst ? start.first?.id : nil)
        let span = layout.areaM * 2.25
        _camera = State(initialValue: .region(MKCoordinateRegion(center: layout.center, latitudinalMeters: span, longitudinalMeters: span)))
    }

    var body: some View {
        GeometryReader { geo in
            // The panel sits below the map, not over it, so no zone can hide behind it.
            VStack(spacing: 8) {
                map
                    // Keeps the game area centered below the buttons.
                    .safeAreaPadding(.top, 56)
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous))
                    .ignoresSafeArea(edges: .top)
                    .overlay(alignment: .top) { topBar }
                ScrollView {
                    panel.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                // Large text scrolls inside the panel instead of squeezing out the map.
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
            Text("The zones you moved or renamed won't be saved.")
        }
        .sensoryFeedback(.selection, trigger: selected)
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
                Annotation("Start", coordinate: layout.center) {
                    Circle().fill(.white).frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Theme.bg, lineWidth: 3))
                        .accessibilityLabel("Start point")
                }
                ForEach(pins) { pin in
                    let tint = color(pin)
                    MapCircle(center: pin.coordinate, radius: layout.zoneM)
                        .foregroundStyle(tint.opacity(pin.id == selected ? 0.4 : 0.18))
                        .stroke(tint, lineWidth: 3)
                    if pin.id == selected {
                        MapCircle(center: pin.coordinate, radius: layout.zoneM * 1.5)
                            .foregroundStyle(.clear)
                            .stroke(tint, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    }
                }
                ForEach(pins) { pin in
                    Annotation("", coordinate: pin.coordinate) { handle(pin, proxy: proxy) }
                }
                UserAnnotation()
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .mapControlVisibility(.hidden)
            .coordinateSpace(name: "zonemap")
            .onTapGesture { select(nil) }
        }
    }

    private func color(_ pin: ZonePin) -> Color {
        if problem?.zones.contains(pin.id) == true { return Theme.crit }
        return pin.id == selected ? Theme.neon : .white
    }

    private func handle(_ pin: ZonePin, proxy: MapProxy) -> some View {
        let wrong = problem?.zones.contains(pin.id) == true
        return ZoneMapLabel(name: pin.trimmedName.isEmpty ? "No name" : pin.trimmedName, detail: wrong ? "Check this" : nil, tint: Theme.crit)
            .offset(y: ZoneMapLabel.belowRing)
            .frame(minWidth: 60, minHeight: 60)
            .contentShape(Rectangle())
            .onTapGesture { select(pin.id) }
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named("zonemap"))
                    .onChanged { value in
                        if dragFrom == nil { dragFrom = pin.coordinate; select(pin.id) }
                        // Moves by how far the finger went, so the zone doesn't jump under it.
                        guard let from = dragFrom, let start = proxy.convert(from, to: .named("zonemap")),
                              let spot = proxy.convert(CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height),
                                                       from: .named("zonemap")) else { return }
                        move(pin.id, to: spot)
                    }
                    .onEnded { _ in dragFrom = nil }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(pin.trimmedName), zone, \(Dist.text(Geo.distance(layout.center, pin.coordinate))) \(direction(pin)) of the start")
            .accessibilityValue(wrong ? problem?.text ?? "" : "")
            .accessibilityAddTraits(pin.id == selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(pin.id) }
            .accessibilityActions {
                ForEach(["north", "east", "south", "west"].indices, id: \.self) { i in
                    Button("Move 30 feet \(["north", "east", "south", "west"][i])") {
                        select(pin.id)
                        move(pin.id, to: ZoneLayout.move(pin.coordinate, meters: 9.14, bearing: Double(i) * 90))
                    }
                }
            }
    }

    private func direction(_ pin: ZonePin) -> String {
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        return names[Int((Geo.bearing(layout.center, pin.coordinate) / 45).rounded()) % 8]
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            pill("Rules", icon: "chevron.left", tint: Theme.ink) {
                if pins != original { confirmDiscard = true } else { dismiss() }
            }
            Spacer()
            pill("Spread out again", tint: Theme.neon) {
                withAnimation(.snappy) { pins = layout.spreadAgain(pins) }
                note = nil
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    private func pill(_ title: String, icon: String? = nil, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.gn(.footnote, .bold)) }
                Text(title)
            }
            .font(.gn(.subheadline, .bold))
            .foregroundStyle(tint)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Theme.bg.opacity(0.94), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Panel

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            CountStepper(title: "\(pins.count) zones", value: Binding(get: { pins.count }, set: setCount),
                         range: ZoneLayout.countRange, noun: "zones")
            if let i = pins.firstIndex(where: { $0.id == selected }) {
                editor(i)
            } else {
                Text(isNew ? "We spread them out for you. Drag any zone, or tap one to rename it."
                           : "Drag any zone, or tap one to rename it.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.ink.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                safetyNote
            }
            if let problem {
                Label(problem.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.gn(.footnote, .semibold)).foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if problem != nil {
                Button("Save zones") {}
                    .buttonStyle(SecondaryButtonStyle(tint: Theme.muted))
                    .disabled(true)
            } else if !changed {
                Button("Done") { dismiss() }.buttonStyle(.cta)
            } else {
                Button(store.busy ? "Saving…" : "Save zones") {
                    naming = false
                    Task { if await store.saveZones(pins) { dismiss() } }
                }
                .buttonStyle(.cta)
                .disabled(store.busy)
            }
        }
        .padding(16)
    }

    private var safetyNote: some View {
        HStack(spacing: 10) {
            Image(systemName: "road.lanes").font(.system(size: 18)).foregroundStyle(Theme.warn).accessibilityHidden(true)
            Text("Walk every zone in daylight. Keep them off roads, water, stairs and doorways.")
                .font(.gn(.footnote))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.warn, lineWidth: 1))
    }

    @ViewBuilder
    private func editor(_ i: Int) -> some View {
        HStack(spacing: 10) {
            TextField("Zone name", text: Binding(
                get: { pins.indices.contains(i) ? pins[i].name : "" },
                set: { if pins.indices.contains(i) { pins[i].name = String($0.prefix(ZoneLayout.maxName)) } }))
                .font(.gn(.body, .semibold))
                .focused($naming)
                .submitLabel(.done)
                .autocorrectionDisabled()
                .fieldStyle(focused: naming)
                .accessibilityLabel("Zone name")
            Button("Done") { select(nil) }
                .font(.gn(.subheadline, .bold)).foregroundStyle(Theme.neon)
                .frame(minWidth: 44, minHeight: 44)
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { zoneButtons }
            VStack(spacing: 10) { zoneButtons }
        }
        if let note {
            Label(note.text, systemImage: note.good ? "checkmark.circle.fill" : "location.slash")
                .font(.gn(.footnote, .semibold))
                .foregroundStyle(note.good ? Theme.ok : Theme.warn)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Move here puts it where you're standing.")
                .font(.gn(.footnote)).foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder
    private var zoneButtons: some View {
        Button { Task { await moveHere() } } label: {
            Label(locating ? "Finding you…" : "Move here", systemImage: "location.fill").lineLimit(1)
        }
        .buttonStyle(SecondaryButtonStyle(tint: Theme.neon))
        .disabled(locating)
        Button { remove(selected) } label: { Label("Remove", systemImage: "trash").lineLimit(1) }
            .buttonStyle(SecondaryButtonStyle(tint: Theme.crit))
            .disabled(pins.count <= ZoneLayout.countRange.lowerBound)
            .opacity(pins.count <= ZoneLayout.countRange.lowerBound ? 0.5 : 1)
    }

    // MARK: Actions

    private func select(_ id: UUID?) {
        if id != selected { note = nil }
        naming = false
        selected = id
    }

    private func move(_ id: UUID, to spot: CLLocationCoordinate2D) {
        guard let i = pins.firstIndex(where: { $0.id == id }) else { return }
        note = nil
        pins[i].coordinate = layout.clamped(spot)
    }

    private func setCount(_ n: Int) {
        if n > pins.count {
            pins = layout.adding(to: pins)
            select(pins.last?.id)
        } else if n < pins.count {
            remove(selected ?? pins.last?.id)
        }
    }

    private func remove(_ id: UUID?) {
        guard let id, pins.count > ZoneLayout.countRange.lowerBound else { return }
        select(nil)
        pins.removeAll { $0.id == id }
    }

    private func moveHere() async {
        guard let id = selected else { return }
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
        guard selected == id, let i = pins.firstIndex(where: { $0.id == id }) else { return }
        switch ZoneMove.check(fix, layout: layout) {
        case .move(let spot, let accuracy):
            withAnimation(.snappy) { pins[i].coordinate = spot }
            note = ("Moved. GPS good to \(Dist.text(accuracy)).", true)
        case .refuse(let why):
            note = (why, false)
        }
    }
}

/// Whether "Move here" can use a GPS reading. Pure, so it can be tested.
enum ZoneMove: Equatable {
    case move(CLLocationCoordinate2D, accuracy: Double)
    case refuse(String)

    /// The game ignores readings worse than this, so a zone shouldn't be placed with one.
    static let maxAccuracyM = 35.0

    static func check(_ fix: LocationSample?, layout: ZoneLayout) -> ZoneMove {
        guard let fix else { return .refuse("Couldn't get a GPS fix. Step into the open and try again.") }
        guard fix.accuracy <= maxAccuracyM else {
            return .refuse("GPS is only good to \(Dist.text(fix.accuracy)) here. Step into the open and try again.")
        }
        guard layout.contains(fix.coordinate) else {
            return .refuse("You're too close to the edge or outside the game area. Walk further in.")
        }
        return .move(fix.coordinate, accuracy: fix.accuracy)
    }

    static func == (a: ZoneMove, b: ZoneMove) -> Bool {
        switch (a, b) {
        case (.move(let x, let i), .move(let y, let j)): x.latitude == y.latitude && x.longitude == y.longitude && i == j
        case (.refuse(let x), .refuse(let y)): x == y
        default: false
        }
    }
}

/// The zones at a glance on the Rules tab, with the way into the map.
struct ZonesCard: View {
    let game: Game
    let zones: [ZonePin]
    let locked: Bool
    var edit: () -> Void

    var body: some View {
        let layout = ZoneLayout(game: game)
        let problem = zones.isEmpty ? nil : layout?.problem(zones)
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Zones")
            if let layout, !zones.isEmpty {
                Map(initialPosition: OrganizerModeMap.camera(game), interactionModes: []) {
                    MapCircle(center: layout.center, radius: layout.areaM)
                        .foregroundStyle(Theme.neon.opacity(0.06)).stroke(Theme.neon, lineWidth: 2)
                    ForEach(zones) { z in
                        let tint = problem?.zones.contains(z.id) == true ? Theme.crit : Color.white
                        MapCircle(center: z.coordinate, radius: layout.zoneM)
                            .foregroundStyle(tint.opacity(0.2)).stroke(tint, lineWidth: 2)
                    }
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                // Redraw when the area or the zones change.
                .id("\(layout)\(zones.map { "\($0.lat),\($0.lng)" })")
                .frame(height: 190)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                Text(zones.map(\.trimmedName).joined(separator: ", ")).font(.gn(.subheadline, .semibold))
            }
            if layout == nil {
                Text("Save the start point first. Then we spread the zones out for you to adjust.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.warn)
            } else if zones.isEmpty {
                Text(locked ? "No zones were placed." : "Not placed yet. The game can't start without them.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.warn)
            } else if let problem {
                Label(problem.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.gn(.footnote, .semibold)).foregroundStyle(Theme.warn)
            }
            if !locked {
                Button(action: edit) {
                    Label(zones.isEmpty ? "Place the zones" : "Edit zones", systemImage: "mappin.and.ellipse")
                }
                .buttonStyle(.secondary)
                .disabled(layout == nil)
                .opacity(layout == nil ? 0.5 : 1)
                Text("Walk every zone in daylight. Keep them off roads, water, stairs and doorways.")
                    .font(.gn(.caption)).foregroundStyle(Theme.muted)
            }
        }
        .panel()
    }
}
