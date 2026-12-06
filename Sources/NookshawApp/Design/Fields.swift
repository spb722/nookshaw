import NookshawKit
import SwiftUI

/// The search and filter field: a pill on the raised sand step with a terracotta search icon, a clear button once there
/// is text, and a terracotta ring while it has the keyboard. `.large` is the search panel's 56-point field, `.medium`
/// the clipboard's 46-point one.
struct PillField<Trailing: View>: View {
    enum Size {
        case regular, medium, large

        var height: CGFloat {
            switch self {
            case .regular: 36
            case .medium: 46
            case .large: 56
            }
        }

        var font: CGFloat {
            switch self {
            case .regular: 14
            case .medium: 16
            case .large: 20
            }
        }

        var icon: CGFloat {
            switch self {
            case .regular: 15
            case .medium: 18
            case .large: 22
            }
        }

        var inset: CGFloat {
            switch self {
            case .regular: 14
            case .medium: 16
            case .large: 20
            }
        }
    }

    let placeholder: String
    @Binding var text: String
    var icon: NookIcon = .search
    var size: Size = .regular
    var onSubmit: () -> Void = {}
    let trailing: Trailing
    @FocusState private var focused: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ placeholder: String, text: Binding<String>, icon: NookIcon = .search, size: Size = .regular,
         onSubmit: @escaping () -> Void = {}, @ViewBuilder trailing: () -> Trailing) {
        self.placeholder = placeholder
        _text = text
        self.icon = icon
        self.size = size
        self.onSubmit = onSubmit
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: size == .large ? 14 : 8) {
            Image(nook: icon)
                .nookIcon(size: size.icon)
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: size.font))
                .foregroundStyle(Theme.text)
                .focused($focused)
                .onSubmit(onSubmit)
                .accessibilityLabel(placeholder)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(nook: .circleX).nookIcon(size: size.icon * 0.8, weight: .medium)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
                .help("Clear")
                .accessibilityLabel("Clear")
            }
            trailing
        }
        .padding(.horizontal, size.inset)
        .frame(height: size.height)
        .background(Pill().fill(Theme.surfaceRaised))
        // No ring at rest, as in the mock (its terracotta icon and placeholder mark it as a field); a hairline on hover
        // and the 2-point focus ring while it has the keyboard.
        .overlay(Pill().strokeBorder(focused ? Theme.focus : Theme.text.opacity(hovering ? 0.3 : 0),
                                        lineWidth: focused ? 2 : 1))
        .contentShape(Pill())
        // Disabled dims the whole field like the buttons, not just the text SwiftUI already greys.
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 && isEnabled }
        .onTapGesture { if isEnabled { focused = true } }
    }
}

extension PillField where Trailing == EmptyView {
    init(_ placeholder: String, text: Binding<String>, icon: NookIcon = .search, size: Size = .regular,
         onSubmit: @escaping () -> Void = {}) {
        self.init(placeholder, text: text, icon: icon, size: size, onSubmit: onSubmit) { EmptyView() }
    }
}

/// A plain text field for Settings, in place of `.roundedBorder`: `PillField`'s 36-point pill and type without the
/// search icon or clear button. With no icon to say "field", it keeps a resting hairline that holds 3:1 on the ground,
/// sand and raised surfaces (KitContrastTests); hover deepens it and keyboard focus turns it into the 2-point
/// terracotta ring. `secure` makes it a `SecureField`. Give it a width (`.frame(width: 220)`, as the mock's are).
struct NookTextField: View {
    let label: String
    @Binding var text: String
    var prompt: String?
    var secure = false
    var onSubmit: () -> Void
    var onFocusChange: (Bool) -> Void
    @FocusState private var focused: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    /// `label` is what VoiceOver calls the field; `prompt` the placeholder (the label when nil). `onFocusChange` hears
    /// it gain and lose the keyboard, to apply an edit when the user tabs away.
    init(_ label: String, text: Binding<String>, prompt: String? = nil, secure: Bool = false,
         onSubmit: @escaping () -> Void = {}, onFocusChange: @escaping (Bool) -> Void = { _ in }) {
        self.label = label
        _text = text
        self.prompt = prompt
        self.secure = secure
        self.onSubmit = onSubmit
        self.onFocusChange = onFocusChange
    }

