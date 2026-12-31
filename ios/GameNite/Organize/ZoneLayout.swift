import CoreLocation
import Foundation

/// A spot on the map where a Hot Zone zone can open.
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

/// Where spots may go. The server checks the same rules again when they're saved and
/// when the game starts.
struct ZoneLayout: Equatable {
    var centerLat: Double
    var centerLng: Double
    var areaM: Double
    var zoneM: Double

    static let countRange = 5...10
    static let maxName = 16
    /// Their centers stay at least this many radii apart.
    static let spacing = 2.5
    /// Keeps rounding from pushing a spot at the edge over it.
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
    /// How far from the start point a spot's middle can be.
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

    /// An even ring around the start point, so no spot is closer to the start than another.
    /// When the area is too small for that many in one ring, the rest go in a ring inside it.
    func spread(_ count: Int) -> [CLLocationCoordinate2D] {
        guard count > 0 else { return [] }
        let needed = ringFor(count)
        if needed <= reachM { return ring(count, meters: max(needed, min(areaM * 0.62, reachM))) }
        let inner = reachM - minGapM - 1
        for outside in stride(from: count - 1, to: 1, by: -1) where ringFor(outside) <= reachM {
            let inside = count - outside
            if inside == 1 { return ring(outside, meters: reachM) + [center] }
            guard ringFor(inside) <= inner else { break }
            return ring(outside, meters: reachM) + ring(inside, meters: inner)
        }
        // Doesn't fit at all. The map says so, and the organizer can take some away.
        return ring(count, meters: reachM)
    }

    /// The smallest ring that keeps this many spots far enough apart.
    private func ringFor(_ count: Int) -> Double {
        count > 1 ? (minGapM + 1) / (2 * sin(.pi / Double(count))) : 0
    }

    private func ring(_ count: Int, meters: Double) -> [CLLocationCoordinate2D] {
        (0..<count).map { point(meters: meters, bearing: Double($0) * 360 / Double(count)) }
    }

    /// What the map opens with: a fresh spread, or the saved spots. Games made before there
    /// were at least 5 get the missing ones added.
    func opening(saved: [ZonePin], count: Int) -> [ZonePin] {
        guard !saved.isEmpty else { return spreadPins(min(max(count, Self.countRange.lowerBound), Self.countRange.upperBound)) }
        var pins = saved
        while pins.count < Self.countRange.lowerBound { pins = adding(to: pins) }
        return pins
    }

    func spreadPins(_ count: Int) -> [ZonePin] {
        spread(count).enumerated().map { ZonePin(name: "Spot \($0.offset + 1)", lat: $0.element.latitude, lng: $0.element.longitude) }
    }

    /// Same spots and names, back in an even ring.
    func spreadAgain(_ pins: [ZonePin]) -> [ZonePin] {
        zip(pins, spread(pins.count)).map { pin, spot in
            var pin = pin
            pin.coordinate = spot
            return pin
        }
    }

    /// A new spot in the emptiest part of the area.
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
        let n = (1...20).first { !taken.contains("spot \($0)") } ?? pins.count + 1
        return pins + [ZonePin(name: "Spot \(n)", lat: best.latitude, lng: best.longitude)]
    }

    /// Pulls a place back to where the whole spot is inside the game area.
    func clamped(_ spot: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        guard Geo.distance(center, spot) > reachM else { return spot }
        return point(meters: reachM, bearing: Geo.bearing(center, spot))
    }

    func contains(_ spot: CLLocationCoordinate2D) -> Bool {
        Geo.distance(center, spot) + zoneM <= areaM
    }

    /// "northeast", for where something is from the start.
    static func direction(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> String {
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        return names[Int((Geo.bearing(from, to) / 45).rounded()) % 8]
    }

    // MARK: Checking

    struct Problem: Equatable {
        let text: String
        let zones: Set<UUID>
    }

    /// The first thing that keeps these spots from being saved.
    func problem(_ pins: [ZonePin]) -> Problem? {
        if !Self.countRange.contains(pins.count) {
            return Problem(text: "A game needs 5 to 10 spots.", zones: [])
        }
        for p in pins {
            if p.trimmedName.isEmpty { return Problem(text: "Give every spot a name.", zones: [p.id]) }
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
                    return Problem(text: "Two spots are called \(a.trimmedName).", zones: [a.id, b.id])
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
