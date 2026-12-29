import SwiftUI

extension PlayerRole {
    /// Blue and Gold, for anything that shows a team.
    var teamTint: Color { self == .gold ? Theme.warn : Theme.neon }
    var teamName: String? {
        switch self {
        case .blue: "Blue"
        case .gold: "Gold"
        default: nil
        }
    }
    var otherTeam: PlayerRole { self == .blue ? .gold : .blue }
}

/// Who's on which team. Pure, so it can be tested.
struct TeamSplit: Equatable {
    var blue: [Player] = []
    var gold: [Player] = []
    var none: [Player] = []

    init(players: [Player], roles: [UUID: PlayerRole]) {
        for p in players {
            switch roles[p.userId] {
            case .blue: blue.append(p)
            case .gold: gold.append(p)
            default: none.append(p)
            }
        }
    }

    var smaller: PlayerRole { gold.count < blue.count ? .gold : .blue }

    var note: String? {
        let gap = abs(blue.count - gold.count)
        guard gap > 1 else { return nil }
        return "\(blue.count > gold.count ? "Blue" : "Gold") has \(gap) more players. Move someone or shuffle."
    }
}

/// Organizer's Teams tab: tap a player to switch sides, or shuffle everyone.
struct TeamsSection: View {
    let game: Game
    /// You're playing and the game has started, so teams aren't shown here.
    let hidden: Bool
    @Environment(AppState.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirmShuffle = false

    private var store: OrganizerStore { app.organizer }
    private var split: TeamSplit { TeamSplit(players: store.joined, roles: store.roles) }
    private var editable: Bool { game.status.isJoinable }

    var body: some View {
        if hidden {
            Label("You're playing this game, so teams are hidden here. The Game tab shows your own team.", systemImage: "eye.slash")
                .font(.gn(.footnote)).panel()
        } else {
            VStack(alignment: .leading, spacing: 14) {
                Text(editable ? "Tap a player to switch sides." : "Teams are locked while the game is on.")
                    .font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.8))
                let columns = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                columns {
                    team(.blue, split.blue)
                    team(.gold, split.gold)
                }
                if !split.none.isEmpty { unplaced }
                if editable {
                    if let note = split.note { Banner(icon: "person.2.fill", text: note) }
                    Button { confirmShuffle = true } label: { Label("Shuffle teams", systemImage: "shuffle") }
                        .buttonStyle(.secondary)
                        .disabled(store.busy || store.joined.count < 2)
                    Text("New players join the smaller team. Hand out glow bands before you start.")
                        .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                }
            }
            .confirmationDialog("Shuffle the teams?", isPresented: $confirmShuffle, titleVisibility: .visible) {
                Button("Shuffle teams") { Task { await store.shuffleTeams() } }
            } message: {
                Text("Everyone gets a new random team. Tell them to check their phone.")
            }
        }
    }

    private func team(_ side: PlayerRole, _ players: [Player]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(side.teamName ?? "").font(.display(18, .bold)).foregroundStyle(side.teamTint)
                Spacer()
                Text("\(players.count)").font(.display(18, .bold).monospacedDigit())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(side.teamName ?? ""), \(players.count) \(players.count == 1 ? "player" : "players")")
            .accessibilityAddTraits(.isHeader)
            if players.isEmpty {
                Text("Nobody yet").font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            }
            ForEach(players) { row($0, side: side) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func row(_ p: Player, side: PlayerRole) -> some View {
        let name = p.userId == app.myUserId ? "\(p.name) (you)" : p.name
        return Button {
            Task { await store.setRole(p, side.otherTeam) }
        } label: {
            HStack(spacing: 8) {
                // The arrow points at the team they'd move to.
                if editable, side == .gold { arrow("chevron.left") }
                Text(name).font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if editable, side == .blue { arrow("chevron.right") }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 46)
            .background(Theme.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editable || store.busy)
        .accessibilityLabel("\(name), \(side.teamName ?? "")")
        .accessibilityHint(editable ? "Moves them to \(side.otherTeam.teamName ?? "")" : "")
    }

    private func arrow(_ icon: String) -> some View {
        Image(systemName: icon).font(.gn(.caption, .bold)).foregroundStyle(Theme.muted)
    }

    private var unplaced: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No team yet").font(.gn(.headline))
            ForEach(split.none) { p in
                Button { Task { await store.setRole(p, split.smaller) } } label: {
                    HStack {
                        Text(p.name).font(.gn(.subheadline, .semibold)).foregroundStyle(Theme.ink)
                        Spacer()
                        if editable {
                            Text("Add to \(split.smaller.teamName ?? "")").font(.gn(.footnote, .semibold))
                                .foregroundStyle(split.smaller.teamTint)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!editable || store.busy)
            }
            if editable {
                Text("They join the smaller team when the game starts.").font(.gn(.footnote)).foregroundStyle(Theme.muted)
            }
        }
        .panel()
    }
}

/// The player's own team, in the lobby.
struct TeamBadge: View {
    let team: PlayerRole

    var body: some View {
        if let name = team.teamName {
            HStack(spacing: 12) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.ctaInk)
                    .frame(width: 44, height: 44)
                    .background(team.teamTint, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("You're on \(name)").font(.display(20, .bold)).foregroundStyle(team.teamTint)
                    Text("The organizer can still change teams before the start.")
                        .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(team.teamTint.opacity(0.7), lineWidth: 1.5))
            .accessibilityElement(children: .combine)
        }
    }
}
