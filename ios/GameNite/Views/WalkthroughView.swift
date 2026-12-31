import SwiftUI

/// Plays a short round of the game over the real game area while people wait.
/// Tap right or left to move, hold to pause. It never blocks the game: GameView
/// closes it the moment the organizer starts.
struct WalkthroughView: View {
    let game: Game
    let walkthrough: Walkthrough
    let hereCount: Int
    let joinedCount: Int
    let finish: (RulesState) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Seconds already played when the clock last (re)started.
    @State private var base: Double = 0
    @State private var startedAt = Date.now
    @State private var pressedAt: Date?

    /// With Reduce Motion or VoiceOver each step waits for you.
    private var manual: Bool { reduceMotion || voiceOver }
    private var beatS: Double { Walkthrough.beatSeconds }

    private func time(_ now: Date) -> Double {
        if manual || pressedAt != nil { return base }
        return min(base + max(0, now.timeIntervalSince(startedAt)), walkthrough.duration)
    }

    private func beat(at t: Double) -> Int { min(Int(t / beatS), walkthrough.beats.count - 1) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: manual || pressedAt != nil)) { ctx in
            let t = time(ctx.date)
            let i = beat(at: t)
            ZStack {
                Theme.bg.ignoresSafeArea()
                GameMapArt(game: game, distance: 1100).ignoresSafeArea()
                Theme.bg.opacity(0.35).ignoresSafeArea()
                // Manual mode shows each step's finished picture.
                scene(manual ? Double(i) * beatS + beatS * 0.8 : t)
                    .accessibilityHidden(true)
                touchLayer
                VStack(spacing: 14) {
                    progress(t, beat: i)
                    topBar
                    Spacer()
                    caption(i)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
        }
        .foregroundStyle(Theme.ink)
        .onChange(of: manual) { _, _ in jump(to: beat(at: base)) }
    }

    @ViewBuilder
    private func scene(_ t: Double) -> some View {
        switch game.mode {
        case .sardines: SardinesScene(t: t)
        case .curfew: CurfewWalkthroughScene(t: t, config: game.config)
        case .hotZone: HotZoneWalkthroughScene(t: t, config: game.config)
        case .unknown: EmptyView()
        }
    }

    // MARK: Moving around

    private func jump(to i: Int) {
        base = Double(max(0, min(i, walkthrough.beats.count - 1))) * beatS
        startedAt = .now
    }

    private var touchLayer: some View {
        GeometryReader { geo in
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard pressedAt == nil else { return }
                        base = time(.now)
                        pressedAt = .now
                    }
                    .onEnded { v in
                        let held = pressedAt.map { Date.now.timeIntervalSince($0) } ?? 0
                        pressedAt = nil
                        startedAt = .now
                        guard held < 0.3 else { return }
                        let i = beat(at: base)
                        jump(to: v.startLocation.x < geo.size.width / 3 ? i - 1 : i + 1)
                    })
        }
        .accessibilityHidden(true)
    }

    // MARK: Pieces

    private func progress(_ t: Double, beat i: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(walkthrough.beats.indices, id: \.self) { k in
                let fill = manual ? (k <= i ? 1 : 0) : min(max(t / beatS - Double(k), 0), 1)
                Capsule().fill(Theme.ink.opacity(0.25))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in Capsule().fill(Theme.neon).frame(width: g.size.width * fill) }
                    }
                    .frame(height: 5)
            }
        }
        .accessibilityHidden(true)
    }

    private var topBar: some View {
        HStack {
            Text("How \(walkthrough.gameName) works").font(.gn(.subheadline, .bold))
                .lineLimit(1).minimumScaleFactor(0.5)
            Spacer()
            Button { finish(.skipped) } label: {
                Text("Skip")
                    .font(.gn(.subheadline, .bold))
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(Theme.bg.opacity(0.9), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func words(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Already big, so it stops growing before it pushes the explanation out of sight.
            Text(walkthrough.beats[i].title).font(.display(25, .bold, most: 32))
            Text(walkthrough.beats[i].text)
                .font(.gn(.body)).foregroundStyle(Theme.ink.opacity(0.85))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(i + 1) of \(walkthrough.beats.count). \(walkthrough.beats[i].title). \(walkthrough.beats[i].text)")
    }

    private func caption(_ i: Int) -> some View {
        let last = i == walkthrough.beats.count - 1
        return VStack(alignment: .leading, spacing: 12) {
            // At the largest text sizes the words scroll, so the picture and the buttons stay in view.
            ViewThatFits(in: .vertical) {
                words(i)
                ScrollView { words(i) }.id(i)
            }
            .frame(maxHeight: typeSize.isAccessibilitySize ? 270 : nil)
            if last {
                Button("Got it") { finish(.done) }.buttonStyle(.cta)
            } else if manual {
                Button("Next") { jump(to: i + 1) }.buttonStyle(.cta)
            }
            HStack(spacing: 8) {
                Circle().fill(Theme.ok).frame(width: 8, height: 8)
                Text("\(hereCount) of \(joinedCount) here. Waiting to start.")
                    .font(.gn(.footnote, .semibold)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(18)
        .background(Theme.bg.opacity(0.95), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// The little round of Sardines: one white dot hides, three blue dots look for it
/// and pile in. Positions are fractions of the space between the bars.
struct SardinesScene: View {
    let t: Double

    typealias Key = (t: Double, x: Double, y: Double)
    static let start = CGPoint(x: 0.26, y: 0.60)
    static let spot = CGPoint(x: 0.78, y: 0.30)
    static let hider: [Key] = [(0, 0.26, 0.60), (1, 0.26, 0.60), (5, 0.78, 0.30)]
    static let seekers: [[Key]] = [
        [(6.4, 0.21, 0.585), (9, 0.44, 0.42), (11.5, 0.64, 0.36), (13.6, 0.74, 0.315)],
        [(6.4, 0.31, 0.585), (9.6, 0.15, 0.38), (13.2, 0.42, 0.24), (18.3, 0.80, 0.335)],
        [(6.4, 0.26, 0.635), (10, 0.60, 0.62), (14.5, 0.84, 0.53), (17.5, 0.50, 0.48), (21.5, 0.75, 0.35)],
    ]

    /// Eased position along a path of timed points.
    static func position(_ keys: [Key], at t: Double) -> CGPoint {
        guard let first = keys.first, let last = keys.last else { return .zero }
        if t <= first.t { return CGPoint(x: first.x, y: first.y) }
        if t >= last.t { return CGPoint(x: last.x, y: last.y) }
        let i = keys.lastIndex { $0.t <= t }!
        let a = keys[i], b = keys[i + 1]
        let u = (t - a.t) / (b.t - a.t), e = u * u * (3 - 2 * u)
        return CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)
    }

    static func ramp(_ t: Double, _ from: Double, _ to: Double) -> Double { min(max((t - from) / (to - from), 0), 1) }

    var body: some View {
        Canvas { ctx, size in
            func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
            func circle(_ c: CGPoint, _ r: Double) -> Path {
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
            func dot(_ c: CGPoint, _ color: Color, _ r: Double) {
                ctx.fill(circle(c, r + 3), with: .color(Theme.bg))
                ctx.fill(circle(c, r), with: .color(color))
            }
            func label(_ s: String, _ c: CGPoint, _ color: Color = Theme.ink) {
                ctx.draw(Text(s).font(.picture(13)).foregroundStyle(color), at: c)
            }
            // Game area
            let area = CGRect(x: size.width * 0.04, y: size.height * 0.17, width: size.width * 0.92, height: size.height * 0.53)
            ctx.stroke(Path(ellipseIn: area), with: .color(Theme.neon.opacity(0.7)),
                       style: StrokeStyle(lineWidth: 2.5, dash: [8, 7]))
            // Start and the hiding spot
            let s = pt(Self.start), h = pt(Self.spot)
            ctx.fill(circle(s, 32), with: .color(Theme.neon.opacity(0.2)))
            label("Start", CGPoint(x: s.x, y: s.y + 46))
            for (dx, dy, r) in [(-24.0, -24.0, 19.0), (3, -34, 23), (27, -21, 18)] {
                ctx.fill(circle(CGPoint(x: h.x + dx, y: h.y + dy), r), with: .color(Color(red: 0.12, green: 0.36, blue: 0.32)))
            }
            // Warmer rings while people search
            let rings = Self.ramp(t, 6.6, 7.6) * (1 - Self.ramp(t, 12.6, 13.6))
            if rings > 0 {
                for (r, o) in [(56.0, 1.0), (96, 0.45)] {
                    ctx.stroke(circle(h, r), with: .color(Theme.warn.opacity(rings * o)), lineWidth: 2.5)
                }
                ctx.opacity = rings
                label("Warmer", CGPoint(x: h.x - 62, y: h.y + 62), Theme.warn)
                ctx.opacity = 1
            }
            for k in Self.seekers.reversed() { dot(pt(Self.position(k, at: t)), Theme.neon, 9) }
            // The hider fades: seekers can't see them on the map
            let hidden = Self.ramp(t, 5.2, 6.2) * (1 - Self.ramp(t, 13, 13.6))
            ctx.opacity = 1 - 0.75 * hidden
            dot(pt(Self.position(Self.hider, at: t)), .white, 10)
            ctx.opacity = 1
            let found = Self.ramp(t, 13.6, 14)
            if found > 0 {
                ctx.opacity = found
                label(t > 21.5 ? "Everyone's in!" : "Found!", CGPoint(x: min(h.x, size.width - 64), y: h.y + 70), Theme.ok)
                ctx.opacity = 1
            }
        }
        .allowsHitTesting(false)
    }
}
