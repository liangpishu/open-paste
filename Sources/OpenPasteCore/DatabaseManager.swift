import Foundation
import GRDB

private struct PinboardRecord: Codable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "pinboards"

    var id: Int64?
    var name: String
    var color_hex: String
    var sort_order: Int
    var created_at: Double

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    func toModel() -> Pinboard {
        Pinboard(
            id: id ?? 0,
            name: name,
            colorHex: color_hex,
            sortOrder: sort_order,
            createdAt: Date(timeIntervalSince1970: created_at)
        )
    }
}

private struct ClipRecord: Codable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "clips"

    var id: Int64?
    var kind: String
    var content_hash: String
    var preview_text: String
    var plain_text_inline: String?
    var plain_text_blob: String?
    var rtf_blob: String?
    var html_blob: String?
    var image_blob: String?
    var thumbnail_blob: String?
    var files_json: String?
    var character_count: Int
    var byte_size: Int64
    var image_width: Int?
    var image_height: Int?
    var color_hex: String?
    var link_host: String?
    var custom_title: String?
    var link_title: String?
    var link_description: String?
    var link_favicon_blob: String?
    var link_image_blob: String?
    var source_app_bundle_id: String?
    var source_app_name: String?
    var source_app_color_hex: String?
    var pinboard_id: Int64?
    var created_at: Double
    var updated_at: Double

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    var allBlobPaths: [String] {
        [plain_text_blob, rtf_blob, html_blob, image_blob, thumbnail_blob, link_favicon_blob, link_image_blob].compactMap { $0 }
    }

    func toModel() -> ClipItem {
        let fileEntries: [FileEntry]
        if let files_json,
           let data = files_json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([FileEntry].self, from: data) {
            fileEntries = decoded
        } else {
            fileEntries = []
        }

        return ClipItem(
            id: id ?? 0,
            kind: ClipKind(rawValue: kind) ?? .text,
            contentHash: content_hash,
            previewText: preview_text,
            plainTextInline: plain_text_inline,
            plainTextBlob: plain_text_blob,
            rtfBlob: rtf_blob,
            htmlBlob: html_blob,
            imageBlob: image_blob,
            thumbnailBlob: thumbnail_blob,
            fileEntries: fileEntries,
            characterCount: character_count,
            byteSize: byte_size,
            imageWidth: image_width,
            imageHeight: image_height,
            colorHex: color_hex,
            linkHost: link_host,
            customTitle: custom_title,
            linkTitle: link_title,
            linkDescription: link_description,
            linkFaviconBlob: link_favicon_blob,
            linkImageBlob: link_image_blob,
            sourceAppBundleID: source_app_bundle_id,
            sourceAppName: source_app_name,
            sourceAppColorHex: source_app_color_hex,
            pinboardID: pinboard_id,
            createdAt: Date(timeIntervalSince1970: created_at),
            updatedAt: Date(timeIntervalSince1970: updated_at)
        )
    }
}

