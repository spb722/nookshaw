import SwiftUI

/// The sage label every AI window carries: where the work ran and with which model, "On this Mac · Qwen3 4B" or
/// "Anthropic · Claude Sonnet 4.5".
struct WhereItRan: View {
    enum Place: Hashable {
        case thisMac
        /// A cloud provider, by the name the user knows it by.
        case cloud(String)
    }

    let place: Place
    var model: String?

    init(_ place: Place, model: String? = nil) {
        self.place = place
        self.model = model
    }

    var body: some View {
        NookTag(text, style: .accent2, icon: place == .thisMac ? .laptop : .cloudUpload, label: spoken)
    }

    /// "On this Mac · Qwen3 4B"
    var text: String {
        guard let model, !model.isEmpty else { return placeName }
        return "\(placeName) · \(model)"
    }

    private var placeName: String {
        switch place {
        case .thisMac: "On this Mac"
        case .cloud(let provider): provider
        }
    }

    private var spoken: String {
        let ran = switch place {
        case .thisMac: "Ran on this Mac"
        case .cloud(let provider): "Sent to \(provider)"
        }
        guard let model, !model.isEmpty else { return ran }
        return "\(ran), with \(model)"
    }
}
