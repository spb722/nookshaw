import NookshawKit
import SwiftUI

// The design's form controls, drawn in SwiftUI rather than left to AppKit: system switches and checkboxes take the
// `AccentColor` only in the key window and draw gray everywhere else (inactive windows, offscreen snapshots). Each keeps
// the native control's VoiceOver role through `accessibilityRepresentation`, and its keyboard focus gets the kit's
// 2-point terracotta ring.

/// `.toggleStyle(.nookSwitch)`: the mock's 42 × 24 switch, sage while on, with a raised cream thumb. The label (if not
/// hidden) sits before it; `.nookSwitch(showsLabel: false)` drops it on every macOS, where `.labelsHidden()` only
/// works on 15 and later. Both tracks are a step deeper than the mock's so they keep 3:1 on the ground and surface,
/// and the cream thumb 3:1 on them (KitContrastTests).
struct NookSwitchStyle: ToggleStyle {
    var showsLabel = true

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            if showsLabel { ToggleLabel(label: configuration.label) }
            Button { configuration.isOn.toggle() } label: { EmptyView() }
                .buttonStyle(SwitchTrack(isOn: configuration.isOn))
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }

    static let onTrack = Theme.swatch(Palette.sage[600])
    static let offTrack = Theme.swatch(Palette.neutral[600])
    static let thumb = Theme.swatch(Palette.neutral[100])
}

extension ToggleStyle where Self == NookSwitchStyle {
    static var nookSwitch: NookSwitchStyle { NookSwitchStyle() }
    static func nookSwitch(showsLabel: Bool) -> NookSwitchStyle { NookSwitchStyle(showsLabel: showsLabel) }
}

private struct SwitchTrack: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        SwitchTrackBody(isOn: isOn, pressed: configuration.isPressed)
    }
}

private struct SwitchTrackBody: View {
    let isOn: Bool
    let pressed: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Pill().fill(isOn ? NookSwitchStyle.onTrack : NookSwitchStyle.offTrack)
            Circle()
                .fill(NookSwitchStyle.thumb)
                .frame(width: 18, height: 18)
                .nookShadow(.sm)
                .padding(3)
        }
        .frame(width: 42, height: 24)
        .brightness(pressed && isEnabled ? -0.06 : 0)
        .overlay(Pill().strokeBorder(Theme.focus, lineWidth: 2).padding(-3).opacity(isFocused ? 1 : 0))
        .contentShape(Pill())
        .opacity(isEnabled ? 1 : 0.45)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isOn)
    }
}

/// `.toggleStyle(.nookCheckbox)`: the mock's rounded square, terracotta with a tick while on (the filled buttons'
/// `accentFill` and `onAccent`, which keep 3:1 on sand where the lighter accent doesn't), an outlined raised square
/// while off, then the label (unless `.nookCheckbox(showsLabel: false)`, as for `.nookSwitch`).
struct NookCheckboxStyle: ToggleStyle {
    var showsLabel = true

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(CheckboxBox(isOn: configuration.isOn, showsLabel: showsLabel))
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
            }
    }
}

extension ToggleStyle where Self == NookCheckboxStyle {
    static var nookCheckbox: NookCheckboxStyle { NookCheckboxStyle() }
    static func nookCheckbox(showsLabel: Bool) -> NookCheckboxStyle { NookCheckboxStyle(showsLabel: showsLabel) }
}

private struct CheckboxBox: ButtonStyle {
    let isOn: Bool
    let showsLabel: Bool

    func makeBody(configuration: Configuration) -> some View {
        CheckboxBody(configuration: configuration, isOn: isOn, showsLabel: showsLabel)
    }
}

private struct CheckboxBody: View {
    let configuration: ButtonStyle.Configuration
    let isOn: Bool
    let showsLabel: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 7) {
            NookCheckboxMark(isOn ? .on : .off, pressed: configuration.isPressed)
            if showsLabel {
                ToggleLabel(label: configuration.label)
                    .foregroundStyle(Theme.text)
                    .opacity(isEnabled ? 1 : 0.45)
            }
        }
        .contentShape(Rectangle())
    }
}

/// `.nookCheckbox`'s box on its own, for a checkbox that isn't a `Toggle`: it can also show a dash for "some of it"
/// (FolderChoices' folder rows). `pressed` is the hosting button's; it reads disabled and focus from the environment.
struct NookCheckboxMark: View {
    enum Mark { case off, on, mixed }

    let mark: Mark
    let pressed: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    init(_ mark: Mark, pressed: Bool = false) {
        self.mark = mark
        self.pressed = pressed
    }