public final class DatabaseManager: @unchecked Sendable {
    public let databaseURL: URL
    private let dbPool: DatabasePool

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

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL;")
            try db.execute(sql: "PRAGMA temp_store = MEMORY;")
        }
        self.dbPool = try DatabasePool(path: self.databaseURL.path, configuration: config)
        try migrator().migrate(dbPool)
    }

    private func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_initial_schema") { db in
            // Use IF NOT EXISTS so existing openpaste.sqlite databases upgrade seamlessly without data loss
            try db.execute(sql: """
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

        migrator.registerMigration("v2_link_metadata_and_custom_title") { db in
            let existingCols = Set(try db.columns(in: "clips").map(\.name))
            if !existingCols.contains("custom_title") {
                try db.execute(sql: "ALTER TABLE clips ADD COLUMN custom_title TEXT;")
            }
            if !existingCols.contains("link_title") {
                try db.execute(sql: "ALTER TABLE clips ADD COLUMN link_title TEXT;")
            }
            if !existingCols.contains("link_favicon_blob") {
                try db.execute(sql: "ALTER TABLE clips ADD COLUMN link_favicon_blob TEXT;")
            }
        }

        migrator.registerMigration("v3_fts_title_columns") { db in
            // Rebuild FTS5 table with dedicated custom_title and link_title columns so edits/clears overwrite cleanly
            try db.execute(sql: """
            DROP TABLE IF EXISTS clips_fts;
            CREATE VIRTUAL TABLE clips_fts USING fts5(
                searchable_text,
                source_app_name,
                file_names,
                custom_title,
                link_title,
                tokenize='unicode61'
            );
            INSERT INTO clips_fts (rowid, searchable_text, source_app_name, file_names, custom_title, link_title)
            SELECT
                id,
                COALESCE(plain_text_inline, preview_text, ''),
                COALESCE(source_app_name, ''),
                COALESCE(files_json, ''),
                COALESCE(custom_title, ''),
                COALESCE(link_title, '')
            FROM clips;
            """)
        }

        migrator.registerMigration("v4_link_og_description_and_image") { db in
            let existingCols = Set(try db.columns(in: "clips").map(\.name))
            if !existingCols.contains("link_description") {
                try db.execute(sql: "ALTER TABLE clips ADD COLUMN link_description TEXT;")
            }
            if !existingCols.contains("link_image_blob") {
                try db.execute(sql: "ALTER TABLE clips ADD COLUMN link_image_blob TEXT;")
            }
            try db.execute(sql: """
            DROP TABLE IF EXISTS clips_fts;
            CREATE VIRTUAL TABLE clips_fts USING fts5(
                searchable_text,
                source_app_name,
                file_names,
                custom_title,
                link_title,
                link_description,
                tokenize='unicode61'
            );
            INSERT INTO clips_fts (rowid, searchable_text, source_app_name, file_names, custom_title, link_title, link_description)
            SELECT
                id,
                COALESCE(plain_text_inline, preview_text, ''),
                COALESCE(source_app_name, ''),
                COALESCE(files_json, ''),
                COALESCE(custom_title, ''),
                COALESCE(link_title, ''),
                COALESCE(link_description, '')
            FROM clips;
            """)
        }
        return migrator
    }

    /// Promotes an existing item with the same content hash to the top without rewriting blobs.
    public func touchIfExists(
        contentHash: String,
        sourceAppBundleID: String?,
        sourceAppName: String?,
        sourceAppColorHex: String?,
        timestamp: Date = Date()
    ) throws -> ClipItem? {
        try dbPool.write { db in
            guard var record = try ClipRecord.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE content_hash = ? LIMIT 1",
                arguments: [contentHash]
            ), let existingID = record.id else {
                return nil
            }

            record.updated_at = timestamp.timeIntervalSince1970
            if let sourceAppBundleID { record.source_app_bundle_id = sourceAppBundleID }
            if let sourceAppName { record.source_app_name = sourceAppName }
            if let sourceAppColorHex { record.source_app_color_hex = sourceAppColorHex }
            try record.update(db)

            if let appName = sourceAppName {
                try db.execute(
                    sql: "UPDATE clips_fts SET source_app_name = ? WHERE rowid = ?",
                    arguments: [appName, existingID]
                )
            }

            return record.toModel()
        }
    }

    public func insertClip(
        _ draft: ClipDraft,
        maxHistoryCount: Int
    ) throws -> (item: ClipItem, prunedBlobs: [String]) {
        try dbPool.write { db in
            let filesJSON: String?
            if draft.fileEntries.isEmpty {
                filesJSON = nil
            } else if let encoded = try? JSONEncoder().encode(draft.fileEntries) {
                filesJSON = String(data: encoded, encoding: .utf8)
            } else {
                filesJSON = nil
            }

            let ts = draft.createdAt.timeIntervalSince1970
            var record = ClipRecord(
                id: nil,
                kind: draft.kind.rawValue,
                content_hash: draft.contentHash,
                preview_text: draft.previewText,
                plain_text_inline: draft.plainTextInline,
                plain_text_blob: draft.plainTextBlob,
                rtf_blob: draft.rtfBlob,
                html_blob: draft.htmlBlob,
                image_blob: draft.imageBlob,
                thumbnail_blob: draft.thumbnailBlob,
                files_json: filesJSON,
                character_count: draft.characterCount,
                byte_size: draft.byteSize,
                image_width: draft.imageWidth,
                image_height: draft.imageHeight,
                color_hex: draft.colorHex,
                link_host: draft.linkHost,
                custom_title: draft.customTitle,
                link_title: draft.linkTitle,
                link_description: draft.linkDescription,
                link_favicon_blob: draft.linkFaviconBlob,
                link_image_blob: draft.linkImageBlob,
                source_app_bundle_id: draft.sourceAppBundleID,
                source_app_name: draft.sourceAppName,
                source_app_color_hex: draft.sourceAppColorHex,
                pinboard_id: nil,
                created_at: ts,
                updated_at: ts
            )
            try record.insert(db)

            let newID = record.id ?? db.lastInsertedRowID
            let fileNames = draft.fileEntries.map(\.name).joined(separator: " ")
            try db.execute(
                sql: "INSERT INTO clips_fts (rowid, searchable_text, source_app_name, file_names, custom_title, link_title, link_description) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    newID,
                    draft.searchableText,
                    draft.sourceAppName ?? "",
                    fileNames,
                    draft.customTitle ?? "",
                    draft.linkTitle ?? "",
                    draft.linkDescription ?? ""
                ]
            )

            let prunedBlobs = try pruneUnpinned(db, maxHistoryCount: max(50, maxHistoryCount))
            return (record.toModel(), prunedBlobs)
        }
    }

    public func updateThumbnailBlob(clipID: Int64, thumbnailBlob: String) throws {
        try dbPool.write { db in
            try db.execute(
                sql: "UPDATE clips SET thumbnail_blob = ? WHERE id = ?",
                arguments: [thumbnailBlob, clipID]
            )
        }
    }

    public func updateLinkMetadata(
        clipID: Int64,
        linkTitle: String?,
        linkDescription: String? = nil,
        faviconBlob: String?,
        imageBlob: String? = nil
    ) throws -> [String] {
        try dbPool.write { db in
            let cleanedTitle = linkTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = (cleanedTitle?.isEmpty == false) ? cleanedTitle : nil
            let cleanedDesc = linkDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalDesc = (cleanedDesc?.isEmpty == false) ? cleanedDesc : nil

            let row = try Row.fetchOne(
                db,
                sql: "SELECT link_favicon_blob, link_image_blob FROM clips WHERE id = ?",
                arguments: [clipID]
            )
            let oldFavicon: String? = row?["link_favicon_blob"]
            let oldImage: String? = row?["link_image_blob"]

            try db.execute(
                sql: """
                UPDATE clips
                SET link_title = COALESCE(?, link_title),
                    link_description = COALESCE(?, link_description),
                    link_favicon_blob = COALESCE(?, link_favicon_blob),
                    link_image_blob = COALESCE(?, link_image_blob)
                WHERE id = ?
                """,
                arguments: [finalTitle, finalDesc, faviconBlob, imageBlob, clipID]
            )
            if let finalTitle {
                try db.execute(
                    sql: "UPDATE clips_fts SET link_title = ? WHERE rowid = ?",
                    arguments: [finalTitle, clipID]
                )
            }
            if let finalDesc {
                try db.execute(
                    sql: "UPDATE clips_fts SET link_description = ? WHERE rowid = ?",
                    arguments: [finalDesc, clipID]
                )
            }

            var obsoleteBlobs: [String] = []
            if let faviconBlob, let oldFavicon, oldFavicon != faviconBlob {
                obsoleteBlobs.append(oldFavicon)
            }
            if let imageBlob, let oldImage, oldImage != imageBlob {
                obsoleteBlobs.append(oldImage)
            }
            return obsoleteBlobs
        }
    }

    public func updateCustomTitle(clipID: Int64, customTitle: String?) throws {
        try dbPool.write { db in
            let cleaned = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalValue = (cleaned?.isEmpty == false) ? cleaned : nil
            try db.execute(
                sql: "UPDATE clips SET custom_title = ? WHERE id = ?",
                arguments: [finalValue, clipID]
            )
            // Exact overwrite in FTS so renaming or clearing immediately removes stale title tokens
            try db.execute(
                sql: "UPDATE clips_fts SET custom_title = ? WHERE rowid = ?",
                arguments: [finalValue ?? "", clipID]
            )
        }
    }

    /// Moves an existing clip to the top of the recents list (e.g. after pasting or copying it).
    public func promoteClipToTop(id: Int64, timestamp: Date = Date()) throws {
        try dbPool.write { db in
            try db.execute(
                sql: "UPDATE clips SET updated_at = ? WHERE id = ?",
                arguments: [timestamp.timeIntervalSince1970, id]
            )
        }
    }

    public func fetchClips(
        query: String = "",
        kinds: [ClipKind]? = nil,
        pinboardID: Int64? = nil,
        limit: Int = 80,
        offset: Int = 0
    ) throws -> [ClipItem] {
        try dbPool.read { db in
            let (whereSQL, baseArgs) = buildWhereClause(query: query, kinds: kinds, pinboardID: pinboardID)
            var args = baseArgs
            let sql = """
            SELECT c.*
            FROM clips c
            \(whereSQL)
            ORDER BY c.updated_at DESC
            LIMIT ? OFFSET ?
            """
            args.append(limit)
            args.append(offset)

            let records = try ClipRecord.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return records.map { $0.toModel() }
        }
    }

    public func countClips(
        query: String = "",
        kinds: [ClipKind]? = nil,
        pinboardID: Int64? = nil
    ) throws -> Int {
        try dbPool.read { db in
            let (whereSQL, args) = buildWhereClause(query: query, kinds: kinds, pinboardID: pinboardID)
            let sql = "SELECT COUNT(*) FROM clips c \(whereSQL)"
            return try Int.fetchOne(db, sql: sql, arguments: StatementArguments(args)) ?? 0
        }
    }

    private func buildWhereClause(
        query: String,
        kinds: [ClipKind]?,
        pinboardID: Int64?
    ) -> (whereSQL: String, args: [DatabaseValueConvertible]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var whereClauses: [String] = []
        var args: [DatabaseValueConvertible] = []

        if let kinds, !kinds.isEmpty {
            let placeholders = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
            whereClauses.append("c.kind IN (\(placeholders))")
            for kind in kinds {
                args.append(kind.rawValue)
            }
        }

        if let pinboardID {
            whereClauses.append("c.pinboard_id = ?")
            args.append(pinboardID)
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
                    OR c.custom_title LIKE ? ESCAPE '\\'
                    OR c.link_title LIKE ? ESCAPE '\\'
                    OR c.link_description LIKE ? ESCAPE '\\'
                )
                """)
                args.append(ftsQuery)
                for _ in 0..<9 {
                    args.append(likePattern)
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
                    OR c.custom_title LIKE ? ESCAPE '\\'
                    OR c.link_title LIKE ? ESCAPE '\\'
                    OR c.link_description LIKE ? ESCAPE '\\'
                )
                """)
                for _ in 0..<9 {
                    args.append(likePattern)
                }
            }
        }

        let whereSQL = whereClauses.isEmpty ? "" : "WHERE " + whereClauses.joined(separator: " AND ")
        return (whereSQL, args)
    }

    public func deleteClip(id: Int64) throws -> [String] {
        try dbPool.write { db in
            let record = try ClipRecord.fetchOne(db, key: id)
            let blobs = record?.allBlobPaths ?? []
            try db.execute(sql: "DELETE FROM clips WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM clips_fts WHERE rowid = ?", arguments: [id])
            return blobs
        }
    }

    public func clearHistory(keepPinned: Bool = true) throws -> [String] {
        try dbPool.write { db in
            let selectSQL = keepPinned
                ? "SELECT * FROM clips WHERE pinboard_id IS NULL"
                : "SELECT * FROM clips"
            let records = try ClipRecord.fetchAll(db, sql: selectSQL)
            let blobs = records.flatMap(\.allBlobPaths)
            guard !records.isEmpty else { return [] }

            if keepPinned {
                try db.execute(sql: "DELETE FROM clips_fts WHERE rowid IN (SELECT id FROM clips WHERE pinboard_id IS NULL)")
                try db.execute(sql: "DELETE FROM clips WHERE pinboard_id IS NULL")
            } else {
                try db.execute(sql: "DELETE FROM clips_fts")
                try db.execute(sql: "DELETE FROM clips")
            }
            return blobs
        }
    }

    /// Removes unpinned clips whose `updated_at` is older than `cutoffDate`, returning their blob paths for disk cleanup.
    public func pruneExpiredUnpinned(olderThan cutoffDate: Date) throws -> [String] {
        try dbPool.write { db in
            let cutoffTs = cutoffDate.timeIntervalSince1970
            let records = try ClipRecord.fetchAll(
                db,
                sql: "SELECT * FROM clips WHERE pinboard_id IS NULL AND updated_at < ?",
                arguments: [cutoffTs]
            )
            guard !records.isEmpty else { return [] }
            let blobs = records.flatMap(\.allBlobPaths)
            for record in records {
                if let id = record.id {
                    try db.execute(sql: "DELETE FROM clips WHERE id = ?", arguments: [id])
                    try db.execute(sql: "DELETE FROM clips_fts WHERE rowid = ?", arguments: [id])
                }
            }
            return blobs
        }
    }

    /// Enforces `maxHistoryCount` on unpinned clips immediately (e.g. after lowering the limit in Settings).
    public func pruneUnpinnedToLimit(_ maxHistoryCount: Int) throws -> [String] {
        try dbPool.write { db in
            try pruneUnpinned(db, maxHistoryCount: max(50, maxHistoryCount))
        }
    }

    /// Estimates exact number of unpinned clips that would be removed by applying `(retentionDays, maxHistoryCount)`.
    public func countUnpinnedAffected(retentionDays: Int, maxHistoryCount: Int, now: Date = Date()) throws -> Int {
        try dbPool.read { db in
            let safeMax = max(50, maxHistoryCount)
            var affectedIDs = Set<Int64>()
            if retentionDays > 0 {
                let cutoffTs = now.addingTimeInterval(-TimeInterval(retentionDays) * 86_400).timeIntervalSince1970
                let expiredIDs = try Int64.fetchAll(
                    db,
                    sql: "SELECT id FROM clips WHERE pinboard_id IS NULL AND updated_at < ?",
                    arguments: [cutoffTs]
                )
                affectedIDs.formUnion(expiredIDs)
            }
            let remainingOrderedIDs = try Int64.fetchAll(
                db,
                sql: "SELECT id FROM clips WHERE pinboard_id IS NULL ORDER BY updated_at DESC"
            ).filter { !affectedIDs.contains($0) }
            if remainingOrderedIDs.count > safeMax {
                affectedIDs.formUnion(remainingOrderedIDs.dropFirst(safeMax))
            }
            return affectedIDs.count
        }
    }

    public func assignPinboard(clipID: Int64, pinboardID: Int64?) throws {
        try dbPool.write { db in
            if let pinboardID {
                try db.execute(
                    sql: "UPDATE clips SET pinboard_id = ? WHERE id = ?",
                    arguments: [pinboardID, clipID]
                )
            } else {
                // Refresh updated_at when unpinning so a previously old pinned item gets a fresh retention window
                try db.execute(
                    sql: "UPDATE clips SET pinboard_id = NULL, updated_at = ? WHERE id = ?",
                    arguments: [Date().timeIntervalSince1970, clipID]
                )
            }
        }
    }

    /// Returns the default "常用收藏" pinboard (creating it on first use) for one-click star favoriting.
    public func ensureDefaultFavoritePinboard(name: String = "常用收藏", colorHex: String = "#F59E0B") throws -> Pinboard {
        try dbPool.write { db in
            if let existing = try PinboardRecord.fetchOne(
                db,
                sql: "SELECT * FROM pinboards WHERE name = ? ORDER BY id ASC LIMIT 1",
                arguments: [name]
            ) {
                return existing.toModel()
            }
            let nextOrder = (try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort_order), 0) + 1 FROM pinboards")) ?? 1
            var record = PinboardRecord(
                id: nil,
                name: name,
                color_hex: colorHex,
                sort_order: nextOrder,
                created_at: Date().timeIntervalSince1970
            )
            try record.insert(db)
            return record.toModel()
        }
    }

    public func totalClipCount() throws -> Int {
        try dbPool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clips") ?? 0
        }
    }

    // MARK: - Pinboards

    public func fetchPinboards() throws -> [Pinboard] {
        try dbPool.read { db in
            let records = try PinboardRecord.fetchAll(
                db,
                sql: "SELECT * FROM pinboards ORDER BY sort_order ASC, id ASC"
            )
            return records.map { $0.toModel() }
        }
    }

    public func createPinboard(name: String, colorHex: String) throws -> Pinboard {
        try dbPool.write { db in
            let nextOrder = (try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort_order), 0) + 1 FROM pinboards")) ?? 1
            var record = PinboardRecord(
                id: nil,
                name: name,
                color_hex: colorHex,
                sort_order: nextOrder,
                created_at: Date().timeIntervalSince1970
            )
            try record.insert(db)
            return record.toModel()
        }
    }

    public func updatePinboard(id: Int64, name: String, colorHex: String) throws -> Pinboard? {
        try dbPool.write { db in
            try db.execute(
                sql: "UPDATE pinboards SET name = ?, color_hex = ? WHERE id = ?",
                arguments: [name, colorHex, id]
            )
            return try PinboardRecord
                .fetchOne(db, sql: "SELECT * FROM pinboards WHERE id = ?", arguments: [id])?
                .toModel()
        }
    }

    public func reorderPinboards(orderedIDs: [Int64]) throws {
        guard !orderedIDs.isEmpty else { return }
        try dbPool.write { db in
            for (index, id) in orderedIDs.enumerated() {
                try db.execute(
                    sql: "UPDATE pinboards SET sort_order = ? WHERE id = ?",
                    arguments: [index + 1, id]
                )
            }
        }
    }

    public func deletePinboard(id: Int64) throws {
        try dbPool.write { db in
            // Refresh updated_at of clips in this pinboard so they return to normal history with a fresh retention window
            try db.execute(
                sql: "UPDATE clips SET pinboard_id = NULL, updated_at = ? WHERE pinboard_id = ?",
                arguments: [Date().timeIntervalSince1970, id]
            )
            try db.execute(sql: "DELETE FROM pinboards WHERE id = ?", arguments: [id])
        }
    }

    // MARK: - Private Helpers

    private func pruneUnpinned(_ db: Database, maxHistoryCount: Int) throws -> [String] {
        let records = try ClipRecord.fetchAll(
            db,
            sql: """
            SELECT * FROM clips
            WHERE pinboard_id IS NULL
            ORDER BY updated_at DESC
            LIMIT -1 OFFSET ?
            """,
            arguments: [maxHistoryCount]
        )
        var blobs: [String] = []
        for record in records {
            blobs.append(contentsOf: record.allBlobPaths)
            if let id = record.id {
                try db.execute(sql: "DELETE FROM clips WHERE id = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM clips_fts WHERE rowid = ?", arguments: [id])
            }
        }
        return blobs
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
}