    var body: some View {
        Group {
            if secure {
                SecureField(label, text: $text, prompt: Text(prompt ?? label).foregroundStyle(Theme.textSecondary))
            } else {
                TextField(label, text: $text, prompt: Text(prompt ?? label).foregroundStyle(Theme.textSecondary))
            }
        }
        .textFieldStyle(.plain)
        .labelsHidden()
        .font(.system(size: 14))
        .foregroundStyle(Theme.text)
        .focused($focused)
        .onSubmit(onSubmit)
        .onChange(of: focused) { _, now in onFocusChange(now) }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Pill().fill(Theme.surfaceRaised))
        .overlay(Pill().strokeBorder(focused ? Theme.focus : hovering ? Self.hoverBoundary : Self.boundary,
                                     lineWidth: focused ? 2 : 1))
        .contentShape(Pill())
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 && isEnabled }
        .onTapGesture { if isEnabled { focused = true } }
        .accessibilityLabel(label)
    }

    /// neutral-600 in light, neutral-500 in dark: the lightest steps that keep the hairline at 3:1 everywhere.
    static let boundary = Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: Palette.neutral[600],
                                                                       dark: Palette.neutral[500]),
                                                          name: "textFieldBoundary"))
    /// One step past the boundary under the pointer (neutral-700 in light, neutral-400 in dark), so hover deepens it.
    static let hoverBoundary = Theme.textSecondary
}

/// A pill chip that is either a filter you switch on and off (kinds in search and clipboard) or an example you tap (the
/// search panel's "Try" queries, drawn as `.tag-outline`).
struct PillToggleChip: View {
    let title: String
    var icon: NookIcon?
    private let isOn: Binding<Bool>?
    private let action: (() -> Void)?

    /// A filter: tinted terracotta while on.
    init(_ title: String, icon: NookIcon? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.icon = icon
        self.isOn = isOn
        action = nil
    }

    /// An example: a terracotta outline that runs `action`.
    init(_ title: String, icon: NookIcon? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        isOn = nil
        self.action = action
    }

    var body: some View {
        let on = isOn?.wrappedValue ?? false
        Button {
            if let isOn { isOn.wrappedValue.toggle() } else { action?() }
        } label: {
            HStack(spacing: 5) {
                if let icon { Image(nook: icon).nookIcon(size: 11) }
                Text(title).lineLimit(1)
            }
        }
        .buttonStyle(ChipStyle(on: on, example: isOn == nil))
        .accessibilityAddTraits(isOn != nil && on ? .isSelected : [])
    }
}

private struct ChipStyle: ButtonStyle {
    let on: Bool
    let example: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration, on: on, example: example)
    }
}

private struct ChipBody: View {
    let configuration: ButtonStyle.Configuration
    let on: Bool
    let example: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .font(.system(size: 12, weight: on ? .semibold : .regular))
            .foregroundStyle(example ? Theme.accentText : Theme.text)
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(Pill().fill(fill(pressed: pressed)))
            .overlay(Pill().strokeBorder(example ? Theme.accent : on ? .clear : Theme.divider, lineWidth: 1))
            .overlay(Pill().strokeBorder(Theme.focus, lineWidth: 2).padding(-3).opacity(isFocused ? 1 : 0))
            .contentShape(Pill())
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 && isEnabled }
    }

    private func fill(pressed: Bool) -> Color {
        if on { return pressed ? Self.selectedPressed : hovering ? Self.selectedHover : Theme.selection }
        return example ? Theme.accent.opacity(pressed ? 0.12 : hovering ? 0.06 : 0)
                       : Theme.text.opacity(pressed ? 0.14 : hovering ? 0.07 : 0)
    }

    // A selected chip's label is ink on the terracotta tint, which hover and press deepen: opaque 300 and 400 in light,
    // the 400 tint at 34% and 40% in dark. Every state keeps 4.5:1 on the ground, surface and raised surface (checked in
    // KitContrastTests, as is the example chip's terracotta label on its lighter tints).
    private static let selectedHover = color(light: Palette.terracotta[300], dark: Palette.terracotta[400].opacity(0.34),
                                             name: "chipSelectedHover")
    private static let selectedPressed = color(light: Palette.terracotta[400], dark: Palette.terracotta[400].opacity(0.4),
                                               name: "chipSelectedPressed")

    private static func color(light: Palette.Swatch, dark: Palette.Swatch, name: String) -> Color {
        Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: light, dark: dark), name: name))
    }
}
