import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Safe Upgrade & Update Config")
struct SafeUpgradeTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Creates a temporary old-format Dowse database stopped at `stopAfter` (e.g. `schema-v11-dated-fact-snoozes`)
    /// with fictional folders, rules, history, reminders, snoozes, and paired-phone settings.
    private func seedOldDatabase(at path: String, stopAfter: String = "schema-v11-dated-fact-snoozes") throws {
        // Ensure sqlite-vec extension is loaded in this process before applying schema-v1.
        _ = try BrainDatabase.inMemory()
        var cfg = Configuration()
        cfg.journalMode = .wal
        cfg.foreignKeysEnabled = true
        let q = try DatabaseQueue(path: path, configuration: cfg)

        // Apply migrations up through `stopAfter` only.
        try BrainDatabase.makeMigrator().migrate(q, upTo: stopAfter)

        let now = Date().timeIntervalSince1970
        try q.write { db in
            // Volume + fictional file
            try db.execute(sql: "INSERT INTO volumes (volume_uuid, label, is_mounted, last_seen_at) VALUES ('vol-1', 'Macintosh HD', 1, ?)", arguments: [now])
            try db.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('file-1', 1001, 'vol-1', '/tmp/fake/Lease 2027.pdf', 'Lease 2027.pdf', 'pdf', 2048, ?, ?, 0)
                """, arguments: [now, now])

            // Watched folder
            try db.execute(sql: """
                INSERT INTO granted_folders (id, url_path, bookmark_data, created_at, is_active)
                VALUES ('folder-1', '/tmp/fake/Documents', X'010203', ?, 1)
                """, arguments: [now])

            // Custom collection / folder
            try db.execute(sql: "INSERT INTO collections (id, name, sort_order, created_at) VALUES ('col-1', 'Goa trip', 0, ?)", arguments: [now])
            try db.execute(sql: "INSERT INTO collection_items (collection_id, file_id, added_at) VALUES ('col-1', 'file-1', ?)", arguments: [now])

            // Rules (both table and savedRulesJSON setting)
            try db.execute(sql: """
                INSERT INTO rules (id, raw_prompt, compiled_rule_json, source_folder_id, target_folder_path, is_auto_apply, created_at)
                VALUES ('rule-1', 'Move receipts to Finance', '{"name":"Receipts"}', 'folder-1', '/tmp/fake/Finance', 0, ?)
                """, arguments: [now])
            try db.execute(sql: """
                INSERT INTO settings (key, value, updated_at)
                VALUES ('savedRulesJSON', '[{"name":"Move receipts"}]', ?)
                """, arguments: [now])

            // History / ledger batch + entry
            try db.execute(sql: """
                INSERT INTO ledger_batches (id, intent_description, initiated_by, applied_at, is_reverted, undo_status)
                VALUES ('batch-1', 'Renamed 2 files', 'user', ?, 0, 'none')
                """, arguments: [now])
            try db.execute(sql: """
                INSERT INTO ledger_entries (id, batch_id, operation_type, source_path, destination_path, file_id, volume_uuid, inode_before, created_at, seq, undo_state)
                VALUES ('entry-1', 'batch-1', 'rename', '/tmp/fake/old.pdf', '/tmp/fake/Lease 2027.pdf', 'file-1', 'vol-1', 1001, ?, 0, 'pending')
                """, arguments: [now])

            // Reminders (dated fact + snooze)
            try db.execute(sql: """
                INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                VALUES ('fact-1', 'file-1', 'renewal', '2027-01-31', 4, 'Lease renewal notice due 31 January 2027.', ?, ?)
                """, arguments: [now, now])
            try db.execute(sql: """
                INSERT INTO dated_fact_dismissals (file_id, fact_kind, fact_date, reason, created_at, snooze_until)
                VALUES ('file-1', 'renewal', '2027-01-31', 'snoozed', ?, ?)
                """, arguments: [now, now + 86_400])

            // Paired phone setting metadata (sessions.json lives alongside DB)
            try db.execute(sql: """
                INSERT INTO settings (key, value, updated_at)
                VALUES ('pairedPhoneName', 'Test iPhone', ?)
                """, arguments: [now])
        }
    }

    @Test("Old schema-v11 database upgrades cleanly preserving folders, rules, history, reminders, and phone info")
    func fullUpgradeFromV11PreservesAllData() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("dowse.sqlite").path
        let sessionsPath = dir.appendingPathComponent("sessions.json").path
        let fakeSessions = #"[{"id":"phone-1","name":"Test iPhone","tokenHash":"abc"}]"#
        try Data(fakeSessions.utf8).write(to: URL(fileURLWithPath: sessionsPath))

        try seedOldDatabase(at: dbPath, stopAfter: "schema-v11-dated-fact-snoozes")

        // Upgrade by opening with BrainDatabase.
        let upgraded = try BrainDatabase(path: dbPath)

        // The safety copy holds uncleaned text, so it must be gone after a good upgrade.
        #expect(!FileManager.default.fileExists(atPath: dbPath + ".pre-upgrade-backup"))

        // Verify all data survived.
        let counts = try upgraded.queue.read { db in
            (
                folders: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM granted_folders WHERE id = 'folder-1'") ?? 0,
                collections: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM collections WHERE id = 'col-1' AND name = 'Goa trip'") ?? 0,
                collectionItems: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM collection_items WHERE collection_id = 'col-1' AND file_id = 'file-1'") ?? 0,
                rules: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM rules WHERE id = 'rule-1'") ?? 0,
                batches: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ledger_batches WHERE id = 'batch-1'") ?? 0,
                entries: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ledger_entries WHERE id = 'entry-1'") ?? 0,
                facts: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dated_facts WHERE id = 'fact-1'") ?? 0,
                snoozes: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dated_fact_dismissals WHERE file_id = 'file-1'") ?? 0,
                phone: try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'pairedPhoneName'"),
                latest: try String.fetchOne(db, sql: "SELECT identifier FROM grdb_migrations WHERE identifier = ?", arguments: [BrainDatabase.latestSchemaID])
            )
        }
        #expect(counts.folders == 1)
        #expect(counts.collections == 1)
        #expect(counts.collectionItems == 1)
        #expect(counts.rules == 1)
        #expect(counts.batches == 1)
        #expect(counts.entries == 1)
        #expect(counts.facts == 1)
        #expect(counts.snoozes == 1)
        #expect(counts.phone == "Test iPhone")
        #expect(counts.latest == BrainDatabase.latestSchemaID)

        // Paired phone sessions.json untouched.
        let sessionsAfter = try String(contentsOfFile: sessionsPath, encoding: .utf8)
        #expect(sessionsAfter == fakeSessions)
    }

    @Test("Interrupted upgrade at schema-v13 resumes safely to latest without data loss")
    func interruptedUpgradeResumesSafely() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("dowse.sqlite").path

        // Simulate stopping midway after schema-v13.
        try seedOldDatabase(at: dbPath, stopAfter: "schema-v13-folder-appearance")

        let resumed = try BrainDatabase(path: dbPath)
        let (hasBatch, hasLatest) = try resumed.queue.read { db in
            let b = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ledger_batches WHERE id = 'batch-1'") ?? 0
            let l = try String.fetchOne(db, sql: "SELECT identifier FROM grdb_migrations WHERE identifier = ?", arguments: [BrainDatabase.latestSchemaID]) != nil
            return (b == 1, l)
        }
        #expect(hasBatch)
        #expect(hasLatest)
    }

    @Test("Failed upgrade leaves old data untouched and throws a plain-words error")
    func failedUpgradeLeavesOldDataUntouched() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("dowse.sqlite").path

        try seedOldDatabase(at: dbPath, stopAfter: "schema-v11-dated-fact-snoozes")

        // Force schema-v12 to fail by pre-creating a conflicting column `entity_rules_version`.
        let raw = try DatabaseQueue(path: dbPath)
        try raw.write { db in
            try db.execute(sql: "ALTER TABLE files ADD COLUMN entity_rules_version INTEGER NOT NULL DEFAULT 0;")
        }

        var caughtError: BrainDatabaseError?
        do {
            _ = try BrainDatabase(path: dbPath)
        } catch let err as BrainDatabaseError {
            caughtError = err
        }

        guard case .upgradeFailed(let backupPath, let message) = caughtError else {
            Issue.record("Expected BrainDatabaseError.upgradeFailed, got \(String(describing: caughtError))")
            return
        }
        #expect(backupPath != nil)
        #expect(FileManager.default.fileExists(atPath: backupPath!))
        #expect(message.contains("left untouched"))

        // Verify original rows are still intact.
        let folderCount = try raw.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM granted_folders WHERE id = 'folder-1'") ?? 0
        }
        #expect(folderCount == 1)
    }

    @Test("Without a safety copy the upgrade does not start")
    func noCopyNoUpgrade() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("dowse.sqlite").path
        try seedOldDatabase(at: dbPath)
        // A folder that is not empty in the copy's place makes the copy fail.
        let blocker = dir.appendingPathComponent("elsewhere/missing.sqlite").path
        try FileManager.default.createSymbolicLink(atPath: dbPath + ".pre-upgrade-backup", withDestinationPath: blocker)
        #expect(throws: BrainDatabaseError.self) { _ = try BrainDatabase(path: dbPath) }
        let raw = try DatabaseQueue(path: dbPath)
        let applied = try raw.read { try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(!applied.contains(BrainDatabase.latestSchemaID))
        #expect(!applied.contains("schema-v12-entity-rules-version"))
        // Next time there is room, it works.
        _ = try BrainDatabase(path: dbPath)
    }

    @Test("Four programs opening an old database together upgrade it once")
    func simultaneousOpen() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("dowse.sqlite").path
        try seedOldDatabase(at: dbPath)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { _ = try BrainDatabase(path: dbPath) } }
            try await group.waitForAll()
        }
        #expect(!FileManager.default.fileExists(atPath: dbPath + ".pre-upgrade-backup"))
    }

    @Test("DowseUpdateConfig hides Check for Updates until a valid http/https address is set")
    func updateConfigValidation() {
        #expect(DowseUpdateConfig.downloadURL(from: "") == nil)
        #expect(DowseUpdateConfig.downloadURL(from: "   \n ") == nil)
        #expect(DowseUpdateConfig.downloadURL(from: "javascript:alert(1)") == nil)
        #expect(DowseUpdateConfig.downloadURL(from: "file:///etc/passwd") == nil)
        #expect(DowseUpdateConfig.downloadURL(from: "https://example.com/dowse/download")?.absoluteString == "https://example.com/dowse/download")
        #expect(DowseUpdateConfig.downloadURL()?.scheme == "https")
    }
}
