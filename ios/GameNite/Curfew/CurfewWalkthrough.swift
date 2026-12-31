import SwiftUI

/// The steps of the Curfew walkthrough. Each game only gets the ones its settings turn on, and
/// the words and the picture both follow this list.
enum CurfewStep: Equatable {
    case run, area, hints, lantern, tagged, breakout, end

    static func steps(_ c: GameConfig) -> [CurfewStep] {
        let on = CurfewSetup(c)
        return [.run, .area] + (on.hints ? [.hints] : []) + (on.lanterns ? [.lantern] : [])
            + [.tagged] + (on.jail ? [.breakout] : []) + [.end]
    }
}

extension Walkthrough {
    /// How Curfew works, from the organizer's settings.
    static func curfew(_ c: GameConfig) -> Walkthrough {
        Walkthrough(gameName: GameMode.curfew.name, beats: CurfewStep.steps(c).map { curfewBeat($0, c, CurfewSetup(c)) })
    }

    private static func curfewBeat(_ step: CurfewStep, _ c: GameConfig, _ on: CurfewSetup) -> Beat {
        switch step {
        case .run:
            return Beat(title: c.hunters == 1 ? "One hunter, everyone else runs" : "\(c.hunters) hunters, everyone else runs",
                        text: c.headStart ? "Hunters wait at the start for \(count(c.headStartMin)). Use it to get away."
                            : "There's no head start, so get moving right away.")
        case .area:
            return on.shrinks
                ? Beat(title: "Stay in the light", text: "The circle on your map gets smaller. Spend a minute outside it and hunters see you live.")
                : Beat(title: "Stay in the game area", text: "It's the circle on your map. Spend a minute outside it and hunters see you live.")
        case .hints:
            return Beat(title: "Hunters get hints",
                        text: "Every \(minutes(c.hintEveryMin)), they see a circle with a runner somewhere inside. It never says who.")
        case .lantern:
            let unseen = CurfewWords.span(Double(c.durationMin * 60) * CurfewRules.unseenShare)
            let spots = c.lanternSpots == 1 ? "Only 1 person fits." : "Only \(c.lanternSpots) people fit."
            return Beat(title: "Reach a lantern",
                        text: "Stand by it for \(CurfewRules.lanternDwellS) seconds and there are no hints about you for \(unseen). \(spots)")
        case .tagged:
            return on.jail
                ? Beat(title: "Tagged? Go to jail", text: "Light touch only. Tap \"I was tagged\", say who got you, and walk to the jail on your map.")
                : Beat(title: "Tagged? Now you hunt", text: "Light touch only. Tap \"I was tagged\", say who got you, and help catch the rest.")
        case .breakout:
            return Beat(title: "Break people out",
                        text: "Stay in the jail circle for \(CurfewWords.span(CurfewRules.rescueS)) to free one person. They can't be tagged for the next \(CurfewWords.span(CurfewRules.safeS)).")
        case .end:
            return Beat(title: on.jail ? "Be free when time runs out" : "Stay free for \(count(c.durationMin))",
                        text: (on.jail ? "You play for \(count(c.durationMin)). " : "") + "Everyone still free at the end wins. Watch for cars, and tap the shield if you need help.")
        }
    }
}

/// A short round of Curfew: white runners, blue hunters, and a light that closes in.
/// `t` is seconds since the first step began. Positions are fractions of the light's size,
/// measured from the middle of the picture.
///
/// The paths below are one round with every step in it. A game that skips a step skips that
/// stretch of the round, and the dots glide across the gap.
struct CurfewWalkthroughScene: View {
    let t: Double
    let config: GameConfig

    typealias Key = SardinesScene.Key
    enum Who: CaseIterable { case maya, leo, sam, hunterA, hunterB }

    /// Where each step sits in the full round. Tags, rescues and the end play out differently
    /// with a jail, so those have their own paths.
    static func start(of step: CurfewStep, jail: Bool) -> Double {
        switch step {
        case .run: 0
        case .area: 6
        case .hints: 12
        case .lantern: 18
        case .tagged: 24
        case .breakout: 30
        case .end: jail ? 36 : 30
        }
    }

    static func path(_ who: Who, _ step: CurfewStep, jail: Bool, shrinks: Bool) -> [Key] {
        let late = jail && (step == .tagged || step == .breakout || step == .end)
        return switch who {
        case .maya: late ? mayaJail : maya
        case .leo: late ? leoJail : step == .area && !shrinks ? leoWide : leo
        case .sam: late ? samJail : sam
        case .hunterA: late ? hunterAJail : hunterA
        case .hunterB: late ? hunterBJail : hunterB
        }
    }

