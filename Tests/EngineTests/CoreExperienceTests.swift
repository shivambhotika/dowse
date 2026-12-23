import Foundation
import GRDB
import Testing
@testable import Engine

@Suite("Core experience")
struct CoreExperienceTests {
    private func chunk(_ text: String, file: String = "Lease.pdf", id: String = "f1", page: Int? = nil) -> RetrievedChunk {
        RetrievedChunk(chunkID: id + "-c", fileID: id, fileName: file, path: "/tmp/\(file)", text: text, pageNumber: page)
    }

    // MARK: Blocking work

    @Test("Blocking work leaves Swift's thread pool free, and cancelling returns at once")
    func blockingWorkIsOffThePool() async throws {
        let jobs = ProcessInfo.processInfo.activeProcessorCount * 2
        let release = DispatchSemaphore(value: 0)
        let blocked = (0..<jobs).map { _ in Task { try await BlockingWork.run { release.wait() } } }
        // Would never finish if the blocked jobs were holding the cooperative threads.
        let sums = await withTaskGroup(of: Int.self) { group in
            for i in 0..<jobs { group.addTask { await Task.yield(); return i } }
            return await group.reduce(0, +)
        }
        #expect(sums == (0..<jobs).reduce(0, +))

        let started = ContinuousClock.now
        blocked.last?.cancel()
        await #expect(throws: CancellationError.self) { try await blocked.last?.value }
        #expect(ContinuousClock.now - started < .seconds(2))
        for _ in 0..<jobs { release.signal() }
        for task in blocked.dropLast() { try await task.value }
    }

    // MARK: Answer cards

    @Test("A value counts only when its own sentence is about what was asked")
    func answerNeedsMatchingSentence() {
        let text = "The current tenant paid a deposit of $900.00. Monthly rent is $1,450.00. The lease starts 1 February 2026 and expires 31 January 2027."
        #expect(AnswerCardExtractor.extract(query: "monthly rent", passages: [chunk(text)])?.value == "$1,450.00")
        #expect(AnswerCardExtractor.extract(query: "lease expiry", passages: [chunk(text)])?.value == "31 January 2027")
        #expect(AnswerCardExtractor.extract(query: "lease renewal", passages: [chunk(text)]) == nil)
        #expect(AnswerCardExtractor.extract(query: "boat rent", passages: [chunk(text)]) == nil)
    }

    @Test("Two different values that fit equally well give no card")
    func ambiguousAnswerIsWithheld() {
        let text = "Total for March is $20.00.\nTotal for April is $35.00."
        #expect(AnswerCardExtractor.extract(query: "total", passages: [chunk(text)]) == nil)
        #expect(AnswerCardExtractor.extract(query: "april total", passages: [chunk(text)])?.value == "$35.00")
    }

    @Test("A date wrapped onto the next line still belongs to its sentence")
    func wrappedLines() {
        let card = AnswerCardExtractor.extract(query: "lease renewal", passages: [chunk("Lease renewal notice is due by\n31 January 2027.")])
        #expect(card?.value == "31 January 2027")
        #expect(card?.label == "Renewal notice due")
    }

    @Test("A date that belongs to another event is never the answer")
    func claimedDates() {
        let ends = chunk("The lease ends on 30 April 2027 unless a renewal is agreed.", page: 5)
        let due = chunk("Lease renewal notice is due by 31 January 2027.", page: 4)
        #expect(AnswerCardExtractor.extract(query: "lease renewal", passages: [ends]) == nil)
        #expect(AnswerCardExtractor.extract(query: "lease renewal", passages: [ends, due])?.pageNumber == 4)
        let rival = chunk("Lease renewal is due by 28 February 2027.", page: 9)
        #expect(AnswerCardExtractor.extract(query: "lease renewal", passages: [due, rival]) == nil)
        #expect(AnswerCardExtractor.extract(query: "rent", passages: [chunk("Rent deposit is $900.00.")]) == nil)
    }

    @Test("Quoted answers leave out sentences about something else")
    func extractiveRelevance() async throws {
        let answer = try await ExtractiveAnswerGenerator().answer(question: "what is the dentist appointment date", chunks: [
            chunk("Your dentist appointment date is 12 February 2027."), chunk("Monthly rent is paid on the first of the month.")
        ])
        #expect(answer.contains("12 February 2027") && !answer.contains("rent"))
    }

    @Test("Sensitive names match whole words")
    func sensitiveWords() {
        #expect(!AnswerCardExtractor.isSensitiveDocument(fileName: "arbitration-shipping.pdf"))
        #expect(AnswerCardExtractor.isSensitiveDocument(fileName: "ITR_2025.pdf"))
        #expect(AnswerCardExtractor.isSensitiveDocument(fileName: "GSTR3B_March.pdf"))
        #expect(AnswerCardExtractor.isSensitiveDocument(fileName: "SampleDriversLicense.pdf"))
        let card = AnswerCardExtractor.extract(query: "total", passages: [chunk("Total is $5.00.")], sensitiveFileIDs: ["f1"])
        #expect(card?.isSensitive == true)
    }

