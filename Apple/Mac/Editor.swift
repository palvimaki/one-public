import AppKit

@MainActor
final class OneTextView: NSTextView {
    var onURLs: (([URL]) -> Void)?
    var onImage: ((Data) -> Void)?
    var onActivity: (() -> Void)?
    var clickPasteboard = NSPasteboard.general

    override func keyDown(with event: NSEvent) {
        onActivity?()
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        onActivity?()
        // Let AppKit track the entire gesture, including drags and modified clicks.
        super.mouseDown(with: event)
        guard event.clickCount >= 2,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let up = NSApp.currentEvent, up.type == .leftMouseUp,
              abs(up.locationInWindow.x - event.locationInWindow.x) <= 3,
              abs(up.locationInWindow.y - event.locationInWindow.y) <= 3 else { return }

        switch event.clickCount {
        case 2:
            break // AppKit already selected the word under the pointer.
        case 3, 4:
            let point = convert(event.locationInWindow, from: nil)
            let index = characterIndexForInsertion(at: point)
            guard index != NSNotFound else { return }
            setSelectedRange(NSRange(location: index, length: 0))
            if event.clickCount == 3 { selectLine(nil) } else { selectParagraph(nil) }
        default:
            selectAll(nil)
        }
        if selectedRange().length > 0 {
            clickPasteboard.clearContents()
            clickPasteboard.setString((string as NSString).substring(with: selectedRange()), forType: .string)
        }
    }

    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, .init("public.jpeg"), .init("public.heic")
    ]

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .string] + Self.imageTypes + super.readablePasteboardTypes
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .string, .rtf, .rtfd, .URL] + Self.imageTypes
    }

    private func importMedia(from board: NSPasteboard) -> Bool {
        if let onURLs, board.availableType(from: [.fileURL]) != nil,
           let files = board.readObjects(forClasses: [NSURL.self],
                                         options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            onURLs(files)
            return true
        }
        if let onImage, board.availableType(from: [.string]) == nil,
           let type = board.availableType(from: Self.imageTypes), let data = board.data(forType: type) {
            onImage(data)
            return true
        }
        return false
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard isEditable else { return false }
        if importMedia(from: board) { return true }
        return super.readSelection(from: board, type: type)
    }

    override func dragOperation(for info: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        if info.draggingSource as? OneTextView === self {
            return super.dragOperation(for: info, type: type)
        }
        // External drops use the existing caret. Do not draw a second caret under the pointer.
        return isEditable && info.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isEditable else { return false }
        if sender.draggingSource as? OneTextView === self {
            return super.performDragOperation(sender)
        }
        return readSelection(from: sender.draggingPasteboard)
    }
}
