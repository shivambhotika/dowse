import Foundation
import GRDB

/// Virtual collections keyed by Dowse `file_id`, so membership survives renames, moves, and restarts.
/// Deleting a collection never moves or deletes any file on disk.
public struct FileCollection: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let sortOrder: Int
    public let fileCount: Int
}

public struct CollectionMember: Identifiable, Equatable, Sendable {
    public var id: String { fileID }
    public let fileID: String
    public let fileName: String?
    public let path: String?
    public let ext: String?
    public let byteSize: Int64
    public let modifiedAt: TimeInterval
    public let isICloudOffloaded: Bool
    public let isAvailable: Bool

    public init(
        fileID: String,
        fileName: String?,
        path: String?,
        ext: String? = nil,
        byteSize: Int64 = 0,
        modifiedAt: TimeInterval = 0,
        isICloudOffloaded: Bool = false,
        isAvailable: Bool
    ) {
        self.fileID = fileID
        self.fileName = fileName
        self.path = path
        self.ext = ext
        self.byteSize = byteSize
        self.modifiedAt = modifiedAt
        self.isICloudOffloaded = isICloudOffloaded
        self.isAvailable = isAvailable
    }
}

public struct CollectionStore: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    @discardableResult
    public func create(name: String) -> FileCollection? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let id = UUID().uuidString
        let now = Date().timeIntervalSince1970
        let order: Int = (try? database.write { db in
            let next = ((try Int.fetchOne(db, sql: "SELECT MAX(sort_order) FROM collections")) ?? -1) + 1
            try db.execute(sql: "INSERT INTO collections (id, name, sort_order, created_at) VALUES (?, ?, ?, ?)", arguments: [id, trimmed, next, now])
            return next
        }) ?? 0
        return FileCollection(id: id, name: trimmed, sortOrder: order, fileCount: 0)
    }

    public func rename(id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = try? database.write { db in
            try db.execute(sql: "UPDATE collections SET name = ? WHERE id = ?", arguments: [trimmed, id])
        }
    }

    public func delete(id: String) {
        _ = try? database.write { db in
            try db.execute(sql: "DELETE FROM collections WHERE id = ?", arguments: [id])
        }
    }

    public func reorder(orderedIDs: [String]) {
        _ = try? database.write { db in
            for (idx, id) in orderedIDs.enumerated() {
                try db.execute(sql: "UPDATE collections SET sort_order = ? WHERE id = ?", arguments: [idx, id])
            }
        }
    }

    public func add(fileID: String, to collectionID: String) {
        let now = Date().timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO collection_items (collection_id, file_id, added_at) VALUES (?, ?, ?)", arguments: [collectionID, fileID, now])
        }
    }

    public func remove(fileID: String, from collectionID: String) {
        _ = try? database.write { db in
            try db.execute(sql: "DELETE FROM collection_items WHERE collection_id = ? AND file_id = ?", arguments: [collectionID, fileID])
        }
    }

    public func list() -> [FileCollection] {
        (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.id, c.name, c.sort_order, COUNT(ci.file_id) AS cnt
                FROM collections c
                LEFT JOIN collection_items ci ON ci.collection_id = c.id
                GROUP BY c.id
                ORDER BY c.sort_order ASC, c.created_at ASC
                """).map { row in
                FileCollection(id: row["id"], name: row["name"], sortOrder: row["sort_order"], fileCount: row["cnt"])
            }
        }) ?? []
    }

    /// Returns all members, keeping missing or deleted files visibly flagged `isAvailable == false`.
    /// Pass `verifyOnDisk: true` from UI/disk-backed callers to also flag files deleted outside Dowse.
    public func members(of collectionID: String, verifyOnDisk: Bool = false) -> [CollectionMember] {
        (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT ci.file_id, f.file_name, f.current_path, f.file_extension, f.byte_size,
                       f.modified_at, f.is_icloud_offloaded, f.is_deleted
                FROM collection_items ci
                LEFT JOIN files f ON f.id = ci.file_id
                WHERE ci.collection_id = ?
                ORDER BY ci.added_at DESC
                """, arguments: [collectionID]).map { row in
                let deleted = (row["is_deleted"] as Int64?) ?? 1
                let path = row["current_path"] as String?
                let exists = !verifyOnDisk || (path.map { FileManager.default.fileExists(atPath: $0) } ?? false)
                let available = deleted == 0 && path != nil && exists
                return CollectionMember(
                    fileID: row["file_id"],
                    fileName: row["file_name"],
                    path: path,
                    ext: row["file_extension"],
                    byteSize: (row["byte_size"] as Int64?) ?? 0,
                    modifiedAt: (row["modified_at"] as Double?) ?? 0,
                    isICloudOffloaded: ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0,
                    isAvailable: available
                )
            }
        }) ?? []
    }
}

