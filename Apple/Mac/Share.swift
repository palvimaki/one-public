import AppKit
import Carbon
import PDFKit
import UniformTypeIdentifiers

@MainActor
enum OneShare {
    static func present(text: String, title: String, in window: NSWindow) {
        let sheet = ShareSheet(text: text, title: title)
        window.beginSheet(sheet.panel) { [sheet] _ in sheet.panel.orderOut(nil) }
    }

    // Only insert spacing between adjacent nonempty lines. Existing breaks stay intact.
    static func xPost(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?m)^([^\S\r\n]*\S[^\r\n]*)(\r\n|\n|\r)(?=[^\S\r\n]*\S)"#,
                                  with: "$1$2$2", options: .regularExpression)
    }

    static func whatsapp(_ text: String) -> String { "```\n\(text)\n```" }

    static func filename(_ title: String) -> String {
        let invalid = CharacterSet.controlCharacters.union(.init(charactersIn: "/:"))
        let clean = title.components(separatedBy: invalid).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".")))
        var name = ""
        for character in clean {
            guard name.utf8.count + character.utf8.count <= 180 else { break }
            name.append(character)
        }
        return name.isEmpty ? "One" : name
    }

    private static let address = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[\s<(:])([A-Z0-9_'+%-]+(?:\.[A-Z0-9_'+%-]+)*@(?:[A-Z0-9-]+\.)+[A-Z]{2,63})(?=\.?([\s>),;!?]|$))"#)

    static func suggestedRecipient(_ text: String) -> String {
        // Avoid guessing between people or suggesting a partial address.
        guard let at = text.firstIndex(of: "@"), at == text.lastIndex(of: "@"),
              let match = address.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return "" }
        return (text as NSString).substring(with: match.range(at: 1))
    }

    static func validRecipient(_ text: String) -> Bool {
        !text.isEmpty && suggestedRecipient(text) == text
    }

    // User data never becomes AppleScript source. Only the Send button calls this.
    static let mailSource = """
    on deliver(destinationAddress, messageTitle, messageBody)
        tell application id "com.apple.mail"
            set draftMessage to make new outgoing message with properties {visible:false, subject:messageTitle, content:messageBody}
            tell draftMessage to make new to recipient at end of to recipients with properties {address:destinationAddress}
            return send draftMessage
        end tell
    end deliver
    """

    static func mailEvent(to: String, subject: String, body: String) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kASAppleScriptSuite),
            eventID: AEEventID(kASSubroutineEvent), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(.init(string: "deliver"), forKeyword: AEKeyword(keyASSubroutineName))
        let arguments = NSAppleEventDescriptor.list()
        for (index, value) in [to, subject, body].enumerated() {
            arguments.insert(.init(string: value), at: index + 1)
        }
        event.setParam(arguments, forKeyword: AEKeyword(keyDirectObject))
        return event
    }

    static let charcoal = NSColor(srgbRed: 0.095, green: 0.091, blue: 0.086, alpha: 1)
    static let ivory = NSColor(srgbRed: 0.975, green: 0.957, blue: 0.91, alpha: 1)

    enum ExportError: LocalizedError {
        case tooTall, render
        var errorDescription: String? {
            switch self {
            case .tooTall: return "Too long for one image. Choose PDF to keep every line."
            case .render: return "Couldn’t render the whole document. Try Text."
            }
        }
    }

    private static func layout(_ text: String, size: CGFloat, dark: Bool) -> CTFramesetter {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = size * 0.32
        let formatted = NSAttributedString(string: text, attributes: [
            .font: NSFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size),
            .foregroundColor: dark ? ivory : charcoal,
            .paragraphStyle: paragraph, .ligature: 0
        ])
        return CTFramesetterCreateWithAttributedString(formatted)
    }

    private static func draw(_ layout: CTFramesetter, at start: Int, on context: CGContext,
                             page: CGRect, margin: CGFloat, dark: Bool) -> Int {
        context.textMatrix = .identity
        context.setFillColor((dark ? charcoal : ivory).cgColor)
        context.fill(page)
        let path = CGPath(rect: page.insetBy(dx: margin, dy: margin), transform: nil)
        let frame = CTFramesetterCreateFrame(layout, CFRange(location: start, length: 0), path, nil)
        CTFrameDraw(frame, context)
        return CTFrameGetVisibleStringRange(frame).length
    }

    static func pdf(_ text: String, dark: Bool) throws -> Data {
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw ExportError.render }
        let layout = layout(text, size: 15, dark: dark)
        var offset = 0
        let count = text.utf16.count
        repeat {
            context.beginPDFPage(nil)
            let length = draw(layout, at: offset, on: context, page: page, margin: 62, dark: dark)
            context.endPDFPage()
            guard length > 0 || count == 0 else { throw ExportError.render }
            offset += length
        } while offset < count
        context.closePDF()
        return data as Data
    }

    static func image(_ text: String) throws -> Data {
        let width: CGFloat = 1440, margin: CGFloat = 130
        let size: CGFloat = text.count < 150 ? 62 : 43
        let layout = layout(text, size: size, dark: true)
        var fit = CFRange()
        let content = CTFramesetterSuggestFrameSizeWithConstraints(layout, CFRange(), nil,
            CGSize(width: width - 2 * margin, height: 16000 - 2 * margin), &fit)
        guard fit.length == text.utf16.count else { throw ExportError.tooTall }
        let height = max(760, ceil(content.height) + 2 * margin + 6)
        guard let context = CGContext(data: nil, width: Int(width), height: Int(height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ExportError.render }
        let page = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(charcoal.cgColor)
        context.fill(page)
        let inset = max(0, floor((height - content.height - 2 * margin - 6) / 2))
        let drawn = draw(layout, at: 0, on: context, page: page.insetBy(dx: 0, dy: inset),
                         margin: margin, dark: true)
        guard drawn == text.utf16.count, let result = context.makeImage() else { throw ExportError.render }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString,
                                                                 1, nil) else { throw ExportError.render }
        CGImageDestinationAddImage(destination, result, nil)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.render }
        return bytes as Data
    }
}

