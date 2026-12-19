import AppKit

// Compile with Apple/Mac/Workshop.swift. Optional argument: a test One Public.app
// built by Scripts/build-mac.sh. All replacements target a disposable copy.
@main
@MainActor
enum WorkshopTests {
    static func main() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let workshop = Workshop(root: root)
        var looks = [[String: String]]()
        workshop.onChange = { looks.append($0) }
        workshop.sync = root.appendingPathComponent("Cloud")
        try workshop.accept()
        let original = workshop.versions()[0]
        let patch = Data(#"{"fontSize":24,"lineSpacing":"4","ink":"FFFFFF"}"#.utf8)
        _ = try Workshop.stageSettings(patch, root: root)
        try workshop.accept()
        let changed = workshop.versions()[0]
        precondition(looks.count == 2 && changed != original)
        precondition(looks.last?["fontSize"] == "24" && looks.last?["ink"] == "#FFFFFF")
        for invalid in [#"{"fontSize":"nan"}"#, #"{"lineSpacing":true}"#, #"{"columnWidth":42}"#,
                        #"{"ink":"121315"}"#, #"{"paper":"link"}"#, #"{"run":"anything"}"#] {
            do {
                _ = try Workshop.stageSettings(Data(invalid.utf8), root: root)
                fatalError("Invalid appearance accepted")
            } catch {}
        }
        try workshop.activate(original)
        precondition(looks.last == looks.first)
        try workshop.activate(changed)
        let restored = try Workshop.current(root: root)
        precondition(restored == looks[1])
        let cloud = workshop.sync!.appendingPathComponent("Appearance.json")
        try Data(#"{"fontSize":"31"}"#.utf8).write(to: cloud, options: .atomic)
        try workshop.syncNow()
        precondition(looks.last?["fontSize"] == "31")
        try Data(#"{"build":"something.app"}"#.utf8).write(to: cloud, options: .atomic)
        do { try workshop.syncNow(); fatalError("Unexpected cloud key accepted") } catch {}
        precondition(looks.count == 5 && workshop.versions().count == 3)
        workshop.sync = nil
        let pending = root.appendingPathComponent("Workshop/pending.json")
        try Data(#"{"fontSize":"0"}"#.utf8).write(to: pending)
        do { try workshop.accept(); fatalError("Invalid pending appearance accepted") } catch {}
        precondition(!FileManager.default.fileExists(atPath: pending.path))
        try workshop.accept()
        precondition(looks.count == 5 && looks.last?["fontSize"] == "31")
        print("PASS validated appearance, restore, cloud import, invalid settings and rejected pending change")

        if let app = CommandLine.arguments.dropFirst().first {
            try await exerciseBuilds(original: URL(fileURLWithPath: app), root: root)
        }
    }

    private static func exerciseBuilds(original: URL, root: URL) async throws {
        let files = FileManager.default
        let target = root.appendingPathComponent("One Public.app")
        let folder = root.appendingPathComponent("Workshop")
        let builds = OneBuilds(folder: folder, installed: target)
        let candidate = root.appendingPathComponent("Candidate")
        let source = target.appendingPathComponent("Contents/Resources/Source")
        let main = "Apple/Mac/Main.swift"
        let entry = candidate.appendingPathComponent(main)
        try files.copyItem(at: original, to: target)
        try files.copyItem(at: source, to: candidate)
        let oldCode = try String(contentsOf: entry, encoding: .utf8)
        let test = "static func checkStorage() throws {"
        precondition(oldCode.contains(test))
        let failure = oldCode.replacingOccurrences(of: test, with: test + "\n exit(7)")
        try failure.write(to: entry, atomically: true, encoding: .utf8)
        let task = Task.detached { try builds.stage(source: candidate) }
        // Wait for this build's working directory before starting synthetic typing.
        func building() throws -> Bool {
            try files.contentsOfDirectory(atPath: folder.path).contains { UUID(uuidString: $0) != nil }
        }
        for _ in 0..<500 {
            if try building() { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let started = try building()
        precondition(started)
        let draft = NSTextStorage(string: "Keep typing")
        for character in " while the test fails. 🐾" {
            draft.replaceCharacters(in: NSRange(location: draft.length, length: 0), with: String(character))
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        do { _ = try await task.value; fatalError("Failed candidate staged") }
        catch {
            guard error.localizedDescription.contains("private test") else { throw error }
        }
        precondition(draft.string == "Keep typing while the test fails. 🐾")
        precondition(builds.versions().isEmpty)
        let unchanged = try String(contentsOf: source.appendingPathComponent(main), encoding: .utf8)
        precondition(unchanged == oldCode)
        print("PASS deliberate candidate failure during synthetic typing, original unchanged")

        let outside = root.appendingPathComponent("Outside.txt")
        try "synthetic note".write(to: outside, atomically: true, encoding: .utf8)
        let probe = """
            if FileManager.default.contents(atPath: \(String(reflecting: outside.path))) != nil { exit(8) }
        """
        let updated = oldCode.replacingOccurrences(of: test, with: test + "\n" + probe)
        try updated.write(to: entry, atomically: true, encoding: .utf8)
        try "exit 1".write(to: candidate.appendingPathComponent("Scripts/build-mac.sh"),
                           atomically: true, encoding: .utf8)
        let result = try await Task.detached { try builds.stage(source: candidate) }.value
        let versions = builds.versions()
        precondition(versions.count == 2)
        let next = versions.first { result.contains($0.name) }!
        let previous = versions.first { $0.id != next.id }!
        try builds.activate(next.name)
        let active = try String(contentsOf: source.appendingPathComponent(main), encoding: .utf8)
        precondition(active == updated)
        try builds.activate(previous.name)
        let rollback = try String(contentsOf: source.appendingPathComponent(main), encoding: .utf8)
        precondition(rollback == oldCode)
        let resource = next.app.appendingPathComponent("Contents/Resources/Source/" + main)
        try "altered".write(to: resource, atomically: true, encoding: .utf8)
        do { try builds.activate(next.name); fatalError("Modified app activated") } catch {}
        let final = try String(contentsOf: source.appendingPathComponent(main), encoding: .utf8)
        precondition(final == oldCode)
        print("PASS signed staging, isolated test, trusted build script, atomic activation, rollback and tamper rejection")
    }
}
