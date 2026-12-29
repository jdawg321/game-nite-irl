import SwiftUI

/// Pick a game, and for the new ones say about how many people are coming.
struct GamePickerView: View {
    /// The setup it opens with. Using the same game and count again changes nothing.
    let current: GameSetup
    var onUse: (GameSetup) -> Void

    @State private var mode: GameMode
    @State private var players: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    init(current: GameSetup, onUse: @escaping (GameSetup) -> Void) {
        self.current = current
        self.onUse = onUse
        _mode = State(initialValue: current.mode)
        _players = State(initialValue: current.players)
    }

    private var suggestion: GameSetup { .suggested(mode, players: players) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Pick a game")
                    .font(.display(30, .bold, relativeTo: .largeTitle))
                    .accessibilityAddTraits(.isHeader)
                ForEach(GameMode.playable, id: \.self) { card($0) }
                if let summary = suggestion.summary { count(summary) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .animation(.snappy, value: mode)
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .safeAreaInset(edge: .bottom) {
            Button("Use \(mode.name)") {
                onUse(mode == current.mode && players == current.players ? current : suggestion)
            }
            .buttonStyle(.cta)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Theme.bg)
        }
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: mode)
    }

    private func card(_ m: GameMode) -> some View {
        let on = m == mode
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return Button { mode = m } label: {
            row {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(m.name).font(.display(18, .bold))
                        if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.neon) }
                    }
                    Text(m.pitch).font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(m.bestWith).font(.gn(.footnote, .bold)).foregroundStyle(Theme.ink.opacity(0.8))
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .background(on ? Theme.neonSoft : Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(on ? Theme.neon : Theme.line, lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(m.name). \(m.pitch) Best with \(m.bestWith) players.")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func count(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CountStepper(title: "About how many?", value: $players, range: GameSetup.playerRange, noun: "players")
            Text(summary).font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// A title with big minus and plus buttons around a number. Hold a button to keep counting.
struct CountStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let noun: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        row {
            Text(title).font(.display(18, .bold)).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                button("minus", by: -1)
                Text("\(value)").font(.display(22, .bold).monospacedDigit()).frame(minWidth: 34)
                    .contentTransition(.numericText())
                button("plus", by: 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(value) \(noun)")
        .accessibilityAdjustableAction { change($0 == .increment ? 1 : -1) }
    }

    private func change(_ by: Int) {
        guard range.contains(value + by) else { return }
        withAnimation(.snappy(duration: 0.15)) { value += by }
    }

    private func button(_ icon: String, by: Int) -> some View {
        Button { change(by) } label: {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .disabled(!range.contains(value + by))
        .opacity(range.contains(value + by) ? 1 : 0.4)
    }
}
