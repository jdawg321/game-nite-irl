import SwiftUI
import UIKit

/// The TAP button and the bar. The button is pinned to the bottom, so it stays put while the
/// words above it change, and the whole panel swallows touches that miss it.
struct HotZoneBattlePanel<Extra: View>: View {
    let battle: HotZoneBattle
    let zoneName: String
    let zone: HotZoneState.Zone?
    let team: HotZoneTeam
    @ViewBuilder let extra: Extra
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Never smaller than this.
    static var diameter: CGFloat { 184 }

    var body: some View {
        let words = HotZoneBattleWords.make(zone: zoneName, team: team, owner: zone?.owner, meter: battle.shown,
                                            open: battle.open, over: battle.over)
        VStack(spacing: 10) {
            extra
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(words.title).font(.display(19, .bold, relativeTo: .title1))
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.5)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let sides = HotZoneBattleWords.sides(zone, team: team), battle.open {
                    Text(sides).font(.gn(.caption, .bold)).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
                }
            }
            HotZoneMeterBar(meter: battle.shown, words: words)
            pad
            if !typeSize.isAccessibilitySize {
                Text("Works only inside the zone. You'll feel each tap, so keep your head up.")
                    .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        // Its full height always, or the words get squeezed and the button moves.
        .fixedSize(horizontal: false, vertical: true)
        .background(HotZoneTouchSink())
    }

    private var pad: some View {
        let live = battle.open
        return ZStack {
            Circle().fill(live ? team.tint : Theme.surface2)
            Circle().strokeBorder(live ? Color.white : Theme.line, lineWidth: 6)
            if battle.over {
                Image(systemName: zone?.owner == team ? "checkmark" : "hourglass").font(.system(size: 44, weight: .heavy)).foregroundStyle(Theme.ink)
            } else {
                Text(live ? "TAP" : "WAIT").font(Font(GNType.uiFont(.display, size: 38, weight: .heavy)))
                    .foregroundStyle(live ? Theme.ctaInk : Theme.muted)
            }
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .scaleEffect(battle.pressed && live && !reduceMotion ? 0.95 : 1)
        .brightness(battle.pressed && live ? 0.12 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.07), value: battle.pressed)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay {
            HotZoneTapPad(diameter: Self.diameter, team: team, live: live,
                          tap: { battle.tap($0) }, press: { battle.press($0) })
        }
    }
}

/// Blue pushes from the left, Gold from the right.
struct HotZoneMeterBar: View {
    let meter: Double
    let words: HotZoneBattleWords
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let split = max(0, geo.size.width - 4) * TapMeter.blueShare(meter)
                HStack(spacing: 0) {
                    HotZoneTeam.blue.tint.frame(width: split)
                    Color.white.frame(width: 4)
                    HotZoneTeam.gold.tint
                }
            }
            .frame(height: 22)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color(hex: 0x4A525A), lineWidth: 1))
            // The middle, where every battle starts.
            .overlay { Theme.bg.opacity(0.55).frame(width: 2, height: 10) }
            HStack {
                Text(words.left).foregroundStyle(HotZoneTeam.blue.tint)
                Spacer(minLength: 8)
                Text(words.right).foregroundStyle(HotZoneTeam.gold.tint)
            }
            .font(.gn(.caption, .bold)).lineLimit(1).minimumScaleFactor(0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.bar)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Counts every finger that comes down, at the moment it does. A SwiftUI button only counts one
/// finger at a time, and only when it lifts.
struct HotZoneTapPad: UIViewRepresentable {
    let diameter: CGFloat
    let team: HotZoneTeam
    let live: Bool
    let tap: (Int) -> Void
    let press: (Bool) -> Void

    func makeUIView(context: Context) -> HotZoneTapView { HotZoneTapView() }

    func updateUIView(_ view: HotZoneTapView, context: Context) {
        view.diameter = diameter
        view.live = live
        view.tap = tap
        view.press = press
        view.accessibilityLabel = live ? "Tap" : "Tap, waiting"
        view.accessibilityHint = "Tap as fast as you can to push the bar to \(team.name)."
    }
}

final class HotZoneTapView: UIView {
    /// A near miss still counts, since people look up while they tap.
    static let slop: CGFloat = 22

    var diameter: CGFloat = 176
    var live = true
    var tap: (Int) -> Void = { _ in }
    var press: (Bool) -> Void = { _ in }
    private var down: Set<UITouch> = []
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        // VoiceOver passes touches straight through here, so tapping works the same.
        accessibilityTraits = .allowsDirectInteraction
        accessibilityDirectTouchOptions = .silentOnTouch
        haptic.prepare()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Three fingers tapping would open the system's undo menu.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    func isOnButton(_ p: CGPoint) -> Bool {
        hypot(p.x - bounds.midX, p.y - bounds.midY) <= diameter / 2 + Self.slop
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let hits = touches.filter { isOnButton($0.location(in: self)) }
        guard !hits.isEmpty else { return }
        down.formUnion(hits)
        count(hits.count)
        press(true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }

    private func lift(_ touches: Set<UITouch>) {
        down.subtract(touches)
        if down.isEmpty { press(false) }
    }

    private func count(_ n: Int) {
        tap(n)
        guard live else { return }
        haptic.impactOccurred()
        haptic.prepare()
    }

    /// For Switch Control, Voice Control and VoiceOver without direct touch, where one press takes
    /// about a second to make: each one is worth a second of steady tapping.
    static let activationTaps = 5
    override func accessibilityActivate() -> Bool {
        count(Self.activationTaps)
        return true
    }
}

/// Takes touches that miss the button, so they never reach the map underneath.
struct HotZoneTouchSink: UIViewRepresentable {
    final class Sink: UIView {
        override init(frame: CGRect) { super.init(frame: frame); isMultipleTouchEnabled = true }
        required init?(coder: NSCoder) { fatalError("Not used") }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
    }

    func makeUIView(context: Context) -> Sink { Sink() }
    func updateUIView(_ view: Sink, context: Context) {}
}
