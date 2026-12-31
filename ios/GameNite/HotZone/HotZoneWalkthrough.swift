import SwiftUI

extension Walkthrough {
    /// How Hot Zone works, from the organizer's settings.
    static func hotZone(_ c: GameConfig) -> Walkthrough {
        let spread = c.headStart ? " You get \(count(c.headStartMin)) to spread out first." : ""
        let live = HotZoneStatus.Words.number(c.zonesLive).lowercased()
        return Walkthrough(gameName: GameMode.hotZone.name, beats: [
            Beat(title: "Two teams, \(live) live zones",
                 text: "Be the only team inside a zone for \(c.takeS) seconds, and it's yours.\(spread)"),
            Beat(title: "Hold zones to score",
                 text: "Every zone you hold scores a point every 5 seconds, even after you leave. The other team can take it back."),
            Beat(title: "Both teams inside? Tap!",
                 text: "Tap the big button as fast as you can. Fill the bar for your team and the zone is yours."),
            Beat(title: "Zones keep moving",
                 text: "Each one stays open for \(count(c.zoneOpenMin)), then a new one opens. The team that's behind votes on where."),
            Beat(title: "Most points wins",
                 text: "You have \(count(c.durationMin)). Stay in the game area, and tap the shield if you need help."),
        ])
    }
}

/// The moving picture behind the steps: one short round, 6 s a step. Blue takes a zone, Gold takes
/// another and gets ahead, they tap it out, the zone moves where Blue called it, and Blue wins.
/// `t` is seconds since the first step began.
struct HotZoneWalkthroughScene: View {
    let t: Double
    let config: GameConfig

    struct Spot {
        let x: Double, y: Double
        /// When it's live, and who owns it from when.
        var open: ClosedRange<Double>?
        var owners: [(t: Double, team: HotZoneTeam)] = []
    }

    static let moveAt = 21.0
    /// The zone they fight over, the one Gold holds, the one Blue calls, a third live one, then the rest.
    static let spots: [Spot] = [
        Spot(x: 0.27, y: 0.31, open: 0...moveAt, owners: [(4.6, .blue)]),
        Spot(x: 0.73, y: 0.52, open: 0...99, owners: [(7.6, .gold)]),
        Spot(x: 0.74, y: 0.27, open: moveAt...99, owners: [(24.4, .blue)]),
        Spot(x: 0.27, y: 0.55, open: 0...99, owners: [(8.6, .gold)]),
        Spot(x: 0.50, y: 0.42),
        Spot(x: 0.50, y: 0.23),
        Spot(x: 0.50, y: 0.60),
        Spot(x: 0.12, y: 0.43),
        Spot(x: 0.88, y: 0.40),
        Spot(x: 0.12, y: 0.22),
    ]

    static let blue: [[SardinesScene.Key]] = [
        [(0.4, 0.06, 0.40), (3, 0.22, 0.32), (21.3, 0.22, 0.32), (23.6, 0.70, 0.265)],
        [(0.6, 0.08, 0.44), (3.2, 0.28, 0.335), (21.5, 0.28, 0.335), (23.8, 0.77, 0.285)],
        [(0.2, 0.10, 0.36), (3, 0.25, 0.285), (20.4, 0.25, 0.285), (22.8, 0.74, 0.245)],
    ]
    static let gold: [[SardinesScene.Key]] = [
        [(0.5, 0.94, 0.42), (4.6, 0.71, 0.51), (9.6, 0.71, 0.51), (12.4, 0.33, 0.30), (18.4, 0.33, 0.30), (21.6, 0.55, 0.45)],
        [(0.8, 0.94, 0.47), (5, 0.76, 0.53), (9.9, 0.76, 0.53), (12.8, 0.32, 0.335), (18.4, 0.32, 0.335), (21.8, 0.60, 0.49)],
    ]

    static func isLive(_ i: Int, at t: Double, zonesLive: Int) -> Bool {
        guard let open = spots[i].open, i != 3 || zonesLive > 2 else { return false }
        return t >= open.lowerBound && t < open.upperBound
    }

    static func owner(_ spot: Spot, at t: Double) -> HotZoneTeam? { spot.owners.last { $0.t <= t }?.team }

    /// The battle's bar, from -100 (Gold) to 100 (Blue). nil when there's no battle.
    static func meter(at t: Double) -> Double? {
        guard t >= 12.8, t < 18.4 else { return nil }
        let r = SardinesScene.ramp
        return -45 * r(t, 12.9, 14.4) + 145 * r(t, 14.4, 17.4)
    }

