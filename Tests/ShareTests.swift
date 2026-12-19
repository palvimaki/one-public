import AppKit
import Carbon
import PDFKit

// No windows, system clipboard writes or delivery. Test Mail's argument list only.
@main
struct ShareTests {
    @MainActor static func main() throws {
        let input = "  Äiti   🌲\nKiitos!\n\n  This is text.  \n"
        let spaced = "  Äiti   🌲\n\nKiitos!\n\n  This is text.  \n"
        precondition(OneShare.xPost(input) == spaced)
        precondition(OneShare.xPost(spaced) == spaced)
        precondition(OneShare.xPost("A\r\nB\r\n\r\nC") == "A\r\n\r\nB\r\n\r\nC")
        precondition(OneShare.whatsapp(input) == "```\n" + input + "\n```")
        precondition(OneShare.filename("../a:b/c") == "a b c")
        precondition(OneShare.filename("...") == "One")
        precondition(OneShare.filename(String(repeating: "🏔️", count: 100)).utf8.count <= 180)

        let email = "a+b@example.invalid"
        precondition(OneShare.suggestedRecipient("To \(email).") == email)
        precondition(OneShare.suggestedRecipient("From \(email) to b@example.invalid") == "")
        precondition(OneShare.suggestedRecipient("Alex <a.o'neal@example.invalid>") == "a.o'neal@example.invalid")
        precondition(OneShare.suggestedRecipient("bad..a@example.invalid") == "")
        precondition(OneShare.suggestedRecipient("a@example.invalid-123") == "")
        precondition(OneShare.validRecipient(email))
        precondition(!OneShare.validRecipient("\(email)\nBcc: b@example.invalid"))
        precondition(!OneShare.validRecipient(""))
        let quote = "A \"quoted\" subject"
        let body = "\(input)\t\" end tell \n\t \\"
        let event = OneShare.mailEvent(to: email, subject: quote, body: body)
        let arguments = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))!
        precondition(arguments.numberOfItems == 3)
        precondition(arguments.atIndex(1)?.stringValue == email)
        precondition(arguments.atIndex(2)?.stringValue == quote)
        precondition(arguments.atIndex(3)?.stringValue == body)

        let book = (1...240).map { "Line \($0) with Nordic text äöå and office." }.joined(separator: "\n")
        for dark in [false, true] {
            let data = try OneShare.pdf(book, dark: dark)
            let document = PDFDocument(data: data)!
            precondition(document.pageCount > 1)
            precondition(document.findString("Line 240", withOptions: []).count == 1)
            precondition(document.findString("äöå", withOptions: []).count == 240)
            let extracted = document.string!.split(whereSeparator: \.isWhitespace)
            precondition(extracted == book.split(whereSeparator: \.isWhitespace))
        }

        for note in [input, "A", String(repeating: "Å ✍🏽 ありがとう \n", count: 45)] {
            let png = try OneShare.image(note)
            let source = CGImageSourceCreateWithData(png as CFData, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            precondition(image.width == 1440 && image.height >= 760)
        }
        do {
            _ = try OneShare.image(book + "\n" + book)
            preconditionFailure("An oversize image must never be silently cropped.")
        } catch OneShare.ExportError.tooTall {}
        print("Share tests passed. No messages sent.")
    }
}
