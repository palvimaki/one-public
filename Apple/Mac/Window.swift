import AppKit

extension NSColor {
    convenience init(one hex: String) {
        let n = UInt32(hex.dropFirst(), radix: 16) ?? 0xE8E6DF
        self.init(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat(n >> 8 & 255) / 255,
                  blue: CGFloat(n & 255) / 255, alpha: 1)
    }
}

final class Frame: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    var offscreen = false
    override func sendEvent(_ event: NSEvent) {
        if event.type == .mouseMoved { (contentView as? Surface)?.moved?() }
        super.sendEvent(event)
    }
}

final class Surface: NSView {
    override var isFlipped: Bool { true }
    var resize: (() -> Void)?
    var moved: (() -> Void)?
    var drop: (([URL]) -> Void)?
    override func layout() { super.layout(); resize?() }
    override func draw(_ dirtyRect: NSRect) {
        (window?.backgroundColor ?? NSColor.black).setFill()
        dirtyRect.fill()
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) }
        else { window?.performDrag(with: event) }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.availableType(from: [.fileURL]) == nil ? [] : .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly:true]) as? [URL], !urls.isEmpty else { return false }
        drop?(urls)
        return true
    }
}

final class Control: NSButton {
    var run: (() -> Void)?
    var hover = false
    var normal: CGFloat = 0.72
    var hasFill = false
    var hoverArea: NSTrackingArea?
    init(_ name: String, _ symbol: String?, _ action: @escaping () -> Void) {
        super.init(frame: .zero)
        run = action
        title = symbol == nil ? name : ""
        toolTip = name
        setAccessibilityLabel(name)
        target = self
        self.action = #selector(hit)
        isBordered = false
        focusRingType = .default
        wantsLayer = true
        layer?.cornerRadius = 9
        if let symbol {
            let item = symbol == "Ridge" ? NSImage(named: "Ridge")?.copy() as? NSImage :
                NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            item?.isTemplate = true
            image = item
            imagePosition = .imageOnly
            imageScaling = .scaleProportionallyUpOrDown
            if symbol != "Ridge" {
                symbolConfiguration = .init(pointSize: 16, weight: .regular)
                imageScaling = .scaleNone
            }
        }
        redraw()
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func hit() { run?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = hoverArea { removeTrackingArea(old) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) { hover = true; redraw() }
    override func mouseExited(with event: NSEvent) { hover = false; redraw() }
    func redraw() {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(hover ? 0.105 : (hasFill ? 0.052 : 0)).cgColor
        contentTintColor = NSColor.white.withAlphaComponent(hover ? 1 : normal)
    }
}

@MainActor
final class Page: NSObject, NSWindowDelegate, NSTextViewDelegate, NSSearchFieldDelegate {
    unowned let owner: Workspace
    let window: Frame
    let surface = Surface()
    let editor = OneTextView(frame: .zero)
    let scroll = NSScrollView()
    let message = NSTextField(labelWithString: "")
    let title = NSTextField(labelWithString: "")
    let search = NSSearchField()
    let results = NSScrollView()
    let list = Surface()
    var tools = [Control]()
    var rows = [Note]()
    var identity = UUID()
    var saved: Note?
    var editing = false
    var browsing = false
    var edited = false
    var generation = 0
    var session = UUID()
    var pendingSave: Timer?
    var pendingSearch: Task<Void,Never>?
    var job: Task<Void,Never>?
    var autoHide: Timer?
    var fading = false
    var style: [String:String] { owner.style }
    var width: CGFloat { min(max(280, surface.bounds.width - 92), Double(style["columnWidth"] ?? "") ?? 710) }
    var paper: NSColor { NSColor(one: style["paper"] ?? "#121315") }
    var ink: NSColor { NSColor(one: style["ink"] ?? "#E8E6DF") }
    var target: NSResponder? { editing ? editor : (browsing ? search : nil) }
    var earlier: [Note]?
    var later = [Note]()
    var restoring = false

    init(owner: Workspace) {
        self.owner = owner
        window = Frame(contentRect: .init(x: 0, y: 0, width: 870, height: 660),
                       styleMask: [.titled,.resizable,.fullSizeContentView,.closable,.miniaturizable],
                       backing: .buffered, defer: false)
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary,.moveToActiveSpace]
        window.minSize = .init(width: 440, height: 350)
        window.acceptsMouseMovedEvents = true
        window.isRestorable = false
        window.setContentSize(NSSize(width: 870, height: 660))
        for button in [NSWindow.ButtonType.closeButton,.miniaturizeButton,.zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.contentView = surface
        surface.registerForDraggedTypes([.fileURL])
        surface.resize = { [weak self] in self?.layout() }
        surface.drop = { [weak self] in self?.importFiles($0) }
        surface.moved = { [weak self] in self?.reveal() }
        window.center()
        setupEditor()
        setupLibrary()
        message.alignment = .center
        message.font = .systemFont(ofSize: 12, weight: .medium)
        message.lineBreakMode = .byTruncatingTail
        message.isSelectable = true
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.alignment = .center
        applyStyle()
    }

    func setupEditor() {
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFindPanel = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.minSize = .zero
        editor.maxSize = .init(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = .width
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 710, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = NSSize(width: 0, height: 12)
        editor.delegate = self
        editor.onURLs = { [weak self] in self?.importFiles($0) }
        editor.onImage = { [weak self] in self?.importImage($0) }
        editor.onActivity = { [weak self] in self?.dim() }
        scroll.documentView = editor
    }

    func applyStyle() {
        window.backgroundColor = paper
        surface.needsDisplay = true
        list.needsDisplay = true
        let size = CGFloat(Double(style["fontSize"] ?? "") ?? 19)
        let font = NSFont(name: style["fontName"] ?? "", size: size) ?? .systemFont(ofSize: size)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = Double(style["lineSpacing"] ?? "") ?? 6
        editor.font = font
        editor.textColor = ink
        editor.insertionPointColor = ink
        editor.selectedTextAttributes = [.backgroundColor:ink.withAlphaComponent(0.23),.foregroundColor:ink]
        editor.defaultParagraphStyle = paragraph
        let attrs: [NSAttributedString.Key:Any] = [.font: font,.foregroundColor: ink,.paragraphStyle: paragraph]
        editor.typingAttributes = attrs
        editor.textStorage?.setAttributes(attrs, range: NSRange(location: 0, length: editor.string.utf16.count))
        message.textColor = ink.withAlphaComponent(0.76)
        title.textColor = ink.withAlphaComponent(0.52)
        if editing { layout() }
    }

    func show() {
        guard !window.offscreen else { return }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(target)
    }

    func clear() {
        job?.cancel(); job = nil
        pendingSave?.invalidate()
        pendingSearch?.cancel()
        autoHide?.invalidate()
        session = UUID()
        message.stringValue = ""
        window.makeFirstResponder(nil)
        window.undoManager?.removeAllActions()
        editor.string = ""
        editor.undoManager?.removeAllActions()
        surface.subviews.forEach { $0.removeFromSuperview() }
        surface.addSubview(message)
        message.frame = NSRect(x: 28, y: surface.bounds.height-31, width: surface.bounds.width-56, height: 20)
        message.autoresizingMask = [.width, .minYMargin]
        list.subviews.forEach { $0.removeFromSuperview() }
        tools.removeAll()
        rows.removeAll()
        editing = false
        browsing = false
        saved = nil
        edited = false
        generation = 0
        earlier = nil
        later.removeAll()
        identity = UUID()
        title.stringValue = ""
        title.alphaValue = 1
        fading = false
        window.title = "One Public"
    }

    @discardableResult
    func button(_ name: String, _ symbol: String?, _ action: @escaping () -> Void) -> Control {
        let control = Control(name, symbol, action)
        tools.append(control)
        surface.addSubview(control)
        return control
    }

    func start() {
        guard flush() else { return }
        clear()
        button("Close", "xmark") { [weak self] in self?.window.performClose(nil) }
        let mark = button("Ask One  ⌘K", "Ridge") { [weak self] in self?.prompt() }
        mark.normal = 0.9; mark.redraw()
        let word = NSTextField(labelWithString: "One Public")
        let serif = NSFont.systemFont(ofSize: 60, weight: .regular).fontDescriptor.withDesign(.serif)
        word.font = serif.flatMap { NSFont(descriptor: $0, size: 60) } ?? .systemFont(ofSize: 60, weight: .light)
        word.textColor = ink
        word.alignment = .center
        word.identifier = .init("wordmark")
        surface.addSubview(word)
        for (i, label) in ["New", "Load"].enumerated() {
            let control = button(label, nil) { [weak self] in
                guard let self else { return }
                if i == 0 { self.begin(note: nil); self.show() } else { self.loadView() }
            }
            control.hasFill = true; control.redraw()
            let line = NSMutableAttributedString(string: label, attributes: [.font:NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor:ink])
            let para = NSMutableParagraphStyle()
            para.firstLineHeadIndent = 22
            para.tabStops = [NSTextTab(textAlignment: .right, location: 222)]
            line.append(.init(string: i == 0 ? "\t⌘N" : "\t⌘L", attributes: [.font:NSFont.systemFont(ofSize: 13), .foregroundColor:ink.withAlphaComponent(0.50)]))
            line.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: line.length))
            control.attributedTitle = line
        }
        layout()
    }

    func begin(note: Note?, seed: String = "") {
        guard flush() else { return }
        clear()
        editing = true
        saved = note
        identity = note?.id ?? UUID()
        surface.addSubview(scroll)
        surface.addSubview(title)
        button("Close  ⌘W", "xmark") { [weak self] in self?.window.performClose(nil) }
        button("Load  ⌘L", "tray.full") { [weak self] in self?.loadView() }
        button("Document history", "clock.arrow.circlepath") { [weak self] in self?.history() }
        button("Share and export", "square.and.arrow.up") { [weak self] in self?.share() }
        button("Ask One  ⌘K", "Ridge") { [weak self] in self?.prompt() }
        layout()
        editor.string = note?.text ?? seed
        applyStyle()
        editor.setSelectedRange(NSRange(location: note == nil ? seed.utf16.count : 0, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        window.undoManager?.removeAllActions()
        updateHeading()
        if note == nil && !seed.isEmpty { edited = true; _ = flush() }
        window.makeFirstResponder(editor)
    }

    func layout() {
        let w = surface.bounds.width, h = surface.bounds.height
        guard w > 0, h > 0, let close = tools.first else { return }
        close.frame = NSRect(x: 14, y: 18, width: 32, height: 32)
        if editing, tools.count >= 2 {
            tools[1].frame = NSRect(x: 50, y: 18, width: 32, height: 32)
            for i in tools.indices.dropFirst(2) {
                tools[i].frame = NSRect(x: w - 51 - CGFloat(tools.count-1-i)*39, y: 18, width: 32, height: 32)
            }
            let left = min(148, max(98, (w-300)/2))
            title.frame = NSRect(x: left, y: 26, width: max(0,w - 148 - left), height: 18)
            let top = min(90, max(61, h * 0.115))
            scroll.frame = NSRect(x: (w-width)/2, y: top, width: width, height: max(60, h-top-42))
            editor.minSize = NSSize(width: 0, height: scroll.contentSize.height)
            editor.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, editor.frame.height)))
            message.frame = NSRect(x: 28, y: h-31, width: w-56, height: 20)
        } else if browsing, tools.count >= 3 {
            let margin = max(40, (w-600)/2)
            tools[1].frame = NSRect(x: w-93, y: 18, width: 32, height: 32)
            tools[2].frame = NSRect(x: w-51, y: 18, width: 32, height: 32)
            search.frame = NSRect(x: margin, y: 67, width: w-2*margin, height: 35)
            results.frame = NSRect(x: margin, y: 116, width: w-2*margin, height: max(100,h-150))
            layoutRows()
        } else if tools.count == 4 {
            let y = h/2 - 144
            tools[1].frame = NSRect(x: w/2-24, y: y, width: 48, height: 48)
            surface.subviews.first { $0.identifier?.rawValue == "wordmark" }?.frame =
                NSRect(x: 12, y: y+60, width: w-24, height: 92)
            for i in 2...3 {
                tools[i].frame = NSRect(x: w/2-123, y: y+178+CGFloat(i-2)*58, width: 246, height: 50)
            }
        }
    }

