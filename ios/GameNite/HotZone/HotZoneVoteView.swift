import SwiftUI

/// The team that's behind picks the next hot zone. Covers the map until you vote or go back.
struct HotZoneVoteView: View {
    let game: Game
    let state: HotZoneState
    let vote: HotZoneState.Vote
    let close: () -> Void

    @Environment(AppState.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var picked: Int?

    /// With 20 seconds to vote, the zones matter more than the explanation at the largest text sizes.
    private var brief: Bool { typeSize.isAccessibilitySize }

    private var choice: Int? { picked ?? vote.myVote }
    private var team: HotZoneTeam { vote.team }

    static func title(_ score: HotZoneScore, team: HotZoneTeam) -> String {
        score.leader == team.other ? "You're behind. Call the hot zone" : "Call the hot zone"
    }

    static func detail(_ score: HotZoneScore, team: HotZoneTeam, multiplier: Int, hotSeconds: Double) -> String {
        let gap = score[team.other] - score[team]
        let where_ = gap > 0 ? "\(team.name) is down \(gap)." : gap == 0 ? "The score is tied." : "\(team.name) is up \(-gap)."
        return "\(where_) Pick one zone to score \(HotZoneStatus.Words.score(multiplier)) for \(HotZoneStatus.Words.length(hotSeconds))."
    }

    /// "Yours · 5 votes", "Gold's · 1 vote", "Open · no votes"
    static func rowNote(_ zone: HotZoneState.Zone, team: HotZoneTeam, votes: Int) -> String {
        let owner = zone.owner.map { $0 == team ? "Yours" : "\($0.name)'s" } ?? "Open"
        return "\(owner) · \(votes == 0 ? "no votes" : votes == 1 ? "1 vote" : "\(votes) votes")"
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button(action: close) {
                    Label("Map", systemImage: "chevron.left").font(.gn(.callout, .semibold))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Theme.neon)
                Spacer()
                ShieldButton(game: game)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(brief ? "Call the hot zone" : Self.title(state.score, team: team)).font(.display(28, .bold, relativeTo: .largeTitle))
                        .accessibilityAddTraits(.isHeader)
                    if !brief {
                        Text(Self.detail(state.score, team: team, multiplier: game.config.multiplier,
                                         hotSeconds: HotZoneStatus.hotSeconds(duration: app.mode.common?.durationS ?? Double(game.config.durationMin * 60),
                                                                              calledAt: vote.closesAtS)))
                            .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                    }
                    ForEach(state.zones) { row($0) }
                    Text("Most votes wins. Everyone sees the pick, including \(team.other.name).")
                        .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                }
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            timer
            button
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .sensoryFeedback(.selection, trigger: picked)
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-demoHotZoneVotePicked") { picked = 3 } }
        #endif
        .accessibilityAddTraits(.isModal)
    }

    private func row(_ zone: HotZoneState.Zone) -> some View {
        let on = choice == zone.id
        return Button { picked = zone.id } label: {
            ViewThatFits(in: .horizontal) {
                HStack { name(zone, on); Spacer(minLength: 12); note(zone) }
                VStack(alignment: .leading, spacing: 4) { name(zone, on); note(zone) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(on ? team.tint.opacity(0.18) : Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(on ? team.tint : Theme.line, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zone.name)
        .accessibilityValue(Self.rowNote(zone, team: team, votes: vote.votes(for: zone.id)))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func name(_ zone: HotZoneState.Zone, _ on: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? team.tint : Theme.muted)
            Text(zone.name).font(.gn(.body, .bold)).lineLimit(1)
        }
    }

    private func note(_ zone: HotZoneState.Zone) -> some View {
        Text(Self.rowNote(zone, team: team, votes: vote.votes(for: zone.id)))
            .font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.muted).lineLimit(1)
    }

    private var timer: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let left = vote.closesAtS - app.mode.elapsed(at: ctx.date)
            HStack {
                Text(left > 0 ? (brief ? "Time left" : "Voting closes in") : "Counting votes").font(.gn(.subheadline, .semibold))
                Spacer()
                if left > 0 {
                    Text(PhaseHeader.clock(left)).font(.display(22, .heavy, relativeTo: .title1).monospacedDigit())
                        .foregroundStyle(left <= 5 ? Theme.crit : team.tint)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var button: some View {
        let zone = state.zone(choice)
        if let zone, vote.myVote == zone.id {
            Button("You voted for \(zone.name). Back to the map", action: close).buttonStyle(.secondary)
        } else if zone == nil {
            Text("Pick a zone").font(.gn(.callout, .semibold)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 50)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        } else {
            Button(app.mode.busy ? "Sending…" : "Call \(zone?.name ?? "")") {
                Task { await send() }
            }
            .buttonStyle(.cta)
            .disabled(app.mode.busy)
        }
    }

    private struct Params: Encodable, Sendable { let gid: UUID; let zone_id: Int }

    private func send() async {
        guard let choice else { return }
        // On a failure the app's alert says why, and the vote stays open to try again.
        guard await app.mode.call("hot_zone_vote", params: Params(gid: game.id, zone_id: choice)) else { return }
        #if DEBUG
        if app.mode.demo { app.mode.hotZone?.vote?.myVote = choice }
        #endif
        close()
    }
}
