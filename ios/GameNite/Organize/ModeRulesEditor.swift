import SwiftUI

/// Rules for one of the new games. Same building blocks as the Sardines editor, so it works
/// inside a Form and on the Rules tab.
struct ModeRulesEditor: View {
    @Binding var config: GameConfig
    /// Size of the game area, to show the last circle in feet.
    let radiusM: Int
    /// Before the game exists you pick a number of zones. After that they're counted on the map.
    var picksZoneCount = false

    var body: some View {
        Group {
            switch config.mode {
            case .curfew: curfew
            case .hotZone: hotZone
            case .sardines, .unknown: EmptyView()
            }
            Section {
                Stepper("Capacity: \(config.capacity)", value: $config.capacity, in: max(4, config.minPlayers)...50)
                Stepper("Minimum players: \(config.minPlayers)", value: $config.minPlayers, in: 2...config.capacity)
            } header: {
                SectionLabel(text: "Players")
            }
        }
        .tint(Theme.neon)
    }

    @ViewBuilder
    private var curfew: some View {
        Section {
            Stepper("Hunters at the start: \(config.hunters)", value: $config.hunters, in: 1...8)
            LabeledPicker("Chosen by", selection: $config.method) {
                Text("Random").tag("random")
                Text("Organizer picks").tag("manual")
                Text("Volunteers").tag("volunteer")
            }
            Toggle("Head start", isOn: $config.headStart)
            if config.headStart {
                Stepper("Head start: \(config.headStartMin) min", value: $config.headStartMin, in: 1...15)
            }
            note("Runners who get tagged become hunters.")
        } header: {
            SectionLabel(text: "Hunters")
        }
        Section {
            Stepper("Game length: \(config.durationMin) min", value: $config.durationMin, in: 5...120, step: 5)
            Stepper("Last circle: \(GameSetup.feet(GameSetup.lightEndM(radiusM: radiusM, pct: config.lightEndPct))) from its center",
                    value: $config.lightEndPct, in: 20...90)
            note("The light starts as the whole game area, then shrinks to this size.")
            Stepper("Hint every \(config.hintEveryMin) min", value: $config.hintEveryMin, in: 1...10)
            note("Hunters see a circle around one runner for a minute. It never says who.")
            Stepper("Lantern spots: \(config.lanternSpots)", value: $config.lanternSpots, in: 1...10)
            note("Three lanterns light up during the game. Runners who reach one stay out of the hints for a while, until its spots run out.")
        } header: {
            SectionLabel(text: "Light, hints & lanterns")
        }
    }

    @ViewBuilder
    private var hotZone: some View {
        Section {
            Stepper("Game length: \(config.durationMin) min", value: $config.durationMin, in: 5...120, step: 5)
            Toggle("Head start", isOn: $config.headStart)
            if config.headStart {
                Stepper("Head start: \(config.headStartMin) min", value: $config.headStartMin, in: 1...15)
                note("Time for both teams to spread out before zones count.")
            }
        } header: {
            SectionLabel(text: "Timing")
        }
        Section {
            if picksZoneCount {
                Stepper("Zones: \(config.zones)", value: $config.zones, in: ZoneLayout.countRange)
                note("You place them on the map after you create the game.")
            }
            Stepper("Zone size: \(Dist.text(config.zoneRadiusM * 2)) across", value: $config.zoneRadiusM, in: 10...50, step: 5)
            Stepper("Seconds to take a zone: \(config.takeS)", value: $config.takeS, in: 10...60, step: 5)
            note("The team with more players inside has to stay ahead this long.")
            Stepper("Hot zone points: \(config.multiplier) times", value: $config.multiplier, in: 2...5)
        } header: {
            SectionLabel(text: "Zones")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.gn(.caption)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