@MainActor
final class ShareSheet: NSObject {
    private enum Format: String, CaseIterable {
        case x = "X", whatsapp = "WhatsApp", image = "Image", pdf = "PDF", mail = "Email", text = "Text"
    }

    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 592, height: 490),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    private let text: String
    private let name: String
    private let format = NSSegmentedControl(labels: Format.allCases.map(\.rawValue),
                                             trackingMode: .selectOne, target: nil, action: nil)
    private let style = NSSegmentedControl(labels: ["Paper", "Dark"], trackingMode: .selectOne,
                                            target: nil, action: nil)
    private let recipient = NSTextField()
    private let subject = NSTextField()
    private let search = NSSearchField()
    private let preview = NSView(frame: NSRect(x: 24, y: 68, width: 544, height: 358))
    private let status = NSTextField(labelWithString: "")
    private let action = NSButton(title: "", target: nil, action: nil)
    private var selected: Format { Format.allCases[format.selectedSegment] }
    private var bytes: Data?
    private var pdf: PDFView?
    private var displayed = ""

    init(text: String, title: String) {
        self.text = text
        self.name = OneShare.filename(title)
        super.init()
        panel.title = "Share"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(srgbRed: 0.15, green: 0.145, blue: 0.135, alpha: 1)
        panel.isReleasedWhenClosed = false
        let content = panel.contentView!
        format.target = self
        format.action = #selector(refresh)
        format.selectedSegment = 0
        format.segmentDistribution = .fillProportionally
        format.frame = NSRect(x: 22, y: 440, width: 548, height: 30)
        style.target = self
        style.action = #selector(refresh)
        style.selectedSegment = 0
        style.frame = NSRect(x: 0, y: 330, width: 152, height: 26)
        search.frame = NSRect(x: 310, y: 331, width: 234, height: 24)
        search.placeholderString = "Find in PDF"
        search.target = self
        search.action = #selector(find)
        recipient.stringValue = OneShare.suggestedRecipient(text)
        subject.stringValue = title.components(separatedBy: .newlines).joined(separator: " ")
        recipient.placeholderString = "Recipient’s email address"
        subject.placeholderString = "Subject"
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 9
        preview.layer?.masksToBounds = true
        status.frame = NSRect(x: 24, y: 24, width: 302, height: 20)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        status.lineBreakMode = .byTruncatingTail
        let close = NSButton(title: "Done", target: self, action: #selector(dismiss))
        close.keyEquivalent = "\u{1b}"
        close.frame = NSRect(x: 332, y: 16, width: 80, height: 32)
        action.target = self
        action.action = #selector(performAction)
        action.frame = NSRect(x: 415, y: 16, width: 157, height: 32)
        action.bezelColor = NSColor(srgbRed: 0.42, green: 0.32, blue: 0.21, alpha: 1)
        for view in [format, preview, status, close, action] { content.addSubview(view) }
        refresh()
    }

    private func showText(_ string: String, height: CGFloat, monospaced: Bool = false) {
        displayed = string
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: preview.bounds.width, height: height)
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.textContainerInset = NSSize(width: 19, height: 18)
        view.backgroundColor = OneShare.charcoal
        view.textColor = OneShare.ivory
        view.font = monospaced ? .monospacedSystemFont(ofSize: 15, weight: .regular) : .systemFont(ofSize: 17)
        view.string = string
        scroll.backgroundColor = OneShare.charcoal
        preview.addSubview(scroll)
    }

    private func showMail() {
        for (field, label, y) in [(recipient, "To", 328), (subject, "Subject", 294)] {
            let caption = NSTextField(labelWithString: label)
            caption.frame = NSRect(x: 0, y: y + 3, width: 63, height: 19)
            caption.textColor = .secondaryLabelColor
            field.frame = NSRect(x: 67, y: y, width: 474, height: 25)
            preview.addSubview(caption)
            preview.addSubview(field)
        }
        showText(text, height: 280)
        status.stringValue = "Check the recipient before sending."
        action.title = "Send through Mail"
    }

    private func showPDF() throws {
        let data = try OneShare.pdf(text, dark: style.selectedSegment == 1)
        guard let document = PDFDocument(data: data) else { throw OneShare.ExportError.render }
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 544, height: 317))
        view.backgroundColor = OneShare.charcoal
        view.document = document
        view.displayMode = .singlePageContinuous
        view.scaleFactor = (view.bounds.width - 30) / 595
        if let page = document.page(at: 0) { view.go(to: page) }
        pdf = view
        bytes = data
        preview.addSubview(view)
        preview.addSubview(style)
        preview.addSubview(search)
        find()
        action.title = "Save PDF…"
    }

    @objc private func find() {
        guard let view = pdf, let document = view.document else { return }
        let term = search.stringValue
        if term.isEmpty {
            view.clearSelection()
            status.stringValue = document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages"
        } else if let match = document.findString(term, fromSelection: view.currentSelection, withOptions: .caseInsensitive)
                    ?? document.findString(term, fromSelection: nil, withOptions: .caseInsensitive) {
            view.setCurrentSelection(match, animate: true)
            view.scrollSelectionToVisible(nil)
            status.stringValue = "Press Return to find the next match."
        } else {
            view.clearSelection()
            status.stringValue = "No matches"
        }
    }

    @objc private func refresh() {
        preview.subviews.forEach { $0.removeFromSuperview() }
        pdf = nil
        bytes = nil
        action.isEnabled = true
        status.toolTip = nil
        action.title = "Copy"
        do {
            switch selected {
            case .x:
                showText(OneShare.xPost(text), height: 358)
                status.stringValue = "\(displayed.count) characters including spaces"
            case .whatsapp:
                showText(OneShare.whatsapp(text), height: 358, monospaced: true)
                status.stringValue = "Copy with the backticks for WhatsApp."
            case .image:
                action.title = "Save Image…"
                let data = try OneShare.image(text)
                guard let image = NSImage(data: data) else { throw OneShare.ExportError.render }
                let view = NSImageView(frame: preview.bounds)
                view.imageScaling = .scaleProportionallyUpOrDown
                view.image = image
                preview.addSubview(view)
                bytes = data
                status.stringValue = "PNG  ·  \(Int(image.size.width)) × \(Int(image.size.height))"
            case .pdf:
                try showPDF()
            case .mail:
                showMail()
            case .text:
                showText(text, height: 358)
                bytes = Data(text.utf8)
                status.stringValue = "Plain text with any filename."
                action.title = "Save Text…"
            }
        } catch {
            showText(error.localizedDescription, height: 358)
            status.stringValue = ""
            action.isEnabled = false
        }
    }

    @objc private func dismiss() {
        panel.sheetParent?.endSheet(panel)
    }

    @objc private func performAction() {
        switch selected {
        case .x, .whatsapp:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            status.stringValue = pasteboard.setString(displayed, forType: .string) ? "Copied" : "Copy failed"
        case .mail:
            send()
        case .text, .image, .pdf:
            guard let data = bytes else { return }
            let save = NSSavePanel()
            let ext = selected == .text ? "txt" : selected == .image ? "png" : "pdf"
            save.nameFieldStringValue = name + "." + ext
            save.isExtensionHidden = false
            save.allowsOtherFileTypes = true
            save.beginSheetModal(for: panel) { [weak self] response in
                guard response == .OK, let url = save.url, let self else { return }
                do {
                    try data.write(to: url, options: .atomic)
                    self.status.stringValue = "Saved \(url.lastPathComponent)"
                } catch {
                    self.panel.presentError(error)
                }
            }
        }
    }

    private func send() {
        let to = recipient.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OneShare.validRecipient(to) else {
            status.stringValue = "Enter one valid email address."
            panel.makeFirstResponder(recipient)
            return
        }
        guard !subject.stringValue.contains(where: \.isNewline) else {
            status.stringValue = "Keep the subject on one line."
            return
        }
        action.isEnabled = false
        var error: NSDictionary?
        let event = OneShare.mailEvent(to: to, subject: subject.stringValue, body: text)
        let result = NSAppleScript(source: OneShare.mailSource)?.executeAppleEvent(event, error: &error)
        guard error == nil && result?.booleanValue == true else {
            status.stringValue = "Check Mail before trying again."
            status.toolTip = error?[NSAppleScript.errorMessage] as? String
            action.isEnabled = true
            return
        }
        status.stringValue = "Handed to Mail"
        action.title = "Sent to Mail"
    }
}
