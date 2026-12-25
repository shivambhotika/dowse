import Foundation
import GRDB
import SQLiteExtensions

private let sqliteExtensionsInitializationResult = initialize_sqlite3_extensions()

public enum BrainDatabaseError: Error, Equatable, Sendable, LocalizedError {
    case sqliteExtensionInitializationFailed(Int32)
    case upgradeFailed(backupPath: String?, userMessage: String)

    public var errorDescription: String? {
        switch self {
        case .sqliteExtensionInitializationFailed(let code):
            return "Dowse couldn't start its local search engine (code \(code))."
        case .upgradeFailed(_, let userMessage):
            return userMessage
        }
    }
}

public final class BrainDatabase: @unchecked Sendable {
    /// A pool for the real database, so screens can read while background work writes.
    /// Tests use an in-memory queue, which cannot be shared between connections.
    public let queue: any DatabaseWriter
    public static let latestSchemaID = "schema-v16-privacy-hardening"

    public init(path: String) throws {
        guard sqliteExtensionsInitializationResult == 0 else {
            throw BrainDatabaseError.sqliteExtensionInitializationFailed(sqliteExtensionsInitializationResult)
        }

        var configuration = Configuration()
        configuration.label = "LocalMacBrain"
        configuration.journalMode = .wal
        configuration.foreignKeysEnabled = true
        configuration.busyMode = .timeout(10.0)
        configuration.prepareDatabase { db in
            let current = (try? Int.fetchOne(db, sql: "PRAGMA auto_vacuum")) ?? 0
            if current != 2 {
                try? db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
            }
        }

        queue = try DatabasePool(path: path, configuration: configuration)
        try migrate(databasePath: path)
    }

    public static func inMemory() throws -> BrainDatabase {
        guard sqliteExtensionsInitializationResult == 0 else {
            throw BrainDatabaseError.sqliteExtensionInitializationFailed(sqliteExtensionsInitializationResult)
        }

        var configuration = Configuration()
        configuration.label = "LocalMacBrainTests"
        configuration.journalMode = .wal
        configuration.foreignKeysEnabled = true
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
        }

