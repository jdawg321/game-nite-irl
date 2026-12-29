import CoreLocation
import Foundation

/// A Hot Zone zone while it's being placed.
struct ZonePin: Identifiable, Equatable {
    var id = UUID()
    var name: String
    var lat: Double
    var lng: Double

    var coordinate: CLLocationCoordinate2D {
        get { .init(latitude: lat, longitude: lng) }
        set { lat = newValue.latitude; lng = newValue.longitude }
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Where zones may go. The server checks the same rules again when zones are saved and
/// when the game starts.
struct ZoneLayout: Equatable {
    var centerLat: Double
    var centerLng: Double
    var areaM: Double
    var zoneM: Double

    static let countRange = 3...7
    static let maxName = 16
    /// Zone centers stay at least this many radii apart.
    static let spacing = 2.5
    /// Keeps rounding from pushing a zone at the edge over it.
    private static let margin = 0.5

    init(center: CLLocationCoordinate2D, areaM: Double, zoneM: Double) {
        centerLat = center.latitude
        centerLng = center.longitude
        self.areaM = areaM
        self.zoneM = zoneM
    }

    /// nil until the game has a start point.
    init?(game: Game) {
        guard let lat = game.startLat, let lng = game.startLng else { return nil }
        self.init(center: .init(latitude: lat, longitude: lng), areaM: Double(game.boundaryM ?? 600),
                  zoneM: Double(game.config.zoneRadiusM))
    }

    var center: CLLocationCoordinate2D { .init(latitude: centerLat, longitude: centerLng) }
    var minGapM: Double { zoneM * Self.spacing }
    /// How far from the start point a zone's middle can be.
    var reachM: Double { max(0, areaM - zoneM - Self.margin) }

    /// The point `meters` from the center toward a compass bearing.
    func point(meters: Double, bearing: Double) -> CLLocationCoordinate2D {
        Self.move(center, meters: meters, bearing: bearing)
    }

    static func move(_ from: CLLocationCoordinate2D, meters: Double, bearing: Double) -> CLLocationCoordinate2D {
        let r = 6_371_000.0, b = bearing * .pi / 180
        let dLat = meters * cos(b) / r
        let dLng = meters * sin(b) / (r * cos(from.latitude * .pi / 180))
        return .init(latitude: from.latitude + dLat * 180 / .pi, longitude: from.longitude + dLng * 180 / .pi)
    }

    // MARK: Placing

    /// An even ring around the start point, so no zone is closer to the start than another.
    func spread(_ count: Int) -> [CLLocationCoordinate2D] {
        guard count > 0 else { return [] }
        var ring = areaM * 0.62
        if count > 1 {
            // Small areas: move the ring out until neighbors are far enough apart.
            ring = max(ring, (minGapM + 1) / (2 * sin(.pi / Double(count))))
        }
        ring = min(ring, reachM)
        return (0..<count).map { point(meters: ring, bearing: Double($0) * 360 / Double(count)) }
    }

    func spreadPins(_ count: Int) -> [ZonePin] {
        spread(count).enumerated().map { ZonePin(name: "Zone \($0.offset + 1)", lat: $0.element.latitude, lng: $0.element.longitude) }
    }

    /// Same zones and names, back in an even ring.
    func spreadAgain(_ pins: [ZonePin]) -> [ZonePin] {
        zip(pins, spread(pins.count)).map { pin, spot in
            var pin = pin
            pin.coordinate = spot
            return pin
        }
    }

    /// A new zone in the emptiest part of the area.
    func adding(to pins: [ZonePin]) -> [ZonePin] {
        var best = center, bestGap = -1.0
        for step in 1...6 {
            let meters = reachM * Double(step) / 6
            for bearing in stride(from: 0.0, to: 360, by: 15) {
                let spot = point(meters: meters, bearing: bearing)
                // Staying off the start point counts too: that's where everyone stands.
                let gap = ([center] + pins.map(\.coordinate)).map { Geo.distance($0, spot) }.min() ?? 0
                if gap > bestGap + 0.01 { best = spot; bestGap = gap }
            }
        }
        let taken = Set(pins.map { $0.trimmedName.lowercased() })
        let n = (1...20).first { !taken.contains("zone \($0)") } ?? pins.count + 1
        return pins + [ZonePin(name: "Zone \(n)", lat: best.latitude, lng: best.longitude)]
    }

    /// Pulls a spot back to where the whole zone is inside the game area.
    func clamped(_ spot: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        guard Geo.distance(center, spot) > reachM else { return spot }
        return point(meters: reachM, bearing: Geo.bearing(center, spot))
    }

    func contains(_ spot: CLLocationCoordinate2D) -> Bool {
        Geo.distance(center, spot) + zoneM <= areaM
    }

    // MARK: Checking

    struct Problem: Equatable {
        let text: String
        let zones: Set<UUID>
    }

    /// The first thing that keeps these zones from being saved.
    func problem(_ pins: [ZonePin]) -> Problem? {
        if !Self.countRange.contains(pins.count) {
            return Problem(text: "A game needs 3 to 7 zones.", zones: [])
        }
        for p in pins {
            if p.trimmedName.isEmpty { return Problem(text: "Give every zone a name.", zones: [p.id]) }
            if p.trimmedName.count > Self.maxName {
                return Problem(text: "\(p.trimmedName) is too long. Use up to \(Self.maxName) letters.", zones: [p.id])
            }
            if !contains(p.coordinate) {
                return Problem(text: "\(p.trimmedName) reaches outside the game area.", zones: [p.id])
            }
        }
        for (i, a) in pins.enumerated() {
            for b in pins[(i + 1)...] {
                if a.trimmedName.lowercased() == b.trimmedName.lowercased() {
                    return Problem(text: "Two zones are called \(a.trimmedName).", zones: [a.id, b.id])
                }
                if Geo.distance(a.coordinate, b.coordinate) < minGapM {
                    return Problem(text: "\(a.trimmedName) and \(b.trimmedName) are too close. Keep their centers \(Dist.text(minGapM)) apart.",
                                   zones: [a.id, b.id])
                }
            }
        }
        return nil
    }
}
