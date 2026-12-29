import CryptoKit
import FileProvider
import SQLite3

/// A complete listing and its most recent delta. The working set has one
/// consumer. Keep the delta until the consumer asks for changes from its end,
/// so a retry (including after extension termination) can resume the same batch.
final class ListingIndex {
    struct Cursor: Codable {
        let generation: String
        var after: Int64 = 0
        var byDate = false

        func data() throws -> Data { try JSONEncoder().encode(self) }
    }

    struct Batch {
        var updated: [String] = []
        var deleted: [String] = []
        var next: Cursor
        var more = false
    }

    private let db: OpaquePointer
    private let root: String
    private let dir: String?
    private let fm = FileManager.default
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(root: URL, dir: String?, storage: URL) throws {
        self.root = root.path
        self.dir = dir
        // Fixed length, no overlap between the working set and a real folder.
        let scope = dir.map { "directory/" + $0 } ?? "working-set"
        let key = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        try fm.createDirectory(at: storage, withIntermediateDirectories: true)
        let file = storage.appendingPathComponent(key + ".sqlite")
        var h: OpaquePointer?
        guard sqlite3_open(file.path, &h) == SQLITE_OK, let h else {
            sqlite3_close(h)
            throw CocoaError(.fileReadUnknown)
        }
        db = h
        sqlite3_busy_timeout(h, 5000)
        try execute("""
            PRAGMA cache_size=-512;
            CREATE TABLE IF NOT EXISTS state(current TEXT, previous TEXT);
            CREATE TABLE IF NOT EXISTS items(id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL, version TEXT, modified INTEGER);
            CREATE INDEX IF NOT EXISTS dates ON items(modified, path);
            CREATE TABLE IF NOT EXISTS changes(path TEXT, removed INTEGER);
            CREATE TEMP TABLE scan(path TEXT PRIMARY KEY, version TEXT, modified INTEGER) WITHOUT ROWID;
            """)
    }

    deinit { sqlite3_close(db) }

