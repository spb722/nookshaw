import AppKit
import NookshawKit
import SwiftUI

/// -debugMeetings <fixture.json>   fake meetings (`CalendarEventFixtures`; scripts/testbed/meetings/) instead of the
///                                 Mac's calendars: Meetings is on with access granted, and no event store is made,
///                                 so no permission prompt can appear. Calendar ids "<account>/<name>" name them.
/// -debugMeetingsReadDelay S       publish the fixture S seconds after each read starts, as a slow EventKit read would
/// -debugNow <ISO8601>             the time meetings are filtered and labelled for ("2026-10-20T10:10:00Z")
/// -debugTimeZone <id>             the time zone of today, tomorrow and the times shown ("UTC"), so output matches
/// -debugMeetingsAccess granted|notDetermined|denied|restricted|writeOnly   that access state, without EventKit (with
///                                 -meetingsEnabled YES, or with -debugMeetings)
/// -debugJoin dry                  log what Join opens for each fixture event, with and without the Zoom app, then
///                                 run the menu's first Join as a dry run
/// -debugJoin <n>                  join fixture event n (from 0) for real: the browser or Zoom comes forward, so only
///                                 with someone at the Mac (with -debugOffscreen YES it's a dry run, like every Join)
/// -debugMeetingsMenu <png>        draw the menu's Meetings section into <png>
/// -debugMeetingsSteps "exclude:Google/Holidays;include:Google/Holidays;off;on"   from 2.5 s after launch, one step
///                                 every 0.5 s (uncheck or check a calendar, turn Meetings off or on), logging the
///                                 Meetings menu section after each
/// -debugMeetingsCloseAfter S      with -debugWindow meetings: close the view S seconds after it opens
/// -debugWindow meetings[:<occurrence id>]   open the Meetings view (that meeting highlighted) and snapshot it;
///                                 -debugWindow settings:meetings snapshots the Settings tab
/// Settings for a run: -meetingsEnabled YES, -meetingsExcludedCalendars '(a, b)'.
extension DebugHooks {
    static let calendar = FeatureDebugHooks(
        drivesUI: ["debugMeetingsMenu", "debugJoin", "debugMeetingsSteps"] + meetingPrep.drivesUI,
        windows: meetingPrep.windows.merging(["meetings": { parts, app in
            let meetings = app.meetings!
            if parts.count > 1, let event = meetings.event(occurrenceID: parts.dropFirst().joined(separator: ":")) {
                // The Meetings view with it highlighted, not meeting prep's details (`detailsOpener`).
                let opener = meetings.detailsOpener
                meetings.detailsOpener = nil
                meetings.showDetails(event)
                meetings.detailsOpener = opener
            } else {
                meetings.window.show()
            }
            let defaults = UserDefaults.standard
            if defaults.object(forKey: "debugMeetingsCloseAfter") != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + defaults.double(forKey: "debugMeetingsCloseAfter")) {
                    log("debug meetings: closing the view")
                    meetings.window.close()
                }
            }
            return DebugWindowPage(loaded: { meetings.window.isOpen }, draw: { try meetings.window.snapshot(to: $0) },
                                   close: { meetings.window.close() })
        }]) { $1 },
        run: { app in
            let defaults = UserDefaults.standard
            let meetings = app.meetings!
            if let mode = defaults.string(forKey: "debugJoin") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { DebugMeetings.join(mode, meetings, app) }
            }
            if let path = defaults.string(forKey: "debugMeetingsMenu") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    DebugMeetings.drawMenu(meetings, to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
                }
            }
            if let steps = defaults.string(forKey: "debugMeetingsSteps") {
                DebugMeetings.run(steps.split(separator: ";").map(String.init), meetings, after: 2.5)
            }
            meetingPrep.run(app)   // meeting reminders and prep (DebugHooks+MeetingPrep.swift)
        })
}

/// What the debug launch arguments give the Meetings feature at launch: read before it starts, so a fixture run never
/// makes an event store.
struct MeetingsDebug {
    var fixture: [CalendarEvent]?
    var access: MeetingsAccess?

    static func load() -> MeetingsDebug {
        let defaults = UserDefaults.standard
        var debug = MeetingsDebug()
        if let text = defaults.string(forKey: "debugNow") {
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: text) { MeetingsClock.fixedNow = date }
            else { log("debug meetings: can't read -debugNow \(text)") }
        }
        if let id = defaults.string(forKey: "debugTimeZone") {
            MeetingsClock.timeZone = TimeZone(identifier: id)
            if MeetingsClock.timeZone == nil { log("debug meetings: no time zone \(id)") }
        }
        if let name = defaults.string(forKey: "debugMeetingsAccess") {
            debug.access = MeetingsAccess(rawValue: name)
            // An unknown state still keeps EventKit out of a debug run.
            if debug.access == nil {
                log("debug meetings: no access state \(name), using denied")
                debug.access = .denied
            }
        }
        if let path = defaults.string(forKey: "debugMeetings") {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            do {
                debug.fixture = try CalendarEventFixtures.decode(Data(contentsOf: url))
            } catch {
                // An empty fixture, never the real calendars.
                log("debug meetings: can't read \(url.lastPathComponent): \(error)")
                debug.fixture = []
            }
        }
        return debug
    }
}

