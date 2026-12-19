import Foundation
import SQLite3

struct Note: Equatable, Sendable {
    let id: UUID
    let text: String
    let title: String
    let tags: [String]
    let updated: Date
    let revision: UUID
}

private enum LibraryError: LocalizedError {
    case storage(String)
    case invalidRevision
    case missingBase

    var errorDescription: String? {
        switch self {
        case .storage(let message): return "One could not access the library. \(message)"
        case .invalidRevision: return "A saved version could not be read. All local copies were kept."
        case .missingBase: return "The earlier version of this document is missing."
        }
    }
}

// This is also the wire format used by the desktop clients. The id stays
// constant across forks. Only the local, rebuildable heads table uses branch ids.
private struct Revision: Codable {
    let id: UUID
    let revision: UUID
    let base: UUID?
    let text: String
    let updated: Double

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(revision, forKey: .revision)
        try values.encode(base, forKey: .base) // Explicit null for a root.
        try values.encode(text, forKey: .text)
        try values.encode(updated, forKey: .updated)
    }
}

private struct Row {
    let statement: OpaquePointer

    func string(_ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    func uuid(_ column: Int32) throws -> UUID {
        guard let id = string(column).flatMap(UUID.init(uuidString:)) else {
            throw LibraryError.invalidRevision
        }
        return id
    }

    func value() throws -> Revision {
        try Revision(id: uuid(0), revision: uuid(1), base: string(2).flatMap(UUID.init(uuidString:)),
                     text: string(3) ?? "", updated: sqlite3_column_double(statement, 4))
    }
}

final class Library: @unchecked Sendable {
    private let db: OpaquePointer
    private let directory: URL?
    private let lock = NSLock()
    private final class Labels {
        let title: String
        let tags: [String]
        init(_ text: String) {
            title = Intelligence.title(text)
            tags = Intelligence.tags(text)
        }
    }
    private let labels = NSCache<NSUUID, Labels>()

    init(root: URL, sync: URL?) throws {
        directory = sync
        labels.countLimit = 4096
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var connection: OpaquePointer?
        let status = sqlite3_open(root.appendingPathComponent("Library.sqlite3").path, &connection)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw LibraryError.storage(String(cString: sqlite3_errstr(status)))
        }
        db = connection
        sqlite3_busy_timeout(db, 5000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=FULL")
        try transaction {
            try execute("""
                CREATE TABLE IF NOT EXISTS revisions(
                    id TEXT NOT NULL, revision TEXT PRIMARY KEY, base TEXT,
                    text TEXT NOT NULL, updated REAL NOT NULL
                )
                """)
            try execute("CREATE INDEX IF NOT EXISTS children ON revisions(id,base,updated,revision)")
            try execute("""
                CREATE TABLE IF NOT EXISTS heads(
                    branch TEXT PRIMARY KEY, id TEXT NOT NULL, revision TEXT UNIQUE NOT NULL,
                    lastWritten TEXT
                )
                """)
            try execute("CREATE INDEX IF NOT EXISTS families ON heads(id)")
        }
    }

    deinit { sqlite3_close(db) }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else {
            throw LibraryError.storage(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func rows<T>(_ sql: String, _ parameters: [Any?] = [],
                         _ read: (Row) throws -> T) throws -> [T] {
        var raw: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &raw, nil))
        guard let statement = raw else { throw LibraryError.invalidRevision }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in parameters.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case nil: try check(sqlite3_bind_null(statement, index))
            case let number as Double: try check(sqlite3_bind_double(statement, index, number))
            default:
                guard let string = (value as? UUID)?.uuidString ?? (value as? String)
                else { throw LibraryError.invalidRevision }
                guard let length = Int32(exactly: string.utf8.count) else {
                    throw LibraryError.storage("This document is too large.")
                }
                try check(sqlite3_bind_text(statement, index, string, length,
                                            unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
            }
        }
        var result: [T] = []
        while true {
            let code = sqlite3_step(statement)
            switch code {
            case SQLITE_ROW: result.append(try read(Row(statement: statement)))
            case SQLITE_DONE: return result
            default: try check(code)
            }
        }
    }

