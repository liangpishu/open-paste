import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .executeFailed(let msg): return "SQLite execute failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        }
    }
}

public final class DatabaseManager: @unchecked Sendable {
    public let databaseURL: URL
    private let queue = DispatchQueue(label: "com.openpaste.database", qos: .userInitiated)
    private var db: OpaquePointer?

    public init(databaseURL: URL? = nil) throws {
        let fm = FileManager.default
        if let databaseURL {
            self.databaseURL = databaseURL
            try fm.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let dir = appSupport.appendingPathComponent("OpenPaste", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            self.databaseURL = dir.appendingPathComponent("openpaste.sqlite")
        }

        try queue.sync {
            try openAndMigrate()
        }
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func openAndMigrate() throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let handle { sqlite3_close(handle) }
            throw DatabaseError.openFailed(msg)
        }
        self.db = handle

        try exec("PRAGMA journal_mode = WAL;")
        try exec("PRAGMA synchronous = NORMAL;")
        try exec("PRAGMA foreign_keys = ON;")
        try exec("PRAGMA temp_store = MEMORY;")

        try exec("""
        CREATE TABLE IF NOT EXISTS pinboards (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            color_hex TEXT NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS clips (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            kind TEXT NOT NULL,
            content_hash TEXT NOT NULL UNIQUE,
            preview_text TEXT NOT NULL,
            plain_text_inline TEXT,
            plain_text_blob TEXT,
            rtf_blob TEXT,
            html_blob TEXT,
            image_blob TEXT,
            thumbnail_blob TEXT,
            files_json TEXT,
            character_count INTEGER NOT NULL DEFAULT 0,
            byte_size INTEGER NOT NULL DEFAULT 0,
            image_width INTEGER,
            image_height INTEGER,
            color_hex TEXT,
            link_host TEXT,
            source_app_bundle_id TEXT,
            source_app_name TEXT,
            source_app_color_hex TEXT,
            pinboard_id INTEGER REFERENCES pinboards(id) ON DELETE SET NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_clips_updated_at ON clips(updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clips_kind ON clips(kind);
        CREATE INDEX IF NOT EXISTS idx_clips_pinboard ON clips(pinboard_id);

        CREATE VIRTUAL TABLE IF NOT EXISTS clips_fts USING fts5(
            searchable_text,
            source_app_name,
            file_names,
            tokenize='unicode61'
        );
        """)
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? currentErrorMessage()
            if let errMsg { sqlite3_free(errMsg) }
            throw DatabaseError.executeFailed(msg)
        }
    }

    private func currentErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    /// Promotes an existing item with the same content hash to the top without rewriting blobs.
    public func touchIfExists(
        contentHash: String,
        sourceAppBundleID: String?,
        sourceAppName: String?,
        sourceAppColorHex: String?,
        timestamp: Date = Date()
    ) throws -> ClipItem? {
        try queue.sync {
            let findSQL = "SELECT id FROM clips WHERE content_hash = ? LIMIT 1;"
            var findStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, findSQL, -1, &findStmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(findStmt) }

            bindText(findStmt, index: 1, value: contentHash)
            guard sqlite3_step(findStmt) == SQLITE_ROW else {
                return nil
            }
            let existingID = sqlite3_column_int64(findStmt, 0)

            let updateSQL = """
            UPDATE clips
            SET updated_at = ?,
                source_app_bundle_id = COALESCE(?, source_app_bundle_id),
                source_app_name = COALESCE(?, source_app_name),
                source_app_color_hex = COALESCE(?, source_app_color_hex)
            WHERE id = ?;
            """
            var updateStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(updateStmt) }

            sqlite3_bind_double(updateStmt, 1, timestamp.timeIntervalSince1970)
            bindOptionalText(updateStmt, index: 2, value: sourceAppBundleID)
            bindOptionalText(updateStmt, index: 3, value: sourceAppName)
            bindOptionalText(updateStmt, index: 4, value: sourceAppColorHex)
            sqlite3_bind_int64(updateStmt, 5, existingID)

            guard sqlite3_step(updateStmt) == SQLITE_DONE else {
                throw DatabaseError.executeFailed(currentErrorMessage())
            }

            if let appName = sourceAppName {
                let ftsUpdate = "UPDATE clips_fts SET source_app_name = ? WHERE rowid = ?;"
                var ftsStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, ftsUpdate, -1, &ftsStmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(ftsStmt) }
                    bindText(ftsStmt, index: 1, value: appName)
                    sqlite3_bind_int64(ftsStmt, 2, existingID)
                    sqlite3_step(ftsStmt)
                }
            }

            return try fetchClipByIDLocked(existingID)
        }
    }

    public func insertClip(
        _ draft: ClipDraft,
        maxHistoryCount: Int
    ) throws -> (item: ClipItem, prunedBlobs: [String]) {
        try queue.sync {
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let insertSQL = """
                INSERT INTO clips (
                    kind, content_hash, preview_text, plain_text_inline, plain_text_blob,
                    rtf_blob, html_blob, image_blob, thumbnail_blob, files_json,
                    character_count, byte_size, image_width, image_height,
                    color_hex, link_host, source_app_bundle_id, source_app_name,
                    source_app_color_hex, pinboard_id, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?);
                """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK else {
                    throw DatabaseError.prepareFailed(currentErrorMessage())
                }
                defer { sqlite3_finalize(stmt) }

                let filesJSON: String?
                if draft.fileEntries.isEmpty {
                    filesJSON = nil
                } else if let encoded = try? JSONEncoder().encode(draft.fileEntries) {
                    filesJSON = String(data: encoded, encoding: .utf8)
                } else {
                    filesJSON = nil
                }

                let ts = draft.createdAt.timeIntervalSince1970
                bindText(stmt, index: 1, value: draft.kind.rawValue)
                bindText(stmt, index: 2, value: draft.contentHash)
                bindText(stmt, index: 3, value: draft.previewText)
                bindOptionalText(stmt, index: 4, value: draft.plainTextInline)
                bindOptionalText(stmt, index: 5, value: draft.plainTextBlob)
                bindOptionalText(stmt, index: 6, value: draft.rtfBlob)
                bindOptionalText(stmt, index: 7, value: draft.htmlBlob)
                bindOptionalText(stmt, index: 8, value: draft.imageBlob)
                bindOptionalText(stmt, index: 9, value: draft.thumbnailBlob)
                bindOptionalText(stmt, index: 10, value: filesJSON)
                sqlite3_bind_int64(stmt, 11, Int64(draft.characterCount))
                sqlite3_bind_int64(stmt, 12, draft.byteSize)
                bindOptionalInt(stmt, index: 13, value: draft.imageWidth)
                bindOptionalInt(stmt, index: 14, value: draft.imageHeight)
                bindOptionalText(stmt, index: 15, value: draft.colorHex)
                bindOptionalText(stmt, index: 16, value: draft.linkHost)
                bindOptionalText(stmt, index: 17, value: draft.sourceAppBundleID)
                bindOptionalText(stmt, index: 18, value: draft.sourceAppName)
                bindOptionalText(stmt, index: 19, value: draft.sourceAppColorHex)
                sqlite3_bind_double(stmt, 20, ts)
                sqlite3_bind_double(stmt, 21, ts)

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw DatabaseError.executeFailed(currentErrorMessage())
                }

                let newID = sqlite3_last_insert_rowid(db)

                let fileNames = draft.fileEntries.map(\.name).joined(separator: " ")
                let ftsSQL = "INSERT INTO clips_fts (rowid, searchable_text, source_app_name, file_names) VALUES (?, ?, ?, ?);"
                var ftsStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, ftsSQL, -1, &ftsStmt, nil) == SQLITE_OK else {
                    throw DatabaseError.prepareFailed(currentErrorMessage())
                }
                defer { sqlite3_finalize(ftsStmt) }

                sqlite3_bind_int64(ftsStmt, 1, newID)
                bindText(ftsStmt, index: 2, value: draft.searchableText)
                bindText(ftsStmt, index: 3, value: draft.sourceAppName ?? "")
                bindText(ftsStmt, index: 4, value: fileNames)
                guard sqlite3_step(ftsStmt) == SQLITE_DONE else {
                    throw DatabaseError.executeFailed(currentErrorMessage())
                }

                let prunedBlobs = try pruneUnpinnedLocked(maxHistoryCount: max(50, maxHistoryCount))
                try exec("COMMIT;")

                guard let inserted = try fetchClipByIDLocked(newID) else {
                    throw DatabaseError.executeFailed("Inserted row could not be loaded")
                }
                return (inserted, prunedBlobs)
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    public func updateThumbnailBlob(clipID: Int64, thumbnailBlob: String) throws {
        try queue.sync {
            let sql = "UPDATE clips SET thumbnail_blob = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: thumbnailBlob)
            sqlite3_bind_int64(stmt, 2, clipID)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.executeFailed(currentErrorMessage())
            }
        }
    }

    /// Moves an existing clip to the top of the recents list (e.g. after pasting or copying it).
    public func promoteClipToTop(id: Int64, timestamp: Date = Date()) throws {
        try queue.sync {
            let sql = "UPDATE clips SET updated_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, timestamp.timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 2, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.executeFailed(currentErrorMessage())
            }
        }
    }

    public func fetchClips(
        query: String = "",
        kinds: [ClipKind]? = nil,
        pinboardID: Int64? = nil,
        limit: Int = 80,
        offset: Int = 0
    ) throws -> [ClipItem] {
        try queue.sync {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var whereClauses: [String] = []
            var bindings: [SQLBindValue] = []

            if let kinds, !kinds.isEmpty {
                let placeholders = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
                whereClauses.append("c.kind IN (\(placeholders))")
                for kind in kinds {
                    bindings.append(.text(kind.rawValue))
                }
            }
            if let pinboardID {
                whereClauses.append("c.pinboard_id = ?")
                bindings.append(.int64(pinboardID))
            }

            if !trimmed.isEmpty {
                let likePattern = "%\(escapeLike(trimmed))%"
                if let ftsQuery = buildFTSQuery(from: trimmed) {
                    whereClauses.append("""
                    (
                        c.id IN (SELECT rowid FROM clips_fts WHERE clips_fts MATCH ?)
                        OR c.preview_text LIKE ? ESCAPE '\\'
                        OR c.plain_text_inline LIKE ? ESCAPE '\\'
                        OR c.source_app_name LIKE ? ESCAPE '\\'
                        OR c.files_json LIKE ? ESCAPE '\\'
                        OR c.link_host LIKE ? ESCAPE '\\'
                        OR c.color_hex LIKE ? ESCAPE '\\'
                    )
                    """)
                    bindings.append(.text(ftsQuery))
                    for _ in 0..<6 {
                        bindings.append(.text(likePattern))
                    }
                } else {
                    whereClauses.append("""
                    (
                        c.preview_text LIKE ? ESCAPE '\\'
                        OR c.plain_text_inline LIKE ? ESCAPE '\\'
                        OR c.source_app_name LIKE ? ESCAPE '\\'
                        OR c.files_json LIKE ? ESCAPE '\\'
                        OR c.link_host LIKE ? ESCAPE '\\'
                        OR c.color_hex LIKE ? ESCAPE '\\'
                    )
                    """)
                    for _ in 0..<6 {
                        bindings.append(.text(likePattern))
                    }
                }
            }

            let whereSQL = whereClauses.isEmpty ? "" : "WHERE " + whereClauses.joined(separator: " AND ")
            let sql = """
            SELECT
                c.id, c.kind, c.content_hash, c.preview_text, c.plain_text_inline, c.plain_text_blob,
                c.rtf_blob, c.html_blob, c.image_blob, c.thumbnail_blob, c.files_json,
                c.character_count, c.byte_size, c.image_width, c.image_height,
                c.color_hex, c.link_host, c.source_app_bundle_id, c.source_app_name,
                c.source_app_color_hex, c.pinboard_id, c.created_at, c.updated_at
            FROM clips c
            \(whereSQL)
            ORDER BY c.updated_at DESC
            LIMIT ? OFFSET ?;
            """
            bindings.append(.int64(Int64(limit)))
            bindings.append(.int64(Int64(offset)))

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            for (idx, value) in bindings.enumerated() {
                let bindIdx = Int32(idx + 1)
                switch value {
                case .text(let s): bindText(stmt, index: bindIdx, value: s)
                case .int64(let i): sqlite3_bind_int64(stmt, bindIdx, i)
                }
            }

            var items: [ClipItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let item = decodeClipRow(stmt) {
                    items.append(item)
                }
            }
            return items
        }
    }

    public func deleteClip(id: Int64) throws -> [String] {
        try queue.sync {
            let blobs = (try fetchClipByIDLocked(id))?.allBlobPaths ?? []
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try executeIDDelete("DELETE FROM clips WHERE id = ?;", id: id)
                try executeIDDelete("DELETE FROM clips_fts WHERE rowid = ?;", id: id)
                try exec("COMMIT;")
                return blobs
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    public func clearHistory(keepPinned: Bool = true) throws -> [String] {
        try queue.sync {
            let selectSQL = keepPinned
                ? "SELECT id, plain_text_blob, rtf_blob, html_blob, image_blob, thumbnail_blob FROM clips WHERE pinboard_id IS NULL;"
                : "SELECT id, plain_text_blob, rtf_blob, html_blob, image_blob, thumbnail_blob FROM clips;"

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            var ids: [Int64] = []
            var blobs: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                ids.append(sqlite3_column_int64(stmt, 0))
                for col: Int32 in 1...5 {
                    if let path = columnOptionalText(stmt, col: col) {
                        blobs.append(path)
                    }
                }
            }
            sqlite3_finalize(stmt)

            guard !ids.isEmpty else { return [] }

            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                if keepPinned {
                    try exec("DELETE FROM clips_fts WHERE rowid IN (SELECT id FROM clips WHERE pinboard_id IS NULL);")
                    try exec("DELETE FROM clips WHERE pinboard_id IS NULL;")
                } else {
                    try exec("DELETE FROM clips_fts;")
                    try exec("DELETE FROM clips;")
                }
                try exec("COMMIT;")
                return blobs
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    public func assignPinboard(clipID: Int64, pinboardID: Int64?) throws {
        try queue.sync {
            let sql = "UPDATE clips SET pinboard_id = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            if let pinboardID {
                sqlite3_bind_int64(stmt, 1, pinboardID)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            sqlite3_bind_int64(stmt, 2, clipID)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.executeFailed(currentErrorMessage())
            }
        }
    }

    public func totalClipCount() throws -> Int {
        try queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM clips;", -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int64(stmt, 0))
            }
            return 0
        }
    }

    // MARK: - Pinboards

    public func fetchPinboards() throws -> [Pinboard] {
        try queue.sync {
            let sql = "SELECT id, name, color_hex, sort_order, created_at FROM pinboards ORDER BY sort_order ASC, id ASC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            var results: [Pinboard] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let name = columnText(stmt, col: 1)
                let colorHex = columnText(stmt, col: 2)
                let sortOrder = Int(sqlite3_column_int(stmt, 3))
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                results.append(Pinboard(id: id, name: name, colorHex: colorHex, sortOrder: sortOrder, createdAt: createdAt))
            }
            return results
        }
    }

    public func createPinboard(name: String, colorHex: String) throws -> Pinboard {
        try queue.sync {
            let now = Date()
            let sql = "INSERT INTO pinboards (name, color_hex, sort_order, created_at) VALUES (?, ?, (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM pinboards), ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            bindText(stmt, index: 1, value: name)
            bindText(stmt, index: 2, value: colorHex)
            sqlite3_bind_double(stmt, 3, now.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.executeFailed(currentErrorMessage())
            }
            let id = sqlite3_last_insert_rowid(db)
            return Pinboard(id: id, name: name, colorHex: colorHex, sortOrder: Int(id), createdAt: now)
        }
    }

    public func deletePinboard(id: Int64) throws {
        try queue.sync {
            try executeIDDelete("DELETE FROM pinboards WHERE id = ?;", id: id)
        }
    }

    // MARK: - Private Helpers

    private enum SQLBindValue {
        case text(String)
        case int64(Int64)
    }

    private func pruneUnpinnedLocked(maxHistoryCount: Int) throws -> [String] {
        let selectSQL = """
        SELECT id, plain_text_blob, rtf_blob, html_blob, image_blob, thumbnail_blob
        FROM clips
        WHERE pinboard_id IS NULL
        ORDER BY updated_at DESC
        LIMIT -1 OFFSET ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(currentErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, Int64(maxHistoryCount))
        var idsToDelete: [Int64] = []
        var blobs: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            idsToDelete.append(sqlite3_column_int64(stmt, 0))
            for col: Int32 in 1...5 {
                if let path = columnOptionalText(stmt, col: col) {
                    blobs.append(path)
                }
            }
        }

        for id in idsToDelete {
            try executeIDDelete("DELETE FROM clips WHERE id = ?;", id: id)
            try executeIDDelete("DELETE FROM clips_fts WHERE rowid = ?;", id: id)
        }
        return blobs
    }

    private func fetchClipByIDLocked(_ id: Int64) throws -> ClipItem? {
        let sql = """
        SELECT
            id, kind, content_hash, preview_text, plain_text_inline, plain_text_blob,
            rtf_blob, html_blob, image_blob, thumbnail_blob, files_json,
            character_count, byte_size, image_width, image_height,
            color_hex, link_host, source_app_bundle_id, source_app_name,
            source_app_color_hex, pinboard_id, created_at, updated_at
        FROM clips WHERE id = ? LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(currentErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, id)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return decodeClipRow(stmt)
        }
        return nil
    }

    private func executeIDDelete(_ sql: String, id: Int64) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(currentErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.executeFailed(currentErrorMessage())
        }
    }

    private func decodeClipRow(_ stmt: OpaquePointer?) -> ClipItem? {
        guard let stmt else { return nil }
        let id = sqlite3_column_int64(stmt, 0)
        let kindRaw = columnText(stmt, col: 1)
        let kind = ClipKind(rawValue: kindRaw) ?? .text
        let contentHash = columnText(stmt, col: 2)
        let previewText = columnText(stmt, col: 3)
        let plainTextInline = columnOptionalText(stmt, col: 4)
        let plainTextBlob = columnOptionalText(stmt, col: 5)
        let rtfBlob = columnOptionalText(stmt, col: 6)
        let htmlBlob = columnOptionalText(stmt, col: 7)
        let imageBlob = columnOptionalText(stmt, col: 8)
        let thumbnailBlob = columnOptionalText(stmt, col: 9)
        let filesJSON = columnOptionalText(stmt, col: 10)
        let fileEntries: [FileEntry]
        if let filesJSON, let data = filesJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([FileEntry].self, from: data) {
            fileEntries = decoded
        } else {
            fileEntries = []
        }
        let characterCount = Int(sqlite3_column_int64(stmt, 11))
        let byteSize = sqlite3_column_int64(stmt, 12)
        let imageWidth = columnOptionalInt(stmt, col: 13)
        let imageHeight = columnOptionalInt(stmt, col: 14)
        let colorHex = columnOptionalText(stmt, col: 15)
        let linkHost = columnOptionalText(stmt, col: 16)
        let sourceAppBundleID = columnOptionalText(stmt, col: 17)
        let sourceAppName = columnOptionalText(stmt, col: 18)
        let sourceAppColorHex = columnOptionalText(stmt, col: 19)
        let pinboardID = columnOptionalInt64(stmt, col: 20)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 21))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 22))

        return ClipItem(
            id: id,
            kind: kind,
            contentHash: contentHash,
            previewText: previewText,
            plainTextInline: plainTextInline,
            plainTextBlob: plainTextBlob,
            rtfBlob: rtfBlob,
            htmlBlob: htmlBlob,
            imageBlob: imageBlob,
            thumbnailBlob: thumbnailBlob,
            fileEntries: fileEntries,
            characterCount: characterCount,
            byteSize: byteSize,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            colorHex: colorHex,
            linkHost: linkHost,
            sourceAppBundleID: sourceAppBundleID,
            sourceAppName: sourceAppName,
            sourceAppColorHex: sourceAppColorHex,
            pinboardID: pinboardID,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private func buildFTSQuery(from input: String) -> String? {
        let tokens = input
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }

    private func escapeLike(_ input: String) -> String {
        input
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer?, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer?, col: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: cStr)
    }

    private func columnOptionalText(_ stmt: OpaquePointer?, col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, col) else {
            return nil
        }
        return String(cString: cStr)
    }

    private func columnOptionalInt(_ stmt: OpaquePointer?, col: Int32) -> Int? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, col))
    }

    private func columnOptionalInt64(_ stmt: OpaquePointer?, col: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(stmt, col)
    }
}
