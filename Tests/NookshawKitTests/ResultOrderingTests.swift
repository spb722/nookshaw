import Foundation
import Testing
@testable import NookshawKit

/// The search window's Sort, Date and Group-by-folder logic (`ResultOrdering`, `DateBucket`).
struct ResultOrderingTests {
    func item(_ path: String, modified: Double = 0, size: Int64 = 0, order: Int = 0) -> OrderingItem {
        OrderingItem(path: path, name: (path as NSString).lastPathComponent, modified: modified, size: size, order: order)
    }

    @Test func namesSortTheWayFinderDoes() {
        let items = [item("/d/invoice 10.pdf"), item("/d/invoice 2.pdf"), item("/d/Invoice 1.pdf")]
        #expect(ResultOrdering.sort(items, by: .name).map(\.name) == ["Invoice 1.pdf", "invoice 2.pdf", "invoice 10.pdf"])
    }

    @Test func eachSortAndItsTiesAreStable() {
        let items = [item("/b", modified: 5, size: 1, order: 2), item("/a", modified: 5, size: 9, order: 0),
                     item("/c", modified: 1, size: 9, order: 1)]
        #expect(ResultOrdering.sort(items, by: .relevance).map(\.path) == ["/a", "/c", "/b"])
        #expect(ResultOrdering.sort(items, by: .newest).map(\.path) == ["/a", "/b", "/c"])
        #expect(ResultOrdering.sort(items, by: .oldest).map(\.path) == ["/c", "/a", "/b"])
        #expect(ResultOrdering.sort(items, by: .size).map(\.path) == ["/a", "/c", "/b"])
        // Run twice: same order.
        #expect(ResultOrdering.sort(items.reversed(), by: .newest).map(\.path) == ["/a", "/b", "/c"])
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2   // Monday
        return calendar
    }

    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    @Test func dateBucketsFollowTheCalendar() {
        let now = date(2026, 10, 23, 15)   // a Friday
        let week = DateBucket.thisWeek.range(now: now, calendar: calendar)
        #expect(week.lowerBound == date(2026, 10, 19).timeIntervalSince1970)   // Monday
        #expect(!week.contains(date(2026, 10, 18, 23).timeIntervalSince1970))
        #expect(DateBucket.thisMonth.range(now: now, calendar: calendar).lowerBound == date(2026, 10, 1).timeIntervalSince1970)
        #expect(DateBucket.thisYear.range(now: now, calendar: calendar).lowerBound == date(2026, 1, 1).timeIntervalSince1970)
        let older = DateBucket.older.range(now: now, calendar: calendar)
        #expect(older.contains(date(2025, 12, 31, 23).timeIntervalSince1970))
        #expect(!older.contains(date(2026, 1, 1).timeIntervalSince1970))
        // On 1 January, "this year" and "this week" start where they should.
        let newYear = date(2027, 1, 1, 9)
        #expect(DateBucket.thisYear.range(now: newYear, calendar: calendar).lowerBound == date(2027, 1, 1).timeIntervalSince1970)
        #expect(DateBucket.thisWeek.range(now: newYear, calendar: calendar).lowerBound == date(2026, 12, 28).timeIntervalSince1970)
    }

    @Test func groupsAreTitledByShortLocationAndOrderedByTitle() {
        let roots = ["/Users/me/Downloads", "/Users/me/Documents"]
        let items = [item("/Users/me/Downloads/Work/a.pdf", order: 0), item("/Users/me/Documents/b.pdf", order: 1),
                     item("/Users/me/Downloads/Work/c.pdf", order: 2), item("/Users/me/Downloads/d.pdf", order: 3)]
        let groups = ResultOrdering.folderGroups(items, roots: roots)
        #expect(groups.map(\.title) == ["Documents", "Downloads", "Downloads › Work"])
        #expect(groups.map(\.title) == groups.map { LocationText.breadcrumb(path: $0.items[0].path,
                                                                             root: ResultOrdering.innermostRoot(of: $0.items[0].path, in: roots)!) })
        #expect(groups[2].items.map(\.path) == ["/Users/me/Downloads/Work/a.pdf", "/Users/me/Downloads/Work/c.pdf"])
        #expect(groups[2].folder == "/Users/me/Downloads/Work")
    }

    @Test func innermostRootIsTheDeepestThatHoldsThePath() {
        let roots = ["/a", "/a/b", "/ab"]
        #expect(ResultOrdering.innermostRoot(of: "/a/b/c.pdf", in: roots) == "/a/b")
        #expect(ResultOrdering.innermostRoot(of: "/ab/c.pdf", in: roots) == "/ab")
        #expect(ResultOrdering.innermostRoot(of: "/z/c.pdf", in: roots) == nil)
    }
}
