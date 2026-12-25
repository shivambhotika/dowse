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
    public static let rulesVersion: Int = 3
    public static let allowAISettingKey = "allowAIReadPrivateFiles"
    public static let scrubPendingSettingKey = "filePrivacyScrubPending"
    /// Full-text sign scan limit; files longer than this are marked private rather than silently truncated.
    public static let maxFullTextSignScanChars = 200_000

    public static let privateCategories: Set<String> = [
        "id_proof", "credentials", "bank_doc", "tax_return", "travel"
    ]

    /// Extensions that can contain text/OCR and therefore must stay private if no text has been extracted yet.
    public static let textBearingExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "webp", "bmp", "gif",
        "txt", "md", "markdown", "rtf", "doc", "docx", "pages", "odt", "csv", "tsv",
        "json", "yaml", "yml", "env", "toml", "ini", "conf", "log", "xml", "html", "htm",
        "swift", "py", "js", "jsx", "ts", "tsx", "rs", "go", "kt", "java", "c", "cpp", "h", "sh", "rb", "php", "sql"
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
        foundSecret: Bool,
        uncertainSecret: Bool = false,
        hadRedactedSecret: Bool = false
    ) -> Evaluation {
        if foundSecret || hadRedactedSecret {
            return Evaluation(isPrivate: true, reason: "secret_redacted")
        }
        if uncertainSecret {
            return Evaluation(isPrivate: true, reason: "secret_uncertain")
        }
        let lowerCat = category.lowercased()
        if privateCategories.contains(lowerCat) {
            return Evaluation(isPrivate: true, reason: "category:\(lowerCat)")
        }
        if AnswerCardExtractor.isSensitiveDocument(fileName: fileName, path: path, category: lowerCat) {
            return Evaluation(isPrivate: true, reason: "filename")
        }
        if text.count > maxFullTextSignScanChars {
            return Evaluation(isPrivate: true, reason: "text_too_long_to_scan")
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
                SELECT is_private, rules_version, user_override, had_redacted_secret FROM file_privacy WHERE file_id = ?
                """, arguments: [fileID])
        }
        guard let row else { return true }
        if let overrideInt: Int64 = row["user_override"] {
            return overrideInt != 0
        }
        let hadRedacted = ((row["had_redacted_secret"] as Int64?) ?? 0) != 0
        if hadRedacted { return true }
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
                INSERT INTO file_privacy (file_id, is_private, reason, rules_version, had_redacted_secret, updated_at)
                VALUES (?, 1, 'unchecked', 0, 0, ?)
                ON CONFLICT(file_id) DO UPDATE SET
                    is_private = 1,
                    reason = 'unchecked',
                    rules_version = 0,
                    had_redacted_secret = 0,
                    updated_at = excluded.updated_at
                """, arguments: [fileID, now])
        }
    }

    /// Updates the computed privacy classification for one file while preserving any `user_override`.
    /// Called by `ExtractionPipeline` when reading the real file from disk (which is the only path
    /// allowed to clear `had_redacted_secret`).
    public func updateFile(
        fileID: String,
        fileName: String,
        path: String,
        ext: String,
        category: String,
        text: String,
        foundSecret: Bool,
        uncertainSecret: Bool = false
    ) {
        let eval = FilePrivacy.evaluate(
            fileName: fileName,
            path: path,
            ext: ext,
            category: category,
            text: text,
            foundSecret: foundSecret,
            uncertainSecret: uncertainSecret,
            hadRedactedSecret: foundSecret
        )
        let now = Date().timeIntervalSince1970
        let hadFlag = foundSecret ? 1 : 0
        _ = try? database.write { db in
            try db.execute(sql: """
                INSERT INTO file_privacy (file_id, is_private, reason, rules_version, had_redacted_secret, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(file_id) DO UPDATE SET
                    is_private = excluded.is_private,
                    reason = excluded.reason,
                    rules_version = excluded.rules_version,
                    had_redacted_secret = excluded.had_redacted_secret,
                    updated_at = excluded.updated_at
                """, arguments: [fileID, eval.isPrivate ? 1 : 0, eval.reason, FilePrivacy.rulesVersion, hadFlag, now])
        }
    }

    /// Background check of existing files in batches of ≤ 100 using the shared startup lease.
    /// - B2: checks all chunks of a file together in order; if a secret crosses chunk boundaries,
    ///       deletes the saved chunks and queues re-extraction from disk.
    /// - B3: preserves `had_redacted_secret` so already-cleaned files (`••••`) never lose protection.
    /// - B4: unread/no-text images, PDFs, and documents stay unchecked (private); text-less binaries
    ///       (e.g. installers) are evaluated by name, type, and folder.
    /// - B6: persists `filePrivacyScrubPending` before starting, removes the 25k cap, scans full text
    ///       signs, re-enqueues `embedChunks` after deleting stale vectors, and clears the scrub flag
    ///       only after FTS rebuild + checkpoint + VACUUM all succeed.
    @discardableResult
    public func recheckExistingFilesAsync(owner: String, maxFiles: Int? = nil, batchSize: Int = 100) async -> (checked: Int, redactedChunks: Int) {
        guard database.tryAcquireLease(name: "file_privacy_backfill", owner: owner, ttlSeconds: 120) else {
            return (0, 0)
        }
        defer { database.releaseLease(name: "file_privacy_backfill", owner: owner) }

        let step = max(1, min(batchSize, 100))
        var totalChecked = 0
        var totalRedacted = 0
        var needsScrub = ((try? database.setting(forKey: FilePrivacy.scrubPendingSettingKey)) == "1")
        let jobQueue = JobQueue(database: database)

        struct Pending: Sendable {
            let id: String
            let fileName: String
            let path: String
            let ext: String
            let category: String
            let hadRedactedSecret: Bool
        }

        while !Task.isCancelled {
            if let cap = maxFiles, totalChecked >= cap { break }
            // Renew the lease so a long check is not started a second time by another process.
            guard database.tryAcquireLease(name: "file_privacy_backfill", owner: owner, ttlSeconds: 120) else { break }
            let remaining = maxFiles.map { min(step, $0 - totalChecked) } ?? step
            let rows: [Pending] = (try? await database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                           COALESCE((SELECT category FROM file_entities e WHERE e.file_id = f.id AND e.entity_type = 'doc_type' LIMIT 1), 'other') AS category,
                           COALESCE(fp.had_redacted_secret, 0) AS had_redacted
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
                        category: row["category"],
                        hadRedactedSecret: ((row["had_redacted"] as Int64?) ?? 0) != 0
                    )
                }
            }) ?? []
            guard !rows.isEmpty else { break }

            let now = Date().timeIntervalSince1970
            var redactedInBatch: Set<String> = []
            var filesToReextract: [(String, String)] = []

            do { try database.write { db in
                for item in rows {
                    let chunkRows = try Row.fetchAll(db, sql: """
                        SELECT id, text_content FROM chunks WHERE file_id = ? ORDER BY chunk_index ASC
                        """, arguments: [item.id])

                    let lowerExt = item.ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))

                    // B4: No saved text yet.
                    if chunkRows.isEmpty {
                        if FilePrivacy.textBearingExtensions.contains(lowerExt) {
                            // Keep unread/failed/no-text documents, images, and PDFs private until read.
                            try db.execute(sql: """
                                INSERT INTO file_privacy (file_id, is_private, reason, rules_version, had_redacted_secret, updated_at)
                                VALUES (?, 1, 'no_text_yet', ?, ?, ?)
                                ON CONFLICT(file_id) DO UPDATE SET
                                    is_private = 1,
                                    reason = 'no_text_yet',
                                    rules_version = excluded.rules_version,
                                    had_redacted_secret = MAX(file_privacy.had_redacted_secret, excluded.had_redacted_secret),
                                    updated_at = excluded.updated_at
                                """, arguments: [item.id, FilePrivacy.rulesVersion, item.hadRedactedSecret ? 1 : 0, now])
                            continue
                        }
                        // Truly text-less binary/installer: evaluate by name, type, and folder.
                        let eval = FilePrivacy.evaluate(
                            fileName: item.fileName,
                            path: item.path,
                            ext: item.ext,
                            category: item.category,
                            text: "",
                            foundSecret: false,
                            hadRedactedSecret: item.hadRedactedSecret
                        )
                        try db.execute(sql: """
                            INSERT INTO file_privacy (file_id, is_private, reason, rules_version, had_redacted_secret, updated_at)
                            VALUES (?, ?, ?, ?, ?, ?)
                            ON CONFLICT(file_id) DO UPDATE SET
                                is_private = excluded.is_private,
                                reason = excluded.reason,
                                rules_version = excluded.rules_version,
                                had_redacted_secret = MAX(file_privacy.had_redacted_secret, excluded.had_redacted_secret),
                                updated_at = excluded.updated_at
                            """, arguments: [item.id, eval.isPrivate ? 1 : 0, eval.reason, FilePrivacy.rulesVersion, item.hadRedactedSecret ? 1 : 0, now])
                        continue
                    }

                    // B2: Redact per chunk AND check the joined whole text for cross-chunk secrets.
                    var perChunkTexts: [String] = []
                    perChunkTexts.reserveCapacity(chunkRows.count)
                    var foundSecret = false
                    var sawUncertain = false

                    // Pass 1: redact each chunk individually.
                    for cr in chunkRows {
                        let cid: String = cr["id"]
                        let raw: String = cr["text_content"]
                        let res = SecretRedactor.redact(text: raw, fileExtension: item.ext)
                        if res.classification == .uncertain { sawUncertain = true }
                        if res.foundSecret {
                            if !needsScrub {
                                try? db.execute(sql: """
                                    INSERT INTO settings (key, value, updated_at) VALUES (?, '1', ?)
                                    ON CONFLICT(key) DO UPDATE SET value = '1', updated_at = excluded.updated_at
                                    """, arguments: [FilePrivacy.scrubPendingSettingKey, now])
                                needsScrub = true
                            }
                            foundSecret = true
                            totalRedacted += 1
                            redactedInBatch.insert(item.id)
                            try db.execute(sql: "UPDATE chunks SET text_content = ? WHERE id = ?", arguments: [res.text, cid])
                            try? db.execute(sql: "DELETE FROM vectors WHERE chunk_id = ?", arguments: [cid])
                        }
                        perChunkTexts.append(res.text)
                    }

                    // Pass 2: check the whole joined text for secrets split across chunk borders.
                    let joined = perChunkTexts.joined(separator: "\n")
                    let wholeRes = SecretRedactor.redact(text: joined, fileExtension: item.ext)
                    if wholeRes.classification == .uncertain { sawUncertain = true }
                    if wholeRes.foundSecret {
                        // A secret spanned a chunk boundary! Safely clear all saved chunks and re-read from disk.
                        if !needsScrub {
                            try? db.execute(sql: """
                                INSERT INTO settings (key, value, updated_at) VALUES (?, '1', ?)
                                ON CONFLICT(key) DO UPDATE SET value = '1', updated_at = excluded.updated_at
                                """, arguments: [FilePrivacy.scrubPendingSettingKey, now])
                            needsScrub = true
                        }
                        foundSecret = true
                        totalRedacted += 1
                        redactedInBatch.insert(item.id)
                        try db.execute(sql: "DELETE FROM chunks WHERE file_id = ?", arguments: [item.id])
                        filesToReextract.append((item.id, item.path))
                    }

                    let hadFlag = (foundSecret || item.hadRedactedSecret) ? 1 : 0
                    let eval = FilePrivacy.evaluate(
                        fileName: item.fileName,
                        path: item.path,
                        ext: item.ext,
                        category: item.category,
                        text: wholeRes.text,
                        foundSecret: foundSecret,
                        uncertainSecret: sawUncertain,
                        hadRedactedSecret: item.hadRedactedSecret
                    )
                    try db.execute(sql: """
                        INSERT INTO file_privacy (file_id, is_private, reason, rules_version, had_redacted_secret, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        ON CONFLICT(file_id) DO UPDATE SET
                            is_private = excluded.is_private,
                            reason = excluded.reason,
                            rules_version = excluded.rules_version,
                            had_redacted_secret = MAX(file_privacy.had_redacted_secret, excluded.had_redacted_secret),
                            updated_at = excluded.updated_at
                        """, arguments: [item.id, eval.isPrivate ? 1 : 0, eval.reason, FilePrivacy.rulesVersion, hadFlag, now])
                }
            } } catch {
                // For example a full disk. The same files would come back forever, so stop;
                // they stay private and are checked at the next start.
                break
            }

            if !redactedInBatch.isEmpty {
                let factStore = DatedFactStore(database: database)
                for fid in redactedInBatch {
                    _ = factStore.refreshFile(id: fid)
                    // B6: Rebuild meaning search for cleaned chunks.
                    _ = try? jobQueue.enqueueUnique(type: .embedChunks, payload: ["fileID": fid], priority: 10)
                }
            }
            for (fid, path) in filesToReextract {
                _ = try? jobQueue.enqueueUnique(type: .extractAndChunk, payload: ["fileID": fid, "path": path], priority: 20)
            }

            totalChecked += rows.count
            if rows.count < remaining { break }
            await Task.yield()
        }

        if needsScrub || totalRedacted > 0 {
            if scrubDatabaseFreePages() {
                try? database.setSetting("0", forKey: FilePrivacy.scrubPendingSettingKey)
            }
        }
        return (totalChecked, totalRedacted)
    }

    /// Rebuilds FTS, checkpoints WAL, and vacuums so redacted secret bytes cannot remain
    /// in SQLite freelist pages, FTS inverted index segments, or the `-wal` file.
    /// Returns `true` only when every step succeeded.
    @discardableResult
    public func scrubDatabaseFreePages() -> Bool {
        var ftsOK = false
        try? database.write { db in
            try db.execute(sql: "INSERT INTO chunks_fts(chunks_fts) VALUES ('rebuild');")
            try db.execute(sql: "PRAGMA secure_delete = ON;")
            ftsOK = true
        }
        var vacOK = false
        database.queue.writeWithoutTransaction { db in
            do {
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
                try db.execute(sql: "VACUUM;")
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
                vacOK = true
            } catch {
                vacOK = false
            }
        }
        return ftsOK && vacOK
    }
}
