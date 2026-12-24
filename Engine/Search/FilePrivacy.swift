import Foundation
import GRDB

/// Classifies and stores per-file AI privacy state in `file_privacy`.
/// Private files remain fully usable for the person on Mac and phones (search, dates,
/// Important papers, Vault), but are hidden from connected AI tools unless the person
/// explicitly enables Settings > Agents > "Let AI tools read private files".
///
/// Unchecked files (missing row or older `rules_version`) count as private for AI tools.
/// A person's explicit `user_override` always wins in both directions and survives moves/renames.
public enum FilePrivacy {
    public static let rulesVersion: Int = 1
    public static let allowAISettingKey = "allowAIReadPrivateFiles"

    public static let privateCategories: Set<String> = [
        "id_proof", "credentials", "bank_doc", "tax_return", "travel"
    ]

    public struct Evaluation: Equatable, Sendable {
        public let isPrivate: Bool
        public let reason: String
    }

    /// Checks EVERY file type (including screenshots and markdown/text notes) for at least
    /// two strong signs of a private document without changing `DocumentClassifier` outputs.
    public static func classifyTextSigns(text: String) -> String? {
        let lower = text.lowercased()
        guard lower.count >= 12 else { return nil }

        let groups: [(reason: String, signs: [String])] = [
            ("text:id_proof", ["passport", "date of birth", "nationality", "aadhaar", "aadhar", "uidai", "permanent account number", "pan card", "driving licence", "driver license", "date of issue", "date of expiry"]),
            ("text:bank_doc", ["account number", "account no", "ifsc", "routing number", "iban", "swift code", "bank statement", "opening balance", "closing balance", "branch code", "cancelled cheque"]),
            ("text:tax_return", ["income tax", "assessment year", "taxable income", "gstin", "gstr-3b", "gstr3b", "form 16", "w-2", "1099", "acknowledgement number", "tax deducted"]),
            ("text:credentials", ["recovery code", "recovery codes", "backup code", "backup codes", "emergency kit", "1password", "secret key", "seed phrase", "master password", "two-factor"]),
            ("text:travel", ["boarding pass", "pnr", "flight number", "departure", "arrival", "e-ticket", "visa number", "immigration"])
        ]

        for group in groups {
            var hits = 0
            for sign in group.signs {
                if lower.contains(sign) {
                    hits += 1
                    if hits >= 2 { return group.reason }
                }
            }
        }
        return nil
    }

    public static func evaluate(
        fileName: String,
        path: String,
        ext: String,
        category: String,
        text: String,
        foundSecret: Bool
    ) -> Evaluation {
        if foundSecret {
            return Evaluation(isPrivate: true, reason: "secret_redacted")
        }
        let lowerCat = category.lowercased()
        if privateCategories.contains(lowerCat) {
            return Evaluation(isPrivate: true, reason: "category:\(lowerCat)")
        }
        if AnswerCardExtractor.isSensitiveDocument(fileName: fileName, path: path, category: lowerCat) {
            return Evaluation(isPrivate: true, reason: "filename")
        }
        if let textSign = classifyTextSigns(text: text) {
            return Evaluation(isPrivate: true, reason: textSign)
        }
        return Evaluation(isPrivate: false, reason: "ordinary")
    }

    /// Reusable SQL predicate returning TRUE when a file is visible to AI tools.
    /// Expects `files` table aliased as `fileAlias` (e.g., `"f"` or `"files"`).
    public static func sqlVisibleToAIClause(fileAlias: String = "f") -> (sql: String, args: StatementArguments) {
        let sql = """
            EXISTS (
                SELECT 1 FROM file_privacy fp
                WHERE fp.file_id = \(fileAlias).id
                  AND (
                    fp.user_override = 0
                    OR (fp.user_override IS NULL AND fp.is_private = 0 AND fp.rules_version >= ?)
                  )
            )
            """
        return (sql, StatementArguments([rulesVersion]))
    }
}

