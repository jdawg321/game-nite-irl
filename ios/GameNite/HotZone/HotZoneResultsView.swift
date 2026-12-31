import SwiftUI

/// Who won, what you did, and who took the most zones.
struct HotZoneResultsView: View {
    let game: Game
    @Environment(AppState.self) private var app
    @State private var showAll = false

    private var results: HotZoneResults? { app.mode.hotZoneResults }
    private var stopped: Bool { game.status == .terminated }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let r = results {
                    headline(r)
                    if let me = r.me { yourGame(me) }
                    if !r.players.isEmpty { players(r) }
                } else {
                    Text(stopped ? "Game stopped" : "Hot Zone over").font(.gn(.caption, .bold)).foregroundStyle(Theme.muted)
                    Text(game.endReason ?? game.title).font(.display(34, .heavy, relativeTo: .largeTitle))
                    if app.mode.resultsLoaded {
                        Text("The full results didn't load. Pull down to try again.")
                            .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                    } else {
                        ProgressView("Adding it up…").tint(Theme.neon).font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .refreshable { await app.mode.loadResults() }
        .safeAreaInset(edge: .bottom) { buttons }
        .background(Theme.bg)
    }

    private func headline(_ r: HotZoneResults) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text((stopped ? "Game stopped" : "Hot Zone over") + (r.me.map { " · you were on \($0.team.name)" } ?? ""))
                .font(.gn(.caption, .bold)).foregroundStyle(Theme.muted)
            Text(r.headline(stopped: stopped))
                .font(.display(46, .heavy, relativeTo: .largeTitle))
                .foregroundStyle(r.winner.team?.tint ?? Theme.ink)
                .minimumScaleFactor(0.5)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            if stopped, let reason = game.endReason, !reason.isEmpty {
                Text(reason).font(.gn(.subheadline)).foregroundStyle(Theme.muted)
            }
            HotZoneScoreBar(score: r.score, mine: r.me?.team, size: 34)
        }
    }

    private func yourGame(_ me: HotZoneResults.Me) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your game").font(.gn(.caption, .bold)).foregroundStyle(Theme.muted)
            line("Zones you helped take", "\(me.zonesTaken)")
            line("Time in zones", PhaseHeader.clock(me.zoneTimeS))
            if let taps = me.taps { line("Taps in battles", taps.formatted()) }
        }
        .panel()
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.gn(.callout))
            Spacer(minLength: 8)
            Text(value).font(.display(20, .bold).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    private func players(_ r: HotZoneResults) -> some View {
        let shown = showAll ? r.players : r.shortList(app.myUserId)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Most zones taken").font(.gn(.caption, .bold)).foregroundStyle(Theme.muted).padding(.bottom, 8)
            ForEach(shown) { p in row(p) }
            if let top = r.mostTaps, let taps = top.taps {
                Label("Most taps: \(top.userId == app.myUserId ? "you" : top.name), \(taps.formatted())", systemImage: "hand.tap.fill")
                    .font(.gn(.subheadline, .semibold)).foregroundStyle(top.team.tint)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            if r.players.count > shown.count || showAll {
                Button(showAll ? "Show fewer" : "Show all \(r.players.count) players") { withAnimation(.snappy) { showAll.toggle() } }
                    .font(.gn(.subheadline, .bold)).foregroundStyle(Theme.neon)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
            }
        }
        .panel()
    }

    private func row(_ p: HotZoneResults.Player) -> some View {
        let me = p.userId == app.myUserId
        return HStack(spacing: 12) {
            Text("\(p.place)").font(.display(15, .bold).monospacedDigit()).foregroundStyle(Theme.neon)
                .frame(minWidth: 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text(me ? "You" : p.name).font(.gn(.subheadline, .semibold)).lineLimit(1)
                    Text(p.team.name).font(.gn(.caption, .bold)).foregroundStyle(p.team.tint)
                }
                if let taps = p.taps, taps > 0 {
                    Text(HotZoneStatus.Words.taps(taps)).font(.gn(.caption)).foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 8)
            Text("\(p.zonesTaken)").font(.gn(.subheadline, .bold).monospacedDigit()).foregroundStyle(p.team.tint)
        }
        .padding(.horizontal, me ? 12 : 0)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .background(me ? Theme.neonSoft : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .top) { if !me { Theme.line.frame(height: 1) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Ordinal.string(p.place)), \(me ? "you" : p.name), \(p.team.name), \(p.zonesTaken) \(p.zonesTaken == 1 ? "zone" : "zones") taken\(p.taps.map { $0 > 0 ? ", \(HotZoneStatus.Words.taps($0))" : "" } ?? "")")
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if let r = results {
                ShareLink(item: r.shareText(title: game.title, stopped: stopped)) { Text("Share") }
                    .buttonStyle(.secondary)
            }
            Button("Done") { Task { await app.dismissCurrent() } }.buttonStyle(.cta)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Theme.bg)
    }
}
