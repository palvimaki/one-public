import AppKit

extension Page {
    var allText: NSRange { NSRange(location: 0, length: editor.string.utf16.count) }

    func replace(_ selection: NSRange, with replacement: String) {
        guard editing, Range(selection, in: editor.string) != nil else { return }
        guard (editor.string as NSString).substring(with: selection) != replacement else { return }
        guard flush() else { return }
        editor.breakUndoCoalescing()
        editor.insertText(replacement, replacementRange: selection)
        editor.breakUndoCoalescing()
        _ = flush()
    }

    func status(_ value: String, sticky: Bool = false) {
        guard !message.stringValue.hasPrefix("Unsaved") else { return }
        message.stringValue = value
        message.toolTip = value
        autoHide?.invalidate()
        guard !sticky else { return }
        autoHide = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            Task { @MainActor in
                if self?.message.stringValue == value { self?.message.stringValue = "" }
            }
        }
    }

    func pickFiles() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.prompt = "Import"
        picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        show()
        picker.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.importFiles(picker.urls) }
        }
    }

    func importImage(_ data: Data) {
        do {
            let suffix = data.starts(with:[0x49,0x49]) || data.starts(with:[0x4d,0x4d]) ? "tiff" : "png"
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
            try data.write(to: temp, options: .atomic)
            importFiles([temp], temporary: true)
        } catch { owner.alert(error) }
    }

    func importFiles(_ urls: [URL], temporary: Bool = false) {
        guard !urls.isEmpty else { return }
        if !editing { begin(note: nil); show() }
        guard job == nil else {
            if temporary { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
            status("Finish the current request first.")
            return
        }
        let point = editor.selectedRange()
        let token = session, before = generation
        status("Importing…", sticky: true)
        job = Task { [weak self] in
            defer {
                if temporary { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
                if self?.session == token { self?.job = nil }
            }
            var parts = [String](), errors = [String]()
            for url in urls {
                if Task.isCancelled { return }
                self?.status("Reading \(url.lastPathComponent)…", sticky: true)
                do { parts.append(try await OneImport.text(from: url)) }
                catch { errors.append(url.lastPathComponent + "\n" + error.localizedDescription) }
            }
            guard !Task.isCancelled, let self, self.session == token else { return }
            self.status("")
            if !parts.isEmpty {
                let text = parts.joined(separator: "\n\n")
                if before == self.generation { self.replace(point, with: text) }
                else { self.offer(text, title: "Your draft changed while importing") }
            }
            if !errors.isEmpty { self.owner.alert(Failure(errors.joined(separator: "\n\n"))) }
        }
    }

    func share(_ text: String? = nil) {
        guard editing, flush(), window.attachedSheet == nil else { return }
        let content = text ?? editor.string
        guard !content.isEmpty else { status("Write something first."); return }
        OneShare.present(text: content, title: Intelligence.title(content), in: window)
    }

    func export(_ text: String? = nil) {
        guard editing, flush() else { return }
        let value = text ?? editor.string
        let picker = NSSavePanel()
        picker.nameFieldStringValue = OneShare.filename(Intelligence.title(value)) + ".txt"
        picker.isExtensionHidden = false
        picker.allowsOtherFileTypes = true
        picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = picker.url else { return }
            do { try Data(value.utf8).write(to: url, options: .atomic) }
            catch { self?.owner.alert(error) }
        }
    }

    func replyPanel(_ value: String, title: String, insert: Bool) -> NSAlert {
        let panel = NSAlert()
        panel.icon = NSImage(named: "Ridge")
        panel.messageText = title
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 395, height: value.count < 90 ? 68 : 190))
        text.isEditable = false
        text.isSelectable = true
        text.autoresizingMask = .width
        text.textContainerInset = NSSize(width: 9, height: 9)
        text.font = .systemFont(ofSize: 15)
        text.string = value
        let pane = NSScrollView(frame: text.frame)
        pane.hasVerticalScroller = true
        pane.autohidesScrollers = true
        pane.documentView = text
        panel.accessoryView = pane
        panel.addButton(withTitle: "Done")
        if insert { panel.addButton(withTitle: "Insert at Cursor") }
        return panel
    }

    func offer(_ value: String, title: String, insert: Bool = true) {
        let panel = replyPanel(value, title: title, insert: insert)
        let token = session
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard insert, let self, token == self.session, answer == .alertSecondButtonReturn else { return }
            self.replace(NSRange(location: self.editor.selectedRange().location, length: 0), with: value)
        }
    }

    func reviewEdit(_ edit: WritingResult, selection: NSRange) {
        let token = session, before = generation
        let target = edit.whole ? allText : selection
        let panel = replyPanel(edit.text, title: edit.whole ? "Replace draft?" : "Replace selection?", insert: false)
        panel.buttons.first?.title = "Cancel"
        let label = edit.action == "export" ? "Apply and Export…" : edit.action == "share" ? "Apply and Share…" : "Apply"
        panel.addButton(withTitle: label)
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertSecondButtonReturn, let self, self.session == token, self.editing else { return }
            guard self.generation == before else { self.status("Draft changed. The suggestion was discarded."); return }
            guard self.flush() else { return }
            self.replace(target, with: edit.text)
            if edit.action == "export" { self.export(edit.text) }
            if edit.action == "share" { self.share(edit.text) }
        }
    }

    func promptPanel(initial: String = "", includeDraft: Bool = true, clarification: String? = nil) -> (NSAlert, PromptField) {
        let panel = NSAlert()
        panel.messageText = "Ask One"
        panel.icon = NSImage(named: "Ridge")
        if let clarification {
            panel.informativeText = clarification
        } else if !includeDraft || !editing {
            panel.informativeText = "Ask about One. Your configured assistant may read the app source. No draft is shared."
        } else {
            let target = editor.selectedRange().length > 0 ? "your selection" : "this draft"
            panel.informativeText = "Try “word count” offline for \(target). Other requests go to your configured assistant and may include the full draft or app source."
        }
        let input = PromptField(frame: NSRect(x: 0, y: 0, width: 395, height: 88))
        input.font = .systemFont(ofSize: 15)
        input.isRichText = false
        input.textContainerInset = NSSize(width: 9, height: 9)
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.string = initial
        input.setSelectedRange(NSRange(location: initial.utf16.count, length: 0))
        input.autoresizingMask = .width
        input.isVerticallyResizable = true
        let field = NSScrollView(frame: input.frame)
        field.hasVerticalScroller = true
        field.autohidesScrollers = true
        field.documentView = input
        panel.accessoryView = field
        let ask = panel.addButton(withTitle: "Ask One")
        panel.addButton(withTitle: "Cancel")
        input.submit = { [weak ask] in ask?.performClick(nil) }
        panel.window.initialFirstResponder = input
        return (panel, input)
    }

    func prompt(initial: String = "", includeDraft: Bool = true, clarification: String? = nil) {
        guard window.attachedSheet == nil else { return }
        guard job == nil else { status("One request is already in progress."); return }
        guard flush() else { return }
        let point = editor.selectedRange()
        let (panel, input) = promptPanel(initial: initial, includeDraft: includeDraft, clarification: clarification)
        let token = session
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, self.session == token else { return }
            let prompt = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else { return }
            self.performPrompt(prompt, selection: point, includeDraft: self.editing && includeDraft)
        }
    }

    func performPrompt(_ request: String, selection: NSRange, includeDraft: Bool) {
        let token = session, before = generation
        let original = includeDraft ? editor.string : nil
        status("Working…", sticky: true)
        job = Task { [weak self] in
            defer { if self?.session == token { self?.job = nil } }
            do {
                let response = try await OneAgent.ask(prompt: request, text: original, selection: selection)
                guard let self, !Task.isCancelled, token == self.session else { return }
                self.status("")
                switch response {
                case .clarify(let question):
                    self.job = nil
                    self.prompt(initial: request + " ", includeDraft: includeDraft, clarification: question)
                case .app(let message):
                    try self.owner.workshop.accept()
                    self.offer(message, title: "One Public", insert: false)
                case .answer(let message):
                    self.offer(message, title: "One Public", insert: false)
                case .edit(let result):
                    guard let original, self.editing else { return }
                    guard before == self.generation, self.editor.string == original else {
                        self.offer(result.text, title: "Your draft changed while waiting for the reply", insert: false)
                        return
                    }
                    self.reviewEdit(result, selection: selection)
                }
            } catch {
                guard !Task.isCancelled, let self, self.session == token else { return }
                self.status("")
                self.owner.alert(error)
            }
        }
    }
}

final class PromptField: NSTextView {
    var submit: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if [36,76].contains(event.keyCode) && !event.modifierFlags.contains(.shift) { submit?() }
        else { super.keyDown(with: event) }
    }
}
