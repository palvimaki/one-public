import AppKit
import CryptoKit

private struct WorkshopError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class Workshop {
    private static let defaults = [
        "fontSize": "19", "lineSpacing": "6", "columnWidth": "710",
        "paper": "#121315", "ink": "#E8E6DF", "fontName": "system"
    ]

    // Keep the selected appearance and all restore points in a single atomic write.
    private struct History: Codable {
        var looks: [[String: String]]
        var active = 0
        var needsUpload = false
        var current: [String: String] { looks[active] }

        func name(_ index: Int) -> String {
            let look = looks[index]
            return "Look \(index + 1) · \(look["fontName"] ?? "") \(look["fontSize"] ?? "") · \(look["paper"] ?? "")"
        }
    }

    private let folder: URL
    private var lastApplied: [String: String]?
    private var pending: URL { folder.appendingPathComponent("pending.json") }
    private var historyURL: URL { folder.appendingPathComponent("History.json") }
    private var builds: OneBuilds { OneBuilds(folder: folder, installed: Bundle.main.bundleURL) }
    var sync: URL?
    var onChange: (([String: String]) -> Void)?

    init(root: URL) { folder = root.appendingPathComponent("Workshop") }

    nonisolated static func source() -> URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Source")
    }

    static func current(root: URL) throws -> [String: String] {
        try Workshop(root: root).load().current
    }

    static func stage(source: URL, root: URL) async throws -> String {
        let builds = Workshop(root: root).builds
        return try await Task.detached(priority: .utility) {
            try builds.stage(source: source)
        }.value
    }

    static func stageSettings(_ data: Data, root: URL) throws -> String {
        let workshop = Workshop(root: root)
        _ = try validated(data, base: workshop.load().current)
        try FileManager.default.createDirectory(at: workshop.folder, withIntermediateDirectories: true)
        try data.write(to: workshop.pending, options: .atomic)
        return "Appearance checked. Restore any earlier look in One Public > App Versions."
    }

    func versions() -> [String] {
        let looks = (try? load()).map { history in
            history.looks.indices.reversed().map(history.name)
        } ?? []
        return builds.versions().map(\.name) + looks
    }

    func activate(_ version: String) throws {
        if version.hasPrefix("Build ") { return try builds.activate(version) }
        var history = try load()
        guard let index = history.looks.indices.first(where: { history.name($0) == version }) else {
            throw WorkshopError("This look is unavailable.")
        }
        let look = try Self.validated(JSONEncoder().encode(history.looks[index]), base: Self.defaults)
        history.looks[index] = look
        history.active = index
        history.needsUpload = true
        try save(history)
        try? syncNow()
    }

    func accept() throws {
        var history = try load()
        apply(history.current)
        if FileManager.default.fileExists(atPath: pending.path) {
            let next: [String: String]
            do {
                next = try Self.validated(Self.settingsData(at: pending), base: history.current)
            } catch {
                // A failed request must not keep breaking subsequent launches.
                // Move aside only an ordinary file. Never delete a replacement directory.
                if (try? pending.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    try? FileManager.default.moveItem(at: pending, to: folder.appendingPathComponent("Rejected-\(UUID()).json"))
                }
                throw error
            }
            if next != history.current {
                history.looks.append(next)
                history.active = history.looks.count - 1
                history.needsUpload = true
                try save(history)
            }
            try FileManager.default.removeItem(at: pending)
        }
        try syncNow()
    }

    func syncNow() throws {
        guard let sync else { return }
        var history = try load()
        let url = sync.appendingPathComponent("Appearance.json")
        if history.needsUpload {
            try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
            try JSONEncoder().encode(history.current).write(to: url, options: .atomic)
            history.needsUpload = false
            try save(history)
        } else if FileManager.default.fileExists(atPath: url.path) {
            let remote = try Self.validated(Self.settingsData(at: url), base: history.current)
            if remote != history.current {
                history.looks.append(remote)
                history.active = history.looks.count - 1
                try save(history)
            }
        }
    }

    private func load() throws -> History {
        guard FileManager.default.fileExists(atPath: historyURL.path) else {
            return History(looks: [Self.defaults])
        }
        let history = try JSONDecoder().decode(History.self, from: Data(contentsOf: historyURL))
        guard history.looks.indices.contains(history.active) else {
            throw WorkshopError("Cannot read the selected look.")
        }
        return history
    }

    private func save(_ history: History) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(history).write(to: historyURL, options: .atomic)
        apply(history.current)
    }

    private func apply(_ look: [String: String]) {
        guard look != lastApplied else { return }
        lastApplied = look
        onChange?(look)
    }

    private static func settingsData(at url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 4096 else {
            throw WorkshopError("Appearance settings must be a small, ordinary text file.")
        }
        return try Data(contentsOf: url)
    }

    private static func validated(_ data: Data, base: [String: String]) throws -> [String: String] {
        let invalid = WorkshopError("Invalid appearance. Your current look is unchanged.")
        guard data.count <= 4096,
              let patch = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !patch.isEmpty else { throw invalid }
        var values = base
        let ranges = ["fontSize": 10.0...72, "lineSpacing": 0.0...40, "columnWidth": 320.0...2400]
        for (key, value) in patch {
            if let range = ranges[key] {
                if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { throw invalid }
                let text = (value as? String) ?? (value as? NSNumber)?.stringValue
                guard let text, let number = Double(text), range.contains(number) else { throw invalid }
                values[key] = text
            } else if let text = value as? String, key == "fontName" {
                guard text.count <= 128, text == "system" || NSFont(name: text, size: 19) != nil else {
                    throw WorkshopError("Choose a font installed on this Mac.")
                }
                values[key] = text
            } else if let text = value as? String, key == "paper" || key == "ink" {
                values[key] = text.hasPrefix("#") ? text : "#" + text
            } else { throw invalid }
        }
        func luminance(_ key: String) throws -> Double {
            guard let text = values[key], text.count == 7, text.first == "#",
                  text.dropFirst().allSatisfy(\.isHexDigit), let hex = Int(text.dropFirst(), radix: 16) else {
                throw invalid
            }
            func linear(_ shift: Int) -> Double {
                let v = Double((hex >> shift) & 255) / 255
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        }
        let a = try luminance("paper"), b = try luminance("ink")
        guard (max(a, b) + 0.05) / (min(a, b) + 0.05) >= 3 else {
            throw WorkshopError("The text and paper colors are too similar to read.")
        }
        return values
    }
}

