import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Phase 6 Collections, Shelf, and Suggested Rules")
struct Phase6OrganiseTests {
    private func makeDB() throws -> (BrainDatabase, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-p6o-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: dir.appendingPathComponent("brain.sqlite").path)
        return (db, dir)
    }

    @Test("Collections survive rename, move, and flag missing files as unavailable")
    func collectionsSurviveRenameAndMove() throws {
        let (db, dir) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        try db.queue.write { c in
            try c.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('doc-1', 1, 'vol1', '/tmp/a.pdf', 'a.pdf', 'pdf', 100, 100, 100, 0)
                """)
        }

        let store = CollectionStore(database: db)
        let col = try #require(store.create(name: "Tax 2026"))
        store.add(fileID: "doc-1", to: col.id)

        // Rename & move the file on disk (same Dowse file ID).
        try db.queue.write { c in
            try c.execute(sql: "UPDATE files SET file_name = 'tax-final.pdf', current_path = '/tmp/Archive/tax-final.pdf' WHERE id = 'doc-1'")
        }
        var members = store.members(of: col.id)
        #expect(members.count == 1)
        #expect(members[0].fileName == "tax-final.pdf")
        #expect(members[0].isAvailable)

        // Mark deleted -> remains visible as unavailable.
        try db.queue.write { c in
            try c.execute(sql: "UPDATE files SET is_deleted = 1 WHERE id = 'doc-1'")
        }
        members = store.members(of: col.id)
        #expect(members.count == 1)
        #expect(!members[0].isAvailable)
    }

    @Test("FileShelf persists across instances and clears cleanly")
    func shelfPersistence() throws {
        let (db, dir) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("brain.sqlite").path

        let shelf1 = FileShelfStore(database: db)
        shelf1.add(fileID: "f1")
        shelf1.add(fileID: "f2")
        shelf1.add(fileID: "f1") // duplicate ignored
        #expect(shelf1.count == 2)

        let db2 = try BrainDatabase(path: path)
        let shelf2 = FileShelfStore(database: db2)
        #expect(shelf2.listIDs() == ["f1", "f2"])
        shelf2.remove(fileID: "f1")
        #expect(shelf2.listIDs() == ["f2"])
        shelf2.clear()
        #expect(shelf2.count == 0)
    }

    @Test("RuleSuggestionEngine ignores undone moves, sensitive docs, protected folders, and dismissals")
    func ruleSuggestionSafety() throws {
        let (db, dir) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = RuleSuggestionEngine(database: db)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let moves: [RuleSuggestionEngine.MoveRecord] = [
            .init(fileName: "inv1.pdf", destinationPath: "/Users/t/Finance/inv1.pdf", movedAt: now.timeIntervalSince1970 - 100),
            .init(fileName: "inv2.pdf", destinationPath: "/Users/t/Finance/inv2.pdf", movedAt: now.timeIntervalSince1970 - 200),
            .init(fileName: "inv3.pdf", destinationPath: "/Users/t/Finance/inv3.pdf", movedAt: now.timeIntervalSince1970 - 300, isReverted: true)
        ]
        // Only 2 non-reverted -> no suggestion yet.
        #expect(engine.suggest(from: moves, now: now) == nil)

        // Add 3rd non-reverted move -> suggests rule.
        let withThree = moves + [.init(fileName: "inv4.pdf", destinationPath: "/Users/t/Finance/inv4.pdf", movedAt: now.timeIntervalSince1970 - 400)]
        let s = try #require(engine.suggest(from: withThree, now: now))
        #expect(s.matchCount == 3)
        #expect(s.fileExtension == "pdf")

        // Protected folder blocks suggestion.
        #expect(engine.suggest(from: withThree, protectedFolders: ["/Users/t/Finance"], now: now) == nil)

        // Dismissal persists.
        engine.dismiss(signature: s.signature)
        #expect(engine.suggest(from: withThree, now: now) == nil)

        // Sensitive docs never trigger suggestions.
        let sensitiveMoves = (1...4).map {
            RuleSuggestionEngine.MoveRecord(fileName: "passport-\($0).pdf", destinationPath: "/Users/t/ID/p\($0).pdf", movedAt: now.timeIntervalSince1970 - 100, isSensitive: true)
        }
        #expect(engine.suggest(from: sensitiveMoves, now: now) == nil)
    }
}