        let queue = try DatabaseQueue(named: nil, configuration: configuration)
        let database = try BrainDatabase(queue: queue)
        return database
    }

    private init(queue: DatabaseQueue) throws {
        self.queue = queue
        try migrate(databasePath: nil)
    }

    private func hasPendingUpgrade() -> Bool {
        (try? queue.read { db in
            let hasMigrationsTable = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='grdb_migrations')"
            ) ?? false
            guard hasMigrationsTable else { return false }
            let applied = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
            guard !applied.isEmpty else { return false }
            return !applied.contains(Self.latestSchemaID)
        }) ?? false
    }

    static let upgradeCopySuffix = ".pre-upgrade-backup"

    private func writePreUpgradeBackup(databasePath: String) throws -> String {
        let backupPath = databasePath + Self.upgradeCopySuffix
        let backupQueue = try DatabaseQueue(path: backupPath)
        try queue.backup(to: backupQueue)
        return backupPath
    }

    /// The app, `dowse-server` and `dowse-mcp` can open the database at the same moment.
    /// Only one of them may copy and upgrade it; the others wait and then find it done.
    private static func withUpgradeLock<T>(databasePath: String, _ body: () throws -> T) throws -> T {
        let descriptor = open(databasePath + ".upgrade-lock", O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return try body() }
        defer { close(descriptor) }
        flock(descriptor, LOCK_EX)
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    private func migrate(databasePath: String?) throws {
        let migrator = Self.makeMigrator()
        guard let databasePath else { return try migrator.migrate(queue) }
        try Self.withUpgradeLock(databasePath: databasePath) {
            guard hasPendingUpgrade() else {
                try migrator.migrate(queue)
                StorageMaintenance.deleteUpgradeCopy(ofDatabaseAt: databasePath)
                return
            }
            let backupPath: String
            do {
                backupPath = try writePreUpgradeBackup(databasePath: databasePath)
            } catch {
                StorageMaintenance.deleteUpgradeCopy(ofDatabaseAt: databasePath)
                throw BrainDatabaseError.upgradeFailed(
                    backupPath: nil,
                    userMessage: "Dowse needs to update its data but couldn't make a safety copy first, so nothing was changed. Free up some disk space, then open Dowse again."
                )
            }
            do {
                try migrator.migrate(queue)
            } catch {
                throw BrainDatabaseError.upgradeFailed(
                    backupPath: backupPath,
                    userMessage: "Dowse couldn't finish updating your data. Your existing folders, rules, history, reminders, and paired phones were left untouched."
                )
            }
            StorageMaintenance.deleteUpgradeCopy(ofDatabaseAt: databasePath)
        }
    }

    /// Builds the full ordered migrator up to the latest schema version.
    /// Exposed as internal static so tests can simulate older or interrupted upgrades.
    static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("schema-v1") { db in
            try db.execute(sql: Self.schemaSQL)
        }
        migrator.registerMigration("schema-v2") { db in
            try db.execute(sql: Self.schemaV2SQL)
        }
        migrator.registerMigration("schema-v3") { db in
            // FTS5 over file names and paths so Command Bar lexical search is indexed
            // rather than a per-row lower() scan (perf gate: <50 ms on 50k files).
            try db.execute(sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS files_fts USING fts5(
                    file_name,
                    current_path,
                    content='files',
                    content_rowid='rowid',
                    tokenize='unicode61'
                );
                """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS files_ai AFTER INSERT ON files BEGIN
                    INSERT INTO files_fts(rowid, file_name, current_path)
                    VALUES (new.rowid, new.file_name, new.current_path);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS files_ad AFTER DELETE ON files BEGIN
                    INSERT INTO files_fts(files_fts, rowid, file_name, current_path)
                    VALUES ('delete', old.rowid, old.file_name, old.current_path);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS files_au AFTER UPDATE ON files BEGIN
                    INSERT INTO files_fts(files_fts, rowid, file_name, current_path)
                    VALUES ('delete', old.rowid, old.file_name, old.current_path);
                    INSERT INTO files_fts(rowid, file_name, current_path)
                    VALUES (new.rowid, new.file_name, new.current_path);
                END;
                """)
            // Rebuild covers rows created before the triggers existed.
            try db.execute(sql: "INSERT INTO files_fts(files_fts) VALUES ('rebuild');")
        }
        migrator.registerMigration("schema-v4") { db in
            // Line ranges are the citation unit for plain text and code, complementing
            // page_number (PDF) and media_timestamp_ms (audio/video) from SPEC 6.1.
            try db.execute(sql: "ALTER TABLE chunks ADD COLUMN line_start INTEGER;")
            try db.execute(sql: "ALTER TABLE chunks ADD COLUMN line_end INTEGER;")
        }
        migrator.registerMigration("schema-v5-semantic-intelligence", foreignKeyChecks: .deferred) { db in
            // Clean any orphaned chunks left from prior manual purges before FK checks run.
            try db.execute(sql: "DELETE FROM chunks WHERE file_id NOT IN (SELECT id FROM files);")
            // Structured document categories, entities, banks/vendors, and dates extracted
            // safely at index time (works even on iCloud dataless files via filename/path).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS file_entities (
                    file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                    category TEXT NOT NULL,
                    entity_type TEXT NOT NULL,
                    entity_value TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    PRIMARY KEY (file_id, entity_type, entity_value)
                );
                CREATE INDEX IF NOT EXISTS idx_file_entities_file ON file_entities(file_id);
                CREATE INDEX IF NOT EXISTS idx_file_entities_category ON file_entities(category);
                CREATE INDEX IF NOT EXISTS idx_file_entities_lookup ON file_entities(entity_type, entity_value);
                """)
            // Local implicit feedback loop: remembers which files you actually open,
            // preview, download, or cite for similar queries (zero cloud telemetry).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS interaction_events (
                    id TEXT PRIMARY KEY NOT NULL,
                    query_norm TEXT NOT NULL,
                    query_tokens TEXT NOT NULL,
                    file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                    action TEXT NOT NULL,
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_interaction_file ON interaction_events(file_id);
                CREATE INDEX IF NOT EXISTS idx_interaction_query ON interaction_events(query_norm);
                """)
        }
        migrator.registerMigration("schema-v6-icloud-cache") { db in
            // Cache iCloud dataless state in SQLite so search never stalls on per-hit
            // APFS/ubiquity resourceValues() stat calls.
            try db.execute(sql: "ALTER TABLE files ADD COLUMN is_icloud_offloaded INTEGER NOT NULL DEFAULT 0;")
        }
        migrator.registerMigration("schema-v7-dated-facts") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS dated_facts (
                    id TEXT PRIMARY KEY,
                    file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                    fact_kind TEXT NOT NULL,
                    fact_date TEXT NOT NULL,
                    page_number INTEGER,
                    sentence TEXT NOT NULL,
                    file_mtime REAL NOT NULL,
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_dated_facts_file ON dated_facts(file_id);
                CREATE INDEX IF NOT EXISTS idx_dated_facts_date ON dated_facts(fact_date);
                CREATE TABLE IF NOT EXISTS dated_fact_dismissals (
                    file_id TEXT NOT NULL,
                    fact_kind TEXT NOT NULL,
                    fact_date TEXT NOT NULL,
                    reason TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    PRIMARY KEY (file_id, fact_kind, fact_date)
                );
                """)
        }
        migrator.registerMigration("schema-v8-dated-fact-scans") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS dated_fact_scans (
                    file_id TEXT PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE,
                    file_mtime REAL NOT NULL,
                    scanned_at REAL NOT NULL
                );
                """)
        }
        migrator.registerMigration("schema-v9-collections-shelf") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS collections (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL
                );
                CREATE TABLE IF NOT EXISTS collection_items (
                    collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
                    file_id TEXT NOT NULL,
                    added_at REAL NOT NULL,
                    PRIMARY KEY (collection_id, file_id)
                );
                CREATE TABLE IF NOT EXISTS shelf_items (
                    file_id TEXT PRIMARY KEY,
                    added_at REAL NOT NULL
                );
                CREATE TABLE IF NOT EXISTS suggested_rule_dismissals (
                    signature TEXT PRIMARY KEY,
                    reason TEXT NOT NULL,
                    dismissed_at REAL NOT NULL
                );
                """)
        }
        migrator.registerMigration("schema-v10-date-added") { db in
            try db.execute(sql: "ALTER TABLE files ADD COLUMN added_at REAL;")
        }
        migrator.registerMigration("schema-v11-dated-fact-snoozes") { db in
            try db.execute(sql: "ALTER TABLE dated_fact_dismissals ADD COLUMN snooze_until REAL;")
        }
        migrator.registerMigration("schema-v12-part1-speed") { db in
            try db.execute(sql: "ALTER TABLE files ADD COLUMN entity_rules_version INTEGER NOT NULL DEFAULT 0;")
            try db.execute(sql: "ALTER TABLE files ADD COLUMN entity_source_mtime REAL NOT NULL DEFAULT 0;")
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS startup_leases (
                    name TEXT PRIMARY KEY NOT NULL,
                    owner TEXT NOT NULL,
                    expires_at REAL NOT NULL
                );
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_files_entity_version ON files(is_deleted, entity_rules_version, modified_at);")
        }
        migrator.registerMigration("schema-v13-folder-appearance") { db in
            try db.execute(sql: "ALTER TABLE collections ADD COLUMN color TEXT NOT NULL DEFAULT 'blue';")
            try db.execute(sql: "ALTER TABLE collections ADD COLUMN icon TEXT NOT NULL DEFAULT 'folder';")
        }
        migrator.registerMigration("schema-v14-received-items") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS received_items (
                    upload_id TEXT PRIMARY KEY NOT NULL,
                    file_id TEXT,
                    file_name TEXT NOT NULL,
                    phone_id TEXT,
                    phone_name TEXT,
                    byte_size INTEGER NOT NULL DEFAULT 0,
                    received_at REAL NOT NULL,
                    seen INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS idx_received_items_time ON received_items(received_at DESC);
                """)
        }
        migrator.registerMigration("schema-v15-file-privacy") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS file_privacy (
                    file_id TEXT PRIMARY KEY NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                    is_private INTEGER NOT NULL DEFAULT 1,
                    reason TEXT NOT NULL DEFAULT 'unchecked',
                    rules_version INTEGER NOT NULL DEFAULT 0,
                    user_override INTEGER,
                    updated_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_file_privacy_lookup ON file_privacy(is_private, rules_version);
                CREATE INDEX IF NOT EXISTS idx_file_privacy_override ON file_privacy(user_override);
                """)
        }
        migrator.registerMigration("schema-v16-privacy-hardening") { db in
            try db.execute(sql: "ALTER TABLE file_privacy ADD COLUMN had_redacted_secret INTEGER NOT NULL DEFAULT 0;")
            try db.execute(sql: "ALTER TABLE received_items ADD COLUMN status TEXT NOT NULL DEFAULT 'complete';")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_received_items_status ON received_items(status);")
        }
        return migrator
    }

    // MARK: - Startup leases & WAL maintenance

    /// Acquires a short cross-process lease so the Mac app and `dowse-server` do not
    /// duplicate startup backfill work against the same SQLite database.
    public func tryAcquireLease(name: String, owner: String, ttlSeconds: TimeInterval = 60, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        (try? write { db in
            let existing = try Row.fetchOne(db, sql: "SELECT owner, expires_at FROM startup_leases WHERE name = ?", arguments: [name])
            if let existing {
                let currentOwner: String = existing["owner"]
                let expiresAt: Double = existing["expires_at"]
                if currentOwner != owner && expiresAt > now {
                    return false
                }
            }
            try db.execute(sql: """
                INSERT INTO startup_leases (name, owner, expires_at)
                VALUES (?, ?, ?)
                ON CONFLICT(name) DO UPDATE SET owner = excluded.owner, expires_at = excluded.expires_at
                """, arguments: [name, owner, now + ttlSeconds])
            return true
        }) ?? false
    }

    public func releaseLease(name: String, owner: String) {
        try? write { db in
            try db.execute(sql: "DELETE FROM startup_leases WHERE name = ? AND owner = ?", arguments: [name, owner])
        }
    }

    /// Shortens the write-ahead log after large batch writes.
    public func checkpointWAL() {
        queue.writeWithoutTransaction { db in
            try? db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    private let writeCounterLock = NSLock()
    private var writeTransactionCounter = 0

    /// Count of write transactions issued through `write`. Used by tests to verify ledger batching.
    public var writeTransactionCount: Int {
        writeCounterLock.lock()
        defer { writeCounterLock.unlock() }
        return writeTransactionCounter
    }

    public func resetWriteTransactionCount() {
        writeCounterLock.lock()
        writeTransactionCounter = 0
        writeCounterLock.unlock()
    }

    /// Performs a write transaction and counts it. Ledger code must use this instead of `queue.write`
    /// so transaction batching stays measurable.
    public func write<T>(_ block: (Database) throws -> T) throws -> T {
        writeCounterLock.lock()
        writeTransactionCounter += 1
        writeCounterLock.unlock()
        return try queue.write(block)
    }

    // MARK: - Settings

    public func setting(forKey key: String) throws -> String? {
        try queue.read { db in
            try SQLRequest<String>(literal: "SELECT value FROM settings WHERE key = \(key)").fetchOne(db)
        }
    }

    public func setSetting(_ value: String, forKey key: String) throws {
        try write { db in
            try db.execute(literal: """
                INSERT INTO settings (key, value, updated_at)
                VALUES (\(key), \(value), \(Date().timeIntervalSince1970))
                ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
                """)
        }
    }

    // MARK: - Network events

    public func insertNetworkEvent(id: String, occurredAt: Double, purpose: String, host: String, outcome: String, byteCount: Int64) throws {
        try write { db in
            try db.execute(literal: """
                INSERT INTO network_events (id, occurred_at, purpose, host, outcome, byte_count)
                VALUES (\(id), \(occurredAt), \(purpose), \(host), \(outcome), \(byteCount))
                """)
        }
    }

    /// Records a NetworkGate audit event (Settings -> Network live log).
    public func recordNetworkEvent(_ event: NetworkEvent) throws {
        try insertNetworkEvent(
            id: event.id,
            occurredAt: event.occurredAt,
            purpose: event.purpose.rawValue,
            host: event.host,
            outcome: event.outcome.rawValue,
            byteCount: event.byteCount
        )
    }

    /// Most recent network events, newest first.
    public func recentNetworkEvents(limit: Int = 100) throws -> [NetworkEvent] {
        try queue.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM network_events ORDER BY occurred_at DESC LIMIT ?",
                arguments: [limit]
            ).map { row in
                NetworkEvent(
                    id: row["id"],
                    occurredAt: row["occurred_at"],
                    purpose: NetworkPurpose(rawValue: row["purpose"]) ?? .updateCheck,
                    host: row["host"],
                    outcome: NetworkEventOutcome(rawValue: row["outcome"]) ?? .deniedPurpose,
                    byteCount: row["byte_count"]
                )
            }
        }
    }

    public func pragmaValues() throws -> (journalMode: String, autoVacuum: Int, foreignKeys: Int) {
        try queue.read { db in
            (
                try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? "",
                try Int.fetchOne(db, sql: "PRAGMA auto_vacuum") ?? 0,
                try Int.fetchOne(db, sql: "PRAGMA foreign_keys") ?? 0
            )
        }
    }

    public static let schemaSQL = """
    CREATE TABLE granted_folders (
        id TEXT PRIMARY KEY NOT NULL,
        url_path TEXT NOT NULL UNIQUE,
        bookmark_data BLOB NOT NULL,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at REAL NOT NULL
    );

    CREATE TABLE volumes (
        volume_uuid TEXT PRIMARY KEY NOT NULL,
        label TEXT,
        is_mounted INTEGER NOT NULL DEFAULT 1,
        last_seen_at REAL NOT NULL
    );

    CREATE TABLE files (
        id TEXT PRIMARY KEY NOT NULL,
        file_inode INTEGER NOT NULL,
        volume_uuid TEXT NOT NULL,
        current_path TEXT NOT NULL,
        file_name TEXT NOT NULL,
        file_extension TEXT,
        byte_size INTEGER NOT NULL,
        created_at REAL NOT NULL,
        modified_at REAL NOT NULL,
        sha256 TEXT,
        source_url TEXT,
        source_app TEXT,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        bookmark_data BLOB
    );
    CREATE INDEX idx_files_path ON files(current_path);
    CREATE INDEX idx_files_sha ON files(sha256);
    CREATE INDEX idx_files_inode ON files(volume_uuid, file_inode);

    CREATE TABLE chunks (
        pk INTEGER PRIMARY KEY,
        id TEXT NOT NULL UNIQUE,
        file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
        chunk_index INTEGER NOT NULL,
        text_content TEXT NOT NULL,
        token_count INTEGER NOT NULL,
        page_number INTEGER,
        media_timestamp_ms INTEGER,
        created_at REAL NOT NULL
    );
    CREATE INDEX idx_chunks_file ON chunks(file_id);

    CREATE VIRTUAL TABLE chunks_fts USING fts5(
        text_content,
        content='chunks',
        content_rowid='pk',
        tokenize='porter unicode61'
    );

    CREATE VIRTUAL TABLE vectors USING vec0(
        chunk_id TEXT PRIMARY KEY,
        embedding_dim INTEGER NOT NULL,
        modality TEXT NOT NULL,
        quantization TEXT NOT NULL,
        embedding INT8[512]
    );

    CREATE TRIGGER chunks_ai AFTER INSERT ON chunks BEGIN
        INSERT INTO chunks_fts(rowid, text_content) VALUES (new.pk, new.text_content);
    END;
    CREATE TRIGGER chunks_ad AFTER DELETE ON chunks BEGIN
        INSERT INTO chunks_fts(chunks_fts, rowid, text_content) VALUES ('delete', old.pk, old.text_content);
        DELETE FROM vectors WHERE chunk_id = old.id;
    END;
    CREATE TRIGGER chunks_au AFTER UPDATE OF text_content ON chunks BEGIN
        INSERT INTO chunks_fts(chunks_fts, rowid, text_content) VALUES ('delete', old.pk, old.text_content);
        INSERT INTO chunks_fts(rowid, text_content) VALUES (new.pk, new.text_content);
    END;

    CREATE TABLE labels (
        id TEXT PRIMARY KEY NOT NULL,
        chunk_id TEXT NOT NULL REFERENCES chunks(id) ON DELETE CASCADE,
        label_name TEXT NOT NULL,
        confidence REAL NOT NULL
    );
    CREATE INDEX idx_labels_name ON labels(label_name);

    CREATE TABLE inbox_items (
        id TEXT PRIMARY KEY NOT NULL,
        item_type TEXT NOT NULL,
        file_id TEXT REFERENCES files(id),
        raw_payload BLOB,
        extracted_text TEXT,
        source_origin TEXT NOT NULL,
        captured_at REAL NOT NULL,
        is_archived INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE rules (
        id TEXT PRIMARY KEY NOT NULL,
        raw_prompt TEXT NOT NULL,
        compiled_rule_json TEXT NOT NULL,
        source_folder_id TEXT NOT NULL REFERENCES granted_folders(id),
        target_folder_path TEXT NOT NULL,
        is_auto_apply INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL
    );

    CREATE TABLE ledger_batches (
        id TEXT PRIMARY KEY NOT NULL,
        intent_description TEXT NOT NULL,
        initiated_by TEXT NOT NULL,
        applied_at REAL NOT NULL,
        is_reverted INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE ledger_entries (
        id TEXT PRIMARY KEY NOT NULL,
        batch_id TEXT NOT NULL REFERENCES ledger_batches(id) ON DELETE CASCADE,
        operation_type TEXT NOT NULL,
        source_path TEXT NOT NULL,
        destination_path TEXT,
        apfs_clone_path TEXT,
        file_id TEXT REFERENCES files(id),
        volume_uuid TEXT NOT NULL,
        inode_before INTEGER NOT NULL,
        created_at REAL NOT NULL
    );
    CREATE INDEX idx_ledger_batch ON ledger_entries(batch_id);

    CREATE TABLE jobs (
        id TEXT PRIMARY KEY NOT NULL,
        job_type TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        priority INTEGER NOT NULL DEFAULT 10,
        state TEXT NOT NULL DEFAULT 'queued',
        retry_count INTEGER NOT NULL DEFAULT 0,
        scheduled_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX idx_jobs_processing ON jobs(state, priority, scheduled_at);
    """

    /// Milestone 2 additions. Never edit schema-v1; all changes land in new migrations.
    public static let schemaV2SQL = """
    -- Per-entry ordering inside a batch and a per-entry undo state machine
    ALTER TABLE ledger_entries ADD COLUMN seq INTEGER;
    ALTER TABLE ledger_entries ADD COLUMN undo_state TEXT NOT NULL DEFAULT 'pending';
    -- The real Trash location reported by FileManager.trashItem (works for external volumes)
    ALTER TABLE ledger_entries ADD COLUMN trashed_url TEXT;
    -- Post-change fingerprint of a content chore, for undo conflict detection
    ALTER TABLE ledger_entries ADD COLUMN post_change_size INTEGER;
    ALTER TABLE ledger_entries ADD COLUMN post_change_mtime REAL;
    ALTER TABLE ledger_entries ADD COLUMN post_change_sha256 TEXT;

    -- Files changed while the app was not watching must be reindexed
    ALTER TABLE files ADD COLUMN needs_reindex INTEGER NOT NULL DEFAULT 0;

    -- Resumable undo status per batch: none / in_progress / completed / failed
    ALTER TABLE ledger_batches ADD COLUMN undo_status TEXT NOT NULL DEFAULT 'none';

    -- Persisted app settings (network kill switch, hotkey, first-run state)
    CREATE TABLE settings (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL,
        updated_at REAL NOT NULL
    );

    -- Live network audit log for Settings → Network
    CREATE TABLE network_events (
        id TEXT PRIMARY KEY NOT NULL,
        occurred_at REAL NOT NULL,
        purpose TEXT NOT NULL,
        host TEXT NOT NULL,
        outcome TEXT NOT NULL,
        byte_count INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX idx_network_events_time ON network_events(occurred_at);
    """
}
