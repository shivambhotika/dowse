import Foundation
import Testing
@testable import Engine

@Suite("Phase 1 foundation fixes")
struct Phase1FoundationTests {

    @Test("1. UnifiedSearch applies folder and date filters and supports filter-only queries")
    func unifiedSearchFiltersAndFilterOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-p1-filters-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)

        let dlDir = root.appendingPathComponent("Downloads")
        let docDir = root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)

        let dlPDF = dlDir.appendingPathComponent("Lease_Summary.pdf")
        let docPDF = docDir.appendingPathComponent("Lease_Archive.pdf")
        try writeTestFile(dlPDF, contents: "lease")
        try writeTestFile(docPDF, contents: "lease")
        let rDL = try idStore.registerFile(at: dlPDF)
        let rDoc = try idStore.registerFile(at: docPDF)

        // Make docPDF older than 30 days
        let oldTime = Date().addingTimeInterval(-40 * 86_400).timeIntervalSince1970
        try db.write { db in
            try db.execute(sql: "UPDATE files SET modified_at = ? WHERE id = ?", arguments: [oldTime, rDoc.id])
        }

        let unified = UnifiedSearch(database: db)

        // Filter-only query `in:Downloads`
        let filterOnlyParsed = QueryFilterParser.parse("in:Downloads")
        let dlHits = try await unified.search(parsed: filterOnlyParsed, limit: 20).hits
        #expect(dlHits.contains { $0.fileID == rDL.id })
        #expect(!dlHits.contains { $0.fileID == rDoc.id })

        // Combined folder + date filter
        let combinedParsed = QueryFilterParser.parse("kind:pdf in:Downloads last week lease")
        let combinedHits = try await unified.search(parsed: combinedParsed, limit: 20).hits
        #expect(combinedHits.map(\.fileID) == [rDL.id])
    }

    @Test("4. UnifiedSearch.passages returns full chunk text rather than 180-char snippets")
    func unifiedSearchFullPassages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-p1-passages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)
        let file = root.appendingPathComponent("Documents/Apartment Lease.pdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeTestFile(file, contents: "fixture")
        let record = try idStore.registerFile(at: file)

        let filler = String(repeating: "Standard residential tenancy clause concerning utilities and maintenance. ", count: 5)
        let fullText = filler + "Written renewal notice is due by 31 January 2027. Monthly rent is $1,234.50."
        let now = Date().timeIntervalSince1970
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, page_number, created_at)
                VALUES (?, ?, 0, ?, 60, 4, ?)
                """, arguments: [UUID().uuidString, record.id, fullText, now])
        }

        let unified = UnifiedSearch(database: db)
        let passages = try await unified.passages(for: "lease renewal", limit: 4)
        #expect(!passages.isEmpty)
        let first = passages[0]
        #expect(first.pageNumber == 4)
        #expect(first.text.contains("31 January 2027"))
        #expect(first.text.contains("$1,234.50"))
        #expect(first.text.count > 200)
        #expect(!first.text.hasPrefix("Matched filename:"))
    }

    @Test("5. AskEngine.splitSentences handles decimals, abbreviations, and filenames")
    func splitSentencesHandlesDecimalsAndAbbreviations() {
        let s1 = AskEngine.splitSentences("The total due is $1,234.50 [1]. Next payment is on 5 January 2027 [2].")
        #expect(s1.count == 2)
        #expect(s1[0] == "The total due is $1,234.50 [1].")
        #expect(s1[1] == "Next payment is on 5 January 2027 [2].")

        let s2 = AskEngine.splitSentences("See Apartment Lease.pdf, p. 4 for details [1]. Dr. Rao signed it [1].")
        #expect(s2.count == 2)
        #expect(s2[0] == "See Apartment Lease.pdf, p. 4 for details [1].")
        #expect(s2[1] == "Dr. Rao signed it [1].")
    }

    @Test("6. AskEngine drops sentences whose numbers, dates, or amounts are absent from cited passages")
    func askEngineCitationFactSupport() async throws {
        let chunk = RetrievedChunk(
            chunkID: "c1",
            fileID: "f1",
            fileName: "Invoice.pdf",
            path: "/tmp/Invoice.pdf",
            text: "Studio North Invoice total due is ₹24,800.50 on 5 January 2027.",
            pageNumber: 1
        )
        let mixedAnswerer = FixedAnswerer(output: "The invoice total is 24800.50 [1]. A late fee of $999.00 applies [1].")
        let engine = AskEngine(answerer: mixedAnswerer)
        let response = try await engine.ask(question: "invoice total") { _ in [chunk] }
        guard case .answered(let answer) = response.outcome else {
            Issue.record("Expected answered outcome, got \(response.outcome)")
            return
        }
        #expect(answer.sentences.count == 1)
        #expect(answer.sentences[0].text.contains("24800.50"))
    }

    @Test("7. ChorePlanner parses compress percentage, preserves rename case, and protects extension")
    func chorePlannerFixes() async throws {
        let planner = RuleBasedChorePlanner()
        let img = URL(fileURLWithPath: "/tmp/IMG_001.jpg")

        // "compress to 80%" must parse 80, not default 60
        let compressPlan = try await planner.plan(request: "compress to 80%", candidateFiles: [img])
        if case .compressImages(_, let quality, _) = compressPlan {
            #expect(quality == 80)
        } else {
            Issue.record("Expected compressImages(quality: 80), got \(String(describing: compressPlan))")
        }

        // "rename IMG to Trip" preserves case and matches IMG_001.jpg
        let renamePlan = try await planner.plan(request: "rename IMG to Trip", candidateFiles: [img])
        if case .rename(_, let pattern) = renamePlan {
            #expect(pattern.apply(to: "IMG_001.jpg") == "Trip_001.jpg")
        } else {
            Issue.record("Expected rename plan, got \(String(describing: renamePlan))")
        }

        // Renaming must never alter the file extension
        let extPattern = RenamePattern(kind: .findReplace(find: "pdf", replace: "txt"))
        #expect(extPattern.apply(to: "report_pdf.pdf") == "report_txt.pdf")
        #expect(extPattern.apply(to: "notes.pdf") == nil)
    }

    @Test("9. FileIdentityStore registers a single file without watching its parent folder")
    func singleFileIndexDoesNotWatchParent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-p1-single-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("only_me.txt")
        let sibling = root.appendingPathComponent("ignore_me.txt")
        try writeTestFile(target, contents: "hello")
        try writeTestFile(sibling, contents: "world")

        let db = try BrainDatabase(path: root.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)
        let record = try idStore.registerFile(at: target)
        #expect(record.fileName == "only_me.txt")
        let count = try SearchEngine(database: db).searchableFileCount()
        #expect(count == 1)
    }
}

private struct FixedAnswerer: AnswerGenerating {
    let output: String
    func answer(question: String, chunks: [RetrievedChunk]) async throws -> String { output }
}
