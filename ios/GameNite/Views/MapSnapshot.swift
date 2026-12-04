import MapKit
import SwiftUI
import UIKit

/// Renders and caches tilted, dark 3D map images of a game area for cards.
@MainActor
final class MapSnapshotCache {
    static let shared = MapSnapshotCache()
    private var images: [String: UIImage] = [:]
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    func image(lat: Double, lng: Double, size: CGSize, distance: Double = 900) async -> UIImage? {
        let key = String(format: "%.5f,%.5f,%.0fx%.0f,%.0f", lat, lng, size.width, size.height, distance)
        if let hit = images[key] { return hit }
        if let running = inFlight[key] { return await running.value }
        let task = Task<UIImage?, Never> {
            let options = MKMapSnapshotter.Options()
            let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)
            config.pointOfInterestFilter = .excludingAll
            options.preferredConfiguration = config
            options.camera = MKMapCamera(lookingAtCenter: .init(latitude: lat, longitude: lng),
                                         fromDistance: distance, pitch: 55, heading: 20)
            options.size = size
            options.traitCollection = UITraitCollection(traitsFrom: [
                UITraitCollection(userInterfaceStyle: .dark),
                UITraitCollection(displayScale: UIScreen.main.scale),
            ])
            return try? await MKMapSnapshotter(options: options).start().image
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result { images[key] = result }
        return result
    }
}

/// A game's area as a 3D map with the Game Nite neon tint. Falls back to the
/// moving neon gradient when the organizer hasn't set a start point yet.
struct GameMapArt: View {
    let game: Game
    var distance: Double = 900

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity)
                } else {
                    FlowGradient(colors: [Theme.surface2, Theme.neonSoft, Theme.surface2], duration: 10)
                    GridPattern().stroke(Theme.neon.opacity(0.18), lineWidth: 1)
                }
                MapTreatmentLayer()
            }
            .task(id: "\(game.id)-\(Int(geo.size.width))x\(Int(geo.size.height))") {
                guard let lat = game.startLat, let lng = game.startLng, geo.size.width > 0 else { return }
                let img = await MapSnapshotCache.shared.image(lat: lat, lng: lng, size: geo.size, distance: distance)
                withAnimation(.easeOut(duration: 0.35)) { image = img }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Faint street-grid lines for the placeholder art.
struct GridPattern: Shape {
    var spacing: CGFloat = 34

    func path(in rect: CGRect) -> Path {
        var p = Path()
        var x: CGFloat = 0
        while x <= rect.width { p.move(to: .init(x: x, y: 0)); p.addLine(to: .init(x: x, y: rect.height)); x += spacing }
        var y: CGFloat = 0
        while y <= rect.height { p.move(to: .init(x: 0, y: y)); p.addLine(to: .init(x: rect.width, y: y)); y += spacing * 0.8 }
        return p
    }
}
