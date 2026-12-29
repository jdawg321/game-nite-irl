import MapKit
import SwiftUI

/// Organizer map for placing a game's start point: tap anywhere or drag the
/// pin. The neon circle shows the game area; the slider sets its size.
struct StartPinPicker: View {
    @Binding var pin: CLLocationCoordinate2D?
    @Binding var radius: Int
    var area = AreaSize.sardines
    @Environment(AppState.self) private var app
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var locating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MapReader { proxy in
                Map(position: $camera, interactionModes: [.pan, .zoom]) {
                    if let pin {
                        MapCircle(center: pin, radius: CLLocationDistance(radius))
                            .foregroundStyle(Theme.neon.opacity(0.12))
                            .stroke(Theme.neon, lineWidth: 2)
                        Annotation("Start", coordinate: pin, anchor: .bottom) {
                            StartPinMarker()
                                .gesture(
                                    DragGesture(coordinateSpace: .named("pinmap"))
                                        .onChanged { value in
                                            if let c = proxy.convert(value.location, from: .named("pinmap")) { self.pin = c }
                                        }
                                )
                        }
                    }
                    UserAnnotation()
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                .coordinateSpace(name: "pinmap")
                .onTapGesture(coordinateSpace: .named("pinmap")) { location in
                    if let c = proxy.convert(location, from: .named("pinmap")) {
                        withAnimation(.snappy) { pin = c }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                }
            }
            .frame(height: 280)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .accessibilityLabel("Map for placing the start point. Tap to place the pin.")

            Text(pin == nil ? "Tap the map where the game starts." : "Drag the pin or tap anywhere to move it.")
                .font(.gn(.footnote)).foregroundStyle(Theme.muted)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(area.title).font(.gn(.subheadline, .semibold))
                    Spacer()
                    Text("\(area.text(radius)) from the start")
                        .font(.gn(.subheadline).monospacedDigit()).foregroundStyle(Theme.neon)
                }
                Slider(value: Binding(get: { Double(radius) }, set: { radius = Int(($0 / area.step).rounded() * area.step) }),
                       in: area.range)
                    .tint(Theme.neon)
                    .accessibilityLabel(area.title)
                    .accessibilityValue("\(area.text(radius)) from the start")
            }

            Button {
                Task {
                    locating = true
                    defer { locating = false }
                    if !app.location.canTrack { app.location.requestPermission(); return }
                    if let fix = await app.location.freshFix() {
                        withAnimation(.snappy) { pin = fix.coordinate }
                        center(on: fix.coordinate)
                    }
                }
            } label: {
                Label(locating ? "Finding you…" : "Use my location", systemImage: "location.fill")
            }
            .buttonStyle(.secondary)
            .disabled(locating)
        }
        .onAppear { if let pin { center(on: pin) } }
    }

    private func center(on c: CLLocationCoordinate2D) {
        camera = .camera(MapCamera(centerCoordinate: c, distance: Double(radius) * 5, heading: 0, pitch: 0))
    }
}

/// How the area slider works for a game. The new games are smaller, so they move in finer steps.
struct AreaSize {
    var title = "Game area"
    var range: ClosedRange<Double> = 100...3000
    var step: Double = 50
    var text: (Int) -> String = { Dist.text($0) }

    static let sardines = AreaSize()

    static func `for`(_ mode: GameMode) -> AreaSize {
        guard mode.usesModeState else { return sardines }
        return AreaSize(title: mode == .curfew ? "Full light" : "Game area", range: 100...800, step: 10,
                        text: { GameSetup.feet(Double($0)) })
    }
}

struct StartPinMarker: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "flag.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.ctaInk)
                .frame(width: 34, height: 34)
                .background(Theme.neon, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .shadow(color: Theme.neon.opacity(0.9), radius: 8)
            Rectangle().fill(.white).frame(width: 2, height: 12)
        }
        .contentShape(Rectangle().inset(by: -14))
        .accessibilityLabel("Start point. Drag to move.")
    }
}
