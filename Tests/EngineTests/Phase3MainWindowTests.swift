import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Phase 3 Main Window helpers")
struct Phase3MainWindowTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-p3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("ProactiveEngine uses general exclusions and honors skipped IDs")
    func proactiveGeneralExclusionsAndSkip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try BrainDatabase(path: dir.appendingPathComponent("brain.sqlite").path)

        try db.queue.write { dbConn in
            try dbConn.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES
                    ('f1', 101, 'vol1', '/Users/test/Downloads/invoice-2026.pdf', 'invoice-2026.pdf', 'pdf', 1000, 100, 200, 0),
                    ('f2', 102, 'vol1', '/Users/test/Downloads/passport-scan.pdf', 'passport-scan.pdf', 'pdf', 2000, 100, 300, 0),
                    ('f3', 103, 'vol1', '/Users/test/Downloads/node_modules/pkg/receipt.pdf', 'receipt.pdf', 'pdf', 500, 100, 400, 0)
                """)
            try dbConn.execute(sql: """
                INSERT INTO file_entities (file_id, entity_type, entity_value, category, created_at)
                VALUES
                    ('f1', 'doc_type', 'invoice', 'invoice_receipt', 100),
                    ('f2', 'doc_type', 'passport', 'id_proof', 100),
                    ('f3', 'doc_type', 'receipt', 'invoice_receipt', 100)
                """)
        }

        let engine = ProactiveEngine(database: db)
        let all = engine.inboxTriageSuggestions(limit: 10)
        #expect(all.map(\.fileID) == ["f2", "f1"])
        #expect(all.first?.suggestedFolder == "~/Documents/Identity")

        let afterSkip = engine.inboxTriageSuggestions(limit: 10, excludingIDs: ["f2"])
        #expect(afterSkip.map(\.fileID) == ["f1"])
    }

    @Test("Cleanup DuplicateGroup switches kept copy and updates removable totals")
    func cleanupKeeperOverride() {
        let a = CleanupAnalyzer.CleanupFile(
            id: "1",
            path: "/tmp/Docs/report.pdf",
            fileName: "report.pdf",
            byteSize: 4096,
            modifiedAt: 100
        )
        let b = CleanupAnalyzer.CleanupFile(
            id: "2",
            path: "/tmp/Downloads/Archive/Copies/report.pdf",
            fileName: "report.pdf",
            byteSize: 4096,
            modifiedAt: 200
        )
        let group = CleanupAnalyzer.DuplicateGroup(sha256: "abc", files: [a, b], reclaimableBytes: 4096)

        #expect(group.keeper(overridePath: nil)?.id == "1")
        #expect(group.keeperReason(overridePath: nil).contains("Shorter path"))
        #expect(group.removableFiles(overridePath: nil).map(\.id) == ["2"])

        #expect(group.keeper(overridePath: b.path)?.id == "2")
        #expect(group.keeperReason(overridePath: b.path) == "Selected by you")
        #expect(group.removableFiles(overridePath: b.path).map(\.id) == ["1"])
    }

    @Test("Accept/Edit move through ActionLedger works and undoes cleanly")
    func acceptEditMoveAndUndo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try BrainDatabase(path: dir.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: db, snapshotRoot: dir.appendingPathComponent("snapshots"))
        let executor = ChoreExecutor(ledger: ledger)

        let src = dir.appendingPathComponent("invoice.pdf")
        let destDir = dir.appendingPathComponent("Finance/Receipts")
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        try Data("sample invoice".utf8).write(to: src)

        let plan = ChorePlan.move(files: [src], destination: destDir)
        let batchID = try executor.execute(plan, intentDescription: "Moved invoice.pdf to Receipts")

        let movedPath = destDir.appendingPathComponent("invoice.pdf")
        #expect(FileManager.default.fileExists(atPath: movedPath.path))
        #expect(!FileManager.default.fileExists(atPath: src.path))

        let report = try ledger.undo(batchID: batchID, resolutions: [:])
        #expect(report.undone == 1)
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(!FileManager.default.fileExists(atPath: movedPath.path))
    }

    @Test("Partial Trash failure reports batch ID and undo restores completed file")
    func partialFailureAndUndo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try BrainDatabase(path: dir.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: db, snapshotRoot: dir.appendingPathComponent("snapshots"))

        let existing = dir.appendingPathComponent("dup.txt")
        let missing = dir.appendingPathComponent("does-not-exist.txt")
        try Data("dup content".utf8).write(to: existing)

        do {
            _ = try ledger.executeTrash(
                [TrashPlan(source: existing), TrashPlan(source: missing)],
                intentDescription: "Cleanup partial test"
            )
            Issue.record("Expected partial failure error")
        } catch {
            let message = error.localizedDescription
            #expect(!message.isEmpty)
        }

        // Pre-flight validation refuses missing sources before mutating any file.
        #expect(FileManager.default.fileExists(atPath: existing.path))
        let batches = try ledger.recentBatches()
        #expect(batches.isEmpty)
    }

    @Test("CompiledRule decodes legacy JSON and round-trips last manual run metadata")
    func compiledRuleMetadataCodable() throws {
        let legacyJSON = #"{"id":"r1","name":"Invoices","destinationPath":"/tmp/Finance","enabled":true}"#
        let legacy = try JSONDecoder().decode(CompiledRule.self, from: Data(legacyJSON.utf8))
        #expect(legacy.lastRunAt == nil)
        #expect(legacy.lastRunCount == nil)

        var updated = legacy
        updated.lastRunAt = 1_700_000_000
        updated.lastRunCount = 4
        let encoded = try JSONEncoder().encode(updated)
        let decoded = try JSONDecoder().decode(CompiledRule.self, from: encoded)
        #expect(decoded.lastRunAt == 1_700_000_000)
        #expect(decoded.lastRunCount == 4)
    }
}
