import SwiftUI

extension Walkthrough {
    /// How Hot Zone works, from the organizer's settings.
    static func hotZone(_ c: GameConfig) -> Walkthrough {
        let spread = c.headStart ? " You get \(count(c.headStartMin)) to spread out first." : ""
        let hot = HotZoneStatus.Words.length(HotZoneStatus.hotSeconds(duration: Double(c.durationMin * 60)))
        return Walkthrough(gameName: GameMode.hotZone.name, beats: [
            Beat(title: "Two teams, \(c.zones) zones",
                 text: "Get more of your team inside a zone than the other team for \(c.takeS) seconds, and it's yours.\(spread)"),
            Beat(title: "Hold zones to score",
                 text: "Every zone you hold scores a point every 5 seconds, even after you leave. The other team can take it back."),
            Beat(title: "Falling behind? Call the hot zone",
                 text: "Your team votes on one zone. It scores \(HotZoneStatus.Words.score(c.multiplier)) for \(hot.contains(":") ? "the next " : "")\(hot), for whoever holds it."),
            Beat(title: "Most points wins",
                 text: "You have \(count(c.durationMin)). Stay in the game area, and tap the shield if you need help."),
        ])
    }
}

/// The moving picture behind the steps: one short round, 6 s a step. Blue takes the middle
/// zone, Gold spreads out and gets ahead, Blue calls the hot zone and wins.
/// `t` is seconds since the first step began.
struct HotZoneWalkthroughScene: View {
    let t: Double
    let config: GameConfig

    struct Zone {
        let x: Double, y: Double
        /// Who owns it from when.
        let owners: [(t: Double, team: HotZoneTeam)]
    }

    /// The middle one first, since it's the one that turns hot.
    static let zones: [Zone] = [
        Zone(x: 0.50, y: 0.41, owners: [(4.4, .blue)]),
        Zone(x: 0.77, y: 0.27, owners: [(7.6, .gold)]),
        Zone(x: 0.23, y: 0.55, owners: [(8.4, .gold)]),
        Zone(x: 0.23, y: 0.28, owners: [(7.2, .blue)]),
        Zone(x: 0.77, y: 0.55, owners: [(9.2, .gold)]),
        Zone(x: 0.50, y: 0.24, owners: [(9.6, .gold)]),
        Zone(x: 0.50, y: 0.58, owners: [(10.2, .gold)]),
    ]

    static let blue: [[SardinesScene.Key]] = [
        [(0.4, 0.12, 0.42), (3, 0.46, 0.39), (12, 0.46, 0.39)],
        [(0.6, 0.10, 0.46), (3.2, 0.53, 0.445), (12, 0.53, 0.445)],
        [(0.2, 0.14, 0.38), (3, 0.47, 0.44), (4.8, 0.47, 0.44), (6.8, 0.23, 0.29), (13.6, 0.23, 0.29), (16.4, 0.51, 0.375)],
    ]
    static let gold: [[SardinesScene.Key]] = [
        [(0.5, 0.90, 0.40), (3.4, 0.63, 0.37), (4.8, 0.63, 0.37), (7, 0.77, 0.27)],
        [(0.8, 0.90, 0.45), (3.8, 0.64, 0.46), (4.8, 0.64, 0.46), (8, 0.25, 0.55), (14, 0.25, 0.55), (16.8, 0.38, 0.47)],
    ]

    static func owner(_ zone: Zone, at t: Double) -> HotZoneTeam? { zone.owners.last { $0.t <= t }?.team }

    /// The score on the little board. Gold pulls ahead, then the hot zone turns it around.
    static func score(at t: Double) -> HotZoneScore {
        let r = SardinesScene.ramp
        return HotZoneScore(blue: Int(24 * r(t, 6, 12) + 8 * r(t, 12, 15) + 66 * r(t, 15, 22)),
                            gold: Int(36 * r(t, 6.5, 12) + 10 * r(t, 12, 15) + 32 * r(t, 15, 22)))
    }

