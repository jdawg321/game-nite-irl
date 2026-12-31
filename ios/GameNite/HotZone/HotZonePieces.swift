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

/// A live zone's name, who has it and its clock, just below its circle on the map.
struct HotZoneLabel: View {
    let zone: HotZoneState.Zone
    /// "1:48", or nil when it stays open to the end.
    var clock: String?
    /// 0…1 while someone is taking it.
    var progress: Double?

    var status: String {
        if zone.bothInside { return "Both teams" }
        if let t = zone.taking, t != zone.owner { return "\(t.name) taking" }
        return zone.owner?.name ?? "Open"
    }

    /// Grows with the text size, but only so far: bigger labels would cover each other and the zones.
    static func font(_ size: CGFloat) -> Font {
        let scaled = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: size)
        return Font(GNType.uiFont(.text, size: min(scaled, size * 1.4), weight: .heavy))
    }

    private var tint: Color { zone.bothInside ? .white : (zone.taking ?? zone.owner)?.tint ?? Theme.ink }

    var body: some View {
        VStack(spacing: 0) {
            Text(zone.name).font(Self.font(13)).foregroundStyle(.white)
            HStack(spacing: 4) {
                if let progress {
                    Circle().stroke(Theme.line, lineWidth: 2.5)
                        .overlay(Circle().trim(from: 0, to: progress).stroke(tint, lineWidth: 2.5).rotationEffect(.degrees(-90)))
                        .frame(width: 10, height: 10)
                }
                Text(status + (clock.map { " · \($0)" } ?? "")).font(Self.font(11).monospacedDigit()).foregroundStyle(tint)
            }
        }
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Theme.bg.opacity(0.78), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.top, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(zone.name), \(status)\(clock.map { ", closes in \($0)" } ?? "")")
    }
}

/// A spot your team can pick, during its vote.
struct HotZoneSpotButton: View {
    let spot: HotZoneState.Spot
    let votes: Int
    let picked: Bool
    /// The one you voted for.
    let voted: Bool
    let team: HotZoneTeam
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                ZStack {
                    Circle().fill(picked ? team.tint.opacity(0.9) : Theme.bg.opacity(0.7))
                    Circle().strokeBorder(picked ? .white : Theme.ink, style: StrokeStyle(lineWidth: picked ? 3 : 2, dash: picked ? [] : [5, 4]))
                    if voted {
                        Image(systemName: "checkmark").font(.system(size: 17, weight: .heavy))
                    } else if votes > 0 {
                        Text("\(votes)").font(Font(GNType.uiFont(.display, size: 18, weight: .heavy)))
                    } else {
                        Image(systemName: "plus").font(.system(size: 15, weight: .bold))
                    }
                }
                .foregroundStyle(picked ? Theme.ctaInk : Theme.ink)
                .frame(width: 48, height: 48)
                Text(spot.name).font(HotZoneLabel.font(12)).foregroundStyle(.white)
                    .fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.bg.opacity(0.78), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spot.name), \(HotZoneStatus.Words.votes(votes))\(voted ? ", your vote" : "")")
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }
}

/// The capsule at the top while a zone's own clock matters more than the game's.
struct HotZoneClosingHeader: View {
    let team: HotZoneTeam
    let zone: String
    let closesS: Double
    @Environment(AppState.self) private var app

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let left = closesS - app.mode.elapsed(at: ctx.date)
            ViewThatFits(in: .horizontal) {
                row(left, named: true)
                row(left, named: false)
                row(left, named: false).minimumScaleFactor(0.5)
            }
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(team.name) team. \(zone) closes in \(PhaseHeader.clock(left))")
        }
    }

    private func row(_ left: Double, named: Bool) -> some View {
        HStack(spacing: 10) {
            Pill(text: named ? "\(team.name) team" : team.name, tint: team.tint, filled: true)
            Text(left <= 0 ? "\(zone) is closing" : named ? "\(zone) closes in" : zone).font(.gn(.subheadline, .semibold))
            Spacer(minLength: 0)
            Text(PhaseHeader.clock(left)).font(.display(22, .heavy).monospacedDigit())
                .foregroundStyle(left <= 10 ? Theme.crit : Theme.neon)
        }
    }
}

/// Points the way, turning with the phone's compass when there is one.
struct HotZoneWayArrow: View {
    let bearing: Double
    @Environment(AppState.self) private var app

    var body: some View {
        Image(systemName: "location.north.fill")
            .font(.system(size: 18, weight: .bold))
            .rotationEffect(.degrees(PingMath.rotation(bearing: bearing, heading: app.location.heading)))
            .foregroundStyle(.white)
            .accessibilityHidden(true)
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
        case .opened: "mappin.and.ellipse"
        }
    }

    var body: some View {
        let tint = moment.kind == .opened ? Color.white : moment.team?.tint ?? Theme.neon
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