    /// Where someone is `t` seconds into a walkthrough made of `steps`.
    static func position(_ who: Who, at t: Double, steps: [CurfewStep], jail: Bool, shrinks: Bool) -> CGPoint {
        let i = min(max(Int(t / Walkthrough.beatSeconds), 0), steps.count - 1)
        let u = t - Double(i) * Walkthrough.beatSeconds
        func at(_ k: Int, _ u: Double) -> CGPoint {
            SardinesScene.position(path(who, steps[k], jail: jail, shrinks: shrinks), at: start(of: steps[k], jail: jail) + u)
        }
        let p = at(i, u)
        guard i > 0, u < 1.4 else { return p }
        let from = at(i - 1, Walkthrough.beatSeconds), to = at(i, 0)
        // Already lined up when nothing was skipped.
        let e = SardinesScene.ramp(u, 0, 1.4), left = 1 - e * e * (3 - 2 * e)
        return CGPoint(x: p.x + (from.x - to.x) * left, y: p.y + (from.y - to.y) * left)
    }

    // With a jail: Sam is tagged and walks to the middle, Maya comes for them, and both get away.
    static let mayaJail: [Key] = [(24, 0.05, -0.36), (29, -0.22, -0.30), (30.4, -0.22, -0.30), (32, -0.05, -0.05), (34.6, -0.05, -0.05),
                                  (38.5, -0.36, -0.22), (42, -0.34, -0.14)]
    static let leoJail: [Key] = [(24, -0.26, 0.10), (30, -0.38, 0.14), (36, -0.34, 0.24), (39.4, -0.16, 0.38)]
    static let samJail: [Key] = [(24, 0.22, 0.28), (26.4, 0.10, 0.34), (27, 0.10, 0.34), (29.4, 0.05, 0.03), (34.4, 0.05, 0.03),
                                 (36, 0.12, -0.20), (39.4, 0.20, -0.40)]
    static let hunterAJail: [Key] = [(24, 0.30, 0.10), (26.4, 0.17, 0.30), (28, 0.20, 0.30), (31, 0.46, 0.16), (34.4, 0.44, 0.08),
                                     (36.2, 0.30, -0.04), (39.4, 0.36, -0.22)]
    static let hunterBJail: [Key] = [(24, -0.02, 0.12), (27, -0.12, 0.36), (31, 0.08, 0.46), (35, -0.02, 0.42), (39.4, 0.18, 0.28)]
    /// The game area stays full size, so stepping outside it takes a longer walk.
    static let leoWide: [Key] = [(6, -0.55, -0.42), (6.5, -0.55, -0.42), (9.0, -0.88, -0.66), (11, -0.88, -0.66), (12, -0.62, -0.46)]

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

    /// The light closes during the second step, which every game has.
    static func radius(at t: Double, shrinks: Bool = true) -> Double { shrinks ? 1 - 0.38 * SardinesScene.ramp(t, 6.4, 11.4) : 1 }
    static let taggedAt = 26.4
    /// When the rescue is done.
    static let freedAt = 34.4
    private static let bleed: CGFloat = 100

    var body: some View {
        Canvas { ctx, full in
            let size = CGSize(width: full.width - Self.bleed * 2, height: full.height - Self.bleed * 2)
            ctx.translateBy(x: Self.bleed, y: Self.bleed)
            let ramp = SardinesScene.ramp
            let on = CurfewSetup(config), steps = CurfewStep.steps(config)
            let i = min(max(Int(t / Walkthrough.beatSeconds), 0), steps.count - 1), step = steps[i]
            // The same moment in the full round.
            let c = Self.start(of: step, jail: on.jail) + t - Double(i) * Walkthrough.beatSeconds
            let unit = min(size.width * 0.47, size.height * 0.27)
            let mid = CGPoint(x: size.width / 2, y: size.height * 0.40)
            func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: mid.x + p.x * unit, y: mid.y + p.y * unit) }
            func at(_ who: Who) -> CGPoint { pt(Self.position(who, at: t, steps: steps, jail: on.jail, shrinks: on.shrinks)) }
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
            let r = Self.radius(at: t, shrinks: on.shrinks) * unit
            let light = circle(mid, r)
            var dark = Path(CGRect(origin: .zero, size: size).insetBy(dx: -400, dy: -400))
            dark.addPath(light)
            ctx.fill(dark, with: .color(Color(hex: 0x0B0D10, opacity: 0.55)), style: FillStyle(eoFill: true))
            ctx.stroke(light, with: .color(Theme.neon), lineWidth: 3)
            let dashes = on.shrinks ? ramp(t, 5.6, 6.4) * (1 - ramp(t, 11, 11.4)) : 0
            ctx.stroke(circle(mid, 0.62 * unit), with: .color(.white.opacity(0.9 * dashes)), style: StrokeStyle(lineWidth: 2, dash: [7, 7]))

            // A hint: near a runner, not on them
            let hint = step == .hints ? ramp(c, 12.8, 13.4) * (1 - ramp(c, 17.2, 17.8)) : 0
            if hint > 0 {
                let c = pt(CGPoint(x: 0.24, y: -0.24))
                ctx.fill(circle(c, 0.24 * unit), with: .color(Theme.warn.opacity(0.3 * hint)))
                ctx.stroke(circle(c, 0.24 * unit), with: .color(Theme.warn.opacity(hint)), style: StrokeStyle(lineWidth: 2.5, dash: [5, 5]))
                label("Seen here", CGPoint(x: c.x - 4, y: c.y - 6), Theme.warn, hint)
            }

