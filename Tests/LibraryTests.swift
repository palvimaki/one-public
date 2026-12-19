import Foundation

@main
struct LibraryTests {
    private static func check(_ condition: @autoclosure () throws -> Bool,
                              file: StaticString = #file, line: UInt = #line) throws {
        if try !condition() { fatalError("Library check failed", file: file, line: line) }
    }

    static func main() throws {
        let files = FileManager.default
        let temp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
        let root = (temp ?? files.temporaryDirectory).appendingPathComponent("One-library-" + UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let first = root.appendingPathComponent("first")
        let folder = root.appendingPathComponent("Revisions")
        let id = UUID()
        let words = "# Metsä\r\n🌲\0\nÅä\t\n"
        let initial: Note
        do {
            let offline = try Library(root: first, sync: nil)
            initial = try offline.save(id: id, text: words, base: nil)
            try offline.syncNow()
            try check(initial.text.utf8.elementsEqual(words.utf8))
            try check(initial.title == "Metsä")
        }

        let a = try Library(root: first, sync: folder)
        let b = try Library(root: root.appendingPathComponent("second"), sync: folder)
        try check(a.note(id) == initial)
        try check(a.save(id: id, text: words, base: initial.revision) == initial)
        do {
            _ = try a.save(id: id, text: "Missing parent", base: UUID())
            fatalError("Unknown base was accepted")
        } catch { }
        try check(a.history(id) == [initial])
        try a.syncNow()
        let file = folder.appendingPathComponent(initial.revision.uuidString + ".json")
        let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        try check(payload["base"] is NSNull && payload["text"] as? String == words)
        try b.syncNow()
        try check(b.note(id) == initial)

        // Write independently. The later edit is delivered first.
        let left = try a.save(id: id, text: "Lentokenttä", base: initial.revision)
        let right = try b.save(id: id, text: "Snow", base: initial.revision)
        let next = try b.save(id: id, text: "Snow and ice", base: right.revision)
        try b.syncNow()
        try a.syncNow()
        try b.syncNow()
        try check(a.search("") == b.search(""))
        try check(a.search("").count == 2)
        try check(a.search("airport").first == left)
        try check(b.history(right.revision).map(\.revision) == [next.revision, right.revision, initial.revision])
        try check(b.history(id).map(\.revision) == [left.revision, initial.revision])

        // This editor is still holding the id from before the conflict.
        let follow = try b.save(id: id, text: "Ice", base: next.revision)
        try check(follow.id == right.revision)
        let cleared = try b.save(id: follow.id, text: "", base: follow.revision)
        try check(cleared.title == follow.title && cleared.text.isEmpty)
        let fork = try b.save(id: follow.id, text: "Forest", base: follow.revision)
        try check(fork.id == fork.revision)
        try check(b.note(follow.id) == cleared)
        try check(b.history(fork.id).map(\.text) == ["Forest", "Ice", "Snow and ice", "Snow", words])
        try b.syncNow()
        try a.syncNow()
        try check(a.search("") == b.search(""))
        try check(files.contentsOfDirectory(atPath: folder.path).count == 7)

        let late = root.appendingPathComponent("late")
        let c = try Library(root: root.appendingPathComponent("third"), sync: late)
        try files.createDirectory(at: late, withIntermediateDirectories: true)
        for url in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where url.lastPathComponent != file.lastPathComponent {
            try files.copyItem(at: url, to: late.appendingPathComponent(url.lastPathComponent))
        }
        try c.syncNow()
        try check(c.search("").isEmpty)
        try files.copyItem(at: file, to: late.appendingPathComponent(file.lastPathComponent))
        try c.syncNow()
        try check(c.search("") == a.search(""))
        try check(c.note(follow.id) == cleared)

        func deliver(_ doc: UUID, _ key: UUID, _ base: UUID?, _ text: String) throws {
            let json: [String: Any] = ["id": doc.uuidString.lowercased(), "revision": key.uuidString,
                                       "base": base?.uuidString as Any, "text": text, "updated": 1000.25]
            let data = try JSONSerialization.data(withJSONObject: json)
            try data.write(to: late.appendingPathComponent(key.uuidString.lowercased() + ".json"))
        }
        let draft = UUID(), kept = UUID(), old = UUID()
        try deliver(draft, UUID(), nil, "")
        try deliver(kept, old, nil, "First work")
        try deliver(kept, UUID(), old, "")
        try c.syncNow()
        try check(c.note(draft) != nil)
        try c.prune()
        try check(c.note(draft) == nil)
        try check(c.history(kept).map(\.text) == ["", "First work"])
        try check(c.note(kept)?.title == "First work")
        try check(c.history(kept).first == c.note(kept))

        // Equal clocks, reversed delivery and independent replicas.
        let tie = UUID(), keys = [UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }
        try deliver(tie, keys[1], nil, "Delivered first")
        try c.syncNow()
        try check(c.note(tie)?.revision == keys[1])
        try deliver(tie, keys[0], nil, "Lower key")
        try c.syncNow()
        try check(c.note(tie)?.revision == keys[0])
        try check(c.note(keys[1])?.text == "Delivered first")

        let malformed = late.appendingPathComponent(UUID().uuidString + ".json")
        try Data("{".utf8).write(to: malformed)
        let good = try c.save(id: UUID(), text: "Still saved", base: nil)
        do {
            try c.syncNow()
            fatalError("A damaged file was silently accepted")
        } catch { }
        try check(c.note(good.id) == good)
        try check(files.fileExists(atPath: late.appendingPathComponent(good.revision.uuidString + ".json").path))
        try files.removeItem(at: malformed)
        try c.syncNow()
        try check(c.note(good.id) == good)

        // Separate connections saving the same base at once cannot overwrite each other.
        let one = try Library(root: first, sync: nil)
        let two = try Library(root: first, sync: nil)
        let seed = try one.save(id: UUID(), text: "Seed", base: nil)
        DispatchQueue.concurrentPerform(iterations: 8) { index in
            let db = index.isMultiple(of: 2) ? one : two
            do { _ = try db.save(id: seed.id, text: "Thread \(index)", base: seed.revision) }
            catch { fatalError("Save failed: \(error)") }
        }
        let saved = try one.search("").filter { $0.text.hasPrefix("Thread ") }
        try check(Set(saved.map(\.id)).count == 8)
        try check(Set(saved.map(\.text)).count == 8)
        for note in saved {
            try check(two.history(note.id).map(\.revision) == [note.revision, seed.revision])
        }
        print("Library passed concurrent saves, offline restart, exact text, branches, history, late delivery, prune, bad file and retry checks")
    }
}
