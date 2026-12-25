import Foundation
import GRDB

public struct ReceivedItem: Identifiable, Equatable, Sendable {
    public var id: String { uploadID }
    public let uploadID: String
    public let fileID: String?
    public let fileName: String
    public let phoneID: String?
    public let phoneName: String?
    public let byteSize: Int64
    public let receivedAt: TimeInterval
    public let seen: Bool
    public let status: String

    public init(uploadID: String, fileID: String?, fileName: String, phoneID: String?, phoneName: String?, byteSize: Int64, receivedAt: TimeInterval, seen: Bool, status: String = "complete") {
        self.uploadID = uploadID
        self.fileID = fileID
        self.fileName = fileName
        self.phoneID = phoneID
        self.phoneName = phoneName
        self.byteSize = byteSize
        self.receivedAt = receivedAt
        self.seen = seen
        self.status = status
    }
}

/// Durable ledger of files, links, and notes sent from paired phones.
/// Uses two-phase commit (`pending` -> move file into place -> `complete`) so a failed
/// save can never leave a false duplicate record that causes the phone to drop the file.
public struct ReceivedItemStore: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    public func existing(uploadID: String) -> ReceivedItem? {
        try? database.queue.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT upload_id, file_id, file_name, phone_id, phone_name, byte_size, received_at, seen, status
                FROM received_items WHERE upload_id = ?
                """, arguments: [uploadID]) else { return nil }
            return Self.mapRow(row)
        }
    }

    /// Returns only completed items. Only completed items may answer `"duplicate": true`.
    public func existingCompleted(uploadID: String) -> ReceivedItem? {
        try? database.queue.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT upload_id, file_id, file_name, phone_id, phone_name, byte_size, received_at, seen, status
                FROM received_items WHERE upload_id = ? AND status = 'complete'
                """, arguments: [uploadID]) else { return nil }
            return Self.mapRow(row)
        }
    }

    /// Atomically reserves a `pending` row for `uploadID`. Returns `true` if reserved,
    /// `false` if another request already owns or completed this `uploadID`.
    @discardableResult
    public func beginPending(
        uploadID: String,
        fileName: String,
        phoneID: String? = nil,
        phoneName: String? = nil,
        byteSize: Int64,
        receivedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        (try? database.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO received_items (upload_id, file_id, file_name, phone_id, phone_name, byte_size, received_at, seen, status)
                VALUES (?, NULL, ?, ?, ?, ?, ?, 0, 'pending')
                """, arguments: [uploadID, fileName, phoneID, phoneName, byteSize, receivedAt])
            return db.changesCount > 0
        }) ?? false
    }

    /// Marks an upload as safely stored in `inboxDir`.
    public func markComplete(uploadID: String, fileName: String, byteSize: Int64) {
        _ = try? database.write { db in
            try db.execute(sql: """
                UPDATE received_items SET status = 'complete', file_name = ?, byte_size = ?
                WHERE upload_id = ?
                """, arguments: [fileName, byteSize, uploadID])
        }
    }

    /// Removes a pending reservation after a failed write/move so retries can proceed cleanly.
    public func removePending(uploadID: String) {
        _ = try? database.write { db in
            try db.execute(sql: "DELETE FROM received_items WHERE upload_id = ? AND status = 'pending'", arguments: [uploadID])
        }
    }

    /// Removes all unfinished `pending` items at startup.
    @discardableResult
    public func cleanupPending() -> Int {
        (try? database.write { db in
            try db.execute(sql: "DELETE FROM received_items WHERE status = 'pending'")
            return db.changesCount
        }) ?? 0
    }

    /// Inserts a completed item atomically (legacy helper / migration).
    @discardableResult
    public func record(
        uploadID: String,
        fileID: String? = nil,
        fileName: String,
        phoneID: String? = nil,
        phoneName: String? = nil,
        byteSize: Int64,
        receivedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        (try? database.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO received_items (upload_id, file_id, file_name, phone_id, phone_name, byte_size, received_at, seen, status)
                VALUES (?, ?, ?, ?, ?, ?, ?, 0, 'complete')
                """, arguments: [uploadID, fileID, fileName, phoneID, phoneName, byteSize, receivedAt])
            return db.changesCount > 0
        }) ?? false
    }

    public func attachFileID(_ fileID: String, forUploadID uploadID: String) {
        _ = try? database.write { db in
            try db.execute(sql: "UPDATE received_items SET file_id = ? WHERE upload_id = ?", arguments: [fileID, uploadID])
        }
    }

    public func markSeen(uploadID: String) {
        _ = try? database.write { db in
            try db.execute(sql: "UPDATE received_items SET seen = 1 WHERE upload_id = ?", arguments: [uploadID])
        }
    }

    public func recent(withinDays days: Int = 7, limit: Int = 3, now: TimeInterval = Date().timeIntervalSince1970) -> [ReceivedItem] {
        let cutoff = now - Double(days) * 86_400
        return (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT upload_id, file_id, file_name, phone_id, phone_name, byte_size, received_at, seen, status
                FROM received_items
                WHERE status = 'complete' AND received_at >= ?
                ORDER BY received_at DESC
                LIMIT ?
                """, arguments: [cutoff, limit]).map(Self.mapRow)
        }) ?? []
    }

    /// One-time migration of decoded legacy `uploads.json` entries into `received_items`.
    @discardableResult
    public func migrateLegacyUploads(_ entries: [String: String]) -> Int {
        var imported = 0
        let now = Date().timeIntervalSince1970
        for (uploadID, fileName) in entries {
            if record(uploadID: uploadID, fileName: fileName, byteSize: 0, receivedAt: now) {
                imported += 1
            }
        }
        return imported
    }

    private static func mapRow(_ row: Row) -> ReceivedItem {
        ReceivedItem(
            uploadID: row["upload_id"],
            fileID: row["file_id"],
            fileName: row["file_name"],
            phoneID: row["phone_id"],
            phoneName: row["phone_name"],
            byteSize: (row["byte_size"] as Int64?) ?? 0,
            receivedAt: (row["received_at"] as Double?) ?? 0,
            seen: ((row["seen"] as Int64?) ?? 0) != 0,
            status: (row["status"] as String?) ?? "complete"
        )
    }
}
