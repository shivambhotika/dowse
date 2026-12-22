import Foundation
import Testing
@testable import Engine

@Suite("Phase 1 review fixes")
struct Phase1ReviewFixesTests {

    @Test("1. Shared file-type filter handles img, doc, code, screenshots for both kindFilter and typed kind:")
    func sharedFileTypeFilters() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-r1-kind-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)

        let files = [
            "photo_sunset.png",
            "Screenshot 2026-12-20.png",
            "notes.md",
            "helper.swift"
        ]
        for name in files {
            let url = root.appendingPathComponent(name)
            try writeTestFile(url, contents: "sample \(name) searchable token alpha")
            let record = try idStore.registerFile(at: url)
            try db.write { db in
                try db.execute(sql: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                    VALUES (?, ?, 0, ?, 5, ?)
                    """, arguments: [UUID().uuidString, record.id, "sample \(name) searchable token alpha", Date().timeIntervalSince1970])
            }
        }

        let unified = UnifiedSearch(database: db)
        let se = SearchEngine(database: db)
        let hs = HybridSearch(database: db, embeddings: DeterministicEmbeddingProvider())

        // Typed `kind:img` on UnifiedSearch
        let imgTyped = try await unified.search(query: "kind:img").hits
        #expect(imgTyped.count == 2)

        // kindFilter: "img" on UnifiedSearch
        let imgFilter = try await unified.search(query: "alpha", kindFilter: "img").hits
        #expect(imgFilter.count == 2)

        // SearchEngine `kind:doc` and `kind:code` and `kind:screenshots`
        #expect(try se.search(parsed: QueryFilterParser.parse("kind:doc")).count == 1)
        #expect(try se.search(parsed: QueryFilterParser.parse("kind:code")).count == 1)
        #expect(try se.search(parsed: QueryFilterParser.parse("kind:screenshots")).count == 1)

        // HybridSearch `kind:code`
        let hybridCode = try await hs.search(parsed: QueryFilterParser.parse("kind:code alpha"), limit: 10, includeVectorLeg: false).results
        #expect(hybridCode.map(\.fileName) == ["helper.swift"])
    }

    @Test("2. UnifiedSearch.passages finds the matching chunk on page 91 of 100")
    func passagesFindsPage91Of100() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-r1-p91-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)
        let pdf = root.appendingPathComponent("Documents/Long_Handbook.pdf")
        try FileManager.default.createDirectory(at: pdf.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeTestFile(pdf, contents: "fixture")
        let record = try idStore.registerFile(at: pdf)
        let now = Date().timeIntervalSince1970

        try db.write { db in
            for page in 1...100 {
                let text = page == 91
                    ? "Special clause: the renewal notice deadline is 31 January 2027."
                    : "Standard boilerplate text for page \(page) with no relevant terms."
                try db.execute(sql: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, page_number, created_at)
                    VALUES (?, ?, ?, ?, 10, ?, ?)
                    """, arguments: [UUID().uuidString, record.id, page - 1, text, page, now])
            }
        }

        let unified = UnifiedSearch(database: db)
        let passages = try await unified.passages(for: "renewal notice deadline", limit: 4)
        #expect(passages.contains { $0.pageNumber == 91 && $0.text.contains("31 January 2027") })
    }

    @Test("3. Ask questions do not turn 'today' or 'last week' into file-date filters while keeping kind:/in:")
    func askKeepsExplicitFiltersOnly() {
        let parsed = QueryFilterParser.parseExplicitFiltersOnly("What was due today in:Documents kind:pdf last week")
        #expect(parsed.folderFilter == "Documents")
        #expect(parsed.kindFilter == "pdf")
        #expect(parsed.modifiedAfter == nil)
        #expect(parsed.modifiedBefore == nil)
        #expect(parsed.freeText.lowercased().contains("today"))
        #expect(parsed.freeText.lowercased().contains("last week"))
    }

    @Test("4. CommandBarSelection tracks user-moved selection by ID and follows new best match otherwise")
    func stableSelectionHelper() {
        // User did not move selection -> always select new best result (index 0)
        let auto = CommandBarSelection.resolve(
            orderedIDs: ["b", "a", "c"],
            previousID: "a",
            userMovedSelection: false
        )
        #expect(auto.index == 0)
        #expect(auto.selectedID == "b")

        // User moved selection to "a" -> keep "a" selected even when it moves to index 1
        let sticky = CommandBarSelection.resolve(
            orderedIDs: ["b", "a", "c"],
            previousID: "a",
            userMovedSelection: true
        )
        #expect(sticky.index == 1)
        #expect(sticky.selectedID == "a")
    }

    @Test("5. ExtractiveAnswerGenerator keeps decimals intact and places citation before punctuation")
    func extractiveGeneratorFormatting() async throws {
        let chunks = [
            RetrievedChunk(chunkID: "c1", fileID: "f1", fileName: "Invoice.pdf", path: "/tmp/Invoice.pdf", text: "The total amount due is $1,234.50 for studio work.", pageNumber: 1),
            RetrievedChunk(chunkID: "c2", fileID: "f2", fileName: "Lease.pdf", path: "/tmp/Lease.pdf", text: "Written lease renewal notice is due by 31 January 2027.", pageNumber: 4)
        ]
        let out = try await ExtractiveAnswerGenerator().answer(question: "total amount and lease renewal", chunks: chunks)
        #expect(out.contains("$1,234.50"))
        #expect(out.contains("[1]."))
        #expect(out.contains("[2]."))
        #expect(!out.contains(". [1]"))
        #expect(!out.contains(". [2]"))
    }

    @Test("6. AskEngine compares day/month/year together and rejects wrong or ambiguous dates")
    func strictDateVerification() async throws {
        let chunk = RetrievedChunk(
            chunkID: "c1",
            fileID: "f1",
            fileName: "Lease.pdf",
            path: "/tmp/Lease.pdf",
            text: "Notice is due on 5 January 2027.",
            pageNumber: 4
        )
        // Reject "5 March 2027" when source says "5 January 2027"
        let wrongMonth = try await AskEngine(answerer: FixedTestAnswerer(output: "Notice is due on 5 March 2027 [1]."))
            .ask(question: "notice due") { _ in [chunk] }
        #expect(wrongMonth.outcome == .unanswerable)

        // Accept ISO equivalent "2027-01-05" for "5 January 2027"
        let isoMatch = try await AskEngine(answerer: FixedTestAnswerer(output: "Notice is due on 2027-01-05 [1]."))
            .ask(question: "notice due") { _ in [chunk] }
        guard case .answered = isoMatch.outcome else {
            Issue.record("Expected ISO date 2027-01-05 to match 5 January 2027, got \(isoMatch.outcome)")
            return
        }

        // Do not guess ambiguous slash date "05/01/2027"
        let ambiguous = try await AskEngine(answerer: FixedTestAnswerer(output: "Notice is due on 05/01/2027 [1]."))
            .ask(question: "notice due") { _ in [chunk] }
        #expect(ambiguous.outcome == .unanswerable)
    }

    @Test("7. Library SmartSpace filters before paging and reports accurate hasMore")
    func smartSpaceBeforePaging() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-r1-lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)
        let now = Date().timeIntervalSince1970

        // Insert 10 newer .txt files and 2 older .pdf files
        for i in 1...2 {
            let url = root.appendingPathComponent("old_\(i).pdf")
            try writeTestFile(url, contents: "pdf")
            let r = try idStore.registerFile(at: url)
            try db.write { db in
                try db.execute(sql: "UPDATE files SET modified_at = ? WHERE id = ?", arguments: [now - Double(100 + i), r.id])
            }
        }
        for i in 1...10 {
            let url = root.appendingPathComponent("new_\(i).txt")
            try writeTestFile(url, contents: "txt")
            let r = try idStore.registerFile(at: url)
            try db.write { db in
                try db.execute(sql: "UPDATE files SET modified_at = ? WHERE id = ?", arguments: [now - Double(i), r.id])
            }
        }

        let pdfSpace = SmartSpace.builtIns.first { $0.id == "pdfs" }!
        let unified = UnifiedSearch(database: db)
        let page1 = try await unified.browseLibrary(space: pdfSpace, query: "", offset: 0, limit: 1)
        #expect(page1.hits.count == 1)
        #expect(page1.hasMore == true)

        let page2 = try await unified.browseLibrary(space: pdfSpace, query: "", offset: 1, limit: 1)
        #expect(page2.hits.count == 1)
        #expect(page2.hasMore == false)
    }

    @Test("8. Single-file Inbox queues extraction for that file only and skips neighbours")
    func singleFileExtractionOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-r1-single-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("target.txt")
        let neighbour = root.appendingPathComponent("neighbour.txt")
        try writeTestFile(target, contents: "unique lighthouse beacon phrase")
        try writeTestFile(neighbour, contents: "secret neighbour phrase")

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)
        let coordinator = IndexingCoordinator(database: db, identityStore: idStore, throttleProbe: .system(), exclusions: .defaults)
        coordinator.installExtractionPipeline()

        _ = try coordinator.indexSingleFile(at: target)
        var processedCount = 0
        while processedCount < 10, try await coordinator.processNextJob() {
            processedCount += 1
        }
        #expect(processedCount >= 1)

        let targetHits = try await UnifiedSearch(database: db).search(query: "lighthouse beacon").hits
        #expect(targetHits.map(\.fileName) == ["target.txt"])

        let neighbourHits = try await UnifiedSearch(database: db).search(query: "secret neighbour").hits
        #expect(neighbourHits.isEmpty)
    }
}

private struct FixedTestAnswerer: AnswerGenerating {
    let output: String
    func answer(question: String, chunks: [RetrievedChunk]) async throws -> String { output }
}
