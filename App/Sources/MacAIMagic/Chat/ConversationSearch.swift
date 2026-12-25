import Foundation
import SQLite3

/// Searching all conversations: a full-text index (SQLite FTS5) beside conversations.json. The JSON stays the only
/// truth: the index is made from it, is brought up to date when the user searches, and can be deleted at any time.
/// (Files as the truth and an index that can be thrown away is the design of github.com/tigerless-labs/agent-memory, MIT.)
actor ConversationSearch {
    struct Hit: Identifiable, Hashable, Sendable {
        let conversation: UUID
        let message: UUID
        /// The words found stand between \u{2} and \u{3}.
        let snippet: String
        let mine: Bool
        var id: UUID { message }
    }

    /// What the index takes of a conversation: a copy, so the reading happens away from the main thread.
    struct Source: Sendable {
        let id: UUID
        let title: String
        /// Changes whenever something in it changed.
        let stamp: String
        let texts: [(message: UUID, mine: Bool, text: String)]
        /// Texts that are only read when the stamp changed.
        let more: @Sendable () -> [(message: UUID, mine: Bool, text: String)]

        init(id: UUID, title: String, stamp: String, more: @escaping @Sendable () -> [(message: UUID, mine: Bool, text: String)]) {
            self.id = id
            self.title = title
            self.stamp = stamp
            self.more = more
            texts = []
        }

        /// Questions and answers; not the thinking, the tools' output and the app's own notes. Nil: not to be found
        /// (a check of the heartbeat that is not in the sidebar either).
        init?(_ c: Conversation) {
            guard c.hidden != true else { return nil }
            id = c.id
            title = c.displayTitle
            texts = c.messages.filter { ($0.role == .user || $0.role == .assistant) && $0.automatic != true && !$0.text.isEmpty }
                .map { ($0.id, $0.role == .user, $0.text) }
            more = { [] }
            stamp = "\(title)|\(texts.count)|\(texts.reduce(0) { $0 + $1.text.utf8.count })|\(texts.last?.message.uuidString ?? "")"
        }
    }

    private let file: URL
    private var db: OpaquePointer?

    init(file: URL) { self.file = file }
    deinit { sqlite3_close_v2(db) }

    struct Failure: Error { let text: String }

    private static let version = 1

    private func open() throws -> OpaquePointer {
        if let db { return db }
        if let made = connect() { db = made; return made }
        // a damaged index: it holds nothing of its own, so it is made again
        for end in ["", "-journal"] { try? FileManager.default.removeItem(atPath: file.path + end) }
        guard let made = connect() else { throw Failure(text: "the search index cannot be opened") }
        db = made
        return made
    }

    private func connect() -> OpaquePointer? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let handle else {
            sqlite3_close_v2(handle)
            return nil
        }
        // only the user reads their conversations, as conversations.json; and what is deleted is overwritten
        chmod(file.path, 0o600)
        let setup = """
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS seen (conversation TEXT PRIMARY KEY, stamp TEXT NOT NULL);
            CREATE VIRTUAL TABLE IF NOT EXISTS texts USING fts5(text, conversation UNINDEXED, message UNINDEXED, mine UNINDEXED,
                tokenize = 'unicode61 remove_diacritics 2', prefix = '2 3');
            INSERT INTO texts(texts, rank) VALUES('secure-delete', 1);
            """
        guard sqlite3_exec(handle, "SELECT count(*) FROM sqlite_master", nil, nil, nil) == SQLITE_OK,
              sqlite3_exec(handle, setup, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close_v2(handle)
            return nil
        }
        return handle
    }

    @discardableResult
    private func run(_ sql: String, _ values: [String] = [], row: (OpaquePointer) -> Void = { _ in }) throws -> Int {
        let db = try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure(text: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, v) in values.enumerated() { sqlite3_bind_text(statement, Int32(i + 1), v, Int32(v.utf8.count), copy) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return Int(sqlite3_changes(db))
            default: throw Failure(text: String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    private static func text(_ s: OpaquePointer, _ column: Int32) -> String { sqlite3_column_text(s, column).map { String(cString: $0) } ?? "" }

    /// Brings the index up to these conversations: only what changed is read again, and what is gone goes.
    func update(_ sources: [Source]) throws {
        var seen: [String: String] = [:]
        try run("SELECT conversation, stamp FROM seen") { seen[Self.text($0, 0)] = Self.text($0, 1) }
        let changed = sources.filter { seen[$0.id.uuidString] != $0.stamp }
        let here = Set(sources.map(\.id.uuidString))
        let gone = seen.keys.filter { !here.contains($0) }
        guard !changed.isEmpty || !gone.isEmpty else { return }
        try run("BEGIN")
        do {
            for id in gone + changed.map(\.id.uuidString) where seen[id] != nil { try forget(id) }
            for s in changed {
                try run("INSERT INTO texts(text, conversation, message, mine) VALUES(?, ?, ?, 't')", [s.title, s.id.uuidString, ""])
                for t in s.texts + s.more() {
                    // (a zero byte would end the text for SQLite)
                    try run("INSERT INTO texts(text, conversation, message, mine) VALUES(?, ?, ?, ?)",
                            [t.text.replacingOccurrences(of: "\0", with: " "), s.id.uuidString, t.message.uuidString, t.mine ? "1" : "0"])
                }
                try run("INSERT INTO seen VALUES(?, ?)", [s.id.uuidString, s.stamp])
            }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func forget(_ id: String) throws {
        try run("DELETE FROM texts WHERE conversation = ?", [id])
        try run("DELETE FROM seen WHERE conversation = ?", [id])
    }

    /// A deleted conversation is out of the index at once, not at the next search.
    func remove(_ id: UUID) {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try? forget(id.uuidString)
    }

    /// Every word must be there; the last one may still be half typed.
    static func query(_ typed: String) -> String? {
        let words = typed.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let last = words.last, words.count > 1 || last.count > 1 else { return nil }
        return words.map { "\"\($0)\"" }.joined(separator: " ") + "*"
    }

    func find(_ typed: String, limit: Int = 80) throws -> [Hit] {
        guard let q = Self.query(typed) else { return [] }
        var hits: [Hit] = []
        try run("SELECT conversation, message, snippet(texts, 0, char(2), char(3), '…', 14), mine FROM texts WHERE texts MATCH ? ORDER BY rank LIMIT \(limit)", [q]) { s in
            guard let c = UUID(uuidString: Self.text(s, 0)) else { return }
            // a title has no message of its own: its conversation stands for it
            hits.append(Hit(conversation: c, message: UUID(uuidString: Self.text(s, 1)) ?? c, snippet: Self.text(s, 2), mine: Self.text(s, 3) == "1"))
        }
        return hits
    }
}
