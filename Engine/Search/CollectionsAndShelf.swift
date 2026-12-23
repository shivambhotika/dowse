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
    public let isAvailable: Bool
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
    public func members(of collectionID: String) -> [CollectionMember] {
        (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT ci.file_id, f.file_name, f.current_path, f.is_deleted
                FROM collection_items ci
                LEFT JOIN files f ON f.id = ci.file_id
                WHERE ci.collection_id = ?
                ORDER BY ci.added_at DESC
                """, arguments: [collectionID]).map { row in
                let deleted = (row["is_deleted"] as Int64?) ?? 1
                let path = row["current_path"] as String?
                let available = deleted == 0 && path != nil
                return CollectionMember(
                    fileID: row["file_id"],
                    fileName: row["file_name"],
                    path: path,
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

    public var count: Int { listIDs().count }
}

/// Suggests at most one rule when the user moves >= 3 similar files to the same folder
/// within 30 days through Dowse. Ignores undone moves, sensitive docs, protected folders,
/// and previously dismissed signatures.
public struct RuleSuggestion: Equatable, Sendable {
    public let signature: String
    public let fileExtension: String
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

        public init(fileName: String, destinationPath: String, movedAt: TimeInterval, isReverted: Bool = false, isSensitive: Bool = false) {
            self.fileName = fileName
            self.destinationPath = destinationPath
            self.movedAt = movedAt
            self.isReverted = isReverted
            self.isSensitive = isSensitive
        }
    }

    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    public func suggest(from moves: [MoveRecord], protectedFolders: [String] = [], now: Date = Date()) -> RuleSuggestion? {
        let cutoff = now.timeIntervalSince1970 - 30 * 86_400
        let dismissed: Set<String> = (try? database.queue.read { db in
            Set(try String.fetchAll(db, sql: "SELECT signature FROM suggested_rule_dismissals"))
        }) ?? []

        var counts: [String: (ext: String, folder: String, count: Int)] = [:]
        for move in moves {
            guard !move.isReverted, !move.isSensitive, move.movedAt >= cutoff else { continue }
            let folder = (move.destinationPath as NSString).deletingLastPathComponent
            guard !CleanupSafety.isProtected(path: move.destinationPath, protectedFolders: protectedFolders) else { continue }
            let ext = (move.fileName as NSString).pathExtension.lowercased()
            guard !ext.isEmpty else { continue }
            let sig = "\(ext)|\(folder)"
            guard !dismissed.contains(sig) else { continue }
            let prev = counts[sig]?.count ?? 0
            counts[sig] = (ext: ext, folder: folder, count: prev + 1)
        }

        guard let best = counts.filter({ $0.value.count >= 3 }).max(by: { $0.value.count < $1.value.count }) else {
            return nil
        }
        let folderName = (best.value.folder as NSString).lastPathComponent
        return RuleSuggestion(
            signature: best.key,
            fileExtension: best.value.ext,
            destinationFolder: best.value.folder,
            matchCount: best.value.count,
            reason: "You moved \(best.value.count) .\(best.value.ext.uppercased()) files to \(folderName). Do this for new ones?"
        )
    }

    public func dismiss(signature: String, reason: String = "dont_suggest") {
        let now = Date().timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO suggested_rule_dismissals (signature, reason, dismissed_at) VALUES (?, ?, ?)", arguments: [signature, reason, now])
        }
    }
}