// Only the current local app supplies the build script, assets and entitlements.
// Never discover or execute builds in a sync folder.
struct OneBuilds {
    let folder: URL
    let installed: URL
    private let files = FileManager.default
    private var archive: URL { folder.appendingPathComponent("Builds") }

    struct Version {
        let directory: URL
        var app: URL { directory.appendingPathComponent("One Public.app") }
        var id: String { directory.lastPathComponent }
        var name: String {
            let date = try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate
            let when = date?.formatted(date: .abbreviated, time: .shortened) ?? ""
            return "Build " + when + " · " + id.prefix(6)
        }
    }

    func versions() -> [Version] {
        let dirs = (try? files.contentsOfDirectory(at: archive, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return dirs.filter {
            $0.lastPathComponent.count == 64 && $0.lastPathComponent.allSatisfy(\.isHexDigit)
        }.sorted {
            let lhs = try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate
            let rhs = try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate
            return (lhs ?? .distantPast) > (rhs ?? .distantPast)
        }.map(Version.init)
    }

    func stage(source: URL) throws -> String {
        let initial = try verify(installed)
        try files.createDirectory(at: archive, withIntermediateDirectories: true)
        let scratch = folder.appendingPathComponent(UUID().uuidString)
        let work = scratch.appendingPathComponent("Source")
        let app = scratch.appendingPathComponent("One Public.app")
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }
        try files.copyItem(at: installed.appendingPathComponent("Contents/Resources/Source"), to: work)
        for group in ["Apple/Mac", "Apple/Shared"] {
            let target = work.appendingPathComponent(group)
            let input = source.appendingPathComponent(group)
            guard input.resolvingSymlinksInPath().path == source.resolvingSymlinksInPath().appendingPathComponent(group).path
            else { throw WorkshopError("The changes contain a linked source directory.") }
            for file in try files.contentsOfDirectory(at: target, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
                try files.removeItem(at: file)
            }
            for file in try files.contentsOfDirectory(at: input, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true, !file.lastPathComponent.hasPrefix(".")
                else { throw WorkshopError("Only ordinary Swift source files are supported.") }
                try files.copyItem(at: file, to: target.appendingPathComponent(file.lastPathComponent))
            }
        }
        try run("/bin/bash", [work.appendingPathComponent("Scripts/build-mac.sh").path, app.path],
                "The proposed app did not build. The current version is unchanged.", scratch: scratch)
        let candidate = try verify(app)
        // The candidate gets a synthetic home and a private writable test area only.
        let test = scratch.appendingPathComponent("Test")
        try files.createDirectory(at: test, withIntermediateDirectories: false)
        let profile = """
        (version 1)
        (deny default)
        (allow process-exec (literal (param "BINARY")))
        (allow file-read* (literal "/") (subpath (param "APP")) (subpath "/System") (subpath "/usr")
            (subpath "/Library/Apple") (subpath "/private/var/db/timezone") (literal "/dev/null"))
        (allow file-read* file-write* (subpath (param "TEST")))
        (allow sysctl-read process-info*)
        (allow mach-lookup (global-name "com.apple.FileCoordination"))
        (allow file-read* file-write* (regex #"/(TemporaryItems|T)/NSIRD_OnePublic_[A-Za-z0-9]+(/|$)"))
        """
        let binary = app.appendingPathComponent("Contents/MacOS/OnePublic").path
        try run("/usr/bin/sandbox-exec", ["-D", "BINARY=\(binary)", "-D", "APP=\(app.path)",
                "-D", "TEST=\(test.path)", "-p", profile, binary, "--self-test"],
                "The proposed app failed its private test. The current version is unchanged.", scratch: test)
        try preserve(installed, id: initial)
        let version = try preserve(app, id: candidate)
        return "Tests passed. Choose \(version.name) in One Public > App Versions to use it on the next launch."
    }

    func activate(_ name: String) throws {
        guard let version = versions().first(where: { $0.name == name }) else {
            throw WorkshopError("This app version is unavailable.")
        }
        let current = try verify(installed)
        guard version.id != current else { return }
        guard try verify(version.app) == version.id else {
            throw WorkshopError("The saved app no longer matches its tested version.")
        }
        try preserve(installed, id: current)
        let swap = installed.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).app")
        try files.copyItem(at: version.app, to: swap)
        defer { try? files.removeItem(at: swap) }
        guard try verify(swap) == version.id, try verify(installed) == current else {
            throw WorkshopError("The app changed after testing. No replacement was made.")
        }
        // A single same-volume swap leaves either complete version at the launch path.
        guard renamex_np(swap.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw WorkshopError("Cannot replace this app here. Your current version is unchanged.")
        }
    }

