import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Phase 6 Dated Facts (Document Radar)")
struct Phase6DatedFactsTests {
    private func makeDB() throws -> (BrainDatabase, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-p6-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: dir.appendingPathComponent("brain.sqlite").path)
        return (db, dir)
    }

    private func insertFile(_ db: BrainDatabase, id: String, name: String, mtime: Double, text: String, page: Int = 1, deleted: Int = 0) throws {
        try db.queue.write { c in
            try c.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES (?, ?, 'vol1', ?, ?, 'pdf', 1000, 100, ?, ?)
                """, arguments: [id, abs(id.hashValue), "/tmp/\(name)", name, mtime, deleted])
            try c.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, page_number, token_count, created_at)
                VALUES (?, ?, 0, ?, ?, 10, 100)
                """, arguments: [UUID().uuidString, id, text, page])
        }
    }

    @Test("Extracts real expiry, rejects issue date, birth date, copyright year, ambiguous & conflicting dates")
    func extractionRules() {
        let real = DatedFactExtractor.extract(chunks: [("Passport expires on 14 Mar 2027.", 1)])
        #expect(real.count == 1)
        #expect(real[0].kind == .expires)
        #expect(real[0].isoDate == "2027-03-14")

        #expect(DatedFactExtractor.extract(chunks: [("Issued on 10 Jan 2022.", 1)]).isEmpty)
        #expect(DatedFactExtractor.extract(chunks: [("Date of birth: 12 May 1995.", 1)]).isEmpty)
        #expect(DatedFactExtractor.extract(chunks: [("Copyright © 2024 Example Corp. Expires 2024.", 1)]).isEmpty)
        #expect(DatedFactExtractor.extract(chunks: [("Expires on 03/04/2026.", 1)]).isEmpty)

        // Two conflicting expiry dates in the same file -> omitted.
        let conflict = DatedFactExtractor.extract(chunks: [
            ("Policy expires on 14 Mar 2027.", 1),
            ("Policy expires on 20 Apr 2027.", 2)
        ])
        #expect(conflict.isEmpty)
    }

    @Test("Store handles past date, changed file, deleted file, and remembers dismissal after reindex")
    func storeLifecycle() throws {
        let (db, dir) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        try insertFile(db, id: "past", name: "old-pass.pdf", mtime: 100, text: "Pass expires on 2024-01-10.")
        try insertFile(db, id: "doc1", name: "lease.pdf", mtime: 100, text: "Written renewal notice due 31 Jan 2027.", page: 4)
        try insertFile(db, id: "gone", name: "deleted.pdf", mtime: 100, text: "Warranty expires 15 Feb 2028.")

        let store = DatedFactStore(database: db)
        _ = store.refresh()

        var list = store.upcoming()
        #expect(list.count == 3)
        #expect(list.first?.isoDate == "2024-01-10") // past date retained for Overdue

        // Dismiss doc1 and confirm it stays hidden after reindex (mtime bump).
        store.dismiss(fileID: "doc1", kind: .renews, isoDate: "2027-01-31", reason: "not_real_date")
        try db.queue.write { c in
            try c.execute(sql: "UPDATE files SET modified_at = 200 WHERE id = 'doc1'")
            try c.execute(sql: "UPDATE files SET is_deleted = 1 WHERE id = 'gone'")
        }
        _ = store.refresh()

        list = store.upcoming()
        #expect(list.map(\.fileID) == ["past"])
    }

    @Test("refreshAll scans past 999 undated newer files and reaches the oldest expiry date")
    func thousandFileScanReachesOldest() throws {
        let (db, dir) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        try db.queue.write { c in
            for i in 1...999 {
                let id = "undated-\(i)"
                try c.execute(sql: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, ?, 'vol1', ?, ?, 'txt', 100, 100, ?, 0)
                    """, arguments: [id, 10_000 + i, "/tmp/\(id).txt", "\(id).txt", Double(10_000 + i)])
                try c.execute(sql: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, page_number, token_count, created_at)
                    VALUES (?, ?, 0, 'Just a plain meeting note with no dates.', 1, 8, 100)
                    """, arguments: [UUID().uuidString, id])
            }
            // Oldest file (lowest mtime = 10) has an expiry date inside the next 30 days.
            try c.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('oldest-expiry', 99999, 'vol1', '/tmp/passport.pdf', 'passport.pdf', 'pdf', 2000, 10, 10, 0)
                """)
            try c.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, page_number, token_count, created_at)
                VALUES (?, 'oldest-expiry', 0, 'Passport expires on 2027-01-10.', 1, 5, 10)
                """, arguments: [UUID().uuidString])
        }

        let store = DatedFactStore(database: db)
        let added = store.refreshAll(batchSize: 200)
        #expect(added == 1)

        let now = DatedFact.isoFormatter.date(from: "2026-12-23")!
        let grouped = store.upcomingGrouped(now: now)
        #expect(grouped.next30Days.map(\.fileID) == ["oldest-expiry"])
        #expect(grouped.overdue.isEmpty)
        #expect(grouped.later.isEmpty)

        // Second run does not re-scan already-scanned undated files.
        let second = store.refresh(limit: 200)
        #expect(second == 0)
    }
}
