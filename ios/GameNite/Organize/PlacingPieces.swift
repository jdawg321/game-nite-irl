import CoreLocation
import SwiftUI

/// Whether "Move here" can use a GPS reading. Pure, so it can be tested.
enum MoveHere: Equatable {
    case move(CLLocationCoordinate2D, accuracy: Double)
    case refuse(String)

    /// The game ignores readings worse than this, so nothing should be placed with one.
    static let maxAccuracyM = 35.0

    static func check(_ fix: LocationSample?, layout: ZoneLayout) -> MoveHere {
        check(fix, fits: layout.contains, otherwise: "You're too close to the edge or outside the game area. Walk further in.")
    }

    static func check(_ fix: LocationSample?, layout: JailLayout) -> MoveHere {
        check(fix, fits: layout.contains, otherwise: "The light won't cover the jail here until the end. Walk closer to the start point.")
    }

    private static func check(_ fix: LocationSample?, fits: (CLLocationCoordinate2D) -> Bool, otherwise why: String) -> MoveHere {
        guard let fix else { return .refuse("Couldn't get a GPS fix. Step into the open and try again.") }
        guard fix.accuracy <= maxAccuracyM else {
            return .refuse("GPS is only good to \(Dist.text(fix.accuracy)) here. Step into the open and try again.")
        }
        return fits(fix.coordinate) ? .move(fix.coordinate, accuracy: fix.accuracy) : .refuse(why)
    }

    static func == (a: MoveHere, b: MoveHere) -> Bool {
        switch (a, b) {
        case (.move(let x, let i), .move(let y, let j)): x.latitude == y.latitude && x.longitude == y.longitude && i == j
        case (.refuse(let x), .refuse(let y)): x == y
        default: false
        }
    }
}

/// A round button over a full-screen map.
struct MapPill: View {
    let title: String
    var icon: String?
    var tint: Color
    let action: () -> Void

    var body: some View {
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
}

/// A reminder to check the place in person.
struct PlacingNote: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "road.lanes").font(.system(size: 18)).foregroundStyle(Theme.warn).accessibilityHidden(true)
            Text(text).font(.gn(.footnote)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.warn, lineWidth: 1))
    }
}
