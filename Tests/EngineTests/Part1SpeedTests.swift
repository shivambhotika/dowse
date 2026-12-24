import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Part 1 Speed & Startup Lease")
struct Part1SpeedTests {
    private func makeTempDB() throws -> (URL, BrainDatabase) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-p1-speed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        return (root, db)
    }

    @Test("Search completes quickly during 4,000-file chunk backfill, and second run skips unchanged rows")
    func searchCompletesDuringBackfill() async throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date().timeIntervalSince1970
        try db.write { d in
            for i in 0..<4_000 {
                let id = "f-\(i)"
                let name = i == 3_500 ? "unique_passport_renewal.pdf" : "note_\(i).txt"
                try d.execute(sql: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, ?, 'V', ?, ?, ?, 256, ?, ?, 0)
                    """, arguments: [id, i + 1, "/tmp/docs/\(name)", name, i == 3_500 ? "pdf" : "txt", now - Double(i), now - Double(i)])
                let text = i == 3_500 ? "Passport renewal invoice total 1200 due January 2027" : "General project notes entry \(i) discussing timeline and budget."
                try d.execute(sql: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                    VALUES (?, ?, 0, ?, 10, ?)
                    """, arguments: ["c-\(i)", id, text, now])
            }
        }

        let indexer = EntityIndexer(database: db)
        let search = UnifiedSearch(database: db)

        let backfillTask = Task.detached(priority: .utility) {
            await indexer.backfillFromChunksAsync(limit: 4_000, batchSize: 100)
        }
        // Let backfill start its first batch before issuing the concurrent search.
        try? await Task.sleep(nanoseconds: 5_000_000)

        let t0 = CFAbsoluteTimeGetCurrent()
        let outcome = try await search.search(query: "unique_passport_renewal", limit: 10)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        #expect(outcome.hits.contains(where: { $0.fileID == "f-3500" }))
        #expect(elapsedMs < 500, "Expected search during backfill < 500 ms, got \(elapsedMs) ms")

        let processedFirst = await backfillTask.value
        #expect(processedFirst == 4_000)

        // Second pass should process 0 files because rules version + mtime match.
        let processedSecond = await indexer.backfillFromChunksAsync(limit: 4_000, batchSize: 100)
        #expect(processedSecond == 0)
    }

    @Test("Startup lease prevents two processes from running backfills at the same time")
    func startupLeaseBlocksSecondOwner() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date().timeIntervalSince1970
        #expect(db.tryAcquireLease(name: "startup_backfill", owner: "app-1", ttlSeconds: 60, now: now))
        #expect(!db.tryAcquireLease(name: "startup_backfill", owner: "server-2", ttlSeconds: 60, now: now + 10))
        // Same owner can renew.
        #expect(db.tryAcquireLease(name: "startup_backfill", owner: "app-1", ttlSeconds: 60, now: now + 10))
        // Releasing lets the second owner acquire.
        db.releaseLease(name: "startup_backfill", owner: "app-1")
        #expect(db.tryAcquireLease(name: "startup_backfill", owner: "server-2", ttlSeconds: 60, now: now + 11))
        // Expired lease can be taken over.
        #expect(db.tryAcquireLease(name: "startup_backfill", owner: "app-3", ttlSeconds: 60, now: now + 200))
    }
}
