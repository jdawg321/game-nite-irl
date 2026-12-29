import SwiftUI

extension Walkthrough {
    /// How Curfew works, from the organizer's settings.
    static func curfew(_ c: GameConfig) -> Walkthrough {
        let one = c.hunters == 1
        let run = Beat(title: one ? "One hunter, everyone else runs" : "\(c.hunters) hunters, everyone else runs",
                       text: c.headStart ? "Hunters wait at the start for \(count(c.headStartMin)). Use it to get away."
                           : "There's no head start, so get moving right away.")
        let light = Beat(title: "Stay in the light",
                         text: "The circle on your map gets smaller. Spend a minute outside it and hunters see you live.")
        let hints = Beat(title: "Hunters get hints",
                         text: "Every \(minutes(c.hintEveryMin)), they see a circle with a runner somewhere inside. It never says who.")
        let unseen = CurfewWords.span(Double(c.durationMin * 60) * CurfewRules.unseenShare)
        let spots = c.lanternSpots == 1 ? "Only 1 person fits." : "Only \(c.lanternSpots) people fit."
        let lantern = Beat(title: "Reach a lantern",
                           text: "Stand by it for \(CurfewRules.lanternDwellS) seconds and there are no hints about you for \(unseen). \(spots)")
        let tagged = Beat(title: "Tagged? Now you hunt",
                          text: "Light touch only. Tap \"I was tagged\", say who got you, and help catch the rest.")
        let end = Beat(title: "Stay free for \(count(c.durationMin))",
                       text: "Everyone still free at the end wins. Watch for cars, and tap the shield if you need help.")
        return Walkthrough(gameName: GameMode.curfew.name, beats: [run, light, hints, lantern, tagged, end])
    }
}

/// A short round of Curfew: white runners, blue hunters, and a light that closes in.
/// `t` is seconds since the first step began. Positions are fractions of the light's size,
/// measured from the middle of the picture.
struct CurfewWalkthroughScene: View {
    let t: Double
    let config: GameConfig

    typealias Key = SardinesScene.Key
    /// Gets a hint, then the lantern.
    static let maya: [Key] = [(0.6, 0.02, 0.10), (4.6, 0.50, -0.10), (12, 0.30, -0.16), (17.4, 0.34, -0.12), (20.4, 0.05, -0.36),
                              (24, 0.05, -0.36), (30, -0.22, -0.18), (34, -0.16, -0.10)]
    /// Steps outside the light, then comes back.
    static let leo: [Key] = [(0.6, -0.08, 0.12), (4.6, -0.55, -0.42), (6.5, -0.55, -0.42), (9.4, -0.72, -0.50), (11, -0.72, -0.50),
                             (12.8, -0.24, -0.24), (24, -0.26, 0.10), (30, 0.18, 0.05), (34, 0.24, 0.02)]
    /// Gets tagged.
    static let sam: [Key] = [(0.6, 0.06, 0.18), (4.6, 0.42, 0.52), (9.5, 0.26, 0.30), (24, 0.22, 0.28), (26.4, 0.10, 0.34),
                             (29.6, 0.10, 0.34), (33.5, 0.30, 0.30)]
    static let hunterA: [Key] = [(6, -0.04, 0.02), (11.5, 0.02, 0.06), (13.6, 0.06, 0.04), (17, 0.36, 0.04), (24, 0.30, 0.10),
                                 (26.4, 0.17, 0.30), (29.6, 0.20, 0.27), (33.5, 0.04, 0.34)]
    static let hunterB: [Key] = [(6, 0.06, 0.02), (11.5, -0.20, 0.28), (13.8, -0.10, 0.16), (17, 0.14, 0.00), (23, -0.02, 0.12),
                                 (29, -0.28, 0.22), (33.5, -0.30, 0.16)]

    static func radius(at t: Double) -> Double { 1 - 0.38 * SardinesScene.ramp(t, 6.4, 11.4) }
    static let taggedAt = 26.4
    private static let bleed: CGFloat = 100