    var body: some View {
        let pressed = pressed && isEnabled
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            if mark == .off {
                shape.fill(pressed ? Theme.text.opacity(0.1) : Theme.surfaceRaised)
                shape.strokeBorder(Theme.textSecondary, lineWidth: 1.5)
            } else {
                shape.fill(pressed ? Theme.accentFillPressed : Theme.accentFill)
                Image(nook: mark == .on ? .check : .minus).nookIcon(size: 12, weight: .heavy)
                    .foregroundStyle(Theme.onAccent)
            }
        }
        // The mock's 20-point box with a 6-point radius.
        .frame(width: 20, height: 20)
        .overlay(shape.strokeBorder(Theme.focus, lineWidth: 2).padding(-3).opacity(isFocused ? 1 : 0))
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// The mock's linear progress bar, drawn in SwiftUI because `ProgressView(value:)` becomes an `NSProgressIndicator`
/// that ignores `.tint` and draws graphite outside the key window (the status menu, offscreen snapshots). A 4-point
/// pill: `accentFill` over the `track`, a pair that keeps 3:1 on each other and the fill 3:1 on every surface (the
/// lighter `accent` doesn't, in light). VoiceOver reads it as "Indexing, 53 percent".
struct NookProgressBar: View {
    /// 0…1; out-of-range values are clamped.
    let value: Double
    let label: String
    var height: CGFloat = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(value: Double, label: String = "Progress", height: CGFloat = 4) {
        self.value = value
        self.label = label
        self.height = height
    }

    /// `NookProgressBar(value: done, total: count)`
    init(value: Double, total: Double, label: String = "Progress", height: CGFloat = 4) {
        self.init(value: total > 0 ? value / total : 0, label: label, height: height)
    }

    private var fraction: Double { value.isFinite ? min(max(value, 0), 1) : 0 }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Pill().fill(Theme.track)
                if fraction > 0 {
                    // At least as wide as it is tall, so a sliver still draws as a round-ended pill.
                    Pill().fill(Theme.accentFill).frame(width: max(height, proxy.size.width * fraction))
                }
            }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The mock's slider: a 6-point `track` with an `accentFill` fill and an 18-point thumb, no tick marks, and optional
/// end labels ("Similar" … "Same"). Drag or click anywhere on it; with keyboard focus the arrow keys move it by `step`.
/// VoiceOver sees a system slider (`accessibilityRepresentation`), so it can adjust it and reads `valueText`. The
/// thumb is an `onAccent` disc ringed in `accentFill`, so its ring keeps 3:1 on the track and its centre on the fill.
struct NookSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    /// What a drag snaps to and an arrow key moves by; nil drags freely and steps by a hundredth of the range.
    var step: Double?
    var minimumLabel: String?
    var maximumLabel: String?
    var valueText: (Double) -> String
    var onEditingChanged: (Bool) -> Void
    @FocusState private var focused: Bool
    @State private var dragging = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ label: String, value: Binding<Double>, in range: ClosedRange<Double> = 0...1, step: Double? = nil,
         minimumLabel: String? = nil, maximumLabel: String? = nil,
         valueText: @escaping (Double) -> String = { $0.formatted(.number.precision(.fractionLength(0...2))) },
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.label = label
        _value = value
        self.range = range
        self.step = step
        self.minimumLabel = minimumLabel
        self.maximumLabel = maximumLabel
        self.valueText = valueText
        self.onEditingChanged = onEditingChanged
    }

    static let trackHeight: CGFloat = 6
    static let thumb: CGFloat = 18

    private var span: Double { range.upperBound - range.lowerBound }
    private var fraction: Double { span > 0 ? min(max((value - range.lowerBound) / span, 0), 1) : 0 }

    var body: some View {
        HStack(spacing: 10) {
            if let minimumLabel { Text(minimumLabel).accessibilityHidden(true) }
            track
            if let maximumLabel { Text(maximumLabel).accessibilityHidden(true) }
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.textSecondary)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation {
            // Stepped, so VoiceOver's increment moves by `step` (a continuous system slider moves a tenth of the
            // range); each adjustment goes through `adjust` and reports an edit, as an arrow key does.
            Slider(value: Binding(get: { value }, set: { adjust(to: $0) }), in: range, step: step ?? span / 100) {
                Text(label)
            }
            .accessibilityValue(valueText(value))
        }
    }

    private var track: some View {
        GeometryReader { proxy in
            let usable = max(proxy.size.width - Self.thumb, 0)
            let center = Self.thumb / 2 + usable * fraction
            ZStack(alignment: .leading) {
                Pill().fill(Theme.track).frame(height: Self.trackHeight)
                Pill().fill(Theme.accentFill).frame(width: max(center, Self.trackHeight), height: Self.trackHeight)
                Circle()
                    .fill(Theme.onAccent)
                    .overlay(Circle().strokeBorder(Theme.accentFill, lineWidth: 2))
                    .frame(width: Self.thumb, height: Self.thumb)
                    .nookShadow(.md)
                    .overlay(Circle().strokeBorder(Theme.focus, lineWidth: 2).padding(-3).opacity(focused ? 1 : 0))
                    .offset(x: center - Self.thumb / 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard isEnabled else { return }
                    if !dragging { dragging = true; onEditingChanged(true) }
                    set(fraction: usable > 0 ? (drag.location.x - Self.thumb / 2) / usable : 0)
                }
                .onEnded { _ in
                    guard dragging else { return }
                    dragging = false
                    onEditingChanged(false)
                })
        }
        .frame(minWidth: 60, idealWidth: 150)
        .frame(height: Self.thumb)
        .focusable(isEnabled)
        .focused($focused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard isEnabled else { return }
            let delta = step ?? span / 100
            switch direction {
            case .left, .down: adjust(to: value - delta)
            case .right, .up: adjust(to: value + delta)
            @unknown default: break
            }
        }
    }

    /// A keyboard or VoiceOver change: one whole edit, reported as a drag reports its start and end (callers that
    /// act on the end, as Duplicates rescans, see it), unless it lands mid-drag or changes nothing.
    private func adjust(to new: Double) {
        let old = value
        guard !dragging, snapped(new) != old else { return set(value: new) }
        onEditingChanged(true)
        set(value: new)
        onEditingChanged(false)
    }

    private func set(fraction: Double) {
        set(value: range.lowerBound + min(max(fraction, 0), 1) * span)
    }

    private func set(value new: Double) {
        let new = snapped(new)
        if new != value { value = new }
    }

    /// Clamped to the range and, with a `step`, rounded to the nearest step from its lower bound.
    private func snapped(_ new: Double) -> Double {
        var new = min(max(new, range.lowerBound), range.upperBound)
        if let step, step > 0 {
            new = range.lowerBound + ((new - range.lowerBound) / step).rounded() * step
            new = min(max(new, range.lowerBound), range.upperBound)
        }
        return new
    }
}

