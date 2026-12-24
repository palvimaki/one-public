import AppKit

// The test uses an isolated library, hidden windows and an in-memory render.
@MainActor
enum VisualTest {
    static func run(at folder: URL) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let root = folder.deletingLastPathComponent().appendingPathComponent("Synthetic-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let test = try Workspace(root: root, sync: nil)
        test.testing = true
        try test.workshop.accept()
        test.installMenu()
        func capture(_ view: NSView, _ name: String) throws {
            view.layoutSubtreeIfNeeded()
            guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("Cannot render " + name) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
            (view.window?.backgroundColor ?? NSColor.black).setFill()
            view.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
            view.cacheDisplay(in: view.bounds, to: image)
            guard let data = image.representation(using: .png, properties: [:]) else { throw Failure("No pixels for " + name) }
            try data.write(to: folder.appendingPathComponent(name + ".png"))
        }
        test.welcome()
        let first = test.windows[0]
        try capture(first.surface, "Start")
        first.tools[2].performClick(nil)
        guard first.editing else { throw Failure("New failed.") }
        let sample = "At the edge of the lake\n\nThe ice began to sing just before sunrise. From the kitchen window I could see a thin line of open water, dark as ink, between the reeds and the island.\n\nFor a minute the whole lake was still.\n\nThen the light came over the trees."
        first.editor.insertText(sample, replacementRange: first.allText)
        test.summon()
        guard test.windows.count == 1, test.windows.first === first, first.editor.string == sample
        else { throw Failure("Command 1 must keep the open draft.") }
        guard first.flush(), let one = first.saved else { throw Failure("Save failed.") }
        try capture(first.surface, "Writing")
        guard first.tools.count == 5, first.tools.last?.toolTip == "Ask One  ⌘K",
              first.tools.last?.image != nil else { throw Failure("Expected one Ridge Mark.") }
        func waitFor(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(4)
            while !condition() && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            return condition()
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        first.tools.last?.performClick(nil)
        guard waitFor({ first.window.attachedSheet != nil }), let prompt = first.window.attachedSheet,
              let form = prompt.contentView, let field = views(form).compactMap({$0 as? PromptField}).first
        else { throw Failure("The Ridge Mark did not open the prompt.") }
        field.string = "howmany words in this"
        try capture(form, "Ask")
        field.submit?()
        guard waitFor({ first.window.attachedSheet != nil && first.window.attachedSheet !== prompt }),
              let answer = first.window.attachedSheet, let pane = answer.contentView,
              let reply = views(pane).compactMap({$0 as? NSTextView}).first(where: { $0.string.hasPrefix("51 words") }),
              reply.isSelectable, !reply.isEditable, first.editor.string == sample,
              try test.library.history(one.id).count == 1
        else { throw Failure("The word count question failed or changed the writing.") }
        try capture(pane, "Answer")
        first.window.endSheet(answer, returnCode: .alertFirstButtonReturn)
        guard waitFor({ first.window.attachedSheet == nil }) else { throw Failure("Answer did not close.") }
        let edit = WritingResult(text: "By", whole: false, action: nil)
        for choice in [NSApplication.ModalResponse.alertFirstButtonReturn, .alertSecondButtonReturn] {
            first.reviewEdit(edit, selection: NSRange(location: 0, length: 2))
            guard waitFor({ first.window.attachedSheet != nil }), let preview = first.window.attachedSheet,
                  let content = preview.contentView, first.editor.string == sample else {
                throw Failure("A suggestion was applied before review.")
            }
            if choice == .alertFirstButtonReturn { try capture(content, "Review") }
            first.window.endSheet(preview, returnCode: choice)
            guard waitFor({ first.window.attachedSheet == nil }) else { throw Failure("Review did not close.") }
        }
        guard first.editor.string.hasPrefix("By"), try test.library.history(one.id).count == 2 else { throw Failure("Selection replacement failed.") }
        let next = test.draft("Travel notes\nThe train arrives in Helsinki at ten.")!
        let two = next.identity
        test.summon()
        guard test.windows.count == 2, next.identity == two, next.editor.string.hasPrefix("Travel notes")
        else { throw Failure("Command 1 replaced the second draft.") }
        let last = test.draft("A letter to a friend\nFollow the river north.")!
        guard test.windows.count == 2, next === last, test.windows[0] === first,
              try test.library.note(two)?.text.hasPrefix("Travel") == true else { throw Failure("Two window limit failed.") }
        last.loadView()
        last.pendingSearch?.cancel()
        last.display(try test.library.search(""))
        try capture(last.surface,"Load")
        try last.checkRestore(two)
        first.editor.insertText(" Still writing.", replacementRange: NSRange(location: first.editor.string.utf16.count, length: 0))
        let pending = root.appendingPathComponent("Workshop/pending.json")
        try FileManager.default.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"fontSize":"-200"}"#.utf8).write(to: pending)
        var rejected = false
        do { try test.workshop.accept() } catch { rejected = true }
        guard rejected, first.flush(), try test.library.note(one.id)?.text.hasSuffix("Still writing.") == true else {
            throw Failure("A bad app change interrupted editing.")
        }
        try Data(#"{"fontSize":"23"}"#.utf8).write(to: pending)
        try test.workshop.accept()
        guard first.editor.font?.pointSize == 23 else { throw Failure("Appearance did not change.") }
        try capture(first.surface, "NewLook")
        let sheet = ShareSheet(text: sample, title: one.title)
        let content = sheet.panel.contentView!
        guard let tabs = content.subviews.compactMap({$0 as? NSSegmentedControl}).first else { throw Failure("Share tabs missing.") }
        for index in 0..<tabs.segmentCount {
            tabs.selectedSegment = index
            tabs.sendAction(tabs.action, to: tabs.target)
            try capture(content, "Share-" + (tabs.label(forSegment: index) ?? "\(index)"))
        }
        first.window.setContentSize(NSSize(width: 455, height: 410))
        first.layout()
        try capture(first.surface, "Narrow")
        let currentValue = first.editor.string
        first.loadView()
        first.pendingSearch?.cancel()
        first.display(try test.library.search(""))
        try first.checkRestore(one.id)
        first.window.makeFirstResponder(first.editor)
        test.undo()
        guard first.editor.string != currentValue else { throw Failure("Undo after reopening failed.") }
        test.redo()
        guard first.editor.string == currentValue else { throw Failure("Redo after reopening failed.") }
        last.window.performClose(nil)
        guard test.windows.count == 1, test.windows.first === first else { throw Failure("Second window did not close.") }
        first.tools[0].performClick(nil)
        guard test.windows.isEmpty else { throw Failure("Close failed.") }
        let restart = try Library(root: root, sync: nil)
        guard try restart.history(one.id).count >= 3, try restart.search("").count == 3 else { throw Failure("Reopen test failed.") }
        print("PASS start, edit, save, single Ridge, read-only answer, cancel and apply suggestion, third request, history, load, reopen, bad and good changes, share formats, resize, persistent undo, redo, close")
    }
}

extension Page {
    fileprivate func checkRestore(_ id: UUID) throws {
        guard let note = rows.first(where: { $0.id == id }) else { throw Failure("Missing recent document.") }
        owner.load(note, in: self)
        guard editor.string == note.text else { throw Failure("Reload changed text.") }
    }
}
