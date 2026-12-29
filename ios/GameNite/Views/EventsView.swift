import SwiftUI
import VisionKit

/// Events: the next game as a full-bleed 3D-map hero, code entry, and what else
/// is coming up. GAME NITE is big when the page opens and collapses into a slim
/// header as you scroll.
struct EventsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var code = ""
    @State private var codeError: String?
    @State private var detail: Game?
    @State private var scanning = false
    @State private var offset: CGFloat = 0
    @FocusState private var codeFocused: Bool

    private var hero: Game? { EventsLogic.hero(games: app.games, current: app.current) }
    private var others: [Game] { EventsLogic.others(games: app.games, hero: hero) }
    /// 0 = page just opened, 1 = big title fully scrolled away.
    private var collapse: CGFloat { min(1, max(0, (offset - 40) / 140)) }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MegaTitle(lines: ["GAME", "NITE"])
                        .scaleEffect(reduceMotion ? 1 : 1 - collapse * 0.12, anchor: .bottomLeading)
                        .opacity(1 - collapse)
                        .padding(.top, 8)

                    if let hero {
                        HeroGameCard(game: hero, inGame: app.current?.id == hero.id) {
                            if app.current?.id == hero.id { app.selectedTab = .game } else { detail = hero }
                        }
                    } else {
                        emptyState
                    }

                    codeBar

                    if !others.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Also coming up").font(.display(17, .bold))
                            ForEach(others) { game in
                                Button { detail = game } label: { GameRow(game: game) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                offset = y
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await app.loadGames() }

            slimHeader
                .opacity(collapse)
                .allowsHitTesting(collapse > 0.5)
        }
        .background(Theme.bg)
        .sheet(item: $detail) { game in EventDetailView(game: game) }
        .sheet(isPresented: $scanning) {
            QRScannerSheet { scanned in
                scanning = false
                Task { await open(scanned) }
            }
        }
        .onChange(of: app.pendingCode) { _, new in
            guard let new else { return }
            app.pendingCode = nil
            Task { await open(new) }
        }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demoModesDetail") { detail = app.games.first }
            #endif
            if let pending = app.pendingCode {
                app.pendingCode = nil
                await open(pending)
            }
        }
    }

    // MARK: Pieces

    private var slimHeader: some View {
        HStack {
            Text("GAME NITE")
                .font(.display(22, .heavy))
                .kerning(-0.6)
                .foregroundStyle(.clear)
                .overlay { FlowGradient(duration: 8).mask(Text("GAME NITE").font(.display(22, .heavy)).kerning(-0.6)) }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(Theme.bg.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.surface2).frame(height: 1) }
        .accessibilityHidden(true)
    }

    private var codeBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("", text: $code, prompt: Text("Have a code?").foregroundStyle(Theme.muted))
                    .font(.gn(.body, .semibold))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($codeFocused)
                    .submitLabel(.go)
                    .onSubmit { Task { await open(code) } }
                if code.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button { scanning = true } label: {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .foregroundStyle(Theme.neon)
                            .background(Theme.neon.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel("Scan the game's QR code")
                } else {
                    Button { Task { await open(code) } } label: {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 17, weight: .bold))
                            .frame(width: 40, height: 40)
                            .foregroundStyle(Theme.ctaInk)
                            .background(Theme.neon, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel("Open game")
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(minHeight: 52)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(codeFocused ? Theme.neon : Theme.line, lineWidth: 1))
            .animation(.snappy, value: code.isEmpty)
            if let codeError {
                Text(codeError).font(.gn(.footnote)).foregroundStyle(Theme.crit)
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "map")
                .font(.system(size: 28))
                .foregroundStyle(Theme.neon)
            Text("No game nights yet").font(.display(22, .bold))
            Text("Got a code from an organizer? Enter it below or scan their QR code.")
                .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func open(_ raw: String) async {
        codeError = nil
        codeFocused = false
        if let game = await app.game(withCode: raw) {
            detail = game
            code = ""
        } else {
            codeError = "No game uses that code. Check it with the organizer."
        }
    }
}

// MARK: - Hero card (layout A: full-bleed 3D map)

struct HeroGameCard: View {
    let game: Game
    let inGame: Bool
    let action: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            GameMapArt(game: game)
            LinearGradient(stops: [.init(color: Theme.bg.opacity(0), location: 0.28),
                                   .init(color: Theme.bg.opacity(0.94), location: 0.74)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 6) {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(EventsLogic.status(game, now: ctx.date).uppercased())
                        .font(.text(11, .heavy))
                        .tracking(0.8)
                        .foregroundStyle(Theme.ctaInk)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(game.status.heroTint, in: Capsule())
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                Text(game.title)
                    .font(.display(28, .heavy, relativeTo: .title1))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                Text([game.locationName.isEmpty ? nil : game.locationName, game.whenText].compactMap { $0 }.joined(separator: " · "))
                    .font(.gn(.subheadline)).foregroundStyle(Color(hex: 0xC9D1D9))
                Text(game.mode == .unknown ? GameMode.updateText : "\(game.mode.name) · up to \(game.config.capacity) players · 13+")
                    .font(.gn(.caption)).foregroundStyle(Theme.muted)
                Button(action: action) {
                    Text(inGame ? "Go to game" : (game.status.isJoinable ? "Join game" : "In progress"))
                }
                .buttonStyle(.cta)
                .disabled(!inGame && !game.status.isJoinable)
                .padding(.top, 6)
            }
            .padding(18)
        }
        .frame(height: 420)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(color: Theme.neon.opacity(0.45), radius: 20, y: 10)
        .contentShape(RoundedRectangle(cornerRadius: 26))
        .onTapGesture(perform: action)
        .accessibilityElement(children: .contain)
    }
}

