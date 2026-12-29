import CoreImage.CIFilterBuiltins
import SwiftUI

struct GameView: View {
    @Environment(AppState.self) private var app

    /// Each game has its own live screen and results.
    @ViewBuilder
    private func live(_ game: Game) -> some View {
        switch game.mode {
        case .curfew: CurfewGameView(game: game)
        case .hotZone: HotZoneGameView(game: game)
        case .sardines, .unknown: LiveGameView(game: game)
        }
    }

    @ViewBuilder
    private func results(_ game: Game) -> some View {
        switch game.mode {
        case .curfew: CurfewResultsView(game: game)
        case .hotZone: HotZoneResultsView(game: game)
        case .sardines, .unknown:
            if app.revealed.contains(game.id) {
                ResultsView(game: game)
            } else {
                RevealView(game: game)
            }
        }
    }

    var body: some View {
        Group {
            if let game = app.current {
                Group {
                    if game.mode == .unknown {
                        UpdateNeededView(game: game)
                    } else if game.status.isOver {
                        results(game)
                    } else if game.startedAt != nil || [.preparing, .active, .paused].contains(game.status) {
                        live(game)
                    } else {
                        LobbyView(game: game)
                    }
                }
                .animation(.smooth(duration: 0.45), value: game.status)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "figure.walk.motion")
                        .font(.system(size: 44))
                        .foregroundStyle(Theme.neon)
                    Text("You're not in a game").font(.gn(.title3, .bold))
                    Text("Pick a game night on Events, or enter the code from the organizer.")
                        .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                    Button("Browse events") { app.selectedTab = .events }
                        .buttonStyle(.ctaCompact)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg)
        .fullScreenCover(isPresented: Binding(
            get: { app.walkthroughVisible },
            set: { if !$0 { app.showWalkthrough = false } })) {
            if let game = app.current, let walkthrough = app.walkthrough {
                WalkthroughView(game: game, walkthrough: walkthrough,
                                hereCount: app.joinedRoster.filter(\.ready).count,
                                joinedCount: app.joinedRoster.count,
                                finish: app.finishWalkthrough)
            }
        }
        .onChange(of: app.current?.status) { _, _ in
            if !(app.current?.status.isJoinable ?? false) { app.showWalkthrough = false }
        }
    }
}

/// You're in a game this version can't play (joined on another phone, or the app was rolled back).
struct UpdateNeededView: View {
    let game: Game
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.down.app").font(.system(size: 44)).foregroundStyle(Theme.neon)
                .accessibilityHidden(true)
            Text(GameMode.updateText).font(.gn(.title3, .bold))
            Text("\(game.title) needs a newer version of Game Nite. Update the app, then come back here.")
                .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            if game.status.isJoinable {
                Button("Leave game") { Task { await app.leave() } }.buttonStyle(.secondary)
            } else if game.status.isOver {
                Button("Done") { Task { await app.dismissCurrent() } }.buttonStyle(.secondary)
            } else {
                ShieldButton(game: game)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LobbyView: View {
    let game: Game
    @Environment(AppState.self) private var app
    @State private var confirmLeave = false
    @State private var showQR = false
    @State private var hereBusy = false
    @State private var hereMessage: String?

    private var me: Player? { app.me }
    private var players: [Player] { app.joinedRoster }
    private var hereCount: Int { players.filter(\.ready).count }
    private var isHere: Bool { me?.ready ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if game.mode == .hotZone, let team = app.myRole, team.teamName != nil { TeamBadge(team: team) }
                stats
                if !app.location.canTrack { locationCard }
                if game.status == .lobby { actionCard } else { registeredCard }
                roster
                Button("Leave game") { confirmLeave = true }
                    .font(.gn(.footnote, .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .refreshable { await app.loadCurrent() }
        .confirmationDialog("Leave \(game.title)?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave game", role: .destructive) { Task { await app.leave() } }
        }
        .sheet(isPresented: $showQR) { InviteSheet(game: game) }
        .sensoryFeedback(.success, trigger: isHere) { old, new in !old && new }
    }

    // MARK: Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Pill(text: (game.status == .lobby ? "Lobby open · " : "Registered · ") + game.joinCode,
                 tint: game.status == .lobby ? Theme.ok : Theme.neon)
            Text(game.title)
                .font(.display(32, .heavy, relativeTo: .largeTitle))
                .foregroundStyle(Theme.ink)
            Text("\(game.mode.name) · \(game.locationName.isEmpty ? "Location TBA" : game.locationName) · \(game.whenText)")
                .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
            GettingThereButtons(game: game).padding(.top, 6)
        }
        .padding(.top, 8)
    }

    private var stats: some View {
        HStack(spacing: 8) {
            stat("\(players.count)", "joined")
            stat("\(hereCount)", "here")
            stat("\(game.config.minPlayers)", "needed to start")
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.display(26, .heavy)).foregroundStyle(Theme.neon).monospacedDigit()
            Text(label).font(.gn(.caption)).foregroundStyle(Theme.muted)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private var actionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isHere {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(Theme.ok)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("You're here").font(.display(22, .bold))
                        Text("Hang tight. The organizer starts the game.")
                            .font(.gn(.footnote)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Not here") { Task { await app.setReady(false) } }
                        .font(.gn(.footnote, .semibold))
                        .foregroundStyle(Theme.muted)
                }
            } else {
                Text("At the start point? Tap Here so the organizer knows you're ready.")
                    .font(.gn(.subheadline)).foregroundStyle(Theme.muted)
                Button {
                    Task { await tapHere() }
                } label: {
                    Text(hereBusy ? "Checking your location…" : "Here")
                        .font(.display(hereBusy ? 18 : 24, .heavy))
                        .frame(minHeight: 40)
                }
                .buttonStyle(.cta)
                .disabled(hereBusy)
                if let hereMessage {
                    Label(hereMessage, systemImage: "location.slash")
                        .font(.gn(.footnote, .semibold))
                        .foregroundStyle(Theme.warn)
                }
            }
            HStack(spacing: 8) {
                if game.config.method == "volunteer" {
                    PillButton(title: me?.volunteer == true ? "Volunteering ✓" : (game.mode == .curfew ? "Volunteer to hunt" : "Volunteer to hide"),
                               filled: me?.volunteer == true) {
                        Task { await app.setVolunteer(!(me?.volunteer ?? false)) }
                    }
                }
                PillButton(title: "Invite", systemImage: "qrcode") { showQR = true }
                PillButton(title: "How to play", systemImage: "play.fill") { app.openWalkthrough() }
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(isHere ? Theme.ok.opacity(0.6) : Theme.line, lineWidth: 1))
        .animation(.snappy, value: isHere)
    }

