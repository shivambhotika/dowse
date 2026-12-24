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

    public init(uploadID: String, fileID: String?, fileName: String, phoneID: String?, phoneName: String?, byteSize: Int64, receivedAt: TimeInterval, seen: Bool) {
        self.uploadID = uploadID
        self.fileID = fileID
        self.phoneID = phoneID
        self.phoneName = phoneName
        self.fileName = fileName
        self.byteSize = byteSize
        self.receivedAt = receivedAt
        self.seen = seen
    }
}

/// Durable ledger of files, links, and notes sent from paired phones.
/// Keyed by unique `upload_id` so concurrent retries produce at most one record.
public struct ReceivedItemStore: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    public func existing(uploadID: String) -> ReceivedItem? {
        try? database.queue.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT upload_id, file_id, file_name, phone_id, phone_name, byte_size, received_at, seen
                FROM received_items WHERE upload_id = ?
                """, arguments: [uploadID]) else { return nil }
            return Self.mapRow(row)
        }
    }

    /// Inserts a received item atomically. Returns `true` if inserted, `false` if `uploadID` already existed.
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
                INSERT OR IGNORE INTO received_items (upload_id, file_id, file_name, phone_id, phone_name, byte_size, received_at, seen)
                VALUES (?, ?, ?, ?, ?, ?, ?, 0)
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
                SELECT upload_id, file_id, file_name, phone_id, phone_name, byte_size, received_at, seen
                FROM received_items
                WHERE received_at >= ?
                ORDER BY received_at DESC
                LIMIT ?
                """, arguments: [cutoff, limit]).map(Self.mapRow)
        }) ?? []
    }

    /// One-time migration from legacy `uploads.json` into `received_items`.
    @discardableResult
    public func migrateLegacyUploadsJSON(from url: URL) -> Int {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let seen = try? JSONDecoder().decode([String: String].self, from: data) else {
            return 0
        }
        var imported = 0
        let now = Date().timeIntervalSince1970
        for (uploadID, fileName) in seen {
            if record(uploadID: uploadID, fileName: fileName, byteSize: 0, receivedAt: now) {
                imported += 1
            }
        }
        try? FileManager.default.removeItem(at: url)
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
            seen: ((row["seen"] as Int64?) ?? 0) != 0
        )
    }
}
