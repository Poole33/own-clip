import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct HistoryError: LocalizedError {
    let message: AppMessage
    init(message: @autoclosure @escaping () -> String) { self.message = AppMessage(message()) }
    var errorDescription: String? { message.text }
}

struct Favorite {
    let clip: ClipSummary
    let note: String
}

enum FavoriteSaveResult: Equatable {
    case added, alreadySaved, full
}

final class HistoryStore {
    private enum OrderedTable: String, CaseIterable {
        case clips, favorites

        var dateOrder: String {
            switch self {
            case .clips: return "captured DESC, id"
            case .favorites: return "added DESC, rowid DESC"
            }
        }

        var displayOrder: String { "sort_order DESC, \(dateOrder)" }
    }

    static let favoriteLimit = 30
    let directory: URL
    private let contents: URL
    private let queue = DispatchQueue(label: "local.ownclip.history")
    private let decoder = PropertyListDecoder()
    private let encoder = PropertyListEncoder()
    private var database: OpaquePointer?

    init(directory: URL) throws {
        self.directory = directory
        contents = directory.appendingPathComponent("Contents", isDirectory: true)
        encoder.outputFormat = .binary
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let path = directory.appendingPathComponent("History.sqlite3").path
        var connection: OpaquePointer?
        guard sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let connection else {
            sqlite3_close(connection)
            throw HistoryError(message: AppText.text("无法打开本地历史数据库。"))
        }
        database = connection
        do {
            try execute("""
                PRAGMA secure_delete = ON;
                CREATE TABLE IF NOT EXISTS clips (
                    id TEXT PRIMARY KEY NOT NULL,
                    captured REAL NOT NULL,
                    summary BLOB NOT NULL
                );
                CREATE INDEX IF NOT EXISTS clips_by_date ON clips(captured DESC);
                CREATE TABLE IF NOT EXISTS favorites (
                    id TEXT PRIMARY KEY NOT NULL,
                    added REAL NOT NULL,
                    summary BLOB NOT NULL,
                    note TEXT NOT NULL DEFAULT ''
                );
                """)
            try prepareOrdering()
            try reclaimOrphans()
        } catch {
            sqlite3_close(database)
            database = nil
            throw error
        }
    }

    deinit { sqlite3_close(database) }

