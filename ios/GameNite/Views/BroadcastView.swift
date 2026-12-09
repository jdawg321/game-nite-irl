import SwiftUI

/// Admin-only: send a push notification to everyone with Game Nite (option A,
/// form + live lock-screen preview + confirm sheet).
struct BroadcastView: View {
    @Environment(AppState.self) private var app
    @State private var title = ""
    @State private var message = ""
    @State private var audience: Audience = .everyone
    @State private var game: Game?
    @State private var counts = Counts()
    @State private var confirming = false
    @State private var sending = false
    @State private var result: Outcome?

    static let titleMax = 50
    static let messageMax = 180

    enum Audience: String { case everyone, played, game }

    struct Counts: Decodable, Equatable { var everyone = 0; var played = 0; var game = 0 }

    struct Outcome: Decodable, Equatable {
        var status: String
        var targetCount: Int?
        var sentCount: Int?
        var failedCount: Int?
        var error: String?
        enum CodingKeys: String, CodingKey {
            case status, error
            case targetCount = "target_count", sentCount = "sent_count", failedCount = "failed_count"
        }
    }

    private var reach: Int {
        switch audience { case .everyone: counts.everyone; case .played: counts.played; case .game: counts.game }
    }
    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool {
        !cleanTitle.isEmpty && !cleanMessage.isEmpty && reach > 0 && !sending && (audience != .game || game != nil)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let result {
                    sentView(result)
                } else {
                    preview
                    field("TITLE", text: $title, max: Self.titleMax, prompt: "Game night Friday", lines: 1...1)
                    field("MESSAGE", text: $message, max: Self.messageMax,
                          prompt: "Sardines downtown at 8 PM. Open Game Nite to join the lobby.", lines: 3...6)
                    audiencePicker
                    Button(sendLabel) { confirming = true }
                        .buttonStyle(.cta)
                        .disabled(!canSend)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .background(Theme.bg)
        .navigationTitle("Broadcast")
        .navigationBarTitleDisplayMode(.large)
        .task(id: game?.id) { await loadCounts() }
        .onAppear {
            if app.organizer.demo && title.isEmpty {
                title = "Game night Friday"
                message = "Sardines downtown at 8 PM. Open Game Nite to join the lobby."
            }
        }
        .sheet(isPresented: $confirming) { confirmSheet }
    }

    private var sendLabel: String {
        if sending { return "Sending…" }
        if reach == 0 { return "No phones to reach yet" }
        return "Send to \(reach) phone\(reach == 1 ? "" : "s")"
    }

    // MARK: Live preview

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("LIVE PREVIEW").font(.text(11, .heavy)).tracking(1.6).foregroundStyle(Theme.ice)
            NotificationBanner(title: cleanTitle.isEmpty ? "Title" : cleanTitle,
                               message: cleanMessage.isEmpty ? "Your message shows here." : cleanMessage)
                .opacity(cleanTitle.isEmpty && cleanMessage.isEmpty ? 0.6 : 1)
        }
        .padding(14)
        .background(
            RadialGradient(colors: [Color(hex: 0x1F4A5C), Color(hex: 0x16232C), Color(hex: 0x0E1216)],
                           center: .init(x: 0.3, y: 0.1), startRadius: 0, endRadius: 420),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preview: \(cleanTitle). \(cleanMessage)")
    }

    // MARK: Fields

