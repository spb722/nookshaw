import AppKit
import NookshawKit

/// The AI items of the menu-bar menu and of a result's right-click menu: only while AI is on, and each one an action
/// the user starts (`AIActions`).
extension AIController {
    /// A category's files in the search window, as typing `tag:<category>` there would show them (Settings → AI's
    /// counts).
    func showCategory(_ name: String) {
        log("settings: show category \(name)")
        app.showSearchWindow(query: TagQuery.adding(name, to: ""))
    }

    /// The menu-bar menu's AI section. Nothing while AI is off.
    func menuItems() -> [NSMenuItem] {
        guard isOn else { return [] }
        let label = NSMenuItem(title: "AI: \(providerLabel)", action: nil, keyEquivalent: "")
        label.isEnabled = false
        var items: [NSMenuItem] = [.separator(), label,
                                   ActionMenuItem("Ask Your Files…") { [weak self] in self?.askWindow.show() }]
        items += categorizer.menuItems()
        if actions.lastRenameBatch() != nil {
            items.append(ActionMenuItem("Undo Last Rename") { [weak self] in self?.undoLastRename() })
        }
        items.append(ActionMenuItem("AI Settings…") { [weak self] in self?.app.showSettings(.ai) })
        return items
    }

    /// A result's AI actions (`ResultMenu.extraActions`): Ask, Summarize, Check, Suggest Name, and its tags.
    func resultItems(_ url: URL) -> [NSMenuItem] {
        guard isOn else { return [] }
        let kind = resultKind(url)
        var items: [NSMenuItem] = [
            ActionMenuItem("Ask Your Files…") { [weak self] in
                guard let self else { return }
                // The search it came from, as the question to start with.
                let query = app.searchWindow.isVisible ? app.searchWindow.search.query : app.panel.query
                askWindow.show(question: TagQuery.split(query).text)
            },
            ActionMenuItem("Summarize") { [weak self] in self?.fileWindow.summarize(url, kind: kind) },
            ActionMenuItem("Check This File…") { [weak self] in self?.fileWindow.check(url, kind: kind) },
            ActionMenuItem("Suggest Name…") { [weak self] in self?.renameWindow.suggest([url]) },
        ]
        // Screenshots usually come many at a time: name all of the panel's in one reviewed list.
        let shots = app.panel.rows.filter { $0.kind == .screenshot }.map(\.url)
        if shots.count > 1, shots.contains(url) {
            items.append(ActionMenuItem("Suggest Names for \(shots.count) Screenshots…") { [weak self] in
                self?.renameWindow.suggest(shots)
            })
        }
        let tags = actions.tags(of: url.path)
        if !tags.isEmpty {
            let menu = NSMenu()
            for tag in tags {
                menu.addItem(ActionMenuItem("Show Files Tagged “\(tag)”") { [weak self] in
                    guard let self else { return }
                    app.panel.query = TagQuery.adding(tag, to: "")
                    app.panel.show()
                })
            }
            menu.addItem(.separator())
            for tag in tags {
                menu.addItem(ActionMenuItem("Remove Tag “\(tag)”") { [weak self] in
                    self?.actions.removeTag(tag, from: url.path)
                })
            }
            let item = NSMenuItem(title: "Tags: \(tags.joined(separator: ", "))", action: nil, keyEquivalent: "")
            item.submenu = menu
            items.append(item)
        }
        return items
    }

    /// The result's kind as the panel shows it (the index knows best), else guessed from the name.
    private func resultKind(_ url: URL) -> FileKind {
        app.panel.rows.first { $0.url == url }?.kind ?? AIActions.kind(of: url)
    }

    func undoLastRename() {
        switch actions.undoRenames() {
        case .success(let outcome):
            let skipped = outcome.skipped.map(\.url.lastPathComponent)
            let notice = ConfirmationSpec(
                kind: .info, title: "Put \(outcome.renamed.count) \(outcome.renamed.count == 1 ? "name" : "names") back",
                body: skipped.isEmpty ? nil : "Skipped, as they were moved, deleted or their old name is taken:",
                files: skipped, primary: "OK", secondary: nil)
            if !AppController.offscreen { Confirm.run(notice) }
        case .failure(let failure):
            log("ai: undo rename: \(failure)")
        }
    }
}
