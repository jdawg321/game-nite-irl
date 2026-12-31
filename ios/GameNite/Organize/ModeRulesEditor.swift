import SwiftUI

/// Rules for Curfew and Hot Zone, as cards. Works inside a Form and on the Rules tab.
struct ModeRulesEditor: View {
    @Binding var config: GameConfig
    /// Size of the game area, to show the last circle in feet.
    let radiusM: Int
    /// Before the game exists you pick a number of spots. After that they're counted on the map.
    var isNew = false

    var body: some View {
        Group {
            switch config.mode {
            case .curfew: curfew
            case .hotZone: hotZone
            case .sardines, .unknown: EmptyView()
            }
        }
        .tint(Theme.neon)
        .animation(.snappy, value: config)
    }

    // MARK: Curfew

    @ViewBuilder
    private var curfew: some View {
        RuleCard(title: "When a runner is tagged") {
            RuleChoice(label: "When a runner is tagged", selection: $config.onTag,
                       options: [("join", "Joins the hunters"), ("jail", "Goes to jail")])
            RuleNote(config.hasJail
                     ? "They wait in jail until a free runner reaches it. Each rescue frees one person."
                     : "They hunt with everyone else until nobody is left.")
            if config.hasJail, isNew {
                RuleNote("The jail is at the start point. You can move it after you create the game.")
            }
        }
        RuleCard(title: "Extras") {
            RuleLine()
            RuleSwitch(title: "Shrinking light", detail: "The play area closes in, so the game keeps moving.",
                       isOn: $config.lightShrinks)
            if config.lightShrinks {
                RuleStepper(title: "Last circle", value: $config.lightEndPct, range: 20...90, detail: "From its center", text: lastCircle,
                            spoken: { "\(lastCircle($0)) from its center" })
            }
            RuleLine()
            RuleSwitch(title: "Hints", detail: config.lanterns
                       ? "Stays on while lanterns are on."
                       : "Hunters get a rough circle around one runner every few minutes.", isOn: $config.hints)
                .disabled(config.lanterns)
            if config.hints {
                RuleStepper(title: "One every", value: $config.hintEveryMin, range: 1...10, text: Self.minutes, spoken: Self.spokenMinutes)
            }
            RuleLine()
            RuleSwitch(title: "Lanterns", detail: "Runners who reach one stay out of the hints for a while. Turns hints on too.",
                       isOn: $config.lanterns)
            if config.lanterns {
                RuleStepper(title: "Runners per lantern", value: $config.lanternSpots, range: 1...10)
            }
        }
        RuleCard(title: "Hunters") {
            RuleStepper(title: "At the start", value: $config.hunters, range: 1...8,
                        spoken: { $0 == 1 ? "1 hunter" : "\($0) hunters" })
            RuleNote(Self.hunterAdvice(jail: config.hasJail))
            RuleLine()
            LabeledPicker("Chosen by", selection: $config.method) {
                Text("Random").tag("random")
                Text("Organizer picks").tag("manual")
                Text("Volunteers").tag("volunteer")
            }
            .font(.gn(.body, .semibold))
            .frame(minHeight: 48)
        }
        gameCard(headStart: "Runners get this long to spread out before the hunters go.")
    }

    static func hunterAdvice(jail: Bool) -> String {
        jail ? "About 1 for every 4 players, because runners get back out."
             : "About 1 for every 6 players."
    }

    private func lastCircle(_ pct: Int) -> String {
        GameSetup.feet(GameSetup.lightEndM(radiusM: radiusM, pct: pct))
    }

    // MARK: Hot Zone

    @ViewBuilder
    private var hotZone: some View {
        RuleCard(title: "Zones") {
            HStack(spacing: 16) {
                Text("Live at once").font(.gn(.body, .semibold)).accessibilityHidden(true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RuleChoice(label: "Zones live at once", selection: $config.zonesLive, options: [(2, "2"), (3, "3")])
                    .frame(maxWidth: 150)
            }
            RuleLine()
            RuleStepper(title: "Each stays open", value: $config.zoneOpenMin, range: 2...10, text: Self.minutes, spoken: Self.spokenMinutes)
            if !GameSetup.zonesMove(config) {
                Label("The game ends before a zone can move. Make it longer, or keep zones open for less time.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.gn(.footnote, .semibold)).foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isNew {
                RuleLine()
                RuleStepper(title: "Spots on the map", value: $config.zones, range: ZoneLayout.countRange)
            }
            RuleNote("You place the spots. Zones only ever open on one of them.")
        }
        RuleCard(title: "Taking a zone") {
            RuleStepper(title: "Time alone inside", value: $config.takeS, range: 5...60, step: 5, text: { "\($0) sec" },
                        spoken: { "\($0) seconds" })
            RuleNote("One team has to be the only one inside for this long. If both teams are there, they tap for it.")
            RuleLine()
            RuleStepper(title: "Zone size", value: $config.zoneRadiusM, range: 10...50, step: 5, detail: "Across",
                        text: { Dist.text($0 * 2) }, spoken: { "\(Dist.text($0 * 2)) across" })
        }
        gameCard(headStart: "Both teams get this long to spread out before zones count.")
    }

    // MARK: Both

    private func gameCard(headStart: String) -> some View {
        RuleCard(title: "Game") {
            RuleLine()
            RuleStepper(title: "Game length", value: $config.durationMin, range: 5...120, step: 5, text: Self.minutes, spoken: Self.spokenMinutes)
            RuleLine()
            RuleSwitch(title: "Head start", detail: headStart, isOn: $config.headStart)
            if config.headStart {
                RuleStepper(title: "How long", value: $config.headStartMin, range: 1...15, text: Self.minutes, spoken: Self.spokenMinutes)
            }
            RuleLine()
            RuleStepper(title: "Minimum players", value: $config.minPlayers, range: 2...max(2, config.capacity))
            RuleLine()
            RuleStepper(title: "Most players", value: $config.capacity, range: max(4, config.minPlayers)...50)
        }
    }

    private static func minutes(_ n: Int) -> String { "\(n) min" }
    private static func spokenMinutes(_ n: Int) -> String { n == 1 ? "1 minute" : "\(n) minutes" }
}
