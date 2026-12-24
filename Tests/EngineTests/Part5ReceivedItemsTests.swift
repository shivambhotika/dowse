import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Part 5 Received Items")
struct Part5ReceivedItemsTests {
    private func makeTempDB() throws -> (URL, BrainDatabase) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-p5-received-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        return (root, db)
    }

    @Test("Duplicate upload IDs record exactly once, and legacy uploads.json migrates cleanly")
    func deduplicationAndMigration() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ReceivedItemStore(database: db)
        let now = Date().timeIntervalSince1970
        #expect(store.record(uploadID: "up-1", fileName: "receipt.pdf", phoneID: "p1", phoneName: "My iPhone", byteSize: 4096, receivedAt: now))
        #expect(!store.record(uploadID: "up-1", fileName: "receipt-dup.pdf", phoneID: "p1", phoneName: "My iPhone", byteSize: 4096, receivedAt: now))
        #expect(store.existing(uploadID: "up-1")?.fileName == "receipt.pdf")
        #expect(store.existing(uploadID: "up-1")?.phoneName == "My iPhone")

        let legacyURL = root.appendingPathComponent("uploads.json")
        let encoded = try JSONEncoder().encode(["legacy-1": "photo.jpg", "up-1": "ignored.pdf"])
        try encoded.write(to: legacyURL)
        #expect(store.migrateLegacyUploadsJSON(from: legacyURL) == 1)
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
        #expect(store.existing(uploadID: "legacy-1")?.fileName == "photo.jpg")
        #expect(store.recent(withinDays: 7, limit: 10, now: now).count == 2)
    }
}