    // MARK: Dates and conflicts

    @Test("Dates compare by meaning, not spelling")
    func datesNormalize() {
        for text in ["31 January 2027", "31st Jan 2027", "January 31, 2027", "2027-01-31"] {
            #expect(FactFinder.facts(in: "Due \(text).", kinds: [.date]).map(\.normalized) == ["2027-01-31"], "\(text)")
        }
    }

    @Test("Only answers to the question can conflict")
    func conflictsNeedTheQuestion() {
        func source(_ index: Int, _ file: String) -> AskResponse.Source {
            AskResponse.Source(index: index, chunkID: "c\(index)", fileName: file, path: "/tmp/\(file)", pageNumber: nil, mediaTimestampMs: nil)
        }
        let a = source(1, "a.txt"), b = source(2, "b.txt")
        let question = "when is the dentist appointment"
        func conflicts(_ first: String, _ second: String) -> Int {
            AskEngine.detectConflicts(question: question, sources: [(a, first), (b, second)]).count
        }
        #expect(conflicts("Dentist appointment 12 February 2027.", "Dentist appointment 19 February 2027.") == 2)
        #expect(conflicts("Dentist appointment 12 February 2027.", "Dentist appointment February 12, 2027.") == 0)
        #expect(conflicts("Dentist appointment 12 February 2027.", "Invoice sent 1 March 2026.") == 0)
    }

    // MARK: Filters

    @Test("Quoted filters keep file names whole, and remove cleanly")
    func quotedFilters() {
        let query = "today's kind:pdf in:\"Lease 2027.pdf\" rent today"
        let parsed = QueryFilterParser.parse(query)
        #expect(parsed.folderFilter == "Lease 2027.pdf")
        #expect(parsed.kindFilter == "pdf")
        #expect(QueryFilterParser.removing(filter: "in:lease 2027.pdf", from: query) == "today's kind:pdf rent today")
        #expect(QueryFilterParser.removing(filter: "today", from: query) == "today's kind:pdf in:\"Lease 2027.pdf\" rent")
        #expect(QueryFilterParser.folderFilter("Downloads") == "in:Downloads")
    }

    // MARK: Search helpers

    @Test("Typos are measured with swaps as one mistake")
    func typos() {
        #expect(UnifiedSearch.editDistance("reciept", "receipt", atMost: 2) == 1)
        #expect(UnifiedSearch.editDistance("lease", "phrase", atMost: 1) == nil)
    }

    @Test("Best-match reasons only name words that are really there")
    func honestReasons() {
        func hit(_ snippet: String) -> UnifiedSearch.Hit {
            UnifiedSearch.Hit(
                fileID: "f", chunkID: "c", fileName: "a.pdf", path: "/a.pdf", ext: "pdf", byteSize: 1, modifiedAt: 0,
                snippet: snippet, pageNumber: 4, lineStart: nil, mediaTimestampMs: nil, matchKind: "content", score: 1,
                isICloudOffloaded: false, category: "other", matchedConcepts: [], matchRanges: []
            )
        }
        #expect(BestMatchReason.describe(hit: hit("The lease renewal date"), query: "lease renewal") == "Page 4 mentions “lease renewal”")
        #expect(BestMatchReason.describe(hit: hit("The lease begins"), query: "lease renewal") == "Page 4 mentions “lease”")
    }

    // MARK: Do editor

    private func withLedger(_ body: (URL, ChoreExecutor) throws -> Void) throws {
        try withTemporaryWorkspace { root in
            let database = try BrainDatabase(path: root.appendingPathComponent("db.sqlite").path)
            let ledger = ActionLedger(database: database, snapshotRoot: root.appendingPathComponent("snapshots"))
            try body(root, ChoreExecutor(ledger: ledger))
        }
    }

