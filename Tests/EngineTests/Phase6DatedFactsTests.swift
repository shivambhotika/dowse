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
}
