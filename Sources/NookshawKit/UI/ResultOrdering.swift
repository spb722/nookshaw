import Foundation

/// The search window's Sort choices. Relevance keeps the search's own order.
public enum ResultSort: String, CaseIterable, Sendable {
    case relevance, newest, oldest, name, size

    public var title: String {
        switch self {
        case .relevance: "Relevance"
        case .newest: "Newest"
        case .oldest: "Oldest"
        case .name: "Name"
        case .size: "Size"
        }
    }
}

/// The search window's Date choices, by a file's modified date.
public enum DateBucket: String, CaseIterable, Sendable {
    case thisWeek, thisMonth, thisYear, older

    public var title: String {
        switch self {
        case .thisWeek: "This week"
        case .thisMonth: "This month"
        case .thisYear: "This year"
        case .older: "Older"
        }
    }

    /// The modified dates (seconds since 1970) this choice allows on `now`, in `calendar`'s weeks and time zone.
    public func range(now: Date, calendar: Calendar) -> Range<Double> {
        let start: (Calendar.Component) -> Double = {
            (calendar.dateInterval(of: $0, for: now)?.start ?? now).timeIntervalSince1970
        }
        switch self {
        case .thisWeek: return start(.weekOfYear)..<Double.greatestFiniteMagnitude
        case .thisMonth: return start(.month)..<Double.greatestFiniteMagnitude
        case .thisYear: return start(.year)..<Double.greatestFiniteMagnitude
        case .older: return -Double.greatestFiniteMagnitude..<start(.year)
        }
    }
}

/// What sorting and grouping need to know about a result. `order` is its place in the search's own ranking.
public struct OrderingItem: Sendable, Equatable {
    public let path: String
    public let name: String
    public let modified: Double
    public let size: Int64
    public let order: Int

    public init(path: String, name: String, modified: Double, size: Int64, order: Int) {
        self.path = path
        self.name = name
        self.modified = modified
        self.size = size
        self.order = order
    }
}

/// One folder's results when grouped: `folder` is the full path (for the tooltip), `title` its short location.
public struct FolderGroup: Sendable, Equatable {
    public let folder: String
    public let title: String
    public let items: [OrderingItem]
}

public enum ResultOrdering {
    /// `items` in `sort`'s order. Ties go by path, so the order never jumps between two runs.
    public static func sort(_ items: [OrderingItem], by sort: ResultSort) -> [OrderingItem] {
        switch sort {
        case .relevance:
            return items.sorted { $0.order < $1.order }
        case .newest:
            return items.sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.path < $1.path }
        case .oldest:
            return items.sorted { $0.modified != $1.modified ? $0.modified < $1.modified : $0.path < $1.path }
        case .size:
            return items.sorted { $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path }
        case .name:
            // Finder's order: "Invoice 1, invoice 2, invoice 10", whatever the case.
            return items.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order != .orderedSame ? order == .orderedAscending : $0.path < $1.path
            }
        }
    }

    /// `items` by containing folder, each folder titled with its short location inside the innermost of `roots` that
    /// holds it (`LocationText.breadcrumb`). Folders go by title; items keep their order within a folder.
    public static func folderGroups(_ items: [OrderingItem], roots: [String]) -> [FolderGroup] {
        var order: [String] = []
        var byFolder: [String: [OrderingItem]] = [:]
        for item in items {
            let folder = (item.path as NSString).deletingLastPathComponent
            if byFolder[folder] == nil { order.append(folder) }
            byFolder[folder, default: []].append(item)
        }
        let groups = order.map { folder -> FolderGroup in
            let items = byFolder[folder]!
            let root = innermostRoot(of: items[0].path, in: roots)
            let title = root.map { LocationText.breadcrumb(path: items[0].path, root: $0) }
                ?? LocationText.breadcrumb(path: items[0].path, root: folder)
            return FolderGroup(folder: folder, title: title, items: items)
        }
        return groups.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order != .orderedSame ? order == .orderedAscending : $0.folder < $1.folder
        }
    }

    /// The deepest of `roots` that holds `path` (whole path components).
    public static func innermostRoot(of path: String, in roots: [String]) -> String? {
        roots.filter { root in
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return path.hasPrefix(prefix)
        }.max { $0.count < $1.count }
    }
}
