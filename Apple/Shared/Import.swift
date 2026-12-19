import Foundation
import AVFoundation
import PDFKit
import Speech
import UniformTypeIdentifiers
import Vision
import zlib
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum OneImport {
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func text(from url: URL) async throws -> String {
        guard url.isFileURL else { throw Failure("Choose a local file.") }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let text: String
        switch ext {
        case "pdf": text = try pdf(url)
        case "docx", "docm": text = try Word.read(url)
        case "doc":
            #if os(macOS)
            text = try richText(url, type: .docFormat)
            #else
            throw Failure("Save this older Word document as .docx first, or import it on your Mac.")
            #endif
        case "rtf": text = try richText(url, type: .rtf)
        default:
            if type?.conforms(to: .image) == true {
                text = try images(url)
            } else if type?.conforms(to: .audiovisualContent) == true ||
                        ["m4a", "aac", "wav", "flac", "caf", "mp3", "mp4", "mov", "m4v"].contains(ext) {
                text = try await speech(url)
            } else {
                text = try plainText(url)
            }
        }
        try Task.checkCancellation()
        guard text.contains(where: { !$0.isWhitespace }) else {
            throw Failure("One found no readable text or speech in this file.")
        }
        return text
    }

    private static func plainText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let encoding: String.Encoding
        if data.starts(with: [0xFF, 0xFE, 0, 0]) || data.starts(with: [0, 0, 0xFE, 0xFF]) {
            encoding = .utf32
        } else if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16
        } else {
            encoding = .utf8
        }
        guard let value = String(data: data, encoding: encoding), !value.utf8.contains(0) else {
            throw Failure("One can’t read this format. Try saving a copy as Unicode text.")
        }
        return value.first == "\u{FEFF}" ? String(value.dropFirst()) : value
    }

    private static func richText(_ url: URL, type: NSAttributedString.DocumentType) throws -> String {
        try NSAttributedString(data: Data(contentsOf: url), options: [.documentType: type],
                               documentAttributes: nil).string
    }

    private static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private static func images(_ url: URL) throws -> String {
        let failed = Failure("One couldn’t read this image.")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw failed }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 3500
        ]
        let pages = CGImageSourceGetType(source) == UTType.tiff.identifier as CFString
            ? CGImageSourceGetCount(source) : 1
        return try (0..<pages).map { index in
            try Task.checkCancellation()
            return try autoreleasepool {
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
                else { throw failed }
                return try recognize(image)
            }
        }.joined(separator: "\n\n")
    }

    private static func pdf(_ url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else { throw Failure("One couldn’t read this PDF.") }
        guard !document.isLocked, document.allowsCopying else {
            throw Failure("This PDF is locked or copying is disabled. Choose an unlocked copy.")
        }
        return try (0..<document.pageCount).map { index in
            try Task.checkCancellation()
            return try autoreleasepool {
                let failed = Failure("One couldn’t read page \(index + 1).")
                guard let page = document.page(at: index) else { throw failed }
                if let original = page.string, original.contains(where: { !$0.isWhitespace }) {
                    return original
                }
                // Rasterize one scanned page at a time, honoring its crop and rotation.
                guard let ref = page.pageRef else { throw failed }
                let rect = ref.getBoxRect(.cropBox)
                let rotated = ref.rotationAngle % 180 != 0
                let scale = min(3, 3500 / max(rect.width, rect.height))
                guard rect.width > 0, rect.height > 0, scale > 0 else { throw failed }
                let width = Int(ceil(scale * (rotated ? rect.height : rect.width)))
                let height = Int(ceil(scale * (rotated ? rect.width : rect.height)))
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { throw failed }
                let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(bounds)
                context.concatenate(ref.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
                context.drawPDFPage(ref)
                guard let image = context.makeImage() else { throw failed }
                return try recognize(image)
            }
        }.joined(separator: "\n\n")
    }

    private static func speech(_ url: URL) async throws -> String {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw Failure("One couldn’t find an audio track in this file.")
        }
        let range = try await track.load(.timeRange)
        guard range.duration.seconds.isFinite, range.duration.seconds > 0 else {
            throw Failure("One couldn’t determine the recording length.")
        }
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            throw Failure("This copy of One can’t request speech recognition permission.")
        }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw Failure("Allow One Public to use Speech Recognition in Privacy & Security settings to import speech.")
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            throw Failure("On-device speech recognition isn’t available for your current language.")
        }

        // Export only one short audio clip at a time, even for a long movie.
        var parts: [String] = []
        var start = range.start
        while start < range.end {
            try Task.checkCancellation()
            let end = min(start + CMTime(seconds: 48, preferredTimescale: 600), range.end)
            guard end > start,
                  let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
            else { throw Failure("One couldn’t extract this audio track.") }
            export.timeRange = CMTimeRange(start: start, end: end)
            let clip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: clip) }
            try await export.export(to: clip, as: .m4a)
            let part = try await transcribe(clip, with: recognizer)
            if !part.isEmpty { parts.append(part) }
            start = end
        }
        return parts.joined(separator: "\n")
    }

    private static func transcribe(_ clip: URL, with recognizer: SFSpeechRecognizer) async throws -> String {
        guard recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw Failure("On-device speech recognition is unavailable. Try again later.")
        }
        let request = SFSpeechURLRecognitionRequest(url: clip)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                continuation.yield(result.bestTranscription.formattedString)
                continuation.finish()
            } else if let error = error as NSError? {
                // A silent interval in a movie must not discard the rest of the transcript.
                if error.domain == "kAFAssistantErrorDomain", error.code == 1110 {
                    continuation.yield("")
                    continuation.finish()
                } else {
                    continuation.finish(throwing: error)
                }
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(120))
            continuation.finish(throwing: Failure("Speech recognition took too long. Try a shorter recording."))
        }
        defer {
            timeout.cancel()
            task.cancel()
        }
        for try await part in stream { return part }
        throw CancellationError()
    }
}

