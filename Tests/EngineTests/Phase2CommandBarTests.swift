import Foundation
import Testing
@testable import Engine

@Suite("Phase 2 Command Bar helpers")
struct Phase2CommandBarTests {

    @Test("AnswerCardExtractor extracts verified renewal date, amount, and reference without guessing")
    func answerCardExtraction() {
        let lease = RetrievedChunk(
            chunkID: "c1", fileID: "f1", fileName: "Apartment Lease.pdf",
            path: "/tmp/Documents/Apartment Lease.pdf",
            text: "Written renewal notice is due by 31 January 2027. Monthly rent is $1,234.50.",
            pageNumber: 4
        )
        let dateCard = AnswerCardExtractor.extract(query: "lease renewal", passages: [lease])
        #expect(dateCard?.label == "Renewal notice due")
        #expect(dateCard?.value == "31 January 2027")
        #expect(dateCard?.pageNumber == 4)
        #expect(dateCard?.isSensitive == false)

        let amountCard = AnswerCardExtractor.extract(query: "monthly rent amount", passages: [lease])
        #expect(amountCard?.value == "$1,234.50")

        // Uncertain / non-fact query returns nil (never guesses)
        let none = AnswerCardExtractor.extract(query: "blue sailboat", passages: [lease])
        #expect(none == nil)
    }

    @Test("Sensitive documents are excluded from recents and redacted on answer cards")
    func sensitiveDocumentPrivacy() {
        #expect(AnswerCardExtractor.isSensitiveDocument(fileName: "Passport_Scan.pdf", category: "id_proof") == true)
        #expect(AnswerCardExtractor.isSensitiveDocument(fileName: "1Password Emergency Kit.pdf") == true)
        #expect(AnswerCardExtractor.isSensitiveDocument(fileName: "Bank_Cheque.jpeg", category: "bank_doc") == true)
        #expect(AnswerCardExtractor.isSensitiveDocument(fileName: "Tax_Return_2026.pdf", category: "tax_return") == true)
        #expect(AnswerCardExtractor.isSensitiveDocument(fileName: "Apartment Lease.pdf", category: "contract") == false)

        let sensitive = RetrievedChunk(
            chunkID: "s1", fileID: "sf1", fileName: "Passport_Scan.pdf",
            path: "/tmp/Documents/Passport_Scan.pdf",
            text: "Expiry date: 14 March 2027.",
            pageNumber: 1
        )
        let card = AnswerCardExtractor.extract(query: "passport expiry", passages: [sensitive])
        #expect(card?.isSensitive == true)
    }

    @Test("FriendlyLocation formats relative folders cleanly")
    func friendlyLocations() {
        let now = Date()
        let yesterday = now.addingTimeInterval(-86_400).timeIntervalSince1970
        let today = now.timeIntervalSince1970
        #expect(FriendlyLocation.format(path: "/tmp/Downloads/Report.pdf", modifiedAt: today, now: now) == "Downloads, today")
        #expect(FriendlyLocation.format(path: "/tmp/Downloads/Report.pdf", modifiedAt: yesterday, now: now) == "Downloads, yesterday")
    }

    @Test("AskEngine shows only cited sources and detects conflicting dates")
    func askCitedOnlyAndConflicts() async throws {
        let c1 = RetrievedChunk(chunkID: "c1", fileID: "f1", fileName: "Lease_v1.pdf", path: "/tmp/Lease_v1.pdf", text: "Renewal notice due 31 January 2027.", pageNumber: 4)
        let c2 = RetrievedChunk(chunkID: "c2", fileID: "f2", fileName: "Lease_v2.pdf", path: "/tmp/Lease_v2.pdf", text: "Renewal notice due 15 February 2027.", pageNumber: 4)
        let c3 = RetrievedChunk(chunkID: "c3", fileID: "f3", fileName: "Unused.pdf", path: "/tmp/Unused.pdf", text: "Unrelated clause.", pageNumber: 1)

        let engine = AskEngine(answerer: Phase2Answerer(output: "V1 says 31 January 2027 [1]. V2 says 15 February 2027 [2]."))
        let res = try await engine.ask(question: "renewal notice") { _ in [c1, c2, c3] }
        guard case .answered(let answer) = res.outcome else {
            Issue.record("Expected answered, got \(res.outcome)")
            return
        }
        // Only cited sources [1] and [2] appear — Unused.pdf [3] is omitted!
        #expect(answer.sources.map(\.index) == [1, 2])
        #expect(answer.conflicts.count == 2)
    }

    @Test("DoChoreEditor updates counts, detects duplicate names, and produces specific undo labels")
    func doChoreEditorBehavior() {
        let dest = URL(fileURLWithPath: "/tmp/Finance", isDirectory: true)
        var editor = DoChoreEditor(
            verb: "Rename",
            destination: dest,
            rows: [
                .init(sourceURL: URL(fileURLWithPath: "/tmp/a.pdf"), included: true, proposedName: "inv_1.pdf", warning: nil),
                .init(sourceURL: URL(fileURLWithPath: "/tmp/b.pdf"), included: true, proposedName: "inv_2.pdf", warning: nil)
            ]
        )
        #expect(editor.includedCount == 2)
        #expect(editor.specificUndoLabel == "Undo renaming 2 files")
        #expect(editor.warnings.isEmpty)

        // Duplicate target name triggers warning
        editor.updateProposedName(id: "/tmp/b.pdf", newName: "inv_1.pdf")
        #expect(!editor.warnings.isEmpty)
        #expect(editor.rows[1].warning != nil)

        // Unchecking resolves conflict and updates count + undo label
        editor.toggleInclude(id: "/tmp/b.pdf")
        #expect(editor.includedCount == 1)
        #expect(editor.specificUndoLabel == "Undo renaming 1 file")
        #expect(editor.warnings.isEmpty)
    }
}

private struct Phase2Answerer: AnswerGenerating {
    let output: String
    func answer(question: String, chunks: [RetrievedChunk]) async throws -> String { output }
}