    var body: some View {
        Canvas { ctx, full in
            let size = CGSize(width: full.width - Self.bleed * 2, height: full.height - Self.bleed * 2)
            ctx.translateBy(x: Self.bleed, y: Self.bleed)
            let ramp = SardinesScene.ramp
            let unit = min(size.width * 0.47, size.height * 0.27)
            let mid = CGPoint(x: size.width / 2, y: size.height * 0.40)
            func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: mid.x + p.x * unit, y: mid.y + p.y * unit) }
            func at(_ k: [Key]) -> CGPoint { pt(SardinesScene.position(k, at: t)) }
            func circle(_ c: CGPoint, _ r: Double) -> Path {
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
            func dot(_ c: CGPoint, _ color: Color, _ r: Double) {
                ctx.fill(circle(c, r + 3), with: .color(Theme.bg))
                ctx.fill(circle(c, r), with: .color(color))
            }
            func label(_ s: String, _ c: CGPoint, _ color: Color = Theme.ink, _ opacity: Double = 1) {
                guard opacity > 0 else { return }
                ctx.opacity = opacity
                let word = ctx.resolve(Text(s).font(.picture(13)).foregroundStyle(color))
                let half = word.measure(in: size).width / 2 + 8
                ctx.draw(word, at: CGPoint(x: min(max(c.x, half), size.width - half), y: c.y))
                ctx.opacity = 1
            }

            // The light, with the dark around it
            let r = Self.radius(at: t) * unit
            let light = circle(mid, r)
            var dark = Path(CGRect(origin: .zero, size: size).insetBy(dx: -400, dy: -400))
            dark.addPath(light)
            ctx.fill(dark, with: .color(Color(hex: 0x0B0D10, opacity: 0.55)), style: FillStyle(eoFill: true))
            ctx.stroke(light, with: .color(Theme.neon), lineWidth: 3)
            let dashes = ramp(t, 5.6, 6.4) * (1 - ramp(t, 11, 11.4))
            ctx.stroke(circle(mid, 0.62 * unit), with: .color(.white.opacity(0.9 * dashes)), style: StrokeStyle(lineWidth: 2, dash: [7, 7]))

            // A hint: near a runner, not on them
            let hint = ramp(t, 12.8, 13.4) * (1 - ramp(t, 17.2, 17.8))
            if hint > 0 {
                let c = pt(CGPoint(x: 0.24, y: -0.24))
                ctx.fill(circle(c, 0.24 * unit), with: .color(Theme.warn.opacity(0.3 * hint)))
                ctx.stroke(circle(c, 0.24 * unit), with: .color(Theme.warn.opacity(hint)), style: StrokeStyle(lineWidth: 2.5, dash: [5, 5]))
                label("Seen here", CGPoint(x: c.x - 4, y: c.y - 6), Theme.warn, hint)
            }

            // The lantern
            let lamp = pt(CGPoint(x: 0.05, y: -0.36))
            let lit = ramp(t, 18, 18.6) * (1 - ramp(t, 23.8, 24.4))
            if lit > 0 {
                ctx.fill(circle(lamp, 30), with: .color(Theme.warn.opacity(0.28 * lit)))
                ctx.opacity = lit
                dot(lamp, Theme.warn, 6)
                ctx.opacity = 1
                let fill = ramp(t, 20.4, 22.2)
                if fill > 0 {
                    var ring = Path()
                    ring.addArc(center: lamp, radius: 30, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fill), clockwise: false)
                    ctx.stroke(ring, with: .color(Theme.warn.opacity(lit)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
                label("Lantern", CGPoint(x: lamp.x, y: lamp.y + 44), Theme.warn, lit * (1 - ramp(t, 22.2, 22.4)))
            }

            // Hunters
            for k in [Self.hunterB, Self.hunterA] { dot(at(k), Theme.neon, 9) }
            let atStart = at(Self.hunterA)
            label(config.hunters == 1 ? "Hunter" : "Hunters", CGPoint(x: mid.x + 2, y: atStart.y - 22), Theme.neon,
                  ramp(t, 1.4, 2) * (1 - ramp(t, 5.4, 6)))

            // Runners
            let l = at(Self.leo), out = hypot(l.x - mid.x, l.y - mid.y) > r + 2
            dot(l, out ? Theme.outside : .white, 9)
            if out { label("Outside", CGPoint(x: l.x, y: l.y - 22), Theme.outside) }

            let s = at(Self.sam), caught = t >= Self.taggedAt
            dot(s, caught ? Theme.neon : .white, 9)
            label("Tagged", CGPoint(x: s.x - 6, y: s.y + 24), Theme.ink, ramp(t, Self.taggedAt, 26.8) * (1 - ramp(t, 29.6, 30)))
            if caught, t < Self.taggedAt + 0.8 {
                let u = ramp(t, Self.taggedAt, Self.taggedAt + 0.8)
                ctx.stroke(circle(s, 10 + 22 * u), with: .color(Theme.neon.opacity(1 - u)), lineWidth: 3)
            }

            let m = at(Self.maya)
            dot(m, .white, 9)
            let unseen = ramp(t, 22.2, 22.6) * (1 - ramp(t, 29.6, 30))
            if unseen > 0 {
                ctx.stroke(circle(m, 16), with: .color(.white.opacity(unseen)), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                label("Unseen", CGPoint(x: m.x, y: m.y + 44), Theme.ink, unseen)
            }

            // Time's up
            let won = ramp(t, 33.4, 33.9)
            if won > 0 {
                for p in [m, l] { ctx.stroke(circle(p, 16), with: .color(Theme.ok.opacity(won)), lineWidth: 3) }
                label("They made it!", CGPoint(x: mid.x + 6, y: mid.y - 0.36 * unit), Theme.ok, won)
            }
        }
        // Drawn past the edges so the dark covers the whole screen, not just the safe area.
        .padding(-Self.bleed)
        .allowsHitTesting(false)
    }
}