private extension OneImport {
    // UIKit lacks AppKit's Word reader. Read only the document body on both platforms.
    final class Word: NSObject, XMLParserDelegate {
        private static let invalid = Failure("One couldn’t read this Word document. Try saving a new, unlocked .docx copy.")
        var text = ""
        var inText = false

        static func read(_ url: URL) throws -> String {
            let xml = try body(in: Data(contentsOf: url, options: .mappedIfSafe))
            let parser = XMLParser(data: xml)
            parser.shouldProcessNamespaces = true
            parser.externalEntityResolvingPolicy = .never
            let reader = Word()
            parser.delegate = reader
            guard parser.parse() else { throw invalid }
            if reader.text.hasSuffix("\n") { reader.text.removeLast() }
            return reader.text
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name {
            case "t": inText = true
            case "tab": text.append("\t")
            case "br", "cr": text.append("\n")
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { text.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "t" { inText = false }
            if name == "p" { text.append("\n") }
        }

        // Walk the ZIP directory without unpacking attachments or following paths.
        private static func body(in data: Data) throws -> Data {
            func number(_ offset: Int, bytes: Int = 2) throws -> Int {
                guard offset >= 0, offset + bytes <= data.count else { throw invalid }
                return data[offset..<(offset + bytes)].reversed().reduce(0) { ($0 << 8) | Int($1) }
            }
            guard data.count >= 22,
                  let tail = data.suffix(65535 + 22).range(of: Data([80, 75, 5, 6]), options: .backwards)?.lowerBound,
                  try tail + 22 + number(tail + 20) == data.count else { throw invalid }
            var entry = try number(tail + 16, bytes: 4)
            for _ in 0..<(try number(tail + 10)) {
                guard try number(entry, bytes: 4) == 0x02014b50 else { throw invalid }
                let name = entry + 46
                let end = try name + number(entry + 28)
                guard end <= tail else { throw invalid }
                if data[name..<end].elementsEqual("word/document.xml".utf8) {
                    let local = try number(entry + 42, bytes: 4)
                    let method = try number(entry + 10)
                    let size = try number(entry + 24, bytes: 4)
                    let start = try local + 30 + number(local + 26) + number(local + 28)
                    let finish = try start + number(entry + 20, bytes: 4)
                    guard try number(local, bytes: 4) == 0x04034b50, finish <= entry,
                          try number(entry + 8) & 1 == 0, (1...64 * 1024 * 1024).contains(size)
                    else { throw invalid }
                    let packed = data.subdata(in: start..<finish)
                    let xml: Data
                    switch method {
                    case 0: xml = packed
                    case 8: xml = try inflateBody(packed, size: size)
                    default: throw invalid
                    }
                    guard xml.count == size else { throw invalid }
                    let check = xml.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(size)) }
                    guard try number(entry + 16, bytes: 4) == check else { throw invalid }
                    return xml
                }
                entry = try end + number(entry + 30) + number(entry + 32)
            }
            throw invalid
        }

        private static func inflateBody(_ input: Data, size: Int) throws -> Data {
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
            else { throw invalid }
            defer { inflateEnd(&stream) }
            var output = Data(count: size)
            let status = input.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: UInt8.self).baseAddress)
                    stream.avail_in = UInt32(source.count)
                    stream.next_out = destination.bindMemory(to: UInt8.self).baseAddress
                    stream.avail_out = UInt32(size)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END, stream.total_out == size else { throw invalid }
            return output
        }
    }
}
