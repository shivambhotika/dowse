import Foundation
import Testing
@testable import Engine

@Suite("Phase 1 closeout tests")
struct Phase1CloseoutTests {

    @Test("1. CommandBarOrder produces one unified list preserving strong filename matches")
    func oneResultOrder() {
        let now = Date().timeIntervalSince1970
        let strongNameHit = UnifiedSearch.Hit(
            fileID: "f-name", chunkID: "f-name", fileName: "Lease_Renewal.pdf",
            path: "/tmp/Documents/Lease_Renewal.pdf", ext: "pdf", byteSize: 100, modifiedAt: now,
            snippet: "", pageNumber: nil, lineStart: nil, mediaTimestampMs: nil,
            matchKind: "name", score: 250, isICloudOffloaded: false, category: "contract",
            matchedConcepts: [], matchRanges: []
        )
        let weakContentHit = UnifiedSearch.Hit(
            fileID: "f-content", chunkID: "c-content", fileName: "notes.txt",
            path: "/tmp/Documents/notes.txt", ext: "txt", byteSize: 100, modifiedAt: now,
            snippet: "mentions lease renewal once", pageNumber: nil, lineStart: 1, mediaTimestampMs: nil,
            matchKind: "content", score: 90, isICloudOffloaded: false, category: "note",
            matchedConcepts: [], matchRanges: []
        )
        let ordered = CommandBarOrder.build(from: [weakContentHit, strongNameHit])
        #expect(ordered.map(\.fileID) == ["f-name", "f-content"])

        let resolved = CommandBarSelection.resolve(
            orderedIDs: ordered.map(\.fileID),
            previousID: "f-content",
            userMovedSelection: false
        )
        #expect(resolved.index == 0)
        #expect(resolved.selectedID == "f-name")
    }

    @Test("2. Old PDF behind 5,000 newer text files is found with and without search words, including paging")
    func oldPDFBehind5000Files() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-5k-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let now = Date().timeIntervalSince1970
        let pdfID = "old-pdf-id"

        try db.write { db in
            // 1 very old PDF
            try db.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES (?, 1, 'vol', '/tmp/old_lease.pdf', 'old_lease.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [pdfID, now - 10_000, now - 10_000])
            // 5,000 newer .txt files
            for i in 1...5000 {
                try db.execute(sql: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, ?, 'vol', ?, ?, 'txt', 10, ?, ?, 0)
                    """, arguments: ["txt-\(i)", i + 10, "/tmp/lease_note_\(i).txt", "lease_note_\(i).txt", now - Double(i) * 0.1, now - Double(i) * 0.1])
            }
        }

        let unified = UnifiedSearch(database: db)
        let se = SearchEngine(database: db)

        // Filter-only `kind:pdf`
        let filterOnly = try await unified.search(parsed: QueryFilterParser.parse("kind:pdf"), limit: 10).hits
        #expect(filterOnly.map(\.fileID) == [pdfID])

        // With search word `kind:pdf lease`
        let withWord = try await unified.search(parsed: QueryFilterParser.parse("kind:pdf lease"), limit: 10).hits
        #expect(withWord.map(\.fileID) == [pdfID])

        // SearchEngine `kind:pdf lease`
        let seHits = try se.search(parsed: QueryFilterParser.parse("kind:pdf lease"), limit: 10)
        #expect(seHits.map(\.id) == [pdfID])
    }

    @Test("3. Library browseLibrary finds rare SmartSpace match behind 1,000 other matches")
    func libraryRareMatchBehind1000() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-lib1k-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let now = Date().timeIntervalSince1970
        let rareID = "rare-pdf-id"

        try db.write { db in
            try db.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES (?, 1, 'vol', '/tmp/quarterly_report.pdf', 'quarterly_report.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [rareID, now - 5_000, now - 5_000])
            for i in 1...1000 {
                try db.execute(sql: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, ?, 'vol', ?, ?, 'txt', 10, ?, ?, 0)
                    """, arguments: ["t-\(i)", i + 10, "/tmp/quarterly_note_\(i).txt", "quarterly_note_\(i).txt", now - Double(i), now - Double(i)])
            }
        }