    @Test("The edited names, ticks and new folder are what runs")
    func editorRunsWhatItShows() throws {
        try withLedger { root, executor in
            let files = ["a.txt", "b.txt"].map { root.appendingPathComponent($0) }
            for file in files { try writeTestFile(file) }
            let plan = ChorePlan.move(files: files, destination: root.appendingPathComponent("New"))
            var editor = DoChoreEditor(plan: plan, preview: try executor.preview(plan))
            #expect(editor.willCreateDestination)
            editor.toggleInclude(id: files[1].path)
            editor.updateProposedName(id: files[0].path, newName: "renamed.txt")
            #expect(editor.actionLabel == "Move 1 file")
            try executor.execute(editor, intentDescription: "test")
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("New/renamed.txt").path))
            #expect(FileManager.default.fileExists(atPath: files[1].path))
        }
    }

    @Test("Files in different folders are renamed where they are")
    func renameKeepsFolders() throws {
        try withLedger { root, executor in
            let files = ["one/a.txt", "two/a.txt"].map { root.appendingPathComponent($0) }
            for file in files { try writeTestFile(file) }
            var editor = DoChoreEditor(verb: "Rename", destination: root, rows: files.map { .init(sourceURL: $0, included: true, proposedName: "z.txt") })
            #expect(editor.warnings.isEmpty)
            try executor.execute(editor, intentDescription: "test")
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("one/z.txt").path))
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("two/z.txt").path))
            editor.updateProposedName(id: files[0].path, newName: "../escape.txt")
            #expect(!editor.canRun)
        }
    }

    @Test("Conflicts stop a chore, including ones that appear after the preview")
    func editorRefusesConflicts() throws {
        try withLedger { root, executor in
            let file = root.appendingPathComponent("a.txt")
            try writeTestFile(file, contents: "mine")
            let folder = root.appendingPathComponent("Folder")
            let editor = DoChoreEditor(verb: "Move", destination: folder, rows: [.init(sourceURL: file, included: true, proposedName: "a.txt")])
            #expect(editor.canRun)
            try writeTestFile(folder.appendingPathComponent("a.txt"), contents: "theirs")
            #expect(throws: ChoreExecutor.ValidationError.self) { try executor.execute(editor, intentDescription: "test") }
            #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "theirs")
        }
    }

    @Test("Zip has one editable output name and no false duplicate warnings")
    func zipOutput() throws {
        try withLedger { root, executor in
            let files = ["a.txt", "b.txt"].map { root.appendingPathComponent($0) }
            for file in files { try writeTestFile(file) }
            let plan = ChorePlan.zip(files: files, output: root.appendingPathComponent("Out.zip"))
            var editor = DoChoreEditor(plan: plan, preview: try executor.preview(plan))
            #expect(editor.warnings.isEmpty)
            #expect(editor.destination.path == root.path)
            editor.updateOutputName("Better.zip")
            try executor.execute(editor, intentDescription: "test")
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Better.zip").path))
        }
    }

    @Test("Output names are kept exactly as typed")
    func outputNames() async throws {
        let files = [URL(fileURLWithPath: "/tmp/a.pdf")]
        for (request, expected) in [("zip as Tax Papers", "Tax Papers.zip"), ("merge pdfs as \"Lease 2027.pdf\"", "Lease 2027.pdf"),
                                    ("merge pdfs as one pdf", "Merged.pdf"), ("zip these", "Archive.zip")] {
            let plan = try await RuleBasedChorePlanner().plan(request: request, candidateFiles: files)
            switch plan {
            case .zip(_, let output), .mergePDFs(_, let output): #expect(output.lastPathComponent == expected, "\(request)")
            default: Issue.record("No plan for \(request)")
            }
        }
    }

    // MARK: Matches and Inbox

    @Test("Stepping finds every matching page, and skipped files don't hide newer suggestions")
    func matchesAndTriage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("core-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try BrainDatabase(path: root.appendingPathComponent("db.sqlite").path)
        try await database.queue.write { db in
            for n in 0..<30 {
                try db.execute(sql: """
                    INSERT INTO files (id, volume_uuid, file_inode, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, 'v', ?, ?, ?, 'pdf', 1, 0, ?, 0)
                    """, arguments: ["f\(n)", n, "/Users/x/Downloads/resume \(n).pdf", "resume \(n).pdf", Double(100 - n)])
                try db.execute(sql: "INSERT INTO file_entities (file_id, category, entity_type, entity_value, created_at) VALUES (?, 'resume', 'doc_type', 'resume', 0)", arguments: ["f\(n)"])
            }
            for (index, text) in ["lease and renewal", "nothing here", "renewal of the lease", "lease only"].enumerated() {
                try db.execute(sql: "INSERT INTO chunks (id, file_id, chunk_index, text_content, page_number, token_count, created_at) VALUES (?, 'f0', ?, ?, ?, 3, 0)",
                               arguments: ["c\(index)", index, text, index + 1])
            }
        }
        let found = await UnifiedSearch(database: database).matches(in: "f0", for: "lease renewal")
        #expect(found.map(\.pageNumber) == [1, 3])

        let skipped = Set((0..<20).map { "f\($0)" })
        let suggestions = ProactiveEngine(database: database).inboxTriageSuggestions(limit: 5, excludingIDs: skipped)
        #expect(suggestions.map(\.fileID) == ["f20", "f21", "f22", "f23", "f24"])
    }
}
