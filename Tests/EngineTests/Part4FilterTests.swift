import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Part 4 Search Filters")
struct Part4FilterTests {
    private func makeTempDB() throws -> (URL, BrainDatabase) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-p4-filters-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        return (root, db)
    }

    @Test("1 matching file inside a folder is found behind 500 outside matches, including special chars")
    func folderFilterSQLPushdownAndSpecialChars() async throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date().timeIntervalSince1970
        let specialFolder = "/tmp/docs/Tax 100%_Bob's/"
        try db.write { d in
            for i in 0..<500 {
                let id = "out-\(i)"
                try d.execute(sql: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, ?, 'V', ?, ?, 'txt', 100, ?, ?, 0)
                    """, arguments: [id, i + 1, "/tmp/docs/Taxi/doc_\(i).txt", "doc_\(i).txt", now - Double(i), now - Double(i)])
                try d.execute(sql: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                    VALUES (?, ?, 0, 'annual insurance policy renewal statement', 5, ?)
                    """, arguments: ["c-out-\(i)", id, now])
            }
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('target-1', 999, 'V', ?, 'policy.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [specialFolder + "policy.pdf", now - 600, now - 600])
            try d.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                VALUES ('c-target', 'target-1', 0, 'annual insurance policy renewal statement', 5, ?)
                """, arguments: [now])
        }

        let search = UnifiedSearch(database: db)
        let parsed = ParsedQuery(freeText: "insurance", kindFilter: "pdf", folderFilter: specialFolder)
        let outcome = try await search.search(parsed: parsed, limit: 10)
        #expect(outcome.hits.map(\.fileID) == ["target-1"])

        // Trailing slash prevents "Tax" from matching "Taxi".
        let taxOnly = ParsedQuery(freeText: "insurance", folderFilter: specialFolder)
        let taxOutcome = try await search.search(parsed: taxOnly, limit: 10)
        #expect(taxOutcome.hits.map(\.fileID) == ["target-1"])
    }

    @Test("Date range matches first and last second of chosen day and supports paging")
    func dateBoundsAndPaging() async throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let startOfDay = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 0, minute: 0, second: 0))!.timeIntervalSince1970
        let endOfDayExclusive = cal.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 0, minute: 0, second: 0))!.timeIntervalSince1970

        try db.write { d in
            let points: [(String, Double)] = [
                ("before", startOfDay - 1),
                ("first", startOfDay),
                ("last", endOfDayExclusive - 1),
                ("after", endOfDayExclusive)
            ]
            for (idx, item) in points.enumerated() {
                try d.execute(sql: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, ?, 'V', ?, ?, 'txt', 100, ?, ?, 0)
                    """, arguments: [item.0, idx + 1, "/tmp/\(item.0).txt", "\(item.0).txt", item.1, item.1])
            }
            for i in 0..<15 {
                let ts = startOfDay + 100 + Double(i)
                try d.execute(sql: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, ?, 'V', ?, ?, 'txt', 100, ?, ?, 0)
                    """, arguments: ["mid-\(i)", 100 + i, "/tmp/mid_\(i).txt", "mid_\(i).txt", ts, ts])
            }
        }

        let search = UnifiedSearch(database: db)
        let parsed = ParsedQuery(freeText: "", modifiedAfter: startOfDay, modifiedBefore: endOfDayExclusive)
        let page1 = try await search.search(parsed: parsed, limit: 5, offset: 0)
        let page2 = try await search.search(parsed: parsed, limit: 5, offset: 5)
        let page3 = try await search.search(parsed: parsed, limit: 5, offset: 10)
        let page4 = try await search.search(parsed: parsed, limit: 5, offset: 15)
        let allIDs = Set((page1.hits + page2.hits + page3.hits + page4.hits).map(\.fileID))
        #expect(allIDs.contains("first"))
        #expect(allIDs.contains("last"))
        #expect(!allIDs.contains("before"))
        #expect(!allIDs.contains("after"))
        #expect(allIDs.count == 17)
        #expect(page3.hits.count == 5)
    }
}
