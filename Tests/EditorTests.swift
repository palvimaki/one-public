import AppKit

@main
@MainActor
struct EditorTests {
    static func main() {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 180, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let editor = OneTextView(frame: frame)
        window.contentView = editor
        window.makeFirstResponder(editor)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        let board = NSPasteboard.withUniqueName()
        editor.clickPasteboard = board
        defer { board.releaseGlobally() }

        let paragraph = "Hello world, this paragraph wraps across several lines. 🦊\n"
        let draft = paragraph + "A second paragraph."
        editor.string = draft

        func click(_ count: Int, dragTo: CGFloat? = nil) {
            func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
                let point = editor.convert(NSPoint(x: x, y: 10), to: nil)
                return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: count, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp, dragTo ?? 20), atStart: true)
            if let dragTo { NSApp.postEvent(event(.leftMouseDragged, dragTo), atStart: true) }
            editor.mouseDown(with: event(.leftMouseDown, 20))
        }
        func selection() -> String {
            (editor.string as NSString).substring(with: editor.selectedRange())
        }

        board.setString("untouched", forType: .string)
        let initialChange = board.changeCount
        click(1)
        precondition(editor.selectedRange().length == 0 && editor.selectedRange().location > 0)
        click(1, dragTo: 100)
        precondition(!selection().isEmpty && selection().count < paragraph.count)
        editor.selectAll(nil)
        precondition(selection() == draft && board.changeCount == initialChange)
        click(1)
        click(2)
        precondition(selection() == "Hello" && board.string(forType: .string) == selection())
        click(3)
        precondition(selection().hasPrefix("Hello world") && selection().count < paragraph.count)
        precondition(board.string(forType: .string) == selection())
        click(4)
        precondition(selection() == paragraph && board.string(forType: .string) == paragraph)
        click(5)
        precondition(selection() == draft && board.string(forType: .string) == draft)

        editor.setSelectedRange(NSRange(location: 0, length: 5))
        board.clearContents()
        board.setString("Hei", forType: .string)
        precondition(editor.readSelection(from: board))
        precondition(editor.string == "Hei" + draft.dropFirst(5))
        editor.undoManager?.undo()
        precondition(editor.string == draft)

        let drop = Drop(editor, board: board)
        func simulateDrop() {
            precondition(editor.draggingEntered(drop) == .copy)
            precondition(editor.prepareForDragOperation(drop))
            precondition(editor.performDragOperation(drop))
            editor.concludeDragOperation(drop)
        }

        var files: [URL] = []
        editor.onURLs = { files = $0 }
        let paths = ["second file.pdf", "first file.docx"].map { URL(fileURLWithPath: "/tmp/" + $0) }
        board.clearContents()
        board.writeObjects(paths as [NSURL])
        precondition(editor.readSelection(from: board))
        precondition(files == paths && editor.string == draft)
        files.removeAll()
        simulateDrop()
        precondition(files == paths && editor.string == draft)

        var image: Data?
        editor.onImage = { image = $0 }
        let payload = Data([1, 2, 3])
        board.clearContents()
        board.setData(payload, forType: .png)
        precondition(editor.readSelection(from: board))
        precondition(image == payload && editor.string == draft)
        image = nil
        simulateDrop()
        precondition(image == payload && editor.string == draft)

        editor.setSelectedRange(NSRange(location: draft.utf16.count, length: 0))
        board.clearContents()
        board.setString("Drag", forType: .string)
        simulateDrop()
        precondition(editor.string == draft + "Drag")
        editor.undoManager?.undo()
        precondition(editor.string == draft)

        let rich = NSAttributedString(string: "Rich", attributes: [.font: NSFont.boldSystemFont(ofSize: 45)])
        board.clearContents()
        board.setData(rich.rtf(from: NSRange(location: 0, length: 4), documentAttributes: [:])!, forType: .rtf)
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        precondition(editor.readSelection(from: board))
        precondition(editor.string == "Rich" + draft.dropFirst(5))
        let pastedFont = editor.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        precondition(pastedFont?.pointSize == 14)
        var active = false
        editor.onActivity = { active = true }
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: window.windowNumber, context: nil,
                                  characters: "x", charactersIgnoringModifiers: "x",
                                  isARepeat: false, keyCode: 7)!
        editor.keyDown(with: key)
        precondition(active && editor.string == "x" + draft.dropFirst(5))
        print("Editor tests passed")
    }
}

@MainActor
private final class Drop: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    init(_ view: NSView, board: NSPasteboard) {
        draggingPasteboard = board
        draggingDestinationWindow = view.window
        draggingLocation = view.convert(NSPoint(x: 20, y: 10), to: nil)
    }

    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingSource: Any? { nil }
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