    private func check(_ status: Int32) throws {
        if status == SQLITE_OK || status == SQLITE_DONE { return }
        throw NSError(domain: "ListingIndex", code: Int(status),
                      userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }

    private func execute(_ sql: String) throws { try check(sqlite3_exec(db, sql, nil, nil, nil)) }

    private func statement(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var stmt: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &stmt, nil))
        guard let stmt else { throw CocoaError(.fileReadCorruptFile) }
        defer { sqlite3_finalize(stmt) }
        try body(stmt)
    }

    private func rows(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        try statement(sql) { stmt in
            while true {
                let rc = sqlite3_step(stmt)
                if rc != SQLITE_ROW { try check(rc); return }
                try body(stmt)
            }
        }
    }

    private func state() throws -> (current: String, previous: String) {
        var result = ("", "")
        try statement("SELECT current, previous FROM state") { stmt in
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                result = (String(cString: sqlite3_column_text(stmt, 0)), String(cString: sqlite3_column_text(stmt, 1)))
            } else { try check(rc) }
        }
        return result
    }

    /// Use one directory at a time. An unreadable directory or a failed stat
    /// aborts the transaction. A partial walk can never turn into deletions.
    /// What a program deletes while this looks is gone, not an error: a build in
    /// /root/Files would otherwise keep Files from ever seeing a listing.
    private func walk() throws {
        try statement("INSERT INTO scan VALUES (?, ?, ?)") { stmt in
            var todo = [dir ?? ""]
            while let folder = todo.popLast() {
                let base = folder.isEmpty ? root : root + "/" + folder
                let prefix = folder.isEmpty ? "" : folder + "/"
                let names: [String]
                do { names = try fm.contentsOfDirectory(atPath: base) } catch {
                    var gone = stat()
                    if folder != dir ?? "", lstat(base, &gone) != 0, errno == ENOENT { continue }
                    throw error
                }
                for name in names {
                    let path = prefix + name
                    var st = stat()
                    guard lstat(base + "/" + name, &st) == 0 else {
                        if errno == ENOENT { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    if dir == nil, st.st_mode & S_IFMT == S_IFDIR { todo.append(path) }
                    try check(sqlite3_bind_text(stmt, 1, path, -1, Self.transient))
                    try check(sqlite3_bind_text(stmt, 2, Self.version(st), -1, Self.transient))
                    try check(sqlite3_bind_int64(stmt, 3, Int64(st.st_mtimespec.tv_sec)))
                    try check(sqlite3_step(stmt))
                    try check(sqlite3_reset(stmt))
                }
            }
        }
    }

    static func version(_ st: stat) -> String {
        "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec).\(st.st_size).\(st.st_ino).\(st.st_mode).\(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec)"
    }

    /// All SQL mutations, even a failed refresh during a retry, are atomic.
    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func refresh(previous: String) throws -> String {
        try execute("DELETE FROM scan")
        try walk()
        var same = false
        try rows("""
            SELECT (SELECT count(*) FROM scan) = (SELECT count(*) FROM items)
                AND NOT EXISTS (SELECT 1 FROM scan s LEFT JOIN items i ON s.path=i.path WHERE i.version IS NOT s.version)
            """) { same = sqlite3_column_int($0, 0) != 0 }
        if same && !previous.isEmpty { return previous }
        try execute("""
            DELETE FROM changes;
            INSERT INTO changes SELECT s.path, 0 FROM scan s LEFT JOIN items i ON s.path=i.path
                WHERE s.version IS NOT i.version ORDER BY s.path;
            INSERT INTO changes SELECT i.path, 1 FROM items i LEFT JOIN scan s ON s.path=i.path
                WHERE s.path IS NULL ORDER BY i.path DESC;
            DELETE FROM items WHERE path IN (SELECT path FROM changes WHERE removed=1);
            INSERT OR REPLACE INTO items(path,version,modified)
                SELECT s.* FROM changes c JOIN scan s ON c.path=s.path WHERE NOT c.removed;
            DELETE FROM state;
            """)
        let generation = UUID().uuidString
        try statement("INSERT INTO state VALUES (?, ?)") { stmt in
            try check(sqlite3_bind_text(stmt, 1, generation, -1, Self.transient))
            try check(sqlite3_bind_text(stmt, 2, previous, -1, Self.transient))
            try check(sqlite3_step(stmt))
        }
        return generation
    }

    func current() throws -> Cursor {
        try transaction { Cursor(generation: try refresh(previous: state().current)) }
    }

    func items(_ cursor: Cursor, limit: Int) throws -> Batch {
        try transaction {
            guard cursor.generation == (try state().current), cursor.after >= 0 else {
                throw NSFileProviderError(.pageExpired)
            }
            var batch = Batch(next: cursor)
            // Seek from the last row instead of skipping every previous page.
            // Keep even a very long filename out of the 500-byte page token.
            let order = cursor.byDate ? "modified DESC, path DESC" : "path"
            let key = cursor.byDate ? "modified, path" : "path"
            let op = cursor.byDate ? "<" : ">"
            let after = cursor.after == 0 ? "" :
                "WHERE (\(key)) \(op) (SELECT \(key) FROM items WHERE id=\(cursor.after))"
            try rows("SELECT path, id FROM items \(after) ORDER BY \(order) LIMIT \(limit + 1)") { row in
                if batch.updated.count == limit { batch.more = true; return }
                batch.updated.append(String(cString: sqlite3_column_text(row, 0)))
                batch.next.after = sqlite3_column_int64(row, 1)
            }
            return batch
        }
    }

    func changes(from cursor: Cursor, limit: Int) throws -> Batch {
        try transaction {
            let old = try state()
            guard !cursor.generation.isEmpty, cursor.after >= 0,
                  cursor.generation == old.current || cursor.generation == old.previous else {
                throw NSFileProviderError(.syncAnchorExpired)
            }
            var next = old.current
            if cursor.generation == old.current {
                guard cursor.after == 0 else { throw NSFileProviderError(.syncAnchorExpired) }
                next = try refresh(previous: old.current)
                if next == old.current { return Batch(next: cursor) }
            }
            var batch = Batch(next: cursor)
            try rows("""
                SELECT path, rowid, removed
                FROM changes WHERE rowid > \(cursor.after) ORDER BY rowid LIMIT \(limit + 1)
                """) { row in
                if batch.updated.count + batch.deleted.count == limit { batch.more = true; return }
                let path = String(cString: sqlite3_column_text(row, 0))
                if sqlite3_column_int(row, 2) == 0 { batch.updated.append(path) } else { batch.deleted.append(path) }
                batch.next.after = sqlite3_column_int64(row, 1)
            }
            if !batch.more { batch.next = Cursor(generation: next) }
            return batch
        }
    }
}