/// A custom style's label, gone under `.labelsHidden()` as a system toggle's is (macOS 15 and later can tell; on 14 use
/// the style's `showsLabel: false`).
private struct ToggleLabel<Label: View>: View {
    let label: Label

    var body: some View {
        if #available(macOS 15, *) {
            VisibleLabel(label: label)
        } else {
            label
        }
    }
}

@available(macOS 15, *)
private struct VisibleLabel<Label: View>: View {
    let label: Label
    @Environment(\.labelsVisibility) private var visibility

    var body: some View {
        if visibility != .hidden { label }
    }
}

/// A choice among a few values as the mock's `.select`: a raised pill with the current value and ⌃⌄, opening a menu
/// with a tick on the current one. `title` names each value; `label` is what VoiceOver calls the control, which it
/// reads as the pop-up button a system `Picker` is.
struct NookSelect<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [Value]
    var icon: NookIcon?
    let title: (Value) -> String

    init(_ label: String, selection: Binding<Value>, options: [Value], icon: NookIcon? = nil,
         title: @escaping (Value) -> String) {
        self.label = label
        _selection = selection
        self.options = options
        self.icon = icon
        self.title = title
    }

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.self) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 8) {
                if let icon { Image(nook: icon).nookIcon(size: 14).accessibilityHidden(true) }
                Text(title(selection)).lineLimit(1)
                Image(nook: .chevronsUpDown).nookIcon(size: 12).accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .buttonStyle(SelectPill())
        .fixedSize()
        .accessibilityRepresentation {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.self) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.menu)
        }
        .accessibilityLabel(label)
        .accessibilityValue(title(selection))
    }
}

/// `NookSelect` over a `CaseIterable` whose cases name themselves.
extension NookSelect where Value: CaseIterable, Value.AllCases: RandomAccessCollection {
    init(_ label: String, selection: Binding<Value>, icon: NookIcon? = nil, title: @escaping (Value) -> String) {
        self.init(label, selection: selection, options: Array(Value.allCases), icon: icon, title: title)
    }
}

private struct SelectPill: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SelectPillBody(configuration: configuration)
    }
}

private struct SelectPillBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.text)
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .frame(height: 32)
            .background(Pill().fill(Theme.text.opacity(pressed ? 0.14 : hovering ? 0.07 : 0)))
            // No resting ring, as in the mock: the raised fill and the ⌃⌄ mark it as a control.
            .background(Pill().fill(Theme.surfaceRaised))
            .overlay(Pill().strokeBorder(Theme.focus, lineWidth: 2).padding(-3).opacity(isFocused ? 1 : 0))
            .contentShape(Pill())
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 && isEnabled }
    }
}
