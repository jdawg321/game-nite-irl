import SwiftUI

/// The building blocks of the Curfew and Hot Zone rules: a card with a heading and rows in it.
/// They look the same inside a Form and on the Rules tab.
struct RuleCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.display(18, .bold)).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Theme.ink)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            // Several buttons in one Form row: without this a tap anywhere presses all of them.
            .buttonStyle(.borderless)
            .id(title)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}

/// A thin line between the rows of a card.
struct RuleLine: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1).accessibilityHidden(true) }
}

/// Small print under a row.
struct RuleNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.gn(.subheadline)).foregroundStyle(Theme.ink.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A title with big minus and plus buttons around a value. Hold a button to keep counting.
struct RuleStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    var titleFont = Font.gn(.body, .semibold)
    /// What the number measures, under the title.
    var detail: String?
    /// How the value reads, like "4 min".
    var text: (Int) -> String = { "\($0)" }
    /// How VoiceOver says it, when that's different.
    var spoken: ((Int) -> String)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        row {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(titleFont).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.gn(.footnote)).foregroundStyle(Theme.ink.opacity(0.75)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                button("minus", up: false)
                Text(text(value)).font(.display(17, .bold).monospacedDigit()).lineLimit(1).fixedSize()
                    .frame(minWidth: 30)
                    .contentTransition(.numericText())
                button("plus", up: true)
            }
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue((spoken ?? text)(value))
        .accessibilityAdjustableAction { change(up: $0 == .increment) }
    }

    /// The next value, or nil at the end. A saved value outside the range can still step back in.
    static func next(_ value: Int, up: Bool, step: Int, range: ClosedRange<Int>) -> Int? {
        if up { return value < range.upperBound ? min(max(value + step, range.lowerBound), range.upperBound) : nil }
        return value > range.lowerBound ? max(min(value - step, range.upperBound), range.lowerBound) : nil
    }

    private func change(up: Bool) {
        guard enabled, let new = Self.next(value, up: up, step: step, range: range) else { return }
        withAnimation(.snappy(duration: 0.15)) { value = new }
    }

    private func button(_ icon: String, up: Bool) -> some View {
        let possible = Self.next(value, up: up, step: step, range: range) != nil
        return Button { change(up: up) } label: {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(!possible)
        .opacity(possible && enabled ? 1 : 0.4)
    }
}

/// Two or three choices side by side.
struct RuleChoice<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, text: String)]
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        // Long names get a line each at large text sizes.
        let stacked = typeSize.isAccessibilitySize && options.contains { $0.text.count > 3 }
        let row = stacked ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        row {
            ForEach(options, id: \.value) { option in
                let on = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.text)
                        .font(.gn(.subheadline, on ? .heavy : .bold))
                        .foregroundStyle(on ? Theme.ctaInk : Theme.ink)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(on ? Theme.neon : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.ctaInk, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .opacity(enabled ? 1 : 0.5)
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A switch with a line about what it does.
struct RuleSwitch: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.gn(.body, .bold))
                Text(detail).font(.gn(.footnote)).foregroundStyle(Theme.ink.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Theme.neon)
        .frame(minHeight: 48)
    }
}
