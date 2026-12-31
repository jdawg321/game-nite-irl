import SwiftUI

/// Curfew results: how you did in big type, who made it, then how long everyone lasted.
struct CurfewResultsView: View {
    let game: Game
    @Environment(AppState.self) private var app

    private var results: CurfewResults? { app.mode.curfewResults }
    private var stopped: Bool { game.status == .terminated }
    private var headline: CurfewHeadline {
        CurfewHeadline(results, myId: app.myUserId, stopped: stopped, endReason: game.endReason)
    }

    var body: some View {
        Group {
            if results == nil, !app.mode.resultsLoaded {
                ProgressView("Loading the results…").tint(Theme.neon).font(.gn(.subheadline))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        top
                        if let r = results {
                            mine(r)
                            made(r)
                            lasted(r)
                            rescues(r)
                            hunters(r)
                        } else {
                            Text("The rest of the results aren't available right now. Pull down to try again.")
                                .font(.gn(.subheadline)).foregroundStyle(Theme.muted).panel()
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
                .refreshable { await app.mode.loadResults() }
            }
        }
        .safeAreaInset(edge: .bottom) { actions }
        .background(Theme.bg)
    }

    private var top: some View {
        let h = headline
        return VStack(alignment: .leading, spacing: 6) {
            Text(h.kicker).font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
            Text(h.big)
                .font(.display(60, .heavy, relativeTo: .largeTitle).monospacedDigit())
                .foregroundStyle(Theme.neon)
                .lineLimit(1).minimumScaleFactor(0.4)
            if !h.detail.isEmpty {
                Text(h.detail).font(.gn(.body)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Your time in jail

    @ViewBuilder
    private func mine(_ r: CurfewResults) -> some View {
        if r.hasJail, let me = r.me, r.runners.contains(where: { $0.userId == app.myUserId }) {
            VStack(spacing: 10) {
                stat("You went to jail", CurfewWords.times(me.timesJailed ?? 0))
                stat("You broke out", me.rescues.map { $0 == 0 ? "Nobody" : CurfewWords.people($0) } ?? "Nobody")
            }
            .panel()
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        let name = Text(label).font(.gn(.subheadline)), number = Text(value).font(.display(17, .bold))
        return ViewThatFits(in: .horizontal) {
            HStack { name; Spacer(minLength: 10); number }.lineLimit(1)
            VStack(alignment: .leading, spacing: 2) { name; number }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Who made it

    @ViewBuilder
    private func made(_ r: CurfewResults) -> some View {
        let n = r.survivors.count
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(n == 0 ? "Nobody made it" : stopped ? "\(n) still free" : "\(n) made it").font(.display(20, .bold))
                Spacer()
                if n > 0, !stopped { Pill(text: n == 1 ? "Winner" : "Winners", tint: Theme.ok, filled: true) }
            }
            if n == 0 {
                Text(stopped ? "The game was stopped early." : r.hasJail ? "Every runner ended up in jail." : "The hunters caught every runner.")
                    .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
            } else {
                WrapLayout(spacing: 8) {
                    ForEach(r.survivors) { s in
                        Text(s.userId == app.myUserId ? "You" : s.displayName)
                            .font(.gn(.subheadline, .bold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Theme.ok.opacity(0.18), in: Capsule())
                    }
                }
            }
        }
        .panel()
    }

    // MARK: How long everyone lasted

    @ViewBuilder
    private func lasted(_ r: CurfewResults) -> some View {
        // Whoever made it is already above.
        let caught = r.runners.filter { !$0.survived }
        if !caught.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(r.hasJail ? "How long everyone stayed free" : "How long everyone lasted").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
                LazyVStack(spacing: 0) {
                    ForEach(caught) { p in
                        let mine = p.userId == app.myUserId
                        line(p.place.map(String.init) ?? "–", mine ? "You" : p.displayName, CurfewWords.lasted(p.lastedS), mine: mine)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(p.place.map { (p.shared ? "Tied for " : "") + Ordinal.string($0) } ?? "No place"), \(mine ? "you" : p.displayName), \(r.hasJail ? "free for" : "lasted") \(CurfewWords.lasted(p.lastedS))")
                    }
                }
            }
            .panel()
        }
    }

    // MARK: Rescues

    @ViewBuilder
    private func rescues(_ r: CurfewResults) -> some View {
        let shown = r.rescuers
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("People broken out of jail").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
                LazyVStack(spacing: 0) {
                    ForEach(shown) { p in
                        let mine = p.userId == app.myUserId
                        line(nil, mine ? "You" : p.displayName, "\(p.rescues ?? 0)", mine: mine)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(mine ? "You" : p.displayName) broke out \(CurfewWords.people(p.rescues ?? 0))")
                    }
                }
            }
            .panel()
        }
        if let best = r.mostRescues, best.rescues > 0 {
            stat("Most rescues", "\(best.name ?? "Player") · \(best.rescues)").panel()
        }
    }

    // MARK: Hunters

    @ViewBuilder
    private func hunters(_ r: CurfewResults) -> some View {
        // Caught runners who never tagged anyone don't need a row.
        let shown = r.hunters.filter { $0.started || $0.tags > 0 }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tags").font(.gn(.footnote, .bold)).foregroundStyle(Theme.muted)
                LazyVStack(spacing: 0) {
                    ForEach(shown) { h in
                        let mine = h.userId == app.myUserId
                        line(nil, mine ? "You" : h.displayName, "\(h.tags)", mine: mine, note: h.started ? "Started as a hunter" : nil)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(mine ? "You" : h.displayName), \(CurfewWords.tags(h.tags))\(h.started ? ", started as a hunter" : "")")
                    }
                }
            }
            .panel()
        }
        if let best = r.mostTags, best.tags > 0 {
            stat("Most tags", "\(best.name ?? "Player") · \(best.tags)").panel()
        }
    }

    private func line(_ place: String?, _ name: String, _ value: String, mine: Bool, note: String? = nil) -> some View {
        HStack(spacing: 12) {
            if let place {
                Text(place).font(.gn(.subheadline, .bold).monospacedDigit()).foregroundStyle(Theme.neon)
                    .frame(minWidth: 24, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.gn(.subheadline, mine ? .bold : .semibold))
                if let note { Text(note).font(.gn(.caption)).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 8)
            Text(value).font(.gn(.subheadline, .bold).monospacedDigit())
        }
        .padding(.horizontal, mine ? 12 : 0)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .background { if mine { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.neonSoft) } }
        .overlay(alignment: .bottom) { if !mine { Rectangle().fill(Theme.line).frame(height: 1) } }
    }

    // MARK: Buttons

    private var actions: some View {
        HStack(spacing: 10) {
            if let text = shareText {
                ShareLink(item: text) { Text("Share").frame(maxWidth: .infinity) }.buttonStyle(.secondary)
            }
            Button("Done") { Task { await app.dismissCurrent() } }.buttonStyle(.cta)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Theme.bg)
    }

    private var shareText: String? { results.flatMap { Self.shareText($0, myId: app.myUserId, title: game.title) } }

    /// Only your own result, never anyone else's name.
    static func shareText(_ r: CurfewResults, myId: UUID?, title: String) -> String? {
        if let mine = r.runners.first(where: { $0.userId == myId }) {
            if r.hasJail {
                return mine.survived ? "I was free at the end of Curfew at \(title) on Game Nite."
                    : "I stayed free for \(CurfewWords.lasted(mine.lastedS)) in Curfew at \(title) on Game Nite."
            }
            return mine.survived ? "I stayed free the whole game of Curfew at \(title) on Game Nite."
                : "I lasted \(CurfewWords.lasted(mine.lastedS)) in Curfew at \(title) on Game Nite."
        }
        if let h = r.hunters.first(where: { $0.userId == myId }) {
            return "I got \(CurfewWords.tags(h.tags)) as a hunter in Curfew at \(title) on Game Nite."
        }
        return nil
    }
}

/// Lays names out in rows, wrapping when they run out of room.
private struct WrapLayout: Layout {
    var spacing: CGFloat = 8

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + row))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, arrange(b.width, subviews).points) {
            v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: ProposedViewSize(width: b.width, height: nil))
        }
    }
}