    func reveal() {
        guard editing, fading else { return }
        fading = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            (tools as [NSView] + [title]).forEach { $0.animator().alphaValue = 1 }
        }
    }

    func dim() {
        guard editing, !fading, !window.offscreen else { return }
        fading = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.4
            (tools as [NSView] + [title]).forEach { $0.animator().alphaValue = 0.08 }
        }
    }

    func updateHeading() {
        title.stringValue = saved?.title ?? ""
        window.title = saved?.title ?? "One Public"
    }

    func textDidChange(_ notification: Notification) {
        guard editing else { return }
        generation += 1
        if !restoring { earlier = nil; later.removeAll() }
        edited = true
        if saved == nil && !editor.string.isEmpty { _ = flush(); return }
        pendingSave?.invalidate()
        pendingSave = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: false) { [weak self] _ in
            Task { @MainActor in _ = self?.flush() }
        }
    }

    @discardableResult
    func flush() -> Bool {
        guard editing, edited else { return true }
        pendingSave?.invalidate()
        do {
            if saved?.text != editor.string && !(saved == nil && editor.string.isEmpty) {
                let value = try owner.library.save(id: identity, text: editor.string, base: saved?.revision)
                identity = value.id
                saved = value
                updateHeading()
            }
            edited = false
            if message.stringValue.hasPrefix("Unsaved") { message.stringValue = "" }
            return true
        } catch {
            message.stringValue = "Unsaved. " + error.localizedDescription
            message.toolTip = message.stringValue
            return false
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { flush() }
    func windowWillClose(_ notification: Notification) {
        pendingSearch?.cancel(); job?.cancel(); pendingSave?.invalidate()
        owner.closed(self)
    }
    func windowDidResignKey(_ notification: Notification) { _ = flush() }
    func windowDidBecomeKey(_ notification: Notification) { reveal() }
}
