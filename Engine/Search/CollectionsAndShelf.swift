import Foundation
import GRDB

/// Virtual collections keyed by Dowse `file_id`, so membership survives renames, moves, and restarts.
/// Deleting a collection never moves or deletes any file on disk.
public struct FileCollection: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let sortOrder: Int
    public let fileCount: Int
    public let color: String
    public let icon: String

    public init(id: String, name: String, sortOrder: Int, fileCount: Int, color: String = "blue", icon: String = "folder") {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.fileCount = fileCount
        self.color = color
        self.icon = icon
    }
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
    public func create(name: String, color: String = "teal", icon: String = "folder") -> FileCollection? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let id = UUID().uuidString
        let now = Date().timeIntervalSince1970
        let order: Int = (try? database.write { db in
            let next = ((try Int.fetchOne(db, sql: "SELECT MAX(sort_order) FROM collections")) ?? -1) + 1
            try db.execute(
                sql: "INSERT INTO collections (id, name, sort_order, created_at, color, icon) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [id, trimmed, next, now, color, icon]
            )
            return next
        }) ?? 0
        return FileCollection(id: id, name: trimmed, sortOrder: order, fileCount: 0, color: color, icon: icon)
    }

    public func updateAppearance(id: String, color: String? = nil, icon: String? = nil) {
        _ = try? database.write { db in
            if let color {
                try db.execute(sql: "UPDATE collections SET color = ? WHERE id = ?", arguments: [color, id])
            }
            if let icon {
                try db.execute(sql: "UPDATE collections SET icon = ? WHERE id = ?", arguments: [icon, id])
            }
        }
    }

    public func restore(id: String, name: String, sortOrder: Int, color: String, icon: String, fileIDs: [String]) {
        let now = Date().timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO collections (id, name, sort_order, created_at, color, icon) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [id, name, sortOrder, now, color, icon]
            )
            for fid in fileIDs {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO collection_items (collection_id, file_id, added_at) VALUES (?, ?, ?)",
                    arguments: [id, fid, now]
                )
            }
        }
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
                SELECT c.id, c.name, c.sort_order, c.color, c.icon, COUNT(ci.file_id) AS cnt
                FROM collections c
                LEFT JOIN collection_items ci ON ci.collection_id = c.id
                GROUP BY c.id
                ORDER BY c.sort_order ASC, c.created_at ASC
                """).map { row in
                FileCollection(
                    id: row["id"],
                    name: row["name"],
                    sortOrder: row["sort_order"],
                    fileCount: row["cnt"],
                    color: (row["color"] as String?) ?? "blue",
                    icon: (row["icon"] as String?) ?? "folder"
                )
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
    public let docCategory: String?
    public let sourceFolder: String?
    public let destinationFolder: String
    public let matchCount: Int
    public let reason: String

    public init(
        signature: String,
        fileExtension: String,
        sharedKeyword: String?,
        docCategory: String? = nil,
        sourceFolder: String?,
        destinationFolder: String,
        matchCount: Int,
        reason: String
    ) {
        self.signature = signature
        self.fileExtension = fileExtension
        self.sharedKeyword = sharedKeyword
        self.docCategory = docCategory
        self.sourceFolder = sourceFolder
        self.destinationFolder = destinationFolder
        self.matchCount = matchCount
        self.reason = reason
    }
}

public struct RuleSuggestionEngine: Sendable {
    public struct MoveRecord: Sendable {
        public let fileName: String
        public let sourcePath: String?
        public let destinationPath: String
        public let movedAt: TimeInterval
        public let isReverted: Bool
        public let isSensitive: Bool
        public let docCategory: String?

        public init(
            fileName: String,
            sourcePath: String? = nil,
            destinationPath: String,
            movedAt: TimeInterval,
            isReverted: Bool = false,
            isSensitive: Bool = false,
            docCategory: String? = nil
        ) {
            self.fileName = fileName
            self.sourcePath = sourcePath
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
    /// Joins `files` by `file_id`, `destination_path`, OR `source_path` because `ActionLedger`
    /// may leave `file_id` nil on move entries or the index may not have caught up yet.
    public func buildMoveRecords(sinceDays: Int = 30, now: Date = Date()) -> [MoveRecord] {
        let cutoff = now.timeIntervalSince1970 - TimeInterval(sinceDays) * 86_400
        return (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.source_path, e.destination_path, e.created_at, b.is_reverted,
                       COALESCE(f_id.file_name, f_dst.file_name, f_src.file_name) AS file_name,
                       (SELECT category FROM file_entities fe
                        WHERE fe.file_id = COALESCE(e.file_id, f_dst.id, f_src.id)
                          AND fe.entity_type = 'doc_type' LIMIT 1) AS doc_cat
                FROM ledger_entries e
                JOIN ledger_batches b ON b.id = e.batch_id
                LEFT JOIN files f_id ON f_id.id = e.file_id
                LEFT JOIN files f_dst ON e.file_id IS NULL AND f_dst.current_path = e.destination_path AND f_dst.is_deleted = 0
                LEFT JOIN files f_src ON e.file_id IS NULL AND f_dst.id IS NULL AND f_src.current_path = e.source_path AND f_src.is_deleted = 0
                WHERE e.operation_type = 'move'
                  AND e.destination_path IS NOT NULL
                  AND e.created_at >= ?
                ORDER BY e.created_at DESC
                LIMIT 250
                """, arguments: [cutoff]).compactMap { row in
                guard let destPath = row["destination_path"] as String? else { return nil }
                let srcPath = row["source_path"] as String?
                let fileName = (row["file_name"] as String?) ?? (destPath as NSString).lastPathComponent
                let docCat = row["doc_cat"] as String?
                let isReverted = ((row["is_reverted"] as Int64?) ?? 0) != 0
                let sensitive = (docCat.map { Self.sensitiveCategories.contains($0) } ?? false)
                    || AnswerCardExtractor.isSensitiveDocument(fileName: fileName, path: destPath, category: docCat)
                return MoveRecord(
                    fileName: fileName,
                    sourcePath: srcPath,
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

    private static let notNowUntilKey = "suggestedRuleNotNowUntil"

    public func suggest(from moves: [MoveRecord], protectedFolders: [String] = [], now: Date = Date()) -> RuleSuggestion? {
        let nowTs = now.timeIntervalSince1970
        // Global daily snooze: pressing "Not Now" hides ALL new rule suggestions for 24h (survives restart).
        if let rawUntil = try? database.setting(forKey: Self.notNowUntilKey),
           let until = Double(rawUntil), until > nowTs {
            return nil
        }
        let cutoff = nowTs - 30 * 86_400
        let dismissed: Set<String> = (try? database.queue.read { db in
            Set(try String.fetchAll(db, sql: """
                SELECT signature FROM suggested_rule_dismissals
                WHERE reason = 'dont_suggest' OR (reason = 'not_now' AND dismissed_at > ?)
                """, arguments: [nowTs - 86_400]))
        }) ?? []

        struct GroupAgg {
            let ext: String
            let docCategory: String?
            let labelNoun: String?
            let folder: String
            var fileNames: [String]
            var sourceFolderCounts: [String: Int]
        }

        var groups: [String: GroupAgg] = [:]
        for move in moves {
            guard !move.isReverted, !move.isSensitive, move.movedAt >= cutoff else { continue }
            let folder = (move.destinationPath as NSString).deletingLastPathComponent
            guard !CleanupSafety.isProtected(path: move.destinationPath, protectedFolders: protectedFolders) else { continue }
            let ext = (move.fileName as NSString).pathExtension.lowercased()
            guard !ext.isEmpty else { continue }
            let groupKey: String
            let groupCat: String?
            let labelNoun: String?
            if let cat = move.docCategory, !cat.isEmpty {
                groupKey = "cat:\(cat)"
                groupCat = cat
                labelNoun = Self.friendlyCategoryNoun(cat)
            } else if let kw = Self.meaningfulKeyword(from: move.fileName) {
                groupKey = "kw:\(kw)"
                groupCat = nil
                labelNoun = "\(kw)s"
            } else {
                continue
            }
            let sig = "\(ext)|\(groupKey)|\(folder)"
            guard !dismissed.contains(sig) else { continue }
            var agg = groups[sig] ?? GroupAgg(ext: ext, docCategory: groupCat, labelNoun: labelNoun, folder: folder, fileNames: [], sourceFolderCounts: [:])
            agg.fileNames.append(move.fileName)
            if let src = move.sourcePath {
                let srcFolder = (src as NSString).deletingLastPathComponent
                if !srcFolder.isEmpty {
                    agg.sourceFolderCounts[srcFolder, default: 0] += 1
                }
            }
            groups[sig] = agg
        }

        // Deterministic tie-breaker: higher count wins; equal counts break by ascending signature.
        let qualifying = groups.filter { $0.value.fileNames.count >= 3 }
        guard let best = qualifying.max(by: { a, b in
            if a.value.fileNames.count != b.value.fileNames.count {
                return a.value.fileNames.count < b.value.fileNames.count
            }
            return a.key > b.key
        }) else {
            return nil
        }
        let folderName = (best.value.folder as NSString).lastPathComponent
        let noun = best.value.labelNoun ?? ".\(best.value.ext.uppercased()) files"
        // Use a real filename keyword shared by ALL files in the group (never an internal category string like "invoice receipt").
        let keywordSets = best.value.fileNames.map { name -> Set<String> in
            let stem = (name as NSString).deletingPathExtension.lowercased()
            return Set(stem.split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 && !Self.stopWords.contains($0) })
        }
        let sharedKeyword = keywordSets.dropFirst().reduce(keywordSets.first ?? Set<String>()) { $0.intersection($1) }.sorted().first
        let topSourceFolder = best.value.sourceFolderCounts.max(by: {
            $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key
        })?.key
        // Never suggest an unconstrained rule without either a shared keyword OR a doc category.
        guard sharedKeyword != nil || best.value.docCategory != nil else { return nil }
        return RuleSuggestion(
            signature: best.key,
            fileExtension: best.value.ext,
            sharedKeyword: sharedKeyword,
            docCategory: best.value.docCategory,
            sourceFolder: topSourceFolder,
            destinationFolder: best.value.folder,
            matchCount: best.value.fileNames.count,
            reason: "You moved \(best.value.fileNames.count) \(noun) to \(folderName). Do this for new ones?"
        )
    }

    private static func friendlyCategoryNoun(_ category: String) -> String {
        switch category {
        case "invoice_receipt": return "invoices"
        case "tax_return": return "tax returns"
        case "bank_doc": return "bank statements"
        case "resume": return "resumes"
        case "contract": return "contracts"
        case "travel": return "travel docs"
        default: return category.replacingOccurrences(of: "_", with: " ") + "s"
        }
    }

    public func dismiss(signature: String, reason: String = "dont_suggest", now: Date = Date()) {
        let nowTs = now.timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO suggested_rule_dismissals (signature, reason, dismissed_at) VALUES (?, ?, ?)", arguments: [signature, reason, nowTs])
        }
        // Both "Not Now" and "Don't Suggest Again" enforce at least a 24h wait before showing another suggestion.
        if reason == "not_now" || reason == "dont_suggest" {
            try? database.setSetting(String(nowTs + 86_400), forKey: Self.notNowUntilKey)
        }
    }

    public func clearDismissals() {
        _ = try? database.write { db in
            try db.execute(sql: "DELETE FROM suggested_rule_dismissals")
            try db.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [Self.notNowUntilKey])
        }
    }
}