struct GameRow: View {
    let game: Game

    var body: some View {
        HStack(spacing: 12) {
            GameMapArt(game: game, distance: 700)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(game.title).font(.gn(.subheadline, .bold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text([game.mode == .unknown ? nil : game.mode.name, game.whenText, game.locationName.isEmpty ? nil : game.locationName].compactMap { $0 }.joined(separator: " · "))
                    .font(.gn(.caption)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if game.status == .draft {
                TimelineView(.periodic(from: .now, by: 60)) { ctx in
                    Text(EventsLogic.short(game, now: ctx.date))
                        .font(.display(15, .bold).monospacedDigit())
                        .foregroundStyle(Theme.neon)
                }
            } else {
                Pill(text: game.status == .lobby ? "Lobby" : game.status.label, tint: game.status.tint)
            }
        }
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.surface2, lineWidth: 1))
    }
}

extension GameStatus {
    /// Solid pill color on top of the hero map.
    var heroTint: Color {
        switch self {
        case .lobby: Theme.ok
        case .preparing, .active: Theme.neon
        case .paused: Theme.warn
        case .terminated: Theme.crit
        default: Theme.ice
        }
    }
}

// MARK: - Logic (pure, tested)

enum EventsLogic {
    /// The game to feature: the one you're in, else a live or lobby-open game,
    /// else the soonest upcoming one.
    static func hero(games: [Game], current: Game?) -> Game? {
        if let current, !current.status.isOver { return current }
        if let live = games.first(where: { [.preparing, .active, .paused, .lobby].contains($0.status) }) { return live }
        return games
            .filter { $0.status == .draft }
            .sorted { ($0.startsAt ?? .distantFuture) < ($1.startsAt ?? .distantFuture) }
            .first
    }

    static func others(games: [Game], hero: Game?) -> [Game] {
        games
            .filter { $0.id != hero?.id && !$0.status.isOver }
            .sorted { ($0.startsAt ?? .distantFuture) < ($1.startsAt ?? .distantFuture) }
    }

    /// "Live now", "Lobby open", "Starts in 1d 4h", "Starts in 2h 15m", "Starts in 12:30".
    static func status(_ game: Game, now: Date) -> String {
        switch game.status {
        case .preparing, .active: return "Live now"
        case .paused: return "Paused"
        case .lobby: return "Lobby open"
        case .finished: return "Finished"
        case .terminated: return "Stopped"
        case .draft:
            guard game.kind != "instant", let start = game.startsAt else { return "Upcoming" }
            return startsIn(start.timeIntervalSince(now))
        }
    }

    /// Compact "in 4h" / "in 2d" for list rows.
    static func short(_ game: Game, now: Date) -> String {
        guard let start = game.startsAt, game.kind != "instant" else { return "Soon" }
        let s = Int(start.timeIntervalSince(now))
        if s <= 0 { return "Soon" }
        if s >= 86_400 { return "in \(s / 86_400)d" }
        if s >= 3_600 { return "in \(s / 3_600)h" }
        return "in \(max(1, s / 60))m"
    }

    static func startsIn(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.down))
        if s <= 0 { return "Starting soon" }
        let d = s / 86_400, h = (s % 86_400) / 3_600, m = (s % 3_600) / 60
        if d > 0 { return "Starts in \(d)d \(h)h" }
        if h > 0 { return "Starts in \(h)h \(m)m" }
        return String(format: "Starts in %d:%02d", m, s % 60)
    }
}

// MARK: - QR scanning

struct QRScannerSheet: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    QRScanner(onCode: onCode)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "camera.metering.unknown")
                            .font(.system(size: 40))
                            .foregroundStyle(Theme.neon)
                        Text("Scanning isn't available")
                            .font(.gn(.headline))
                        Text("Allow camera access for Game Nite in Settings, or type the game code instead.")
                            .font(.gn(.subheadline))
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.bg)
                }
            }
            .navigationTitle("Scan game code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in items {
                if case .barcode(let code) = item, let payload = code.payloadStringValue {
                    done = true
                    scanner.stopScanning()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onCode(payload)
                    return
                }
            }
        }
    }
}
