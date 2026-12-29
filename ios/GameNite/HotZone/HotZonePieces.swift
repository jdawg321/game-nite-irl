import SwiftUI

/// Both scores over one bar, Blue on the left. Used live and on the results.
struct HotZoneScoreBar: View {
    let score: HotZoneScore
    var mine: HotZoneTeam?
    var size: CGFloat = 26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    number(.blue); name(.blue)
                    Spacer(minLength: 12)
                    name(.gold); number(.gold)
                }
                HStack {
                    VStack(alignment: .leading) { name(.blue); number(.blue) }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing) { name(.gold); number(.gold) }
                }
            }
            GeometryReader { geo in
                HStack(spacing: 4) {
                    Capsule().fill(HotZoneTeam.blue.tint)
                        .frame(width: max(0, geo.size.width - 4) * score.blueShare)
                    Capsule().fill(HotZoneTeam.gold.tint)
                }
            }
            .frame(height: size > 30 ? 14 : 10)
        }
        .animation(reduceMotion ? nil : .smooth, value: score)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Score: Blue \(score.blue), Gold \(score.gold)")
        .accessibilityValue(mine.map { "You're on \($0.name). \(score.standing(for: $0))" } ?? "")
    }

    private func number(_ team: HotZoneTeam) -> some View {
        Text("\(score[team])")
            .font(.display(size, .heavy, relativeTo: .largeTitle).monospacedDigit())
            .foregroundStyle(team.tint)
            .contentTransition(.numericText(value: Double(score[team])))
            .lineLimit(1)
    }

    private func name(_ team: HotZoneTeam) -> some View {
        Text(mine == team ? "\(team.name) · you" : team.name)
            .font(.gn(.caption, .bold)).foregroundStyle(Theme.muted)
            .lineLimit(1)
    }
}

/// How far along a takeover is.
struct HotZoneTakeBar: View {
    let progress: HotZoneStatus.Progress

    var body: some View {
        HStack(spacing: 12) {
            GeometryReader { geo in
                Capsule().fill(Theme.surface2)
                    .overlay(alignment: .leading) {
                        Capsule().fill(progress.team.tint).frame(width: geo.size.width * progress.fraction)
                    }
            }
            .frame(height: 10)
            Text(PhaseHeader.clock(progress.secondsLeft))
                .font(.display(20, .heavy, relativeTo: .title1).monospacedDigit())
                .foregroundStyle(progress.team.tint)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(progress.team.name) takes it in \(Int(progress.secondsLeft.rounded(.up))) seconds")
    }
}

/// A zone's name and who has it, just below its circle on the map.
struct HotZoneLabel: View {
    let zone: HotZoneState.Zone
    let hot: Bool
    /// 0…1 while someone is taking it.
    var progress: Double?

    var status: String {
        if let t = zone.taking { return "\(t.name) taking" }
        if zone.contested { return "\(zone.owner?.name ?? "Open") · both here" }
        return zone.owner?.name ?? "Open"
    }

    /// Grows with the text size, but only so far: bigger labels would cover each other and the zones.
    static func font(_ size: CGFloat) -> Font {
        let scaled = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: size)
        return Font(GNType.uiFont(.text, size: min(scaled, size * 1.4), weight: .heavy))
    }

    private var tint: Color { (zone.taking ?? zone.owner)?.tint ?? Theme.ink }

    var body: some View {
        VStack(spacing: 0) {
            Text(zone.name).font(Self.font(13)).foregroundStyle(.white)
            HStack(spacing: 4) {
                if let progress {
                    Circle().stroke(Theme.line, lineWidth: 2.5)
                        .overlay(Circle().trim(from: 0, to: progress).stroke(tint, lineWidth: 2.5).rotationEffect(.degrees(-90)))
                        .frame(width: 10, height: 10)
                }
                Text(status).font(Self.font(11)).foregroundStyle(tint)
            }
        }
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Theme.bg.opacity(0.78), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.top, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(zone.name), \(status)\(hot ? ", hot zone" : "")")
    }
}

/// A player on the map, in their team's color.
struct HotZoneDot: View {
    let team: HotZoneTeam?
    var stale = false
    var me = false

    var body: some View {
        let color = stale ? Theme.muted : team?.tint ?? Theme.neon
        Circle().fill(color)
            .frame(width: me ? 20 : 15, height: me ? 20 : 15)
            .overlay(Circle().strokeBorder(me ? .white : Theme.bg, lineWidth: 3))
            .shadow(color: color.opacity(stale ? 0 : 0.7), radius: 6)
            .opacity(stale ? 0.7 : 1)
            .accessibilityLabel(me ? "You" : stale ? "\(team?.name ?? "") player, old location" : "\(team?.name ?? "") player")
    }
}

/// A banner for something that just changed.
struct HotZoneMomentBanner: View {
    let moment: HotZoneMoment

    private var icon: String {
        switch moment.kind {
        case .took: "flag.fill"
        case .lost: "flag.slash.fill"
        case .hot: "flame.fill"
        }
    }

    var body: some View {
        let tint = moment.kind == .hot ? Color.white : moment.team?.tint ?? Theme.neon
        Label(moment.text, systemImage: icon)
            .font(.gn(.headline))
            .foregroundStyle(tint)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bg.opacity(0.94), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint, lineWidth: 2))
            .shadow(color: tint.opacity(0.4), radius: 14)
    }
}
