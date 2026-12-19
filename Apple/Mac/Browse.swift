import AppKit

extension Page {
    func setupLibrary() {
        search.placeholderString = "Search by title, words or meaning"
        search.delegate = self
        search.font = .systemFont(ofSize: 17)
        search.controlSize = .large
        search.focusRingType = .none
        search.target = self
        search.action = #selector(firstResult)
        results.drawsBackground = false
        results.hasVerticalScroller = true
        results.autohidesScrollers = true
        results.borderType = .noBorder
        results.documentView = list
    }

    func loadView() {
        guard flush() else { return }
        clear()
        browsing = true
        button("Close  ⌘W", "xmark") { [weak self] in self?.window.performClose(nil) }
        button("Import from Documents", "square.and.arrow.down") { [weak self] in self?.pickFiles() }
        button("New  ⌘N", "square.and.pencil") { [weak self] in self?.begin(note: nil); self?.show() }
        search.stringValue = ""
        surface.addSubview(search)
        surface.addSubview(results)
        layout()
        show()
        findNotes()
    }

    func controlTextDidChange(_ obj: Notification) { findNotes() }
    @objc func firstResult() {
        if let first = rows.first { owner.load(first, in: self) }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            if search.stringValue.isEmpty { start() }
            else { search.stringValue = ""; findNotes() }
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) { firstResult(); return true }
        return false
    }

    func findNotes() {
        pendingSearch?.cancel()
        let query = search.stringValue
        let db = owner.library
        pendingSearch = Task { [weak self] in
            do {
                if !query.isEmpty { try await Task.sleep(nanoseconds: 80_000_000) }
                let found = try await Task.detached(priority: .userInitiated) { try db.search(query) }.value
                guard !Task.isCancelled, let self, self.browsing else { return }
                self.display(found)
            } catch {
                if !Task.isCancelled { self?.owner.alert(error) }
            }
        }
    }

    func display(_ notes: [Note]) {
        let recent = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        let filtered = recent ? Array(notes.prefix { $0.updated >= cutoff }.prefix(100)) : notes
        rows = filtered
        list.subviews.forEach { $0.removeFromSuperview() }
        if filtered.isEmpty {
            let empty = NSTextField(labelWithString: recent ? "No recent drafts. Search all dates or import a file." : "No matching drafts.")
            empty.font = .systemFont(ofSize: 14)
            empty.textColor = .secondaryLabelColor
            empty.identifier = .init("heading")
            list.addSubview(empty)
        }
        var previous: Date?
        let day = DateFormatter()
        day.doesRelativeDateFormatting = true
        day.dateStyle = .long
        day.timeStyle = .none
        for note in filtered {
            if recent && !(previous.map { Calendar.current.isDate($0, inSameDayAs: note.updated) } ?? false) {
                let header = NSTextField(labelWithString: day.string(from: note.updated).uppercased())
                header.identifier = .init("heading")
                header.font = .systemFont(ofSize: 11, weight: .semibold)
                header.textColor = .secondaryLabelColor
                list.addSubview(header)
            }
            previous = note.updated
            let row = Control(note.title, nil) { [weak self] in
                guard let self else { return }
                self.owner.load(note, in: self)
            }
            row.alignment = .left
            row.lineBreakMode = .byTruncatingTail
            let caption = NSMutableAttributedString(string: "  " + note.title, attributes: [.font:NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor:ink])
            let details = note.tags.prefix(4).joined(separator: "   ·   ")
            let date = note.updated.formatted(date: recent ? .omitted : .abbreviated, time: .shortened)
            caption.append(.init(string:"\n   " + date + "     " + details, attributes:[.font:NSFont.systemFont(ofSize: 12), .foregroundColor:ink.withAlphaComponent(0.54)]))
            row.attributedTitle = caption
            list.addSubview(row)
        }
        layoutRows()
        list.scroll(.zero)
    }

    func layoutRows() {
        let w = results.contentSize.width
        var y: CGFloat = 0
        for item in list.subviews {
            if item.identifier?.rawValue == "heading" {
                item.frame = NSRect(x: 8, y: y+16, width: max(0,w-16), height: 19)
                y += 38
            } else {
                item.frame = NSRect(x: 0, y: y, width: w, height: 53)
                y += 55
            }
        }
        list.setFrameSize(NSSize(width: w, height: max(y+12, results.contentSize.height)))
    }

    func refreshLibrary() {
        if browsing { findNotes(); return }
        guard editing, !edited, let old = saved,
              let latest = try? owner.library.note(identity), latest.revision != old.revision else { return }
        // Never patch text under a person's cursor. Opening Load fetches the latest head.
        if latest.text != editor.string { status("A newer version is available in Load. Further edits here keep both versions.") }
    }

    func history() {
        guard editing, flush(), window.attachedSheet == nil else { return }
        do {
            let notes = try owner.library.history(identity)
            guard notes.count > 1 else { status("No earlier versions yet."); return }
            let panel = NSAlert()
            panel.messageText = "Document history"
            let list = NSStackView()
            list.orientation = .vertical
            list.alignment = .leading
            list.spacing = 12
            let text = NSTextView()
            text.isEditable = false
            text.isSelectable = true
            text.font = .systemFont(ofSize: 15)
            text.textContainerInset = NSSize(width: 8, height: 9)
            text.isVerticallyResizable = true
            text.autoresizingMask = .width
            text.textContainer?.widthTracksTextView = true
            let preview = NSScrollView()
            preview.hasVerticalScroller = true
            preview.documentView = text
            let labels = notes.enumerated().map { index, note in
                "\(notes.count-index)    \(note.updated.formatted(date: .abbreviated, time: .standard))    \(note.text.count) characters"
            }
            let selector = VersionPicker(labels: labels, notes: notes, preview: text)
            list.addArrangedSubview(selector)
            list.addArrangedSubview(preview)
            preview.widthAnchor.constraint(equalToConstant: 390).isActive = true
            preview.heightAnchor.constraint(equalToConstant: 225).isActive = true
            list.setFrameSize(list.fittingSize)
            panel.accessoryView = list
            panel.addButton(withTitle: "Restore")
            panel.addButton(withTitle: "Cancel")
            let token = session
            panel.beginSheetModal(for: window) { [weak self] answer in
                guard let self, answer == .alertFirstButtonReturn, self.session == token else { return }
                self.replace(self.allText, with: notes[selector.indexOfSelectedItem].text)
            }
        } catch { owner.alert(error) }
    }
}

final class VersionPicker: NSPopUpButton {
    let notes: [Note]
    weak var preview: NSTextView?
    init(labels: [String], notes: [Note], preview: NSTextView) {
        self.notes = notes
        self.preview = preview
        super.init(frame: .zero, pullsDown: false)
        addItems(withTitles: labels)
        target = self
        action = #selector(change)
        selectItem(at: 1)
        change()
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func change() {
        preview?.string = notes[indexOfSelectedItem].text
        preview?.scrollToBeginningOfDocument(nil)
    }
}