/// Persistent file shelf holding files across searches without moving or copying them.
public struct FileShelfStore: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    public func add(fileID: String) {
        let now = Date().timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO shelf_items (file_id, added_at) VALUES (?, ?)", arguments: [fileID, now])
        }
    }

    public func remove(fileID: String) {
        _ = try? database.write { db in
            try db.execute(sql: "DELETE FROM shelf_items WHERE file_id = ?", arguments: [fileID])
        }
    }

    public func clear() {
        _ = try? database.write { db in
            try db.execute(sql: "DELETE FROM shelf_items")
        }
    }

    public func listIDs() -> [String] {
        (try? database.queue.read { db in
            try String.fetchAll(db, sql: "SELECT file_id FROM shelf_items ORDER BY added_at ASC")
        }) ?? []
    }

    public struct ResolvedShelfItem: Identifiable, Equatable, Sendable {
        public var id: String { fileID }
        public let fileID: String
        public let fileName: String?
        public let path: String?
        public let ext: String?
        public let byteSize: Int64
        public let isAvailable: Bool
    }

    public func resolvedItems() -> [ResolvedShelfItem] {
        (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT s.file_id, f.file_name, f.current_path, f.file_extension, f.byte_size, f.is_deleted
                FROM shelf_items s
                LEFT JOIN files f ON f.id = s.file_id
                ORDER BY s.added_at ASC
                """).map { row in
                let deleted = (row["is_deleted"] as Int64?) ?? 1
                let path = row["current_path"] as String?
                let available = deleted == 0 && path != nil && FileManager.default.fileExists(atPath: path!)
                return ResolvedShelfItem(
                    fileID: row["file_id"],
                    fileName: row["file_name"],
                    path: path,
                    ext: row["file_extension"],
                    byteSize: (row["byte_size"] as Int64?) ?? 0,
                    isAvailable: available
                )
            }
        }) ?? []
    }

    public var count: Int { listIDs().count }
}

/// Suggests at most one rule when the user moves >= 3 similar files to the same folder
/// within 30 days through Dowse. Ignores undone moves, sensitive docs, protected folders,
/// and previously dismissed signatures.
public struct RuleSuggestion: Equatable, Sendable {
    public let signature: String
    public let fileExtension: String
    public let sharedKeyword: String?
    public let destinationFolder: String
    public let matchCount: Int
    public let reason: String
}

public struct RuleSuggestionEngine: Sendable {
    public struct MoveRecord: Sendable {
        public let fileName: String
        public let destinationPath: String
        public let movedAt: TimeInterval
        public let isReverted: Bool
        public let isSensitive: Bool
        public let docCategory: String?

        public init(
            fileName: String,
            destinationPath: String,
            movedAt: TimeInterval,
            isReverted: Bool = false,
            isSensitive: Bool = false,
            docCategory: String? = nil
        ) {
            self.fileName = fileName
            self.destinationPath = destinationPath
            self.movedAt = movedAt
            self.isReverted = isReverted
            self.isSensitive = isSensitive
            self.docCategory = docCategory
        }
    }

    private let database: BrainDatabase
    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "copy", "final", "new", "old", "scan", "file", "doc", "img", "pdf", "draft", "document"
    ]
    private static let sensitiveCategories: Set<String> = ["id_proof", "credentials", "bank_doc"]

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Reads real move entries from `ledger_batches` / `ledger_entries` in SQLite.
    public func buildMoveRecords(sinceDays: Int = 30, now: Date = Date()) -> [MoveRecord] {
        let cutoff = now.timeIntervalSince1970 - TimeInterval(sinceDays) * 86_400
        return (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.destination_path, e.created_at, b.is_reverted,
                       f.file_name,
                       (SELECT category FROM file_entities fe WHERE fe.file_id = e.file_id AND fe.entity_type = 'doc_type' LIMIT 1) AS doc_cat
                FROM ledger_entries e
                JOIN ledger_batches b ON b.id = e.batch_id
                LEFT JOIN files f ON f.id = e.file_id
                WHERE e.operation_type = 'move'
                  AND e.destination_path IS NOT NULL
                  AND e.created_at >= ?
                ORDER BY e.created_at DESC
                LIMIT 250
                """, arguments: [cutoff]).compactMap { row in
                guard let destPath = row["destination_path"] as String? else { return nil }
                let fileName = (row["file_name"] as String?) ?? (destPath as NSString).lastPathComponent
                let docCat = row["doc_cat"] as String?
                let isReverted = ((row["is_reverted"] as Int64?) ?? 0) != 0
                let sensitive = (docCat.map { Self.sensitiveCategories.contains($0) } ?? false)
                    || AnswerCardExtractor.isSensitiveDocument(fileName: fileName, path: destPath, category: docCat)
                return MoveRecord(
                    fileName: fileName,
                    destinationPath: destPath,
                    movedAt: (row["created_at"] as Double?) ?? 0,
                    isReverted: isReverted,
                    isSensitive: sensitive,
                    docCategory: docCat
                )
            }
        }) ?? []
    }

    /// Extracts a meaningful shared keyword from a filename stem (e.g. "invoice-march.pdf" -> "invoice", "inv1.pdf" -> "inv").
    public static func meaningfulKeyword(from fileName: String) -> String? {
        let stem = (fileName as NSString).deletingPathExtension.lowercased()
        let tokens = stem.split { !$0.isLetter }.map(String.init)
        return tokens.first { $0.count >= 3 && !stopWords.contains($0) }
    }

    public func suggest(from moves: [MoveRecord], protectedFolders: [String] = [], now: Date = Date()) -> RuleSuggestion? {
        let nowTs = now.timeIntervalSince1970
        let cutoff = nowTs - 30 * 86_400
        let dismissed: Set<String> = (try? database.queue.read { db in
            Set(try String.fetchAll(db, sql: """
                SELECT signature FROM suggested_rule_dismissals
                WHERE reason = 'dont_suggest' OR (reason = 'not_now' AND dismissed_at > ?)
                """, arguments: [nowTs - 86_400]))
        }) ?? []

        // Require at least one suggestion gap of 24h after a previous "Not Now" snooze.
        var counts: [String: (ext: String, keyword: String?, folder: String, count: Int)] = [:]
        for move in moves {
            guard !move.isReverted, !move.isSensitive, move.movedAt >= cutoff else { continue }
            let folder = (move.destinationPath as NSString).deletingLastPathComponent
            guard !CleanupSafety.isProtected(path: move.destinationPath, protectedFolders: protectedFolders) else { continue }
            let ext = (move.fileName as NSString).pathExtension.lowercased()
            guard !ext.isEmpty else { continue }
            // Group by doc category OR shared meaningful filename word + ext + destination folder.
            // Three unrelated PDFs never trigger a wildcard "move every PDF" rule.
            let groupKey: String
            let labelKeyword: String?
            if let cat = move.docCategory, !cat.isEmpty {
                groupKey = "cat:\(cat)"
                labelKeyword = cat.replacingOccurrences(of: "_", with: " ")
            } else if let kw = Self.meaningfulKeyword(from: move.fileName) {
                groupKey = "kw:\(kw)"
                labelKeyword = kw
            } else {
                continue
            }
            let sig = "\(ext)|\(groupKey)|\(folder)"
            guard !dismissed.contains(sig) else { continue }
            let prev = counts[sig]?.count ?? 0
            counts[sig] = (ext: ext, keyword: labelKeyword, folder: folder, count: prev + 1)
        }

        guard let best = counts.filter({ $0.value.count >= 3 }).max(by: { $0.value.count < $1.value.count }) else {
            return nil
        }
        let folderName = (best.value.folder as NSString).lastPathComponent
        let noun = best.value.keyword.map { "\($0)s" } ?? ".\(best.value.ext.uppercased()) files"
        return RuleSuggestion(
            signature: best.key,
            fileExtension: best.value.ext,
            sharedKeyword: best.value.keyword,
            destinationFolder: best.value.folder,
            matchCount: best.value.count,
            reason: "You moved \(best.value.count) \(noun) to \(folderName). Do this for new ones?"
        )
    }

    public func dismiss(signature: String, reason: String = "dont_suggest") {
        let now = Date().timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO suggested_rule_dismissals (signature, reason, dismissed_at) VALUES (?, ?, ?)", arguments: [signature, reason, now])
        }
    }

    public func clearDismissals() {
        _ = try? database.write { db in
            try db.execute(sql: "DELETE FROM suggested_rule_dismissals")
        }
    }
}