    /// The score on the little board. Gold pulls ahead, then the new zone turns it around.
    static func score(at t: Double) -> HotZoneScore {
        let r = SardinesScene.ramp
        return HotZoneScore(blue: Int(14 * r(t, 6, 12) + 10 * r(t, 12, 21) + 44 * r(t, 24.4, 29)),
                            gold: Int(24 * r(t, 7.6, 12) + 20 * r(t, 12, 21) + 12 * r(t, 21, 29)))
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
            let shown = Self.spots.indices.prefix(min(max(config.zones, 5), Self.spots.count))
            for i in shown {
                let z = Self.spots[i], c = pt(z.x, z.y)
                guard Self.isLive(i, at: t, zonesLive: config.zonesLive) else {
                    ctx.stroke(circle(c, 24), with: .color(.white.opacity(0.4)), style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
                    continue
                }
                let r = 40.0, owner = Self.owner(z, at: t), tint = owner?.tint ?? .white
                // A new one grows into place.
                let pop = i == 2 ? 0.6 + 0.4 * ramp(t, Self.moveAt, Self.moveAt + 0.35) : 1
                ctx.fill(circle(c, r * pop), with: .color(tint.opacity(owner == nil ? 0.16 : 0.34)))
                ctx.stroke(circle(c, r * pop), with: .color(tint), lineWidth: 3)
                // The ring fills while Blue is alone inside.
                for (k, from, to) in [(0, 3.2, 4.6), (2, 23.4, 24.4)] where k == i && owner == nil {
                    let done = ramp(t, from, to)
                    if done > 0 {
                        var arc = Path()
                        arc.addArc(center: c, radius: r + 7, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * done), clockwise: false)
                        ctx.stroke(arc, with: .color(Theme.neon), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    }
                }
                // Points float up from every held zone.
                if owner != nil, t >= 6, t < 29, !(i == 0 && t > 12.8) {
                    let u = (t + Double(i) * 0.37).truncatingRemainder(dividingBy: 1.6) / 1.6
                    ctx.opacity = 1 - u
                    label("+1", CGPoint(x: c.x + r + 6, y: c.y - r * 0.5 - 22 * u), tint, 14)
                    ctx.opacity = 1
                }
            }
            // The fight: rings under tapping fingers, and the bar.
            let a = pt(Self.spots[0].x, Self.spots[0].y)
            if let meter = Self.meter(at: t) {
                for (n, k) in (Self.blue + Self.gold).enumerated() {
                    let u = (t * 3 + Double(n) * 0.31).truncatingRemainder(dividingBy: 1)
                    let p = SardinesScene.position(k, at: t)
                    ctx.stroke(circle(pt(p.x, p.y), 10 + 9 * u), with: .color((n < 3 ? Theme.neon : Theme.warn).opacity(1 - u)), lineWidth: 2)
                }
                let w = 132.0, bar = CGRect(x: max(12, a.x - w / 2), y: a.y + 54, width: w, height: 16)
                let split = w * TapMeter.blueShare(meter)
                ctx.drawLayer { l in
                    l.clip(to: Path(roundedRect: bar, cornerRadius: 8))
                    l.fill(Path(bar), with: .color(Theme.warn))
                    l.fill(Path(CGRect(x: bar.minX, y: bar.minY, width: split, height: bar.height)), with: .color(Theme.neon))
                    l.fill(Path(CGRect(x: bar.minX + split - 1.5, y: bar.minY, width: 3, height: bar.height)), with: .color(.white))
                }
                label(meter >= 100 ? "Blue keeps it" : "Tap!", CGPoint(x: bar.midX, y: bar.maxY + 14), meter >= 100 ? Theme.neon : .white, 15)
            }
            // The clock runs out on the first zone while Blue votes for the next one.
            let next = pt(Self.spots[2].x, Self.spots[2].y)
            if t >= 18.4, t < Self.moveAt {
                label(PhaseHeader.clock(Self.moveAt - t), CGPoint(x: a.x, y: a.y + 56), Theme.neon, 16)
                let votes = min(3, max(0, Int((t - 18.6) / 0.6)))
                if votes > 0 {
                    ctx.stroke(circle(next, 30), with: .color(Theme.neon), lineWidth: 3)
                    label(votes == 1 ? "1 vote" : "\(votes) votes", CGPoint(x: next.x, y: next.y + 46), Theme.neon, 15)
                }
            }
            if t >= Self.moveAt, t < 24.4 { label("New zone", CGPoint(x: next.x, y: next.y + 56), .white, 15) }

            for k in Self.gold { person(ctx, pt, SardinesScene.position(k, at: t), .gold) }
            for k in Self.blue { person(ctx, pt, SardinesScene.position(k, at: t), .blue) }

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
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)), with: .color(Theme.bg))
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)), with: .color(team.tint))
    }
}