            // The lantern
            let lamp = pt(CGPoint(x: 0.05, y: -0.36))
            let lit = step == .lantern ? ramp(c, 18, 18.6) * (1 - ramp(c, 23.5, 24)) : 0
            if lit > 0 {
                ctx.fill(circle(lamp, 30), with: .color(Theme.warn.opacity(0.28 * lit)))
                ctx.opacity = lit
                dot(lamp, Theme.warn, 6)
                ctx.opacity = 1
                let fill = ramp(c, 20.4, 22.2)
                if fill > 0 {
                    var ring = Path()
                    ring.addArc(center: lamp, radius: 30, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fill), clockwise: false)
                    ctx.stroke(ring, with: .color(Theme.warn.opacity(lit)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
                label("Lantern", CGPoint(x: lamp.x, y: lamp.y + 44), Theme.warn, lit * (1 - ramp(c, 22.2, 22.4)))
            }

            // The jail, and the rescue filling up around it
            let jail = on.jail && (step == .tagged || step == .breakout || step == .end) ? ramp(c, 24, 24.6) : 0
            if jail > 0 {
                ctx.fill(circle(mid, 28), with: .color(Theme.warn.opacity(0.25 * jail)))
                ctx.stroke(circle(mid, 28), with: .color(Theme.warn.opacity(jail)), lineWidth: 2.5)
                let fill = ramp(c, 32, Self.freedAt) * (1 - ramp(c, Self.freedAt + 0.8, Self.freedAt + 1.2))
                if fill > 0 {
                    var ring = Path()
                    ring.addArc(center: mid, radius: 28, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fill), clockwise: false)
                    ctx.stroke(ring, with: .color(Theme.neon), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                }
                label("Jail", CGPoint(x: mid.x, y: mid.y + 42), Theme.warn, jail)
            }

            // Hunters
            for k in [Who.hunterB, .hunterA] { dot(at(k), Theme.neon, 9) }
            let atStart = at(.hunterA)
            label(config.hunters == 1 ? "Hunter" : "Hunters", CGPoint(x: mid.x + 2, y: atStart.y - 22), Theme.neon,
                  ramp(t, 1.4, 2) * (1 - ramp(t, 5.4, 6)))

            // Runners
            let l = at(.leo), out = hypot(l.x - mid.x, l.y - mid.y) > r + 2
            dot(l, out ? Theme.outside : .white, 9)
            if out { label("Outside", CGPoint(x: l.x, y: l.y - 22), Theme.outside) }

            let s = at(.sam), caught = c >= Self.taggedAt, freed = on.jail && c >= Self.freedAt
            dot(s, !caught || freed ? .white : on.jail ? Theme.warn : Theme.neon, 9)
            let endOfTag = on.jail ? 28.4 : 29.6
            label("Tagged", CGPoint(x: s.x - 6, y: s.y + 24), Theme.ink, ramp(c, Self.taggedAt, 26.8) * (1 - ramp(c, endOfTag, endOfTag + 0.4)))
            for (from, color) in [(Self.taggedAt, Theme.neon)] + (on.jail ? [(Self.freedAt, Theme.ok)] : []) where c >= from && c < from + 0.8 {
                let u = ramp(c, from, from + 0.8)
                ctx.stroke(circle(s, 10 + 22 * u), with: .color(color.opacity(1 - u)), lineWidth: 3)
            }
            if freed { label("Free!", CGPoint(x: s.x + 34, y: s.y), Theme.ok, ramp(c, Self.freedAt, Self.freedAt + 0.2) * (1 - ramp(c, 36.4, 36.8))) }

            let m = at(.maya)
            dot(m, .white, 9)
            let unseen = on.lanterns && (step == .lantern || step == .tagged) ? ramp(c, 22.2, 22.6) * (1 - ramp(c, 29.6, 30)) : 0
            if unseen > 0 {
                ctx.stroke(circle(m, 16), with: .color(.white.opacity(unseen)), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                label("Unseen", CGPoint(x: m.x, y: m.y + 44), Theme.ink, unseen)
            }

            // Time's up
            let u = c - Self.start(of: .end, jail: on.jail)
            let won = step == .end ? ramp(u, 3.4, 3.9) : 0
            if won > 0 {
                for p in on.jail ? [m, l, s] : [m, l] { ctx.stroke(circle(p, 16), with: .color(Theme.ok.opacity(won)), lineWidth: 3) }
                label("They made it!", CGPoint(x: mid.x + 6, y: mid.y + (on.jail ? 0.52 : -0.36) * unit), Theme.ok, won)
            }
        }
        // Drawn past the edges so the dark covers the whole screen, not just the safe area.
        .padding(-Self.bleed)
        .allowsHitTesting(false)
    }
}
