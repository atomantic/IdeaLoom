import Foundation
import SQLite3

/// Each connection serializes its own transactions. SQLite arbitrates between
/// connections, e.g. the foreground app and the Obsidian utility queue.
final class LibraryStore {
    enum Failure: Error {
        case sqlite(Int32), invalidData, unsupportedSchema, missingDatabase
    }

    enum Key: String {
        case drafts = "ideator_drafts", completed = "ideator_completed"
        case prompts = "custom_prompts", favorites = "favorite_prompt_ids", stars = "starred_idea_keys"
        case checkpoint
        static let legacy: [Key] = [.drafts, .completed, .prompts, .favorites, .stars]
    }

    private static let pathLock = NSLock()
    private static let migratedKey = "idea_library_sqlite_v1"
    private let defaults: UserDefaults
    let url: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var version: Int32 = -1
    private var cached: [Bool: [IdeaList]] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if defaults === UserDefaults.standard {
            url = URL.applicationSupportDirectory.appendingPathComponent("IdeaLoom.sqlite")
        } else {
            // Independent defaults suites, including UI test relaunches, must
            // never read the production store or another test's fixtures.
            let id: UUID = Self.pathLock.withLock {
                let key = "idea_library_test_store"
                if let raw = defaults.string(forKey: key), let existing = UUID(uuidString: raw) { return existing }
                let id = UUID()
                defaults.set(id.uuidString, forKey: key)
                return id
            }
            url = FileManager.default.temporaryDirectory.appendingPathComponent("IdeaLoom-\(id).sqlite")
        }
    }

    deinit { sqlite3_close(db) }

    /// A deferred read transaction gives all five components of a cloud snapshot
    /// the same revision. Write transactions reserve the writer before any reads.
    func transaction<T>(write: Bool = false, _ body: (LibraryStore) throws -> T) throws -> T {
        try lock.withLock {
            // Serialize first opens so connections cannot race WAL setup.
            if db == nil { try Self.pathLock.withLock { try open() } }
            return try atomic(write: write) {
                let current = try scalar("PRAGMA data_version")
                if current != version {
                    cached.removeAll()
                    version = current
                }
                let before = sqlite3_total_changes64(db)
                let result = try body(self)
                if write && sqlite3_total_changes64(db) != before {
                    try execute("""
                        INSERT INTO metadata(name,payload) VALUES ('revision',1)
                        ON CONFLICT(name) DO UPDATE SET payload=payload+1
                        """)
                }
                return result
            }
        }
    }

    private func atomic<T>(write: Bool, _ body: () throws -> T) throws -> T {
        try execute(write ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            cached.removeAll()
            throw error
        }
    }

    private func open() throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let migrated = defaults.bool(forKey: Self.migratedKey)
            // A missing database after an upgrade must not resurrect a stale
            // backup (including entries deleted on other devices).
            let flags = SQLITE_OPEN_READWRITE | (migrated ? 0 : SQLITE_OPEN_CREATE)
            try check(sqlite3_open_v2(url.path, &db, flags, nil))
            try check(sqlite3_busy_timeout(db, 2500))
            let schema = try scalar("PRAGMA user_version")
            if schema == 0 {
                guard !migrated else { throw Failure.missingDatabase }
                try check(sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil))
                try atomic(write: true) {
                    // A second connection may have completed the migration while
                    // this one was waiting for the write lock.
                    if try scalar("PRAGMA user_version") == 0 {
                        try migrate()
                        version = try scalar("PRAGMA data_version")
                    }
                }
            } else if schema != 1 {
                throw Failure.unsupportedSchema
            }
            if !migrated { defaults.set(true, forKey: Self.migratedKey) }
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }

    /// Keep the original defaults untouched as the rollback copy. Every
    /// collection must decode and round-trip before the schema is committed.
    private func migrate() throws {
        func legacy<T: Decodable>(_ key: Key, or fallback: T) throws -> T {
            guard let raw = defaults.object(forKey: key.rawValue) else { return fallback }
            guard let data = raw as? Data else { throw Failure.invalidData }
            return try JSONDecoder().decode(T.self, from: data)
        }
        let drafts = try legacy(.drafts, or: [IdeaList]())
        let history = try legacy(.completed, or: [IdeaList]())
        let prompts = try legacy(.prompts, or: [Prompt]())
        let favorites = try legacy(.favorites, or: Set<UUID>())
        let stars = try legacy(.stars, or: Set<String>())

        try execute("CREATE TABLE lists(id TEXT PRIMARY KEY, prompt TEXT NOT NULL, completed INTEGER NOT NULL, payload BLOB NOT NULL)")
        try execute("CREATE INDEX by_prompt ON lists(prompt, completed)")
        try execute("CREATE INDEX by_status ON lists(completed)")
        try execute("CREATE TABLE metadata(name TEXT PRIMARY KEY, payload BLOB NOT NULL)")
        for var list in history {
            list.isComplete = true
            try put(list, mode: .insert)
        }
        for var list in drafts {
            // A crash between the old two writes could leave the same list in both arrays.
            if let completed = try self.list(id: list.id), completed.isComplete {
                guard completed.ideas == list.ideas, completed.prompt.id == list.prompt.id else { throw Failure.invalidData }
                continue
            }
            list.isComplete = false
            try put(list, mode: .insert)
        }
        try replaceMetadata(prompts: prompts, favorites: favorites, stars: stars)
        let restored = try snapshot()
        guard restored.completed.map(\.id) == history.map(\.id),
              Set((restored.drafts + restored.completed).map(\.id)) == Set((drafts + history).map(\.id)),
              restored.customPrompts == prompts, restored.favoritePromptIds == favorites,
              restored.starredIdeaKeys == stars else { throw Failure.invalidData }
        try execute("PRAGMA user_version=1")
    }

    // MARK: Transaction operations

    func revision() throws -> Int64 {
        try statement("SELECT COALESCE((SELECT payload FROM metadata WHERE name='revision'), 0)", []) { pointer in
            let code = sqlite3_step(pointer)
            guard code == SQLITE_ROW else { throw Failure.sqlite(code) }
            return sqlite3_column_int64(pointer, 0)
        }
    }

    func snapshot() throws -> LibrarySnapshot {
        try LibrarySnapshot(drafts: lists(completed: false), completed: lists(completed: true),
                            customPrompts: metadata(.prompts) ?? [], favoritePromptIds: metadata(.favorites) ?? [],
                            starredIdeaKeys: metadata(.stars) ?? [])
    }

    func count(completed: Bool) throws -> Int {
        if let lists = cached[completed] { return lists.count }
        return Int(try scalar("SELECT count(*) FROM lists WHERE completed=\(completed ? 1 : 0)"))
    }

    /// Fetch only the lists that can affect today's prompt or Best Ideas.
    /// Union rowids first so both indexes can be used, with no duplicate
    /// results when a starred idea belongs to the daily prompt.
    func homeLists(promptID: UUID?, stars: Set<String>) throws -> [IdeaList] {
        let ids = Set(stars.compactMap { key -> String? in
            guard let colon = key.firstIndex(of: ":") else { return nil }
            return UUID(uuidString: String(key[..<colon]))?.uuidString
        })
        guard promptID != nil || !ids.isEmpty else { return [] }
        // One JSON array avoids the SQLite bind limit for large star collections.
        let keys = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try query("""
            SELECT payload FROM lists WHERE rowid IN (
                SELECT rowid FROM lists WHERE prompt=? AND completed=1
                UNION
                SELECT rowid FROM lists WHERE id IN (SELECT value FROM json_each(?)) AND completed=1
            ) ORDER BY rowid
            """, [.text(promptID?.uuidString ?? ""), .text(keys)])
    }

    func lists(completed: Bool) throws -> [IdeaList] {
        if let lists = cached[completed] { return lists }
        let lists: [IdeaList] = try query(
            "SELECT payload FROM lists WHERE completed=? ORDER BY rowid", [.flag(completed)]
        )
        cached[completed] = lists
        return lists
    }

    func lists(ids: Set<UUID>) throws -> [IdeaList] {
        let keys = Array(ids)
        var result: [IdeaList] = []
        // Leave room under SQLite's parameter limit on older devices.
        for offset in stride(from: 0, to: keys.count, by: 400) {
            let batch = keys[offset..<min(offset + 400, keys.count)]
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            result += try query("SELECT payload FROM lists WHERE id IN (\(placeholders))",
                                batch.map { .text($0.uuidString) })
        }
        return result
    }

    func list(id: UUID) throws -> IdeaList? {
        try query("SELECT payload FROM lists WHERE id=?", [.text(id.uuidString)]).first
    }

    func draft(promptID: UUID) throws -> IdeaList? {
        try query("SELECT payload FROM lists WHERE prompt=? AND completed=0 ORDER BY rowid LIMIT 1",
                  [.text(promptID.uuidString)]).first
    }

    enum WriteMode {
        case insert
        case merge
        case local(previous: IdeaList?)
    }

    func put(_ list: IdeaList, mode: WriteMode = .merge) throws {
        let columns = "INTO lists(id,prompt,completed,payload) VALUES (?,?,?,?)"
        let sql: String
        switch mode {
        case .insert:
            sql = "INSERT \(columns)"
        case .local(let previous) where previous != nil && previous?.isComplete != list.isComplete:
            // Give a completed draft a new rowid, appending to History just as
            // the original array store did. Identity always comes from the UUID.
            sql = "INSERT OR REPLACE \(columns)"
        default:
            sql = """
                INSERT \(columns) ON CONFLICT(id) DO UPDATE SET
                completed=excluded.completed,prompt=excluded.prompt,payload=excluded.payload
                """
        }
        try execute(sql, [.text(list.id.uuidString), .text(list.prompt.id.uuidString), .flag(list.isComplete),
                          .blob(try JSONEncoder().encode(list))])

        // Observers synchronously reload after a completion. Patch warm arrays
        // for local saves. Invalidate once for potentially large merge batches.
        guard case .local(let previous) = mode else {
            cached.removeAll()
            return
        }
        if let previous, previous.isComplete != list.isComplete {
            cached[previous.isComplete]?.removeAll { $0.id == list.id }
        }
        if previous?.isComplete == list.isComplete,
           let index = cached[list.isComplete]?.firstIndex(where: { $0.id == list.id }) {
            cached[list.isComplete]?[index] = list
        } else {
            cached[list.isComplete]?.append(list)
        }
    }

    func delete(id: UUID) throws {
        try execute("DELETE FROM lists WHERE id=?", [.text(id.uuidString)])
        cached.removeAll()
    }

    func clear() throws {
        try execute("DELETE FROM lists")
        try execute("DELETE FROM metadata WHERE name != 'revision'")
        try replaceMetadata(prompts: [], favorites: [], stars: [])
        cached.removeAll()
    }

    func metadata<T: Decodable>(_ key: Key) throws -> T? {
        try query("SELECT payload FROM metadata WHERE name=?", [.text(key.rawValue)]).first
    }

    func set<T: Encodable>(_ value: T, for key: Key) throws {
        try execute("INSERT OR REPLACE INTO metadata(name,payload) VALUES (?,?)",
                    [.text(key.rawValue), .blob(try JSONEncoder().encode(value))])
    }

    func replaceMetadata(prompts: [Prompt], favorites: Set<UUID>, stars: Set<String>) throws {
        try set(prompts, for: .prompts)
        try set(favorites, for: .favorites)
        try set(stars, for: .stars)
    }

    // MARK: SQLite bindings

    private enum Value { case text(String), flag(Bool), blob(Data) }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw Failure.sqlite(code) }
    }

    private func statement<T>(_ sql: String, _ values: [Value], body: (OpaquePointer) throws -> T) throws -> T {
        var pointer: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &pointer, nil))
        guard let pointer else { throw Failure.invalidData }
        defer { sqlite3_finalize(pointer) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text):
                try check(sqlite3_bind_text(pointer, index, text, -1, copy))
            case .flag(let flag):
                try check(sqlite3_bind_int(pointer, index, flag ? 1 : 0))
            case .blob(let data):
                try check(data.withUnsafeBytes { sqlite3_bind_blob64(pointer, index, $0.baseAddress, UInt64($0.count), copy) })
            }
        }
        return try body(pointer)
    }

    private func execute(_ sql: String, _ values: [Value] = []) throws {
        try statement(sql, values) { pointer in
            let code = sqlite3_step(pointer)
            guard code == SQLITE_DONE else { throw Failure.sqlite(code) }
        }
    }

    private func scalar(_ sql: String) throws -> Int32 {
        try statement(sql, []) { pointer in
            let code = sqlite3_step(pointer)
            guard code == SQLITE_ROW else { throw Failure.sqlite(code) }
            return sqlite3_column_int(pointer, 0)
        }
    }

    private func query<T: Decodable>(_ sql: String, _ values: [Value]) throws -> [T] {
        try statement(sql, values) { pointer in
            let decoder = JSONDecoder()
            var items: [T] = []
            while true {
                let code = sqlite3_step(pointer)
                if code == SQLITE_DONE { return items }
                guard code == SQLITE_ROW else { throw Failure.sqlite(code) }
                guard let bytes = sqlite3_column_blob(pointer, 0) else { throw Failure.invalidData }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(pointer, 0)))
                items.append(try decoder.decode(T.self, from: data))
            }
        }
    }
}