    static func openDefault() throws -> HistoryStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        return try HistoryStore(directory: support.appendingPathComponent("OwnClip", isDirectory: true))
    }

    func history() throws -> [ClipSummary] {
        try queue.sync {
            try statement("SELECT summary FROM clips ORDER BY \(OrderedTable.clips.displayOrder)") { query in
                var summaries: [ClipSummary] = []
                try forEachRow(in: query) { row in
                    guard let bytes = sqlite3_column_blob(row, 0) else { return }
                    let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
                    summaries.append(try decoder.decode(ClipSummary.self, from: data))
                }
                return summaries
            }
        }
    }

    func save(_ payload: ClipboardPayload, summary: ClipSummary) throws {
        try queue.sync {
            let location = file(for: summary.id)
            let needsFile = !FileManager.default.fileExists(atPath: location.path)
            if needsFile {
                try encoder.encode(payload).write(to: location, options: [.atomic])
            }
            do {
                let bytes = try encoder.encode(summary)
                try statement("""
                    INSERT INTO clips (id, captured, summary, sort_order)
                    VALUES (?, ?, ?, (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM clips))
                    ON CONFLICT(id) DO UPDATE SET captured = excluded.captured, summary = excluded.summary,
                        sort_order = excluded.sort_order
                    """) { query in
                    try bind(summary.id, to: query, at: 1)
                    guard sqlite3_bind_double(query, 2, summary.date.timeIntervalSince1970) == SQLITE_OK else {
                        throw databaseError()
                    }
                    try bytes.withUnsafeBytes { buffer in
                        guard sqlite3_bind_blob(query, 3, buffer.baseAddress, Int32(buffer.count), sqliteTransient) == SQLITE_OK else {
                            throw databaseError()
                        }
                    }
                    try finish(query)
                }
            } catch {
                if needsFile { try? FileManager.default.removeItem(at: location) }
                throw error
            }
        }
    }

    func read(_ id: String) throws -> ClipboardPayload {
        try queue.sync {
            try decoder.decode(ClipboardPayload.self, from: Data(contentsOf: file(for: id), options: .mappedIfSafe))
        }
    }

    func favorites() throws -> [Favorite] {
        try queue.sync {
            try statement("SELECT summary, note FROM favorites ORDER BY \(OrderedTable.favorites.displayOrder)") { query in
                var favorites: [Favorite] = []
                try forEachRow(in: query) { row in
                    guard let bytes = sqlite3_column_blob(row, 0), let note = sqlite3_column_text(row, 1) else {
                        throw databaseError()
                    }
                    let summary = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
                    let noteBytes = UnsafeBufferPointer(start: note, count: Int(sqlite3_column_bytes(row, 1)))
                    favorites.append(Favorite(clip: try decoder.decode(ClipSummary.self, from: summary),
                                              note: String(decoding: noteBytes, as: UTF8.self)))
                }
                return favorites
            }
        }
    }

    func saveFavorite(_ clip: ClipSummary) throws -> FavoriteSaveResult {
        try queue.sync {
            try transaction {
                let ids = try statement("SELECT id FROM favorites", identifiers)
                if ids.contains(clip.id) { return .alreadySaved }
                if ids.count >= Self.favoriteLimit { return .full }
                guard try statement("SELECT id FROM clips WHERE id = ?", { query in
                    try bind(clip.id, to: query, at: 1)
                    return try !identifiers(in: query).isEmpty
                }), try file(for: clip.id).checkResourceIsReachable() else {
                    throw HistoryError(message: AppText.text("这条记录已不可用。"))
                }
                try statement("""
                    INSERT INTO favorites (id, added, summary, sort_order)
                    VALUES (?, ?, ?, (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM favorites))
                    """) { query in
                    try bind(clip.id, to: query, at: 1)
                    guard sqlite3_bind_double(query, 2, Date().timeIntervalSince1970) == SQLITE_OK else { throw databaseError() }
                    try encoder.encode(clip).withUnsafeBytes { buffer in
                        guard sqlite3_bind_blob(query, 3, buffer.baseAddress, Int32(buffer.count), sqliteTransient) == SQLITE_OK else {
                            throw databaseError()
                        }
                    }
                    try finish(query)
                }
                return .added
            }
        }
    }

    func updateFavoriteNote(_ note: String, for id: String) throws {
        try queue.sync {
            try statement("UPDATE favorites SET note = ? WHERE id = ?") { query in
                try bind(note, to: query, at: 1)
                try bind(id, to: query, at: 2)
                try finish(query)
            }
        }
    }

    @discardableResult
    func reorderHistory(_ ids: [String]) throws -> [String] { try queue.sync { try reorder(ids, in: .clips) } }

    @discardableResult
    func reorderFavorites(_ ids: [String]) throws -> [String] { try queue.sync { try reorder(ids, in: .favorites) } }

    func reorderAsync(_ ids: [String], favorites: Bool, completion: @escaping (Result<[String], Error>) -> Void) {
        queue.async {
            let result = Result { try self.reorder(ids, in: favorites ? .favorites : .clips) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func waitForPendingWrites() { queue.sync {} }

    private func prepareOrdering() throws {
        try transaction {
            for table in OrderedTable.allCases {
                let name = table.rawValue
                let hasOrder = try statement("PRAGMA table_info(\(name))") { query in
                    var found = false
                    try forEachRow(in: query) { row in
                        if let column = sqlite3_column_text(row, 1), String(cString: column) == "sort_order" {
                            found = true
                        }
                    }
                    return found
                }
                if !hasOrder {
                    try execute("""
                        ALTER TABLE \(name) ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0;
                        WITH ranked AS (
                            SELECT id, -ROW_NUMBER() OVER (ORDER BY \(table.dateOrder)) AS position FROM \(name)
                        )
                        UPDATE \(name) SET sort_order = (SELECT position FROM ranked WHERE ranked.id = \(name).id);
                        """)
                }
                try execute("CREATE INDEX IF NOT EXISTS \(name)_by_order ON \(name)(sort_order DESC)")
            }
        }
    }

    private func reorder(_ ids: [String], in table: OrderedTable) throws -> [String] {
        try transaction {
            let name = table.rawValue
            let slots = try statement("SELECT id, sort_order FROM \(name) ORDER BY \(table.displayOrder)") { query in
                var result: [(id: String, rank: Int64)] = []
                try forEachRow(in: query) { row in
                    guard let id = sqlite3_column_text(row, 0) else { throw databaseError() }
                    result.append((String(cString: id), sqlite3_column_int64(row, 1)))
                }
                return result
            }
            let original = slots.map(\.id)
            let ordered = ItemOrder.replacing(original, with: ids) ?? original
            guard ordered != original else { return original }
            // Preserve existing ranks and update only items that actually moved.
            let normalize = Set(slots.map(\.rank)).count != slots.count
            try statement("UPDATE \(name) SET sort_order = ? WHERE id = ?") { query in
                for (index, id) in ordered.enumerated() where normalize || id != slots[index].id {
                    let rank = normalize ? -Int64(index) : slots[index].rank
                    guard sqlite3_bind_int64(query, 1, rank) == SQLITE_OK else { throw databaseError() }
                    try bind(id, to: query, at: 2)
                    try finish(query)
                    guard sqlite3_reset(query) == SQLITE_OK else { throw databaseError() }
                }
            }
            return ordered
        }
    }

    func removeFavorite(_ id: String) throws { try remove(id, from: .favorites) }

    func remove(_ id: String) throws { try remove(id, from: .clips) }

    private func remove(_ id: String, from table: OrderedTable) throws {
        try queue.sync {
            try statement("DELETE FROM \(table.rawValue) WHERE id = ?") { query in
                try bind(id, to: query, at: 1)
                try finish(query)
            }
            try removeFiles([id])
        }
    }

    func purge(before cutoff: Date) throws -> Set<String> {
        try queue.sync {
            let date = cutoff.timeIntervalSince1970
            let expired = try statement("SELECT id FROM clips WHERE captured <= ?") { query in
                guard sqlite3_bind_double(query, 1, date) == SQLITE_OK else { throw databaseError() }
                return try identifiers(in: query)
            }
            if !expired.isEmpty {
                try statement("DELETE FROM clips WHERE captured <= ?") { query in
                    guard sqlite3_bind_double(query, 1, date) == SQLITE_OK else { throw databaseError() }
                    try finish(query)
                }
                try removeFiles(expired)
            }
            return expired
        }
    }

    func clear() throws {
        try queue.sync {
            let ids = try statement("SELECT id FROM clips", identifiers)
            try execute("DELETE FROM clips")
            try removeFiles(ids)
        }
    }

    func payloadFile(for id: String) -> URL { file(for: id) }

    private func file(for id: String) -> URL {
        contents.appendingPathComponent(id, isDirectory: false).appendingPathExtension("clip")
    }

    private func reclaimOrphans() throws {
        let knownIDs = try statement("SELECT id FROM clips UNION SELECT id FROM favorites", identifiers)
        let urls = try FileManager.default.contentsOfDirectory(at: contents, includingPropertiesForKeys: nil)
        for url in urls where url.pathExtension == "clip" && !knownIDs.contains(url.deletingPathExtension().lastPathComponent) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func removeFiles(_ ids: Set<String>) throws {
        var firstFailure: Error?
        for id in ids {
            do {
                let referenced = try statement("SELECT id FROM clips WHERE id = ?1 UNION ALL SELECT id FROM favorites WHERE id = ?1") { query in
                    try bind(id, to: query, at: 1)
                    return try !identifiers(in: query).isEmpty
                }
                if !referenced { try FileManager.default.removeItem(at: file(for: id)) }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
                continue
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }

    private func identifiers(in query: OpaquePointer) throws -> Set<String> {
        var ids: Set<String> = []
        try forEachRow(in: query) { row in
            if let value = sqlite3_column_text(row, 0) { ids.insert(String(cString: value)) }
        }
        return ids
    }

    private func forEachRow(in query: OpaquePointer, _ read: (OpaquePointer) throws -> Void) throws {
        while true {
            switch sqlite3_step(query) {
            case SQLITE_ROW:
                try read(query)
            case SQLITE_DONE:
                return
            default:
                throw databaseError()
            }
        }
    }

    private func statement<T>(_ sql: String, _ action: (OpaquePointer) throws -> T) throws -> T {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &query, nil) == SQLITE_OK, let query else {
            throw databaseError()
        }
        defer { sqlite3_finalize(query) }
        return try action(query)
    }

    private func bind(_ value: String, to query: OpaquePointer, at index: Int32) throws {
        guard sqlite3_bind_text(query, index, value, Int32(value.utf8.count), sqliteTransient) == SQLITE_OK else { throw databaseError() }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError() }
    }

    private func transaction<T>(_ action: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try action()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func finish(_ query: OpaquePointer) throws {
        guard sqlite3_step(query) == SQLITE_DONE else { throw databaseError() }
    }

    private func databaseError() -> HistoryError {
        let detail = sqlite3_errmsg(database).map { String(cString: $0) } ?? "SQLite"
        return HistoryError(message: AppText.format("无法更新本地历史（%@）。", detail))
    }
}