    private func execute(_ sql: String, _ parameters: [Any?] = []) throws {
        _ = try rows(sql, parameters) { _ in () }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            try execute("BEGIN IMMEDIATE")
            do {
                let value = try body()
                try execute("COMMIT")
                return value
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    private func insert(_ value: Revision) throws {
        try execute("INSERT INTO revisions(id,revision,base,text,updated) VALUES(?,?,?,?,?)",
                    [value.id, value.revision, value.base, value.text, value.updated])
    }

    // Earliest sibling inherits its parent's branch. Every other sibling
    // starts a branch named by its own revision. A late parent reconnects
    // its entire subtree on the next import, independent of delivery order.
    private func rebuild(_ id: UUID) throws {
        try execute("DELETE FROM heads WHERE id=?", [id])
        try execute("""
            WITH RECURSIVE tree(revision,branch,lastWritten) AS (
                SELECT revision,
                       CASE WHEN revision=(SELECT revision FROM revisions WHERE id=?1 AND base IS NULL
                                          ORDER BY updated,revision LIMIT 1) THEN id ELSE revision END,
                       CASE WHEN text<>'' THEN revision END
                FROM revisions WHERE id=?1 AND base IS NULL
                UNION ALL
                SELECT r.revision,
                       CASE WHEN r.revision=(SELECT revision FROM revisions WHERE id=?1 AND base=t.revision
                                             ORDER BY updated,revision LIMIT 1) THEN t.branch ELSE r.revision END,
                       CASE WHEN r.text<>'' THEN r.revision ELSE t.lastWritten END
                FROM tree t JOIN revisions r ON r.id=?1 AND r.base=t.revision
            )
            INSERT INTO heads(branch,id,revision,lastWritten)
            SELECT branch,?1,revision,lastWritten FROM tree t
            WHERE NOT EXISTS (SELECT 1 FROM revisions WHERE id=?1 AND base=t.revision)
            """, [id])
    }

    private static let current = """
        SELECT r.id,r.revision,r.base,r.text,r.updated,h.branch,
               CASE WHEN r.text='' THEN previous.text END
        FROM heads h JOIN revisions r ON r.revision=h.revision
        LEFT JOIN revisions previous ON previous.revision=h.lastWritten
        """

    private func note(_ value: Revision, branch: UUID, fallback: String?) -> Note {
        // Cache only small derived labels. Immutable revisions never need invalidation.
        let key = value.revision as NSUUID
        let info: Labels
        if let hit = labels.object(forKey: key) {
            info = hit
        } else {
            info = Labels(value.text.isEmpty ? fallback ?? "" : value.text)
            labels.setObject(info, forKey: key)
        }
        return Note(id: branch, text: value.text, title: info.title, tags: info.tags,
                    updated: Date(timeIntervalSince1970: value.updated), revision: value.revision)
    }

    private func snapshot(_ row: Row) throws -> Note {
        try note(row.value(), branch: row.uuid(5), fallback: row.string(6))
    }

    func save(id: UUID, text: String, base: UUID?) throws -> Note {
        try transaction {
            let family: UUID
            if let base, let unchanged = try rows(Self.current + " WHERE h.revision=? AND r.text=?",
                                                   [base, text], snapshot).first {
                return unchanged
            }
            if let base {
                guard let parent = try rows("SELECT id FROM revisions WHERE revision=?", [base],
                                            { try $0.uuid(0) }).first else { throw LibraryError.missingBase }
                family = parent
            } else {
                family = id
            }
            let branch = try rows("SELECT branch FROM heads WHERE revision=?", [base]) { try $0.uuid(0) }.first
            let sibling = try rows("""
                SELECT updated FROM revisions WHERE id=? AND base IS ? ORDER BY updated DESC LIMIT 1
                """, [family, base]) { sqlite3_column_double($0.statement, 0) }.first
            let value = Revision(id: family, revision: UUID(), base: base, text: text,
                                 updated: max(Date().timeIntervalSince1970, sibling?.nextUp ?? 0))
            guard value.updated.isFinite else { throw LibraryError.invalidRevision }
            try insert(value)
            if let branch {
                // Appending to a tip is the normal keystroke path. It touches no history.
                try execute("""
                    UPDATE heads SET revision=?1,lastWritten=CASE WHEN ?2='' THEN lastWritten ELSE ?1 END
                    WHERE branch=?3
                    """, [value.revision, text, branch])
            } else {
                try rebuild(family)
            }
            guard let saved = try rows(Self.current + " WHERE h.revision=?", [value.revision], snapshot).first
            else { throw LibraryError.missingBase }
            return saved
        }
    }

    func note(_ id: UUID) throws -> Note? {
        try lock.withLock { try rows(Self.current + " WHERE h.branch=?", [id], snapshot).first }
    }

    func search(_ query: String) throws -> [Note] {
        let items = try lock.withLock {
            try rows(Self.current + " ORDER BY r.updated DESC,h.branch", [], snapshot)
        }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.isEmpty { return items }
        return items.compactMap { item -> (Note, Double)? in
            let score = Intelligence.score(query: words, title: item.title, text: item.text, tags: item.tags)
            return score > 0 ? (item, score) : nil
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func history(_ id: UUID) throws -> [Note] {
        try lock.withLock {
            var lastWritten: String?
            let history = try rows("""
                WITH RECURSIVE lineage(revision,depth) AS (
                    SELECT revision,0 FROM heads WHERE branch=?
                    UNION ALL
                    SELECT r.base,l.depth+1 FROM lineage l JOIN revisions r ON r.revision=l.revision
                    WHERE r.base IS NOT NULL
                )
                SELECT r.id,r.revision,r.base,r.text,r.updated FROM lineage l
                JOIN revisions r ON r.revision=l.revision ORDER BY l.depth DESC
                """, [id]) { row in
                    let value = try row.value()
                    if !value.text.isEmpty { lastWritten = value.text }
                    return note(value, branch: id, fallback: lastWritten)
                }
            return history.reversed()
        }
    }

    func prune() throws {
        let cutoff = Date().addingTimeInterval(-7 * 86400).timeIntervalSince1970
        try transaction {
            try execute("""
                DELETE FROM revisions WHERE id IN (
                    SELECT h.id FROM heads h WHERE h.lastWritten IS NULL
                    AND NOT EXISTS (SELECT 1 FROM revisions r WHERE r.id=h.id AND (r.updated>=? OR r.text<>''))
                )
                """, [cutoff])
            try execute("DELETE FROM heads WHERE NOT EXISTS (SELECT 1 FROM revisions r WHERE r.revision=heads.revision)")
        }
    }
}

extension Library {
    // Call on a background queue. The editor never waits on coordinated
    // file access, and an unavailable Drive cannot roll back a local save.
    func syncNow() throws {
        guard let directory else { return }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let urls = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let local = try lock.withLock {
            try rows("""
                SELECT revision,EXISTS(SELECT 1 FROM heads h WHERE h.id=r.id AND h.lastWritten IS NOT NULL)
                FROM revisions r
                """) { (try $0.uuid(0), sqlite3_column_int($0.statement, 1) != 0) }
        }
        let known = Set(local.map(\.0))
        var seen = Set<UUID>()
        var firstError: Error?
        var incoming: [Revision] = []
        var bytes = 0
        for url in urls {
            let placeholder = url.lastPathComponent.hasPrefix(".") && url.pathExtension == "icloud"
            let item = placeholder
                ? directory.appendingPathComponent(String(url.deletingPathExtension().lastPathComponent.dropFirst()))
                : url
            guard item.pathExtension == "json",
                  let key = UUID(uuidString: item.deletingPathExtension().lastPathComponent)
            else { continue }
            seen.insert(key)
            if known.contains(key) { continue }
            do {
                if placeholder {
                    try files.startDownloadingUbiquitousItem(at: item)
                    continue
                }
                let info = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                                                             .ubiquitousItemDownloadingStatusKey])
                if info.ubiquitousItemDownloadingStatus == .notDownloaded {
                    try files.startDownloadingUbiquitousItem(at: item)
                    continue
                }
                guard info.isRegularFile == true, info.isSymbolicLink != true
                else { throw LibraryError.invalidRevision }
                let value = try Self.read(item)
                guard value.revision == key, value.base != key, value.updated.isFinite
                else { throw LibraryError.invalidRevision }
                incoming.append(value)
                bytes += value.text.utf8.count
            } catch {
                firstError = firstError ?? error
            }
            if incoming.count >= 512 || bytes >= 8 * 1024 * 1024 {
                try importBatch(incoming)
                incoming.removeAll()
                bytes = 0
            }
        }
        try importBatch(incoming)

        for (key, written) in local where written && !seen.contains(key) {
            do {
                let value = try lock.withLock {
                    try rows("SELECT id,revision,base,text,updated FROM revisions WHERE revision=?", [key]) {
                        try $0.value()
                    }.first
                }
                if let value {
                    try Self.publish(value, to: directory.appendingPathComponent(key.uuidString + ".json"))
                }
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    private func importBatch(_ values: [Revision]) throws {
        guard !values.isEmpty else { return }
        try transaction {
            var changed = Set<UUID>()
            for value in values {
                let present = try rows("SELECT 1 FROM revisions WHERE revision=?", [value.revision]) { _ in true }
                guard present.isEmpty else { continue }
                try insert(value)
                changed.insert(value.id)
            }
            for id in changed { try rebuild(id) }
        }
    }

    private static func read(_ url: URL) throws -> Revision {
        var error: NSError?
        var data: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { item in
            data = Result { try Data(contentsOf: item) }
        }
        if let error { throw error }
        guard let data else { throw LibraryError.invalidRevision }
        return try JSONDecoder().decode(Revision.self, from: data.get())
    }

    private static func publish(_ value: Revision, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        var error: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { item in
            guard !FileManager.default.fileExists(atPath: item.path) else { return }
            do { try data.write(to: item, options: .atomic) }
            catch { writeError = error }
        }
        if let error { throw error }
        if let writeError { throw writeError }
    }
}
