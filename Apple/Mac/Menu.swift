import AppKit

extension Workspace {
    @objc func exportText() { current?.export() }
    @objc func undo() {
        guard let page = current, page.editing, page.window.firstResponder === page.editor else {
            NSApp.keyWindow?.firstResponder?.undoManager?.undo()
            return
        }
        if let undo = page.editor.undoManager, undo.canUndo { undo.undo(); return }
        guard page.flush() else { return }
        do {
            if page.earlier == nil { page.earlier = Array(try library.history(page.identity).dropFirst()) }
            guard var earlier = page.earlier, !earlier.isEmpty else { NSSound.beep(); return }
            let previous = earlier.removeFirst()
            if let current = page.saved { page.later.append(current) }
            page.restoring = true
            page.replace(page.allText, with: previous.text)
            page.restoring = false
            page.editor.undoManager?.removeAllActions()
            page.earlier = earlier
        } catch { alert(error) }
    }
    @objc func redo() {
        guard let page = current, page.editing, page.window.firstResponder === page.editor,
              !page.later.isEmpty else {
            NSApp.keyWindow?.firstResponder?.undoManager?.redo()
            return
        }
        guard page.flush(), let next = page.later.popLast(), let saved = page.saved else { return }
        page.restoring = true
        page.replace(page.allText, with: next.text)
        page.restoring = false
        page.editor.undoManager?.removeAllActions()
        page.earlier?.insert(saved, at: 0)
    }

    func installMenu() {
        let bar = NSMenu()
        func menu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let group = NSMenu(title: name)
            item.submenu = group
            bar.addItem(item)
            return group
        }
        func add(_ menu: NSMenu, _ name: String, _ key: String, _ action: Selector, own: Bool = true) {
            let row = NSMenuItem(title: name, action: action, keyEquivalent: key)
            if own { row.target = self }
            menu.addItem(row)
        }
        let one = menu("One Public")
        add(one, "Ask One…", "k", #selector(askAssistant))
        let restore = NSMenuItem(title: "App Versions", action: nil, keyEquivalent: "")
        let versions = NSMenu(title: "App Versions")
        versions.delegate = self
        restore.submenu = versions
        one.addItem(restore)
        one.addItem(.separator())
        add(one, "Global Shortcut (⌘⇧B)", "", #selector(toggleShortcut(_:)))
        one.items.last?.state = shortcut == nil ? .off : .on
        add(one, "Enable Selection Capture…", "", #selector(requestAccess))
        add(one, "Sync Folder…", "", #selector(syncInfo))
        one.addItem(.separator())
        add(one, "Hide One Public", "h", #selector(NSApplication.hide(_:)), own: false)
        add(one, "Quit One Public", "q", #selector(quit))
        let file = menu("Document")
        add(file, "New", "n", #selector(newDraft))
        add(file, "Second Window", "2", #selector(second))
        add(file, "Load…", "l", #selector(libraryView))
        add(file, "Import…", "o", #selector(importFile))
        file.addItem(.separator())
        add(file, "History…", "H", #selector(self.versions))
        add(file, "Share…", "S", #selector(share))
        add(file, "Export Text…", "e", #selector(exportText))
        add(file, "Close", "w", #selector(NSWindow.performClose(_:)), own: false)
        let edit = menu("Edit")
        add(edit, "Undo", "z", #selector(undo))
        add(edit, "Redo", "Z", #selector(redo))
        edit.addItem(.separator())
        add(edit, "Cut", "x", #selector(NSText.cut(_:)), own: false)
        add(edit, "Copy", "c", #selector(NSText.copy(_:)), own: false)
        add(edit, "Paste", "v", #selector(NSText.paste(_:)), own: false)
        add(edit, "Select All", "a", #selector(NSText.selectAll(_:)), own: false)
        add(edit, "Find…", "f", #selector(NSTextView.performFindPanelAction(_:)), own: false)
        edit.items.last?.tag = NSTextFinder.Action.showFindInterface.rawValue
        let window = menu("Window")
        add(window, "Minimize", "m", #selector(NSWindow.performMiniaturize(_:)), own: false)
        add(window, "Zoom", "", #selector(NSWindow.performZoom(_:)), own: false)
        NSApp.windowsMenu = window
        NSApp.mainMenu = bar
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for version in workshop.versions() {
            let item = NSMenuItem(title: version, action: #selector(restoreBuild(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
    }

    @objc func restoreBuild(_ item: NSMenuItem) {
        do {
            if item.title.hasPrefix("Build ") {
                let confirm = NSAlert()
                confirm.messageText = "Use this version next time One Public opens?"
                confirm.informativeText = item.title + "\nThe current version stays in App Versions. Your drafts are kept separately."
                confirm.addButton(withTitle: "Use Version")
                confirm.addButton(withTitle: "Cancel")
                guard confirm.runModal() == .alertFirstButtonReturn else { return }
            }
            try workshop.activate(item.title)
            current?.status(item.title.hasPrefix("Build ") ? "New version ready. Quit and reopen One Public to use it." : "Appearance restored.")
        } catch { alert(error) }
    }
}
