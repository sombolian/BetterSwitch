import SwiftUI

// Settings are stock macOS controls on glass blocks. Stock switches, sliders
// and menus already are Liquid Glass, follow the system accent and are
// accessible, so nothing here redraws them.

/// A titled block of rows.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary).padding(.leading, 16)
            }
            VStack(spacing: 0) { content }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .glassBlock()
            if let footer {
                Text(footer).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
        }
    }
}

/// One line: a label, an optional explanation, and any control.
struct SettingsRow<Control: View>: View {
    var label: String
    var detail: String?
    var symbol: String?
    @ViewBuilder var control: Control

    init(_ label: String, detail: String? = nil, symbol: String? = nil, @ViewBuilder control: () -> Control) {
        self.label = label
        self.detail = detail
        self.symbol = symbol
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary).frame(width: 22).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(minHeight: Glass.rowHeight - 4)
    }
}

struct SettingsDivider: View {
    var body: some View { Divider().opacity(0.6).padding(.horizontal, 16) }
}

struct ToggleRow: View {
    var label: String
    var detail: String?
    @Binding var isOn: Bool

    init(_ label: String, _ isOn: Binding<Bool>, detail: String? = nil) {
        self.label = label
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        SettingsRow(label, detail: detail) {
            Toggle(label, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct SliderRow: View {
    var label: String
    var detail: String?
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var format: (Double) -> String

    init(_ label: String, _ value: Binding<Double>, in range: ClosedRange<Double>, step: Double = 1,
         detail: String? = nil, format: @escaping (Double) -> String = { "\(Int($0.rounded()))" }) {
        self.label = label
        self.detail = detail
        _value = value
        self.range = range
        self.step = step
        self.format = format
    }

    /// Rounds in the binding, because a stepped Slider draws tick marks.
    private var stepped: Binding<Double> {
        Binding(get: { value }, set: { new in
            let rounded = range.lowerBound + ((new - range.lowerBound) / step).rounded() * step
            value = min(range.upperBound, max(range.lowerBound, rounded))
        })
    }

    var body: some View {
        SettingsRow(label, detail: detail) {
            HStack(spacing: 10) {
                Slider(value: stepped, in: range).controlSize(.small).frame(width: 150)
                    .accessibilityLabel(label).accessibilityValue(format(value))
                Text(format(value)).font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
        }
    }
}

struct ChoiceRow<Value: Hashable>: View {
    var label: String
    var detail: String?
    @Binding var value: Value
    var choices: [(Value, String)]

    init(_ label: String, _ value: Binding<Value>, _ choices: [(Value, String)], detail: String? = nil) {
        self.label = label
        self.detail = detail
        _value = value
        self.choices = choices
    }

    var body: some View {
        SettingsRow(label, detail: detail) {
            Picker(label, selection: $value) {
                ForEach(choices, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden().pickerStyle(.menu).systemGlassButton().fixedSize()
        }
    }
}

struct ActionRow: View {
    var label: String
    var detail: String?
    var button: String
    var action: () -> Void

    init(_ label: String, detail: String? = nil, button: String, action: @escaping () -> Void) {
        self.label = label
        self.detail = detail
        self.button = button
        self.action = action
    }

    var body: some View {
        SettingsRow(label, detail: detail) { Button(button, action: action).systemGlassButton() }
    }
}
