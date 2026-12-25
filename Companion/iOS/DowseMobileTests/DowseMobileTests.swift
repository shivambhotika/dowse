import XCTest
import SwiftUI
import UniformTypeIdentifiers
@testable import DowseMobile

@MainActor
final class DowseMobileTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-ios-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func essential(_ id: String, name: String, category: String = "other") -> EssentialFile {
        EssentialFile(
            fileID: id,
            fileName: name,
            path: "/tmp/\(name)",
            ext: (name as NSString).pathExtension,
            byteSize: 3,
            modifiedAt: 1,
            category: category,
            printedDate: nil,
            isICloudOffloaded: false
        )
    }

    func testSampleFilesAnswerLikeAMac() async throws {
        let client = DowseCompanionClient()
        client.startSample()
        let found = try await client.search(query: "insurance")
        XCTAssertEqual(found.results.first?.fileName, "Car insurance.pdf")
        let bills = try await client.search(query: "bills due")
        XCTAssertEqual(bills.results.first?.fileName, "Electricity bill.pdf")
        let coming = try await client.fetchComingUp()
        XCTAssertEqual(coming.first.map { DueWords.countdown($0.isoDate) }, "4 days")
        for (question, name) in ["When does my lease renew?": "Flat lease.pdf", "What bills are due this month?": "Electricity bill.pdf",
                                 "Summarize my latest receipt": "Rent receipt.pdf"] {
            let answer = try await client.ask(question: question)
            XCTAssertEqual(answer.sources?.first?.fileName, name, question)
        }
        let nothing = try await client.ask(question: "Who won the match?")
        XCTAssertNil(nothing.sentences)
        for paper in SampleMac.papers {
            let url = try await client.downloadFile(fileID: paper.fileID, fileName: paper.name)
            XCTAssertGreaterThan(try Data(contentsOf: url).count, 20)
        }
        let root = try makeTempDir()
        let vault = EssentialsVault(storageRoot: root)
        await vault.syncSelected(Array(try await client.fetchEssentials().prefix(2)), from: client)
        XCTAssertEqual(vault.items.count, 2)
        XCTAssertTrue(EssentialsVault(storageRoot: root).items.isEmpty, "Sample papers must not stay after the app closes")
        vault.removeSamples()
        client.leaveSample()
        XCTAssertTrue(vault.items.isEmpty)
    }

    func testDatesReadLikeWords() throws {
        let parts = DateComponents(year: 2026, month: 12, day: 24, hour: 15)
        let now = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: parts))
        let expected = [
            "2026-12-20": "4 days late", "2026-12-23": "1 day late", "2026-12-24": "Today", "2026-12-25": "Tomorrow",
            "2027-01-05": "12 days", "2027-06-24": "6 months", "2031-12-24": "5 years",
        ]
        for (date, words) in expected { XCTAssertEqual(DueWords.countdown(date, now: now), words) }
        XCTAssertNil(DueWords.countdown("soon", now: now))
    }

    func testPapersGetTheRightGroup() {
        func kind(_ category: String, _ name: String) -> PaperKind {
            PaperKind(item: VaultItem(fileID: "1", fileName: name, ext: "pdf", category: category, byteSize: 1,
                                      modifiedAt: nil, pinnedAt: 0, localFileName: name))
        }
        XCTAssertEqual(kind("other", "My Passport.pdf"), .id)
        XCTAssertEqual(kind("bank_doc", "statement.pdf"), .bank)
        XCTAssertEqual(kind("credentials", "codes.txt"), .recovery)
        XCTAssertEqual(kind("resume", "cv.pdf"), .other)
    }

    func testVaultSavesOnlyPickedFiles() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EssentialsVault(storageRoot: root)
        let picked = essential("pick-1", name: "passport.pdf", category: "id_proof")
        let unpicked = essential("skip-1", name: "other.pdf", category: "other")
        var requested: [String] = []

        await vault.syncPicked([picked]) { file in
            requested.append(file.fileID)
            let source = root.appendingPathComponent("download-\(file.fileID)")
            try Data("PDF".utf8).write(to: source)
            return source
        }

        XCTAssertEqual(requested, [picked.fileID])
        XCTAssertEqual(vault.items.map(\.fileID), [picked.fileID])
        XCTAssertNil(vault.items.first { $0.fileID == unpicked.fileID })
        let fileURL = try XCTUnwrap(vault.localURL(for: vault.items[0]))
        XCTAssertEqual(try Data(contentsOf: fileURL), Data("PDF".utf8))
        let manifest = try Data(contentsOf: root.appendingPathComponent("manifest.json"))
        let decoded = try JSONDecoder().decode([VaultItem].self, from: manifest)
        XCTAssertEqual(decoded.map(\.fileID), [picked.fileID])
    }

    func testVaultFailureKeepsPlainReasonAndRetryCanSucceed() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EssentialsVault(storageRoot: root)
        let file = essential("missing-1", name: "gone.pdf", category: "bank_doc")
        var attempt = 0

        await vault.syncPicked([file]) { _ in
            attempt += 1
            if attempt == 1 {
                throw CompanionClientError.serverError(404)
            }
            let source = root.appendingPathComponent("retry.pdf")
            try Data("OK".utf8).write(to: source)
            return source
        }

        XCTAssertEqual(vault.failedSaves.map(\.file.fileID), ["missing-1"])
        XCTAssertEqual(vault.perFileStatus["missing-1"], "This file is no longer on your Mac.")
        XCTAssertEqual(vault.failedSaves.first?.reason, "This file is no longer on your Mac.")
        XCTAssertTrue(vault.items.isEmpty)

        // Retrying downloads it again and saves it.
        await vault.syncPicked([file]) { _ in
            let source = root.appendingPathComponent("retry.pdf")
            try Data("OK".utf8).write(to: source)
            return source
        }
        XCTAssertTrue(vault.failedSaves.isEmpty)
        XCTAssertEqual(vault.items.map(\.fileID), ["missing-1"])
    }

    func testSaveToVaultNeverChangesExistingCategory() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EssentialsVault(storageRoot: root)
        let source = root.appendingPathComponent("passport.pdf")
        try Data("passport bytes".utf8).write(to: source)
        try vault.saveLocalFile(source, fileID: "id-1", fileName: "passport.pdf", category: "id_proof")
        XCTAssertEqual(vault.items.first?.category, "id_proof")

        // A later preview save without a category must not overwrite the saved category.
        try vault.saveLocalFile(source, fileID: "id-1", fileName: "passport.pdf", category: "other")
        XCTAssertEqual(vault.items.first?.category, "id_proof")
    }

    func testSaveToFilesExportsSameBytes() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((0..<2048).map { UInt8($0 % 251) })
        let source = root.appendingPathComponent("report.pdf")
        try bytes.write(to: source)

        let doc = URLFileDocument(url: source)
        let wrapper = try doc.exportedFileWrapper()
        XCTAssertEqual(wrapper.regularFileContents, bytes)
    }


    func testPreviewSaveUsesRealCategoryAndNeverChangesExistingOne() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EssentialsVault(storageRoot: root)
        let source = root.appendingPathComponent("passport.pdf")
        try Data("passport bytes".utf8).write(to: source)

        var fetchedIDs: [String] = []
        try await vault.saveFromPreview(
            source,
            fileID: "id-1",
            fileName: "passport.pdf",
            knownCategory: nil,
            categoryFetcher: { id in
                fetchedIDs.append(id)
                return "id_proof"
            }
        )
        XCTAssertEqual(fetchedIDs, ["id-1"])
        XCTAssertEqual(vault.items.first?.category, "id_proof")

        // Even if a later preview claims "other", the saved category is preserved.
        try await vault.saveFromPreview(
            source,
            fileID: "id-1",
            fileName: "passport.pdf",
            knownCategory: "other",
            categoryFetcher: { _ in "other" }
        )
        XCTAssertEqual(vault.items.first?.category, "id_proof")
    }

    func testVaultManifestFailureDoesNotReportSaved() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EssentialsVault(storageRoot: root)
        let source = root.appendingPathComponent("doc.pdf")
        try Data("bytes".utf8).write(to: source)
        // Make manifest.json a directory so the manifest write fails.
        let manifestPath = root.appendingPathComponent("manifest.json")
        try FileManager.default.createDirectory(at: manifestPath, withIntermediateDirectories: true)

        XCTAssertThrowsError(try vault.saveLocalFile(source, fileID: "doc-1", fileName: "doc.pdf", category: "travel"))
        XCTAssertTrue(vault.items.isEmpty)
        let dest = root.appendingPathComponent("doc-1_doc.pdf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertNil(try? Data(contentsOf: manifestPath))
    }


    func testKeychainSaveReloadsAfterClientRestart() {
        let key = "round2-token-\(UUID().uuidString)"
        defer { KeychainStore.delete(for: key) }
        XCTAssertEqual(KeychainStore.save("token-value", for: key), errSecSuccess)
        XCTAssertEqual(KeychainStore.load(for: key), "token-value")
        // A fresh load after saving is what happens on relaunch.
        XCTAssertEqual(KeychainStore.load(for: key), "token-value")
        // Saving again replaces the existing item instead of failing with errSecDuplicateItem.
        XCTAssertEqual(KeychainStore.save("replacement", for: key), errSecSuccess)
        XCTAssertEqual(KeychainStore.load(for: key), "replacement")
    }
}