    var body: some View {
        Canvas { ctx, size in
            let ramp = SardinesScene.ramp
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * size.width, y: y * size.height) }
            func circle(_ c: CGPoint, _ r: Double) -> Path {
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
            func label(_ s: String, _ c: CGPoint, _ color: Color = .white, _ size: CGFloat = 13) {
                ctx.draw(Text(s).font(Font(GNType.uiFont(.display, size: size, weight: .heavy))).foregroundStyle(color), at: c)
            }
            let shown = Self.zones.prefix(min(max(config.zones, 3), Self.zones.count))
            for (i, z) in shown.enumerated() {
                let c = pt(z.x, z.y), r = i == 0 ? 42.0 : 34.0
                let owner = Self.owner(z, at: t), tint = owner?.tint ?? .white
                ctx.fill(circle(c, r), with: .color(tint.opacity(owner == nil ? 0.12 : 0.32)))
                ctx.stroke(circle(c, r), with: .color(tint), lineWidth: 3)
                // The ring fills while Blue has more people in the middle
                if i == 0, owner == nil {
                    let done = ramp(t, 3, 4.4)
                    if done > 0 {
                        var arc = Path()
                        arc.addArc(center: c, radius: r + 7, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * done), clockwise: false)
                        ctx.stroke(arc, with: .color(Theme.neon), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    }
                }
                // Points float up from every held zone
                if owner != nil, t >= 6, t < 22 {
                    let u = (t + Double(i) * 0.37).truncatingRemainder(dividingBy: 1.6) / 1.6
                    let hot = i == 0 && t >= 14.6
                    ctx.opacity = 1 - u
                    label(hot ? "+\(config.multiplier)" : "+1", CGPoint(x: c.x + r + 4, y: c.y - r * 0.5 - 22 * u), tint, hot ? 18 : 14)
                    ctx.opacity = 1
                }
            }
            for k in Self.gold { person(ctx, pt, SardinesScene.position(k, at: t), .gold) }
            for k in Self.blue { person(ctx, pt, SardinesScene.position(k, at: t), .blue) }

            // Votes land on the middle zone, then it turns hot
            let c = pt(Self.zones[0].x, Self.zones[0].y)
            let votes = min(3, max(0, Int((t - 12.4) / 0.6)))
            if votes > 0, t < 14.6 { label(votes == 1 ? "1 vote" : "\(votes) votes", CGPoint(x: c.x, y: c.y + 62), Theme.neon, 15) }
            let hot = ramp(t, 14.6, 15)
            if hot > 0 {
                ctx.opacity = hot
                ctx.stroke(circle(c, 58), with: .color(.white), style: StrokeStyle(lineWidth: 3, dash: [6, 6]))
                label("Hot zone x\(config.multiplier)", CGPoint(x: c.x, y: c.y + 74), .white, 15)
                ctx.opacity = 1
            }
            // The score
            let board = ramp(t, 6, 6.6)
            if board > 0 {
                let s = Self.score(at: t), y = size.height * 0.165, x = size.width * 0.08, w = size.width * 0.84
                ctx.opacity = board
                let split = (w - 4) * s.blueShare
                ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: split, height: 10), cornerRadius: 5), with: .color(Theme.neon))
                ctx.fill(Path(roundedRect: CGRect(x: x + split + 4, y: y, width: w - 4 - split, height: 10), cornerRadius: 5), with: .color(Theme.warn))
                label("Blue \(s.blue)", CGPoint(x: x + 36, y: y - 14), Theme.neon, 16)
                label("Gold \(s.gold)", CGPoint(x: x + w - 36, y: y - 14), Theme.warn, 16)
                ctx.opacity = 1
            }
        }
        .allowsHitTesting(false)
    }

    private func person(_ ctx: GraphicsContext, _ pt: (Double, Double) -> CGPoint, _ at: CGPoint, _ team: HotZoneTeam) {
        let c = pt(at.x, at.y)
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24)), with: .color(Theme.bg))
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)), with: .color(team.tint))
    }
}