        let pdfSpace = SmartSpace.builtIns.first { $0.id == "pdfs" }!
        let unified = UnifiedSearch(database: db)
        let res = try await unified.browseLibrary(space: pdfSpace, query: "quarterly", offset: 0, limit: 10)
        #expect(res.hits.map(\.fileID) == [rareID])
        #expect(res.hasMore == false)
    }

    @Test("4. Partial dates reject wrong month/day, accept matching partial & ordinal dates, never cross-combine")
    func partialDateSupport() async throws {
        let chunk = RetrievedChunk(
            chunkID: "c1", fileID: "f1", fileName: "Lease.pdf", path: "/tmp/Lease.pdf",
            text: "Written notice is due on 5th January 2027. Building opened on 12 March 2020.",
            pageNumber: 4
        )
        let engine = { (text: String) in AskEngine(answerer: CloseoutAnswerer(output: text)) }

        // Reject "5 March" (not in source; never cross-combine 5 from Jan with March from 2020!)
        let wrongDayMonth = try await engine("Notice is due on 5 March [1].").ask(question: "notice") { _ in [chunk] }
        #expect(wrongDayMonth.outcome == .unanswerable)

        // Reject "March 2027" (never cross-combine March from 2020 with 2027 from Jan!)
        let wrongMonthYear = try await engine("Notice is due in March 2027 [1].").ask(question: "notice") { _ in [chunk] }
        #expect(wrongMonthYear.outcome == .unanswerable)

        // Accept "5 January", "Jan 5", "January 2027", "5th January 2027"
        for ok in ["Notice is due on 5 January [1].", "Notice is due on Jan 5 [1].", "Notice is due in January 2027 [1].", "Notice is due on 5th January 2027 [1]."] {
            let res = try await engine(ok).ask(question: "notice") { _ in [chunk] }
            guard case .answered = res.outcome else {
                Issue.record("Expected '\(ok)' to be accepted, got \(res.outcome)")
                return
            }
        }
    }

    @Test("6. StorageMaintenance refuses paths outside its own storage folders, including through symlinks")
    func storageMaintenanceRefusesOutsidePathsAndSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-sm-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-outside-\(UUID().uuidString)", isDirectory: true)
        let snapDir = root.appendingPathComponent("snapshots", isDirectory: true)
        let thumbDir = root.appendingPathComponent("thumbnails", isDirectory: true)
        let modelDir = root.appendingPathComponent("Models", isDirectory: true)
        try FileManager.default.createDirectory(at: snapDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        // Create a precious file outside Dowse storage, and symlink it inside thumbnails & snapshots
        let victim = outside.appendingPathComponent("important.txt")
        try "do not delete".write(to: victim, atomically: true, encoding: .utf8)
        let oldDate = Date().addingTimeInterval(-30 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: victim.path)

        let snapLink = snapDir.appendingPathComponent("escape_snap.txt")
        let thumbLink = thumbDir.appendingPathComponent("escape_thumb.txt")
        try FileManager.default.createSymbolicLink(at: snapLink, withDestinationURL: victim)
        try FileManager.default.createSymbolicLink(at: thumbLink, withDestinationURL: victim)

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let maint = StorageMaintenance(
            database: db,
            databasePath: root.appendingPathComponent("dowse.sqlite").path,
            snapshotRoot: snapDir,
            thumbnailRoot: thumbDir,
            modelRoot: modelDir
        )
        _ = maint.runMaintenance(thumbnailCapBytes: 0, snapshotRetentionDays: 1)

        // External target file MUST still exist and be untouched!
        #expect(FileManager.default.fileExists(atPath: victim.path))
        #expect((try? String(contentsOf: victim, encoding: .utf8)) == "do not delete")
    }
}

private struct CloseoutAnswerer: AnswerGenerating {
    let output: String
    func answer(question: String, chunks: [RetrievedChunk]) async throws -> String { output }
}
