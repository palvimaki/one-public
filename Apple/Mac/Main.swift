import AppKit
import ApplicationServices

enum Locations {
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("OnePublic", isDirectory: true)

    // The local library is independent of every other installation. Sharing is opt-in.
    static var sync: URL? {
        UserDefaults.standard.url(forKey: "SyncFolder")?.appendingPathComponent("Revisions", isDirectory: true)
    }
}

@main
@MainActor
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            if args.first == "--self-test" { try checkStorage(); return }
            if args.first == "--visual-test", args.count == 2 {
                try VisualTest.run(at: URL(fileURLWithPath: args[1]))
                return
            }
            if let command = args.first, ["--prune", "--search", "--read", "--history", "--sync"].contains(command) {
                let library = try Library(root: Locations.root, sync: Locations.sync)
                if command == "--prune" { try library.prune(); return }
                if command == "--sync" { try library.syncNow(); return }
                let notes: [Note]
                if command == "--search" {
                    notes = try library.search(args.dropFirst().joined(separator: " "))
                } else {
                    guard args.count == 2, let key = UUID(uuidString: args[1]) else { throw Failure("Give a document ID.") }
                    if command == "--read" {
                        guard let note = try library.note(key) else { throw Failure("Document not found.") }
                        print(note.text, terminator: "")
                        return
                    }
                    notes = try library.history(key)
                }
                let rows = notes.map { note -> [String:Any] in
                    var row: [String:Any] = ["id":note.id.uuidString, "title":note.title, "tags":note.tags,
                                             "revision":note.revision.uuidString, "updated":note.updated.timeIntervalSince1970]
                    if command == "--history" { row["text"] = note.text }
                    return row
                }
                FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]))
                return
            }
            let app = NSApplication.shared
            let quiet = args.contains("--background") && UserDefaults.standard.bool(forKey: "GlobalShortcut")
            app.setActivationPolicy(quiet ? .accessory : .regular)
            app.appearance = NSAppearance(named: .darkAqua)
            let owner = try Workspace(root: Locations.root, sync: Locations.sync, quiet: quiet)
            app.delegate = owner
            withExtendedLifetime(owner) { app.run() }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            if args.isEmpty { _ = NSApplication.shared; NSAlert(error: error).runModal() }
            exit(1)
        }
    }

    static func checkStorage() throws {
        let temp = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let sync = temp.appendingPathComponent("Revisions")
        let first = try Library(root: temp.appendingPathComponent("A"), sync: sync)
        let second = try Library(root: temp.appendingPathComponent("B"), sync: sync)
        let draft = try first.save(id: UUID(), text: "Northern lights\nSnow on the lake", base: nil)
        let changed = try first.save(id: draft.id, text: draft.text + " 🌌", base: draft.revision)
        try first.syncNow()
        try second.syncNow()
        try second.prune()
        guard try second.note(draft.id)?.text == changed.text,
              try second.history(draft.id).map(\.text) == [changed.text,draft.text],
              try second.search("lake").first?.id == draft.id else { throw Failure("Recovery test failed.") }
        print("PASS save, sync, history, cleanup, search")
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

@MainActor
final class Workspace: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let root: URL
    let sync: URL?
    let library: Library
    let workshop: Workshop
    let quiet: Bool
    var style = [String:String]()
    var windows = [Page]()
    var shortcut: OneShortcut?
    var syncing = false
    var pendingSync = false
    var syncFailure: String?
    var testing = false
    var syncTimer: Timer?
    var current: Page? { windows.first { $0.window.isKeyWindow || $0.window.isMainWindow } ?? windows.first }

    init(root: URL, sync: URL?, quiet: Bool = false) throws {
        self.root = root
        self.sync = sync
        self.quiet = quiet
        library = try Library(root: root, sync: sync)
        workshop = Workshop(root: root)
        super.init()
        workshop.sync = sync?.deletingLastPathComponent()
        workshop.onChange = { [weak self] value in
            self?.style = value
            self?.windows.forEach { $0.applyStyle() }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        if UserDefaults.standard.bool(forKey: "GlobalShortcut") {
            do { try enableShortcut() } catch { alert(error) }
        }
        installMenu()
        do { try workshop.accept() } catch { alert(error) }
        if !quiet && windows.isEmpty { welcome() }
        refresh()
        syncTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard sync != nil else { return }
        guard !syncing else { pendingSync = true; return }
        syncing = true
        let db = library
        Task {
            do {
                try await Task.detached(priority: .utility) { try db.syncNow() }.value
                try workshop.syncNow()
                syncFailure = nil
                for page in windows { page.refreshLibrary() }
            } catch { syncFailure = error.localizedDescription }
            syncing = false
            if pendingSync { pendingSync = false; refresh() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if windows.isEmpty { welcome() } else { current?.show() }
        return true
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let page = draft(nil) else { return }
        page.importFiles(urls)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for page in windows where !page.flush() { return .terminateCancel }
        return .terminateNow
    }

    func applicationDidResignActive(_ notification: Notification) {
        windows.forEach { _ = $0.flush() }
    }

    func closed(_ page: Page) {
        windows.removeAll { $0 === page }
        if windows.isEmpty && !testing && shortcut != nil {
            NSApp.hide(nil)
            NSApp.setActivationPolicy(.accessory)
        }
        refresh()
    }

    func makePage() -> Page {
        let page = Page(owner: self)
        page.window.offscreen = testing
        if let first = windows.first {
            var origin = first.window.frame.origin
            origin.x += 44
            origin.y -= 36
            page.window.setFrameOrigin(origin)
        }
        windows.append(page)
        return page
    }

    func welcome() {
        let page = windows.first ?? makePage()
        page.start()
        page.show()
    }

    func summon() {
        guard let page = current else {
            draft(OneShortcut.selectedText())
            return
        }
        if page.window.isMiniaturized { page.window.deminiaturize(nil) }
        page.show()
    }

    @discardableResult
    func draft(_ text: String?, forceSecond: Bool = false) -> Page? {
        let page: Page
        if let free = windows.last(where: { !$0.editing && $0.window.attachedSheet == nil }), !forceSecond { page = free }
        else if windows.count < 2 { page = makePage() }
        else { page = windows[1] }
        guard page.window.attachedSheet == nil, page.flush() else {
            page.show()
            NSSound.beep()
            return nil
        }
        page.begin(note: nil, seed: text ?? "")
        page.show()
        return page
    }

    func load(_ note: Note, in page: Page) {
        if let other = windows.first(where: { $0.editing && $0.identity == note.id }) {
            other.show()
        } else if page.flush() {
            do {
                guard let latest = try library.note(note.id) else { throw Failure("That document is unavailable.") }
                page.begin(note: latest)
                page.show()
            } catch { alert(error) }
        }
    }

    func alert(_ error: Error) {
        let panel = NSAlert(error: error)
        if let window = current?.window, window.attachedSheet == nil { panel.beginSheetModal(for: window) }
        else { panel.runModal() }
    }

    @objc func newDraft() { draft(nil) }
    @objc func second() { draft(nil, forceSecond: true) }
    @objc func libraryView() { (current ?? makePage()).loadView() }
    @objc func importFile() { (current ?? makePage()).pickFiles() }
    @objc func share() { current?.share() }
    @objc func versions() { current?.history() }
    @objc func askAssistant() {
        if current == nil { welcome() }
        current?.prompt()
    }
    @objc func quit() { NSApp.terminate(nil) }

    private func enableShortcut() throws {
        let key = OneShortcut { [weak self] in self?.summon() }
        try key.register()
        shortcut = key
    }

    @objc func toggleShortcut(_ item: NSMenuItem) {
        if shortcut == nil {
            do { try enableShortcut() } catch { alert(error); return }
        } else {
            shortcut = nil
        }
        UserDefaults.standard.set(shortcut != nil, forKey: "GlobalShortcut")
        item.state = shortcut == nil ? .off : .on
    }

    @objc func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if AXIsProcessTrustedWithOptions([key:true] as CFDictionary) {
            let info = NSAlert()
            info.messageText = "Selection capture is available"
            info.informativeText = "When no One window is open, use the enabled global shortcut (Command 1) in another app to start a draft with its selection."
            info.runModal()
        }
    }

    @objc func syncInfo() {
        let info = NSAlert()
        let settings = UserDefaults.standard
        let folder = settings.url(forKey: "SyncFolder")
        info.messageText = folder == nil ? "Saved on this Mac" : "Shared folder"
        let explanation = "Sharing puts readable copies of all drafts, earlier versions and appearance settings in the folder. Choose a dedicated folder you trust."
        let details = [syncFailure, folder?.path, explanation].compactMap { $0 }
        info.informativeText = details.joined(separator: "\n\n")
        info.addButton(withTitle: "Done")
        info.addButton(withTitle: "Choose Folder…")
        if folder != nil { info.addButton(withTitle: "Keep Local Only") }
        switch info.runModal() {
        case .alertSecondButtonReturn:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            settings.set(url, forKey: "SyncFolder")
        case .alertThirdButtonReturn:
            settings.removeObject(forKey: "SyncFolder")
        default: return
        }
        let done = NSAlert()
        done.messageText = "Quit and reopen One Public to use this setting."
        done.informativeText = "Files already shared will stay in their folder."
        done.runModal()
    }
}
