// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import SwiftUI

/// Same szarości o równych składowych RGB, żeby interfejs nie wpływał na ocenę kolorów nagrania.
enum Theme {
    static let window = Color(white: 0.115)
    static let panel = Color(white: 0.145)
    static let control = Color(white: 0.21)
    static let line = Color(white: 0.235)
    static let text = Color(white: 0.92)
    static let secondary = Color(white: 0.64)
    static let selected = Color(white: 0.86)
    static let onSelected = Color(white: 0.08)
    /// Tło podglądu; ta sama wartość trafia do shadera.
    static let previewLevel = 0.055

    // Jedyne barwy w programie: serie wykresu.
    static let rawSeries = Color(red: 0.851, green: 0.349, blue: 0.149)
    static let repairedSeries = Color(red: 0.224, green: 0.529, blue: 0.898)
}

struct ActionButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: prominent ? .semibold : .regular))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, compact ? 9 : 14)
            .frame(minHeight: compact ? 22 : 28)
            .foregroundStyle(prominent ? Theme.onSelected : Theme.text)
            .background(prominent ? Theme.selected : Theme.control, in: RoundedRectangle(cornerRadius: 6))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// Przełącznik i pole wyboru bez barwy akcentu systemu.
struct NeutralToggleStyle: ToggleStyle {
    var checkbox = false
    /// Ukryta etykieta zostaje dla czytnika ekranu.
    var showsLabel = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 7) {
                if checkbox {
                    RoundedRectangle(cornerRadius: 3.5).fill(configuration.isOn ? Theme.selected : Theme.control).frame(width: 14, height: 14)
                        .overlay {
                            if configuration.isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onSelected) }
                        }
                    if showsLabel { configuration.label }
                } else {
                    configuration.label
                    Capsule().fill(configuration.isOn ? Theme.selected : Theme.control).frame(width: 30, height: 17)
                        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                            Circle().fill(configuration.isOn ? Theme.onSelected : Theme.secondary).padding(3)
                        }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Rząd wykluczających się opcji.
struct ChoiceRow<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let active = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(.system(size: 12, weight: active ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .foregroundStyle(active ? Theme.onSelected : Theme.text)
                        .background(active ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.control, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    var range = 0.0...1.0
    let display: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).foregroundStyle(Theme.secondary)
                Spacer()
                Text(display).monospacedDigit()
            }
            .font(.system(size: 12))
            LevelSlider(value: $value, range: range)
                .accessibilityLabel(title)
                .accessibilityValue(display)
        }
    }
}

/// Suwak bez barwy akcentu systemu.
struct LevelSlider: View {
    @Binding var value: Double
    var range = 0.0...1.0
    /// Wyróżniony fragment toru, np. zakres In/Out.
    var highlight: ClosedRange<Double>?

    var body: some View {
        GeometryReader { area in
            let span = max(area.size.width - 14, 1)
            let position = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.control).frame(height: 4)
                Capsule().fill(Theme.secondary).frame(width: 7 + span * position, height: 4)
                if let highlight {
                    let scale = span / (range.upperBound - range.lowerBound)
                    Capsule().fill(Theme.text).frame(width: max((highlight.upperBound - highlight.lowerBound) * scale, 2), height: 8)
                        .offset(x: 7 + (highlight.lowerBound - range.lowerBound) * scale)
                }
                Circle().fill(Theme.selected).frame(width: 14, height: 14).offset(x: span * position)
            }
            .frame(height: area.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let fraction = min(max((drag.location.x - 7) / span, 0), 1)
                value = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
            })
        }
        .frame(height: 16)
        .accessibilityElement()
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            value = min(max(value + (direction == .increment ? step : -step), range.lowerBound), range.upperBound)
        }
    }
}

@MainActor enum Format {
    static func number(_ value: Double, _ digits: Int = 1) -> String { localized(String(format: "%.\(digits)f", value)) }
    static func percent(_ value: Double, _ digits: Int = 0) -> String { tr("unit.percent", number(value * 100, digits)) }
    static func time(_ seconds: Double) -> String {
        let tenths = Int((max(seconds, 0) * 10).rounded(.down))
        return String(format: "%d:%02d", tenths / 600, tenths / 10 % 60) + number(Double(tenths % 10) / 10).dropFirst()
    }
    static func rate(_ value: Double) -> String { tr("unit.fps", number(value, 0)) }
    /// Tylko separator dziesiętny; grupowanie tysięcy myliłoby się z nim w wymiarach w pikselach.
    static func localized(_ number: String) -> String {
        number.replacingOccurrences(of: ".", with: Localizer.shared.language.locale.decimalSeparator ?? ".")
    }
    static func duration(_ seconds: Double) -> String {
        seconds < 60 ? tr("unit.seconds", "\(Int(seconds / 5) * 5 + 5)") : tr("unit.minutes", "\(Int((seconds / 60).rounded(.up)))")
    }
    static func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? number(Double(bytes) / 1e9) + " GB" : number(Double(bytes) / 1e6, 0) + " MB"
    }
}