enum DebugMeetings {
    /// Fixture events only: their links are made up, so they may be logged.
    static func join(_ mode: String, _ meetings: MeetingsController, _ app: AppController) {
        let events = meetings.source.events
        guard UserDefaults.standard.string(forKey: "debugMeetings") != nil else {
            return log("debug join: needs -debugMeetings (real meetings are never logged)")
        }
        if mode == "dry" {
            MeetingJoin.dryRun = true
            for (index, event) in events.enumerated() {
                guard let link = event.meetingLink else {
                    log("debug join: [\(index)] \(event.title): no link, no Join")
                    continue
                }
                let app = link.openURL(zoomAppAvailable: true)
                log("debug join: [\(index)] \(event.title): \(link.provider.rawValue) → "
                    + "browser \(link.webURL.absoluteString)"
                    + (app != link.webURL ? "; Zoom app \(app.absoluteString)" : "; Zoom app: same link")
                    + (link.isSafeToOpen(app) ? "" : " (refused)"))
            }
            log("debug join: Zoom app installed here: \(MeetingJoin.zoomAppInstalled)")
            if let item = meetings.menuItems().first(where: { $0.title.hasSuffix(" — Join") }) {
                log("debug join: menu item \(item.title)")
                app.statusMenu.performItem(titled: item.title)
            }
        } else if let index = Int(mode), events.indices.contains(index) {
            meetings.join(events[index])
        } else {
            log("debug join: no fixture event \(mode)")
        }
    }

    static func run(_ steps: [String], _ meetings: MeetingsController, after delay: Double) {
        guard let step = steps.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if step == "off" || step == "on" {
                meetings.setEnabled(step == "on")
            } else if step.hasPrefix("exclude:") || step.hasPrefix("include:") {
                meetings.setCalendar(String(step.dropFirst(8)), included: step.hasPrefix("include:"))
            } else {
                log("debug meetings: unknown step \(step)")
            }
            log("debug meetings: after \(step): section \(section(meetings))")
            run(Array(steps.dropFirst()), meetings, after: 0.5)
        }
    }

    /// The section's items as -debugMenu writes them.
    static func section(_ meetings: MeetingsController) -> String {
        let items = meetings.menuItems()
        guard !items.isEmpty else { return "(none)" }
        return items.map { $0.isSeparatorItem ? "—" : MeetingsController.loggedTitle($0) + ($0.isEnabled ? "" : " (disabled)") }
            .joined(separator: " | ")
    }

    /// The section as the menu lists it, drawn from the same items.
    static func drawMenu(_ meetings: MeetingsController, to url: URL) {
        // As the menu shows: one line per row (its attributed title), the ⌥ alternates hidden.
        let items = meetings.menuItems().filter { !$0.isSeparatorItem && !$0.isAlternate }
        let view = NSHostingView(rootView: MenuSectionPicture(items: items.map {
            ($0.title, $0.isEnabled && $0.action != nil, $0.isSectionHeader)
        }, attributed: items.map(\.attributedTitle)))
        view.frame.size = view.fittingSize
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        DebugHooks.save("meetings menu", { try Snapshot.write(window, to: $0, cornerRadius: 6) }, to: url)
    }
}

private struct MenuSectionPicture: View {
    let items: [(title: String, enabled: Bool, header: Bool)]
    var attributed: [NSAttributedString?] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index < attributed.count, let line = attributed[index], !item.header {
                    // A text field draws the tab stops that SwiftUI's Text ignores.
                    AttributedLine(text: line)
                        .fixedSize()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 3)
                } else {
                    Text(item.title)
                        .font(.system(size: item.header ? 11 : 13, weight: item.header ? .semibold : .regular))
                        .foregroundStyle(item.header || !item.enabled ? .secondary : .primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 3)
                }
            }
        }
        .padding(.vertical, 5)
        .frame(minWidth: 320, alignment: .leading)   // as wide as the rows' tab stops, as the menu grows to fit them
    }

    private struct AttributedLine: NSViewRepresentable {
        let text: NSAttributedString

        func makeNSView(context: Context) -> NSTextField {
            let field = NSTextField(labelWithAttributedString: text)
            field.lineBreakMode = .byClipping
            return field
        }

        func updateNSView(_ field: NSTextField, context: Context) { field.attributedStringValue = text }
    }
}
