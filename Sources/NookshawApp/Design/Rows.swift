import SwiftUI

/// A sand card of rows, as in Settings: an optional bold header above, the rows separated by hairlines, then an optional
/// "+ Add…" button and a footnote below. Put `SettingRow`s or `CardRow`s inside.
struct GroupCard<Content: View>: View {
    var header: String?
    var addTitle: String?
    var add: (() -> Void)?
    var footnote: String?
    let content: Content

    init(_ header: String? = nil, addTitle: String? = nil, add: (() -> Void)? = nil, footnote: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.header = header
        self.addTitle = addTitle
        self.add = add
        self.footnote = footnote
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let header {
                Text(header)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                // Every row draws a hairline above itself; the card hides the first one.
                .padding(.top, -1)
                .clipped()
                .padding(.horizontal, Theme.space(4))
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Theme.surface))
            if let addTitle, let add {
                Button(action: add) {
                    Label { Text(addTitle) } icon: { Image(nook: .plus).nookIcon(size: 13) }
                }
                // The mock's add buttons are its regular `.btn`, as Copy and Pause beside them are.
                .buttonStyle(.nook(.secondary))
            }
            if let footnote {
                Text(footnote)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// One row of a `GroupCard` with its hairline above, for content that isn't a label and a control (folders, apps).
struct CardRow<Content: View>: View {
    var verticalPadding: CGFloat = 12
    let content: Content

    init(verticalPadding: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.verticalPadding = verticalPadding
        self.content = content()
    }

    var body: some View {
        content
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }
}

/// A setting: its name and an optional description on the left, its control (toggle, picker, button, value) on the
/// right. The text stays at macOS density (13 semibold over 12), not the mock's 15/13: Settings is a standard macOS
/// window (design.md's non-goals and D10: rows and controls stay at standard macOS sizes), and the sidebar, the panes
/// and the system controls around it are all 13.
struct SettingRow<Control: View>: View {
    let title: String
    var description: String?
    let control: Control

    init(_ title: String, description: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.description = description
        self.control = control()
    }

    var body: some View {
        CardRow {
            HStack(alignment: .center, spacing: Theme.space(4)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if let description {
                        Text(description)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                // A label-less control (`Toggle("", …)`) should still be given `.accessibilityLabel(title)`.
                control
                    .fixedSize()
            }
        }
    }
}

extension SettingRow where Control == EmptyView {
    /// A row with no control, such as "No folders yet."
    init(_ title: String, description: String? = nil) {
        self.init(title, description: description) { EmptyView() }
    }
}

/// The fill behind a list row: the terracotta selection tint, a light ink tint on hover, nothing otherwise. Lists draw
/// this themselves rather than using `List` selection, which would be the system accent.
struct SelectableRowBackground: View {
    var isSelected: Bool
    var isHovered = false
    var cornerRadius: CGFloat = Theme.Radius.md

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(isSelected ? Theme.selection : Theme.text.opacity(isHovered ? 0.05 : 0))
    }
}

extension View {
    /// A selectable row: tracks the pointer for the hover tint, draws `SelectableRowBackground`, and tells VoiceOver
    /// which row is selected.
    func selectableRow(isSelected: Bool, cornerRadius: CGFloat = Theme.Radius.md) -> some View {
        modifier(SelectableRow(isSelected: isSelected, cornerRadius: cornerRadius))
    }
}

private struct SelectableRow: ViewModifier {
    let isSelected: Bool
    let cornerRadius: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(SelectableRowBackground(isSelected: isSelected, isHovered: hovering, cornerRadius: cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { hovering = $0 }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