/// Persists the onboarding folder selection across app restarts (path, ticked, skipped, custom folders).
public struct OnboardingFolderSnapshot: Codable, Equatable, Sendable {
    public let name: String
    public let path: String
    public var isIncluded: Bool
    public var isSkipped: Bool

    public init(name: String, path: String, isIncluded: Bool, isSkipped: Bool) {
        self.name = name
        self.path = path
        self.isIncluded = isIncluded
        self.isSkipped = isSkipped
    }
}

public enum OnboardingStateStore {
    public static let foldersKey = "firstRunFoldersJSON"
    public static let stepKey = "firstRunStep"

    public static func save(step: Int, folders: [OnboardingFolderSnapshot], database: BrainDatabase) {
        try? database.setSetting(String(step), forKey: stepKey)
        if let data = try? JSONEncoder().encode(folders) {
            try? database.setSetting(String(decoding: data, as: UTF8.self), forKey: foldersKey)
        }
    }

    public static func loadFolders(database: BrainDatabase) -> [OnboardingFolderSnapshot]? {
        guard let raw = try? database.setting(forKey: foldersKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([OnboardingFolderSnapshot].self, from: data),
              !decoded.isEmpty else { return nil }
        return decoded
    }

    public static func clear(database: BrainDatabase) {
        _ = try? database.write { db in
            try db.execute(sql: "DELETE FROM settings WHERE key IN (?, ?)", arguments: [foldersKey, stepKey])
        }
    }
}

/// Parses dropped string payloads for the File Shelf: handles both multi-row JSON (`dowse-paths:...`)
/// and plain file URL / path strings from Finder or the Library grid (Bug 19).
public enum ShelfDropParser {
    public static func parsePaths(fromString raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("dowse-paths:") {
            let json = String(trimmed.dropFirst("dowse-paths:".count))
            guard let data = json.data(using: .utf8),
                  let paths = try? JSONDecoder().decode([String].self, from: data) else { return [] }
            return paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        }
        if let url = URL(string: trimmed), url.isFileURL {
            return [url.standardizedFileURL.path]
        }
        if trimmed.hasPrefix("/") {
            return [URL(fileURLWithPath: trimmed).standardizedFileURL.path]
        }
        return []
    }
}