public struct FilePrivacyStore: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Reads the setting on every call. Missing or unreadable setting always returns `false`.
    public func allowsAIReadPrivateFiles() -> Bool {
        guard let value = try? database.setting(forKey: FilePrivacy.allowAISettingKey) else {
            return false
        }
        return value == "1" || value.lowercased() == "true"
    }

    public func setAllowsAIReadPrivateFiles(_ allowed: Bool) {
        try? database.setSetting(allowed ? "1" : "0", forKey: FilePrivacy.allowAISettingKey)
    }

    /// Returns `true` when the file must be hidden from AI tools.
    /// Missing/unchecked/stale rows return `true` unless the user explicitly overrode to `false`.
    public func isPrivateForAI(fileID: String) -> Bool {
        let row: Row? = try? database.queue.read { db in
            try Row.fetchOne(db, sql: """
                SELECT is_private, rules_version, user_override FROM file_privacy WHERE file_id = ?
                """, arguments: [fileID])
        }
        guard let row else { return true }
        if let overrideInt: Int64 = row["user_override"] {
            return overrideInt != 0
        }
        let isPrivate = ((row["is_private"] as Int64?) ?? 1) != 0
        let version = Int((row["rules_version"] as Int64?) ?? 0)
        if version < FilePrivacy.rulesVersion { return true }
        return isPrivate
    }

    public func userOverride(fileID: String) -> Bool? {
        guard let val: Int64 = try? database.queue.read({ db in
            try Int64.fetchOne(db, sql: "SELECT user_override FROM file_privacy WHERE file_id = ?", arguments: [fileID])
        }) else {
            return nil
        }
        return val != 0
    }

    /// Explicit user choice: always wins in both directions and stays with `file_id` across moves/renames.
    public func setUserOverride(fileID: String, isPrivate: Bool) {
        let now = Date().timeIntervalSince1970
        let intVal = isPrivate ? 1 : 0
        _ = try? database.write { db in
            try db.execute(sql: """
                INSERT INTO file_privacy (file_id, is_private, reason, rules_version, user_override, updated_at)
                VALUES (?, ?, 'user_override', ?, ?, ?)
                ON CONFLICT(file_id) DO UPDATE SET
                    user_override = excluded.user_override,
                    updated_at = excluded.updated_at
                """, arguments: [fileID, intVal, FilePrivacy.rulesVersion, intVal, now])
        }
    }

    public func clearUserOverride(fileID: String) {
        let now = Date().timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(sql: """
                UPDATE file_privacy SET user_override = NULL, updated_at = ? WHERE file_id = ?
                """, arguments: [now, fileID])
        }
    }

    /// Marks a changed file unchecked so AI tools cannot read it until re-evaluated.
    public func markUnchecked(fileID: String) {
        let now = Date().timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(sql: """
                INSERT INTO file_privacy (file_id, is_private, reason, rules_version, updated_at)
                VALUES (?, 1, 'unchecked', 0, ?)
                ON CONFLICT(file_id) DO UPDATE SET
                    is_private = 1,
                    reason = 'unchecked',
                    rules_version = 0,
                    updated_at = excluded.updated_at
                """, arguments: [fileID, now])
        }
    }

    /// Updates the computed privacy classification for one file while preserving any `user_override`.
    public func updateFile(
        fileID: String,
        fileName: String,
        path: String,
        ext: String,
        category: String,
        text: String,
        foundSecret: Bool
    ) {
        let eval = FilePrivacy.evaluate(
            fileName: fileName,
            path: path,
            ext: ext,
            category: category,
            text: text,
            foundSecret: foundSecret
        )
        let now = Date().timeIntervalSince1970
        _ = try? database.write { db in
            try db.execute(sql: """
                INSERT INTO file_privacy (file_id, is_private, reason, rules_version, updated_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(file_id) DO UPDATE SET
                    is_private = excluded.is_private,
                    reason = excluded.reason,
                    rules_version = excluded.rules_version,
                    updated_at = excluded.updated_at
                """, arguments: [fileID, eval.isPrivate ? 1 : 0, eval.reason, FilePrivacy.rulesVersion, now])
        }
    }

    /// Background check of existing files in batches of ≤ 100 using the shared startup lease.
    /// Also redacts any previously saved secrets from `chunks` and rebuilds `chunks_fts` + checkpoints
    /// and vacuums if secrets were removed so raw DB / `-wal` bytes never retain old secret values.
    @discardableResult
    public func recheckExistingFilesAsync(owner: String, maxFiles: Int = 25_000, batchSize: Int = 100) async -> (checked: Int, redactedChunks: Int) {
        guard database.tryAcquireLease(name: "file_privacy_backfill", owner: owner, ttlSeconds: 120) else {
            return (0, 0)
        }
        defer { database.releaseLease(name: "file_privacy_backfill", owner: owner) }

        let step = max(1, min(batchSize, 100))
        var totalChecked = 0
        var totalRedacted = 0

        struct Pending: Sendable {
            let id: String
            let fileName: String
            let path: String
            let ext: String
            let category: String
        }

        while totalChecked < maxFiles && !Task.isCancelled {
            let remaining = min(step, maxFiles - totalChecked)
            let rows: [Pending] = (try? await database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                           COALESCE((SELECT category FROM file_entities e WHERE e.file_id = f.id AND e.entity_type = 'doc_type' LIMIT 1), 'other') AS category
                    FROM files f
                    LEFT JOIN file_privacy fp ON fp.file_id = f.id
                    WHERE f.is_deleted = 0
                      AND (fp.file_id IS NULL OR fp.rules_version < ?)
                    ORDER BY f.modified_at DESC
                    LIMIT ?
                    """, arguments: [FilePrivacy.rulesVersion, remaining]).map { row in
                    Pending(
                        id: row["id"],
                        fileName: row["file_name"],
                        path: row["current_path"],
                        ext: row["ext"],
                        category: row["category"]
                    )
                }
            }) ?? []
            guard !rows.isEmpty else { break }

            let now = Date().timeIntervalSince1970
            var redactedInBatch: Set<String> = []
            try? database.write { db in
                for item in rows {
                    let chunkRows = try Row.fetchAll(db, sql: """
                        SELECT id, text_content FROM chunks WHERE file_id = ? ORDER BY chunk_index ASC
                        """, arguments: [item.id])
                    var combinedText = ""
                    var foundSecret = false
                    for cr in chunkRows {
                        let cid: String = cr["id"]
                        let raw: String = cr["text_content"]
                        let res = SecretRedactor.redact(text: raw, fileExtension: item.ext)
                        if res.foundSecret {
                            foundSecret = true
                            totalRedacted += 1
                            redactedInBatch.insert(item.id)
                            try db.execute(sql: "UPDATE chunks SET text_content = ? WHERE id = ?", arguments: [res.text, cid])
                            // Remove stale embeddings so vector search cannot retain unredacted signal.
                            try? db.execute(sql: "DELETE FROM vectors WHERE chunk_id = ?", arguments: [cid])
                        }
                        if combinedText.count < 4000 {
                            combinedText += res.text + "\n"
                        }
                    }

                    let eval = FilePrivacy.evaluate(
                        fileName: item.fileName,
                        path: item.path,
                        ext: item.ext,
                        category: item.category,
                        text: combinedText,
                        foundSecret: foundSecret
                    )
                    try db.execute(sql: """
                        INSERT INTO file_privacy (file_id, is_private, reason, rules_version, updated_at)
                        VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(file_id) DO UPDATE SET
                            is_private = excluded.is_private,
                            reason = excluded.reason,
                            rules_version = excluded.rules_version,
                            updated_at = excluded.updated_at
                        """, arguments: [item.id, eval.isPrivate ? 1 : 0, eval.reason, FilePrivacy.rulesVersion, now])
                }
            }

            if !redactedInBatch.isEmpty {
                let factStore = DatedFactStore(database: database)
                for fid in redactedInBatch {
                    _ = factStore.refreshFile(id: fid)
                }
            }

            totalChecked += rows.count
            if rows.count < remaining { break }
            await Task.yield()
        }

        if totalRedacted > 0 {
            scrubDatabaseFreePages()
        }
        return (totalChecked, totalRedacted)
    }

    /// Rebuilds FTS, checkpoints WAL, and vacuums so redacted secret bytes cannot remain
    /// in SQLite freelist pages, FTS inverted index segments, or the `-wal` file.
    public func scrubDatabaseFreePages() {
        try? database.write { db in
            try? db.execute(sql: "INSERT INTO chunks_fts(chunks_fts) VALUES ('rebuild');")
            try? db.execute(sql: "PRAGMA secure_delete = ON;")
        }
        database.queue.writeWithoutTransaction { db in
            try? db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
            try? db.execute(sql: "VACUUM;")
            try? db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }
}