    private var registeredCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("You're on the list").font(.display(20, .bold))
            Text("The lobby opens before the game. Come back then and tap Here at the start point.")
                .font(.gn(.footnote)).foregroundStyle(Theme.muted)
            HStack(spacing: 8) {
                PillButton(title: "Invite friends", systemImage: "qrcode") { showQR = true }
                PillButton(title: "How to play", systemImage: "play.fill") { app.openWalkthrough() }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var locationCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Allow location", systemImage: "location").font(.gn(.headline))
            Text("Game Nite checks you're at the start point, and during the game shares your location about every \(Int(game.mode.reportInterval)) seconds \(game.mode == .sardines ? "to check finds" : "to keep score"). It stops when the game ends.")
                .font(.gn(.footnote)).foregroundStyle(Theme.muted)
            if app.location.isDenied {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.secondary)
            } else {
                Button("Allow location") { app.location.requestPermission() }
                    .buttonStyle(.cta)
            }
        }
        .panel()
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Players").font(.display(18, .bold))
                Spacer()
                Text("\(players.count) / \(game.config.capacity)")
                    .font(.gn(.caption).monospacedDigit()).foregroundStyle(Theme.muted)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(players.filter(\.ready) + players.filter { !$0.ready }) { p in
                    HStack(spacing: 8) {
                        Avatar(name: p.name, highlighted: p.userId == me?.userId)
                        Text(p.userId == me?.userId ? "You" : p.name)
                            .font(.gn(.subheadline, .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(p.ready ? "HERE" : "Not yet")
                            .font(.text(11, p.ready ? .heavy : .semibold))
                            .foregroundStyle(p.ready ? Theme.ok : Theme.muted)
                    }
                    .padding(10)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.surface2, lineWidth: 1))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(p.name), \(p.ready ? "here" : "not here yet")")
                }
            }
        }
    }

    // MARK: Here

    private func tapHere() async {
        hereMessage = nil
        guard app.location.canTrack else {
            app.location.requestPermission()
            hereMessage = "Allow location so Game Nite can check you're at the start point."
            return
        }
        hereBusy = true
        defer { hereBusy = false }
        await Push.enable()
        guard let fix = await app.location.freshFix() else {
            hereMessage = "Couldn't get a GPS fix. Step into the open and try again."
            return
        }
        if let d = HereCheck.distanceToStart(fix, game), !HereCheck.isHere(distance: d, accuracy: fix.accuracy) {
            hereMessage = "You're \(HereCheck.describe(d)) from the start point."
            return
        }
        await app.setReady(true, fix: fix)
        app.offerWalkthrough()
    }
}

/// The lobby's "Here" rule, shared with the server's set_ready check:
/// within 100 m of the start point, with up to 30 m of GPS uncertainty allowed.
enum HereCheck {
    static let radius: Double = 100
    static let accuracyAllowance: Double = 30

    static func distanceToStart(_ fix: LocationSample, _ game: Game) -> Double? {
        guard let lat = game.startLat, let lng = game.startLng else { return nil }
        return Geo.distance(fix.coordinate, .init(latitude: lat, longitude: lng))
    }

    static func isHere(distance: Double, accuracy: Double) -> Bool {
        distance <= radius + min(max(accuracy, 0), accuracyAllowance)
    }

    static func describe(_ meters: Double) -> String {
        Dist.text(meters)
    }
}

/// Small rounded pill button (Volunteer, Invite).
struct PillButton: View {
    let title: String
    var systemImage: String? = nil
    var filled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.gn(.subheadline, .semibold))
            .foregroundStyle(filled ? Theme.ctaInk : Theme.neon)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(filled ? Theme.neon : Theme.neon.opacity(0.10), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.neon.opacity(filled ? 0 : 0.9), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct Avatar: View {
    let name: String
    var highlighted = false

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.text(12, .bold))
            .frame(width: 30, height: 30)
            .foregroundStyle(highlighted ? Theme.ctaInk : Theme.muted)
            .background(highlighted ? Theme.neon : Theme.surface2, in: Circle())
            .overlay(Circle().strokeBorder(highlighted ? Theme.neon : Theme.line, lineWidth: 1))
    }
}

struct InviteSheet: View {
    let game: Game
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let image = QRCode.image(for: "gamenite://join/\(game.joinCode)") {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(14)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: 260)
                        .accessibilityLabel("QR code for game \(game.joinCode)")
                }
                Text(game.joinCode)
                    .font(.display(34, .bold).monospacedDigit())
                    .foregroundStyle(Theme.neon)
                Text("Friends can scan this or type the code on the Events tab.")
                    .font(.gn(.subheadline)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                ShareLink(item: "Join my Game Nite game with code \(game.joinCode)") {
                    Label("Share code", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.cta)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

enum QRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
