import SwiftUI

/// What a window shows when it has nothing to list: an icon in a raised circle, a display-font title, a line of help and
/// optional actions, on a sand card. Never a blank sheet.
struct NookEmptyState<Actions: View>: View {
    var icon: NookIcon?
    let title: String
    var message: String?
    var compact = false
    let actions: Actions

    init(icon: NookIcon? = nil, title: String, message: String? = nil, compact: Bool = false, @ViewBuilder actions: () -> Actions) {
        self.icon = icon
        self.title = title
        self.message = message
        self.compact = compact
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space(2)) {
            if let icon {
                Image(nook: icon)
                    .nookIcon(size: 20)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Theme.surfaceRaised))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(compact ? .system(size: 15, weight: .bold) : .nookDisplay(22))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Secondary unless an action picks its own style. No row (and no gap under the message) without actions.
            if Actions.self != EmptyView.self {
                HStack(spacing: Theme.space(2)) { actions }
                    .buttonStyle(.nook(.secondary))
                    .padding(.top, Theme.space(1))
            }
        }
        .padding(Theme.space(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Theme.surface))
    }
}

extension NookEmptyState where Actions == EmptyView {
    init(icon: NookIcon? = nil, title: String, message: String? = nil, compact: Bool = false) {
        self.init(icon: icon, title: title, message: message, compact: compact) { EmptyView() }
    }
}

extension NookEmptyState where Actions == Button<Text> {
    /// With one secondary action, such as "Add Folder…".
    init(icon: NookIcon? = nil, title: String, message: String? = nil, actionTitle: String,
         action: @escaping () -> Void) {
        self.init(icon: icon, title: title, message: message) { Button(actionTitle, action: action) }
    }
}