    private func field(_ label: String, text: Binding<String>, max: Int, prompt: String,
                       lines: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.text(11, .heavy)).tracking(1.6).foregroundStyle(Theme.muted)
            ZStack(alignment: .bottomTrailing) {
                TextField(prompt, text: Binding(get: { text.wrappedValue },
                                                set: { text.wrappedValue = String($0.prefix(max)) }),
                          axis: .vertical)
                    .lineLimit(lines)
                    .font(.gn(.body))
                    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 22)
                Text("\(text.wrappedValue.count)/\(max)")
                    .font(.gn(.caption2).monospacedDigit())
                    .foregroundStyle(text.wrappedValue.count >= max ? Theme.warn : Theme.muted)
                    .padding(.trailing, 12).padding(.bottom, 6)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
    }

    // MARK: Audience

    private var audiencePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SEND TO").font(.text(11, .heavy)).tracking(1.6).foregroundStyle(Theme.muted)
            FlowChips {
                chip("Everyone · \(counts.everyone)", on: audience == .everyone) { audience = .everyone }
                chip("Played before · \(counts.played)", on: audience == .played) { audience = .played }
                Menu {
                    ForEach(app.organizer.games) { g in
                        Button(g.title) { game = g; audience = .game }
                    }
                } label: {
                    chipLabel(game.map { "In \($0.title) · \(counts.game)" } ?? "Players in a game ▾",
                              on: audience == .game)
                }
                .disabled(app.organizer.games.isEmpty)
            }
        }
    }

    private func chip(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(text, on: on) }.buttonStyle(.plain)
    }

    private func chipLabel(_ text: String, on: Bool) -> some View {
        Text(text)
            .font(.gn(.footnote, on ? .heavy : .semibold))
            .lineLimit(1)
            .foregroundStyle(on ? Theme.ctaInk : Color(hex: 0xC9D1D9))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(on ? Theme.neon : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(on ? .clear : Theme.line, lineWidth: 1))
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Confirm

    private var confirmSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(audience == .everyone ? "Send to everyone?" : "Send this broadcast?")
                .font(.display(22, .heavy))
            Text("\(reach) phone\(reach == 1 ? "" : "s") will get this right away. You can't unsend a notification.")
                .font(.gn(.callout)).foregroundStyle(Color(hex: 0xC9D1D9))
            Button("Send now") {
                confirming = false
                Task { await send() }
            }
            .buttonStyle(.cta)
            Button("Cancel") { confirming = false }
                .font(.gn(.callout, .bold)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity)
        }
        .padding(20)
        .presentationDetents([.height(280)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.surface)
    }

    // MARK: Sent

    private func sentView(_ r: Outcome) -> some View {
        VStack(spacing: 14) {
            let ok = r.status == "sent"
            Image(systemName: ok ? "checkmark" : (r.status == "failed" ? "exclamationmark" : "paperplane"))
                .font(.system(size: 34, weight: .heavy))
                .foregroundStyle(Theme.ctaInk)
                .frame(width: 84, height: 84)
                .background(ok ? Theme.neon : (r.status == "failed" ? Theme.warn : Theme.ice), in: Circle())
                .shadow(color: Theme.neon.opacity(0.6), radius: 20)
                .padding(.top, 30)
            Text(headline(r)).font(.display(28, .heavy)).multilineTextAlignment(.center)
            if let detail = detail(r) {
                Text(detail).font(.gn(.callout)).foregroundStyle(Color(hex: 0xC9D1D9)).multilineTextAlignment(.center)
            }
            NotificationBanner(title: cleanTitle, message: cleanMessage).padding(.top, 6)
            Button("Write another") {
                result = nil; title = ""; message = ""
            }
            .buttonStyle(.secondary)
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
    }

    private func headline(_ r: Outcome) -> String {
        switch r.status {
        case "sent": let n = r.sentCount ?? 0; return "Sent to \(n) phone\(n == 1 ? "" : "s")"
        case "failed": return "Not sent"
        default: return "Sending…"
        }
    }

    private func detail(_ r: Outcome) -> String? {
        if r.status == "failed" { return r.error ?? "Something went wrong." }
        if let f = r.failedCount, f > 0 { return "\(f) phone\(f == 1 ? "" : "s") couldn't be reached (notifications off or app removed)." }
        return nil
    }

    // MARK: Server

    private func loadCounts() async {
        if app.organizer.demo { counts = Counts(everyone: 128, played: 64, game: game == nil ? 0 : 12); return }
        struct P: Encodable { let gid: UUID? }
        do {
            counts = try await supabase.rpc("broadcast_counts", params: P(gid: game?.id)).execute().value
        } catch { app.report(error) }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        if app.organizer.demo {
            result = Outcome(status: "sent", targetCount: reach, sentCount: reach - 2, failedCount: 2); return
        }
        struct P: Encodable { let title: String; let body: String; let audience: String; let gid: UUID? }
        do {
            let id: UUID = try await supabase.rpc("send_broadcast", params: P(
                title: cleanTitle, body: cleanMessage, audience: audience.rawValue,
                gid: audience == .game ? game?.id : nil)).execute().value
            result = Outcome(status: "sending")
            // The server sends it in the background; check in until it reports back.
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(1))
                if let r: Outcome = try? await supabase.rpc("broadcast_status", params: ["bid": id]).execute().value {
                    result = r
                    if r.status == "sent" || r.status == "failed" { break }
                }
            }
            UINotificationFeedbackGenerator().notificationOccurred(result?.status == "sent" ? .success : .error)
        } catch { app.report(error) }
    }
}

/// An iOS-style notification banner for the live preview.
struct NotificationBanner: View {
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("GN")
                .font(.display(13, .heavy))
                .foregroundStyle(Color(hex: 0x0E1216))
                .frame(width: 38, height: 38)
                .background(LinearGradient(colors: [Theme.neon, Color(hex: 0x1B6E8A)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(title).font(.gn(.subheadline, .heavy)).lineLimit(1)
                    Spacer()
                    Text("now").font(.gn(.caption)).foregroundStyle(Color(hex: 0xB8C2CB))
                }
                Text(message).font(.gn(.subheadline)).lineLimit(4)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}

/// Lays chips out left to right, wrapping to new lines.
struct FlowChips: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
