import SwiftUI

/// The vote inside the panel: tap a spot on the map, then the button. The live map stays in view.
struct HotZoneVotePanel: View {
    let state: HotZoneState
    let vote: HotZoneState.Vote
    let picked: Int?
    /// "260 ft west", for the picked spot.
    let way: String?
    /// What's happening where you stand, if you're in a zone.
    let standing: String?
    let busy: Bool
    let list: () -> Void
    let send: () -> Void

    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack { caption; Spacer(minLength: 10); turnout }
                VStack(alignment: .leading, spacing: 2) { caption; turnout }
            }
            Text("Tap where the next zone goes").font(.display(20, .bold, relativeTo: .title1))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let spot = state.spot(picked) {
                ViewThatFits(in: .horizontal) {
                    HStack { name(spot); Spacer(minLength: 10); distance }
                    VStack(alignment: .leading, spacing: 2) { name(spot); distance }
                }
            }
            Text(standing ?? HotZoneVoteCopy.secret(vote.team)).font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(action: list) { Label("List", systemImage: "list.bullet") }
                    .buttonStyle(.secondaryCompact)
                    .accessibilityLabel("Pick from a list")
                HotZoneVoteButton(state: state, vote: vote, picked: picked, busy: busy, send: send)
            }
        }
    }

    private var caption: some View {
        Text(HotZoneVoteCopy.caption(state.score, team: vote.team)).font(.gn(.caption, .bold)).foregroundStyle(vote.team.tint)
    }

    @ViewBuilder private var turnout: some View {
        if let t = HotZoneVoteCopy.turnout(vote) { Text(t).font(.gn(.caption, .bold)).foregroundStyle(Theme.muted) }
    }

    private func name(_ spot: HotZoneState.Spot) -> some View {
        Text("\(spot.name) · \(HotZoneStatus.Words.votes(vote.votes(for: spot.id)))").font(.gn(.callout, .semibold))
    }

    @ViewBuilder private var distance: some View {
        if let way { Text("\(way) of you").font(.gn(.subheadline)).foregroundStyle(Theme.muted) }
    }
}

/// "Vote for Bridge". The same button on the map and in the list.
struct HotZoneVoteButton: View {
    let state: HotZoneState
    let vote: HotZoneState.Vote
    let picked: Int?
    let busy: Bool
    let send: () -> Void
    @Environment(AppState.self) private var app

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            if vote.closesAtS <= app.mode.elapsed(at: ctx.date) {
                idle("Counting votes")
            } else if let spot = state.spot(picked) {
                Button(busy ? "Sending…" : "Vote for \(spot.name)", action: send)
                    .buttonStyle(.cta)
                    .disabled(busy)
            } else {
                idle("Pick a spot")
            }
        }
    }

    private func idle(_ text: String) -> some View {
        Text(text).font(.gn(.callout, .semibold)).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, minHeight: 48)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// The same vote as a list, over the map. Opens by itself with VoiceOver and at the largest text
/// sizes, where picking on a map is hard.
struct HotZoneVoteView: View {
    let game: Game
    let state: HotZoneState
    let vote: HotZoneState.Vote
    @Binding var picked: Int?
    /// "260 ft west", by spot.
    let way: (HotZoneState.Spot) -> String?
    let send: () -> Void
    let close: () -> Void

    @Environment(AppState.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    /// With 30 seconds to vote, the spots matter more than the explanation at the largest text sizes.
    private var brief: Bool { typeSize.isAccessibilitySize }
    private var team: HotZoneTeam { vote.team }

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
                    if !brief {
                        Text(HotZoneVoteCopy.caption(state.score, team: team)).font(.gn(.caption, .bold)).foregroundStyle(team.tint)
                    }
                    Text(brief ? "Pick the next zone" : "Pick where the next zone goes").font(.display(brief ? 22 : 28, .bold, relativeTo: .largeTitle))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(state.spots) { row($0) }
                    Text("Most votes wins. " + HotZoneVoteCopy.secret(team))
                        .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                }
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            timer
            HotZoneVoteButton(state: state, vote: vote, picked: picked, busy: app.mode.busy, send: send)
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .accessibilityAddTraits(.isModal)
    }

    /// "3 votes · 260 ft west"
    static func rowNote(votes: Int, way: String?) -> String {
        [HotZoneStatus.Words.votes(votes), way].compactMap { $0 }.joined(separator: " · ")
    }

    private func row(_ spot: HotZoneState.Spot) -> some View {
        let on = picked == spot.id
        let note = Self.rowNote(votes: vote.votes(for: spot.id), way: way(spot))
        return Button { picked = spot.id } label: {
            ViewThatFits(in: .horizontal) {
                HStack { name(spot, on); Spacer(minLength: 12); noteText(note) }
                VStack(alignment: .leading, spacing: 4) { name(spot, on); noteText(note) }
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
        .accessibilityLabel(spot.name)
        .accessibilityValue(note + (vote.myVote == spot.id ? ", your vote" : ""))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func name(_ spot: HotZoneState.Spot, _ on: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? team.tint : Theme.muted)
            Text(spot.name).font(.gn(.body, .bold)).lineLimit(1)
        }
    }

    private func noteText(_ note: String) -> some View {
        Text(note).font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.muted)
    }

    private var timer: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let left = vote.closesAtS - app.mode.elapsed(at: ctx.date)
            HStack {
                Text(brief ? "Time left" : state.name(vote.closingZoneId).map { "\($0) closes in" } ?? "Voting closes in")
                    .font(.gn(.subheadline, .semibold))
                Spacer()
                Text(PhaseHeader.clock(left)).font(.display(22, .heavy, relativeTo: .title1).monospacedDigit())
                    .foregroundStyle(left <= 10 ? Theme.crit : team.tint)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