    @discardableResult
    private func preserve(_ app: URL, id: String) throws -> Version {
        let version = Version(directory: archive.appendingPathComponent(id))
        if !files.fileExists(atPath: version.directory.path) {
            let temporary = archive.appendingPathComponent(UUID().uuidString)
            try files.createDirectory(at: temporary, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: temporary) }
            let copy = temporary.appendingPathComponent("One Public.app")
            try files.copyItem(at: app, to: copy)
            guard try verify(copy) == id else { throw WorkshopError("The app changed during testing.") }
            try files.moveItem(at: temporary, to: version.directory)
        } else if try verify(version.app) != id {
            throw WorkshopError("The saved app no longer matches its tested version.")
        }
        return version
    }

    private func verify(_ app: URL) throws -> String {
        let invalid = "Could not verify the local One Public app."
        guard app.resolvingSymlinksInPath().path == app.standardizedFileURL.path,
              let info = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "org.oneeditor.OnePublic",
              info["CFBundleExecutable"] as? String == "OnePublic" else { throw WorkshopError(invalid) }
        try run("/usr/bin/codesign", ["--verify", "--strict", app.path], invalid)
        // The signed executable seals both Info.plist and the resource manifest.
        let executable = try Data(contentsOf: app.appendingPathComponent("Contents/MacOS/OnePublic"))
        return SHA256.hash(data: executable).map { String(format: "%02x", $0) }.joined()
    }

    private func run(_ tool: String, _ arguments: [String], _ failure: String, scratch: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if let scratch {
            process.currentDirectoryURL = scratch
            process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": scratch.path,
                                   "TMPDIR": scratch.path + "/", "ONE_PUBLIC_CACHE": scratch.path]
        }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + (tool == "/bin/bash" ? 300 : 15)) == .timedOut {
            if process.isRunning { process.terminate() }
            throw WorkshopError(failure)
        }
        guard process.terminationStatus == 0 else { throw WorkshopError(failure) }
    }
}
