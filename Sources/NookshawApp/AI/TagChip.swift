import NookshawKit
import SwiftUI

/// A `tag:` filter of the search panel's query, as a chip: the tag, and × to take it out of the query. Only while AI
/// is on (search's tag filter works only then); with AI off a `tag:` token is an ordinary word and gets no chip.
struct TagChip: View {
    let tag: String
    let remove: () -> Void

    /// The query's tags to show as chips.
    static func tags(in query: String) -> [String] {
        TagFilter.lookup == nil ? [] : TagQuery.split(query).tags
    }

    var body: some View {
        NookTag(tag.capitalized, style: .accent, label: "Filter: tag \(tag)", remove: remove,
                removeHelp: "Remove this filter")
    }
}
