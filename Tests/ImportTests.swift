import AppKit
import PDFKit

@main
struct ImportTests {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        func write(_ data: Data, _ name: String) throws -> URL {
            let url = directory.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
        func reject(_ url: URL) async {
            do {
                _ = try await OneImport.text(from: url)
                preconditionFailure("Accepted \(url.lastPathComponent)")
            } catch {
                precondition(!error.localizedDescription.isEmpty)
            }
        }

        let original = "  Hyvää iltaa 🌲\r\n\n  A & B\t  \n"
        for encoding in [String.Encoding.utf8, .utf16, .utf32] {
            let file = try write(original.data(using: encoding)!, "TEST.MD")
            let result = try await OneImport.text(from: file)
            precondition(result == original)
        }
        let bom = try write(Data([239, 187, 191]) + Data(original.utf8), "bom.txt")
        let plain = try await OneImport.text(from: bom)
        precondition(plain == original)

        let attributed = NSAttributedString(string: "Metsä & meri\nSecond\tline")
        let formats: [String: NSAttributedString.DocumentType] = [
            "rtf": .rtf, "doc": .docFormat, "docx": .officeOpenXML
        ]
        for (ext, type) in formats {
            let data = try attributed.data(from: NSRange(location: 0, length: attributed.length),
                                           documentAttributes: [.documentType: type])
            let file = try write(data, "example." + ext)
            let result = try await OneImport.text(from: file)
            precondition(result.trimmingCharacters(in: .newlines) == attributed.string, "\(ext) \(result.debugDescription)")
            if ext == "docx" {
                await reject(try write(data.dropLast(10), "truncated.docx"))
            }
        }

        await reject(URL(string: "https://example.invalid/test.txt")!)
        await reject(try write(Data([0, 1, 2]), "binary.txt"))
        await reject(try write(Data("   \n".utf8), "blank.md"))
        await reject(try write(Data("Not a document".utf8), "invalid.docx"))
        print("PASS text encodings, whitespace, rich text, Word, corrupt files and remote URLs")
        if CommandLine.arguments.contains("--scan") {
            try await scans(in: directory)
        }
    }

    // Run with --scan on the visual test host. The second page has no text layer.
    static func scans(in directory: URL) async throws {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 240)
        let text = NSAttributedString(string: "Mountain sunrise",
                                      attributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
        let image = NSImage(size: bounds.size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            text.draw(at: CGPoint(x: 64, y: 80))
            return true
        }
        let picture = directory.appendingPathComponent("page.tiff")
        try image.tiffRepresentation!.write(to: picture)
        let words = try await OneImport.text(from: picture)
        precondition(words.lowercased().contains("mountain sunrise"), words)

        let pdf = directory.appendingPathComponent("mixed.pdf")
        var mediaBox = bounds
        let context = CGContext(pdf as CFURL, mediaBox: &mediaBox, nil)!
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "First page",
                                            attributes: [.font: NSFont.systemFont(ofSize: 42)]))
        context.textPosition = CGPoint(x: 64, y: 80)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.beginPDFPage(nil)
        context.draw(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!, in: bounds)
        context.endPDFPage()
        context.closePDF()
        let pages = try await OneImport.text(from: pdf).lowercased()
        precondition(pages.hasPrefix("first page") && pages.hasSuffix("mountain sunrise"), pages)
        print("PASS image and mixed PDF in page order")
    }
}
