import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Round 4 Part 1 Verification")
struct Round4Part1Tests {
    private func makeTempEnv() throws -> (root: URL, db: BrainDatabase, ledger: ActionLedger) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-r4p1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: root.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: db, snapshotRoot: root.appendingPathComponent("snapshots", isDirectory: true))
        return (root, db, ledger)
    }

    private func insertFile(
        db: BrainDatabase,
        id: String,
        path: String,
        byteSize: Int64 = 1024,
        createdAt: TimeInterval,
        modifiedAt: TimeInterval? = nil,
        sha256: String? = nil,
        sourceURL: String? = nil,
        category: String? = nil,
        chunkText: String? = nil
    ) throws {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        let mod = modifiedAt ?? createdAt
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, sha256, source_url, is_deleted)
                VALUES (?, ?, 'TEST-VOL', ?, ?, ?, ?, ?, ?, ?, ?, 0)
                """, arguments: [id, abs(id.hashValue), path, name, ext, byteSize, createdAt, mod, sha256, sourceURL])
            if let category {
                try d.execute(sql: """
                    INSERT INTO file_entities (file_id, category, entity_type, entity_value, created_at)
                    VALUES (?, ?, 'doc_type', ?, ?)
                    """, arguments: [id, category, category, createdAt])
            }
            if let chunkText {
                let tokenCount = chunkText.split(whereSeparator: \.isWhitespace).count
                try d.execute(sql: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                    VALUES (?, ?, 0, ?, ?, ?)
                    """, arguments: ["\(id)-c0", id, chunkText, tokenCount, createdAt])
            }
        }
    }

    private func touch(_ url: URL, contents: String = "fixture") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    // MARK: - 1.1 Collections filter through UnifiedSearch and survive rename/move/reopen

    @Test("1.1 Collections show only their own files, support search, and survive reopen")
    func collectionsFilterAndPersist() async throws {
        let (root, db, _) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date().timeIntervalSince1970
        let aURL = root.appendingPathComponent("Docs/alpha-report.pdf")
        let bURL = root.appendingPathComponent("Docs/beta-invoice.pdf")
        let cURL = root.appendingPathComponent("Docs/gamma-notes.txt")
        try touch(aURL); try touch(bURL); try touch(cURL)

        try insertFile(db: db, id: "f-a", path: aURL.path, createdAt: now, chunkText: "quarterly alpha budget")
        try insertFile(db: db, id: "f-b", path: bURL.path, createdAt: now, chunkText: "studio invoice beta")
        try insertFile(db: db, id: "f-c", path: cURL.path, createdAt: now, chunkText: "gamma meeting notes")

        let colStore = CollectionStore(database: db)
        let col1 = try #require(colStore.create(name: "Reports"))
        let col2 = try #require(colStore.create(name: "Billing"))
        colStore.add(fileID: "f-a", to: col1.id)
        colStore.add(fileID: "f-b", to: col2.id)

        // Simulate rename & move in DB
        let movedA = root.appendingPathComponent("Archive/alpha-renamed.pdf")
        try touch(movedA)
        try FileManager.default.removeItem(at: aURL)
        try db.write { d in
            try d.execute(sql: "UPDATE files SET current_path = ?, file_name = ? WHERE id = 'f-a'", arguments: [movedA.path, movedA.lastPathComponent])
        }

        // Reopen DB from disk (simulates restart)
        let reopened = try BrainDatabase(path: root.appendingPathComponent("brain.sqlite").path)
        let unified = UnifiedSearch(database: reopened)
        let rColStore = CollectionStore(database: reopened)

        let ids1 = Set(rColStore.members(of: col1.id).map(\.fileID))
        let ids2 = Set(rColStore.members(of: col2.id).map(\.fileID))
        let page1 = try await unified.browseLibrary(space: SmartSpace.builtIns[0], query: "", offset: 0, limit: 20, fileIDs: ids1)
        let page2 = try await unified.browseLibrary(space: SmartSpace.builtIns[0], query: "", offset: 0, limit: 20, fileIDs: ids2)
        #expect(page1.hits.map(\.fileID) == ["f-a"])
        #expect(page1.hits.first?.fileName == "alpha-renamed.pdf")
        #expect(page2.hits.map(\.fileID) == ["f-b"])

        // Searching inside col1 for "beta" finds nothing
        let scopedMiss = try await unified.browseLibrary(space: SmartSpace.builtIns[0], query: "beta", offset: 0, limit: 20, fileIDs: ids1)
        #expect(scopedMiss.hits.isEmpty)

        // Deleting file on disk marks member unavailable
        try FileManager.default.removeItem(at: movedA)
        let afterDelete = rColStore.members(of: col1.id, verifyOnDisk: true)
        #expect(afterDelete.first?.isAvailable == false)
    }

    // MARK: - 1.2 RuleSuggestionEngine builds from real ledger_entries & groups meaningfully

    @Test("1.2 Suggested rule triggers for 3 invoices, ignores 2, unrelated PDFs, undone, IDs, and protected folders")
    func ruleSuggestionsFromRealLedger() throws {
        let (root, db, ledger) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let financeDir = root.appendingPathComponent("Finance", isDirectory: true)
        let protectedDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: financeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: protectedDir, withIntermediateDirectories: true)

        func recordMove(id: String, name: String, to dir: URL, category: String? = nil) throws -> UUID {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let src = root.appendingPathComponent("Downloads/\(name)")
            try touch(src, contents: "data-\(id)")
            try insertFile(db: db, id: id, path: src.path, createdAt: now.timeIntervalSince1970, category: category)
            let dest = dir.appendingPathComponent(name)
            return try ledger.executeMoves([MovePlan(source: src, destination: dest)], intentDescription: "Move \(name)")
        }

        // 2 invoices -> no suggestion yet
        _ = try recordMove(id: "i1", name: "invoice-jan.pdf", to: financeDir, category: "invoice_receipt")
        _ = try recordMove(id: "i2", name: "invoice-feb.pdf", to: financeDir, category: "invoice_receipt")
        let engine = RuleSuggestionEngine(database: db)
        #expect(engine.suggest(from: engine.buildMoveRecords(now: now), now: now) == nil)

        // 3rd invoice -> suggests rule
        _ = try recordMove(id: "i3", name: "invoice-mar.pdf", to: financeDir, category: "invoice_receipt")
        let suggestion = try #require(engine.suggest(from: engine.buildMoveRecords(now: now), now: now))
        #expect(suggestion.matchCount == 3)
        #expect(suggestion.destinationFolder == financeDir.path)

        // Undoing 3rd move -> drops back to 2, no suggestion
        let lastBatch = try #require(try db.queue.read { d in
            try String.fetchOne(d, sql: "SELECT id FROM ledger_batches ORDER BY applied_at DESC LIMIT 1")
        }.flatMap(UUID.init(uuidString:)))
        _ = try ledger.undo(batchID: lastBatch)
        #expect(engine.suggest(from: engine.buildMoveRecords(now: now), now: now) == nil)

        // 3 unrelated PDFs -> no suggestion
        _ = try recordMove(id: "u1", name: "sunset.pdf", to: root.appendingPathComponent("Misc"))
        _ = try recordMove(id: "u2", name: "recipe.pdf", to: root.appendingPathComponent("Misc"))
        _ = try recordMove(id: "u3", name: "manual.pdf", to: root.appendingPathComponent("Misc"))
        #expect(engine.suggest(from: engine.buildMoveRecords(now: now), now: now) == nil)

        // 3 ID documents -> no suggestion
        _ = try recordMove(id: "id1", name: "passport-1.pdf", to: root.appendingPathComponent("IDs"), category: "id_proof")
        _ = try recordMove(id: "id2", name: "passport-2.pdf", to: root.appendingPathComponent("IDs"), category: "id_proof")
        _ = try recordMove(id: "id3", name: "passport-3.pdf", to: root.appendingPathComponent("IDs"), category: "id_proof")
        #expect(engine.suggest(from: engine.buildMoveRecords(now: now), now: now) == nil)

        // 3 invoices moved to a protected folder -> no suggestion
        _ = try recordMove(id: "p1", name: "bill-1.pdf", to: protectedDir, category: "invoice_receipt")
        _ = try recordMove(id: "p2", name: "bill-2.pdf", to: protectedDir, category: "invoice_receipt")
        _ = try recordMove(id: "p3", name: "bill-3.pdf", to: protectedDir, category: "invoice_receipt")
        #expect(engine.suggest(from: engine.buildMoveRecords(now: now), protectedFolders: [protectedDir.path], now: now) == nil)
    }

    // MARK: - 1.3 Protected folders (subfolder + symlink)

    @Test("1.3 Protected folders exclude files, subfolders, and symlinks from Cleanup and Inbox")
    func protectedFoldersSubfolderAndSymlink() throws {
        let (root, db, _) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let protected = root.appendingPathComponent("Downloads/Protected", isDirectory: true)
        let sub = protected.appendingPathComponent("Sub", isDirectory: true)
        let symlink = root.appendingPathComponent("Downloads/ProtectedLink")
        let normal = root.appendingPathComponent("Downloads/Normal", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: normal, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: protected)

        let oldTime = Date().timeIntervalSince1970 - 120 * 86_400
        let protFile = sub.appendingPathComponent("invoice-prot.pdf")
        let linkFile = symlink.appendingPathComponent("Sub/invoice-prot.pdf")
        let normFile = normal.appendingPathComponent("invoice-norm.pdf")
        try touch(protFile, contents: "same")
        try touch(normFile, contents: "same")

        try insertFile(db: db, id: "prot-1", path: protFile.path, createdAt: oldTime, modifiedAt: oldTime, sha256: "DUP1", category: "invoice_receipt")
        try insertFile(db: db, id: "link-1", path: linkFile.path, createdAt: oldTime, modifiedAt: oldTime, sha256: "DUP1", category: "invoice_receipt")
        try insertFile(db: db, id: "norm-1", path: normFile.path, createdAt: oldTime, modifiedAt: oldTime, sha256: "DUP1", category: "invoice_receipt")

        SafetySettingsStore.setProtectedFolders([protected.path], database: db)
        SafetySettingsStore.setCooldownDays(0, database: db)

        // Inbox skips protected subfolder AND symlink
        let triage = ProactiveEngine(database: db).inboxTriageSuggestions(limit: 20)
        #expect(triage.map(\.fileID) == ["norm-1"])

        // Cleanup keeps the protected copy and never marks it removable
        let findings = try CleanupAnalyzer(database: db, installedAppNames: { [] }).analyze()
        #expect(findings.duplicateGroups.count == 1)
        let group = try #require(findings.duplicateGroups.first)
        #expect(group.keeper(overridePath: nil)?.id == "prot-1")
        let removableIDs = group.removableFiles(overridePath: nil).map(\.id)
        #expect(removableIDs == ["norm-1"])
    }

    // MARK: - 1.4 Cooldown Off / 1 / 3 / 7 days

    @Test("1.4 Cooldown uses created_at and respects Off, 1, 3, and 7 days")
    func cooldownDaysFiltering() throws {
        let (root, db, _) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let base = now.timeIntervalSince1970
        let f2d = root.appendingPathComponent("Downloads/receipt-2d.pdf")
        let f5d = root.appendingPathComponent("Downloads/receipt-5d.pdf")
        let f10d = root.appendingPathComponent("Downloads/receipt-10d.pdf")
        try touch(f2d); try touch(f5d); try touch(f10d)

        // modified_at is old (100d ago) to prove cooldown uses created_at, not modified_at.
        let oldMod = base - 100 * 86_400
        try insertFile(db: db, id: "d2", path: f2d.path, createdAt: base - 2 * 86_400, modifiedAt: oldMod, category: "invoice_receipt")
        try insertFile(db: db, id: "d5", path: f5d.path, createdAt: base - 5 * 86_400, modifiedAt: oldMod, category: "invoice_receipt")
        try insertFile(db: db, id: "d10", path: f10d.path, createdAt: base - 10 * 86_400, modifiedAt: oldMod, category: "invoice_receipt")

        let engine = ProactiveEngine(database: db)
        #expect(Set(engine.inboxTriageSuggestions(cooldownDays: 0, now: now).map(\.fileID)) == ["d2", "d5", "d10"])
        #expect(Set(engine.inboxTriageSuggestions(cooldownDays: 1, now: now).map(\.fileID)) == ["d2", "d5", "d10"])
        #expect(Set(engine.inboxTriageSuggestions(cooldownDays: 3, now: now).map(\.fileID)) == ["d5", "d10"])
        #expect(Set(engine.inboxTriageSuggestions(cooldownDays: 7, now: now).map(\.fileID)) == ["d10"])
    }

    // MARK: - 1.5 Undoing a suggested move prevents re-suggesting until reset

    @Test("1.5 Undo suggested move suppresses repeat suggestion until Reset Suggestions")
    func undoSuggestedMoveAndReset() throws {
        let (root, db, _) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let old = Date().timeIntervalSince1970 - 10 * 86_400
        let url = root.appendingPathComponent("Downloads/receipt-undo.pdf")
        try touch(url)
        try insertFile(db: db, id: "u-move", path: url.path, createdAt: old, category: "invoice_receipt")
        SafetySettingsStore.setCooldownDays(0, database: db)

        let engine = ProactiveEngine(database: db)
        let first = try #require(engine.inboxTriageSuggestions().first)
        let batchID = UUID()
        SafetySettingsStore.recordSuggestedMoveBatch(
            batchID: batchID,
            items: [.init(fileID: first.fileID, destinationFolder: first.suggestedFolder)],
            database: db
        )

        SafetySettingsStore.handleUndoneBatch(batchID: batchID, database: db)
        #expect(engine.inboxTriageSuggestions().isEmpty)

        SafetySettingsStore.resetSuggestions(database: db)
        #expect(engine.inboxTriageSuggestions().map(\.fileID) == ["u-move"])
    }

    // MARK: - 1.7 Generic filename with sensitive saved category is never safe to remove

    @Test("1.7 Generic scan_004.pdf with id_proof category is Keep and sourceURL shows domain only")
    func cleanupSafetyUsesCategoryAndSourceDomain() {
        let exp = CleanupSafety.explain(
            fileName: "scan_004.pdf",
            kind: "duplicate",
            hasOtherExactCopy: true,
            sourceURL: "https://example.org/downloads/scan_004.pdf?token=abc",
            isProtected: false,
            category: "id_proof"
        )
        #expect(exp.verdict == .keep)
        #expect(exp.sourceDomain == "example.org")
    }

    // MARK: - 1.8 Shelf resolves real metadata and flags missing files

    @Test("1.8 FileShelfStore.resolvedItems returns real metadata and flags missing files")
    func shelfResolvedItems() throws {
        let (root, db, _) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date().timeIntervalSince1970
        let present = root.appendingPathComponent("present.pdf")
        let missing = root.appendingPathComponent("missing.pdf")
        try touch(present, contents: "hello shelf")
        try insertFile(db: db, id: "s1", path: present.path, byteSize: 11, createdAt: now)
        try insertFile(db: db, id: "s2", path: missing.path, byteSize: 22, createdAt: now)

        let shelf = FileShelfStore(database: db)
        shelf.add(fileID: "s1")
        shelf.add(fileID: "s2")
        let resolved = shelf.resolvedItems()
        #expect(resolved.count == 2)
        #expect(resolved[0].fileName == "present.pdf")
        #expect(resolved[0].isAvailable == true)
        #expect(resolved[1].fileName == "missing.pdf")
        #expect(resolved[1].isAvailable == false)
    }

    // MARK: - Review Fix #2, #3, #4: Not Now daily limit, tie-break, nil file_id id_proof, real source folder, no fake keyword

    @Test("Review #2/#3/#4: Not Now blocks all suggestions for 24h, nil file_id id_proof suppressed, real source folder")
    func reviewFixesRuleSuggestions() throws {
        let (root, db, ledger) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let scansDir = root.appendingPathComponent("Scans", isDirectory: true)
        let idsDir = root.appendingPathComponent("IDs", isDirectory: true)
        let finDir = root.appendingPathComponent("Finance", isDirectory: true)
        let archDir = root.appendingPathComponent("Archive", isDirectory: true)
        for d in [scansDir, idsDir, finDir, archDir] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }

        // 3 front-N.jpg IDs moved with file_id=nil (how ActionLedger records moves)
        for i in 1...3 {
            let src = scansDir.appendingPathComponent("front-\(i).jpg")
            let dst = idsDir.appendingPathComponent("front-\(i).jpg")
            try touch(src, contents: "id-\(i)")
            try insertFile(db: db, id: "id-front-\(i)", path: src.path, createdAt: now.timeIntervalSince1970, category: "id_proof")
            _ = try ledger.executeMoves([MovePlan(source: src, destination: dst)], intentDescription: "Move front-\(i).jpg")
            // Update indexed path to destination like watcher does
            try db.write { d in
                try d.execute(sql: "UPDATE files SET current_path = ? WHERE id = ?", arguments: [dst.path, "id-front-\(i)"])
            }
        }
        let engine = RuleSuggestionEngine(database: db)
        #expect(engine.suggest(from: engine.buildMoveRecords(now: now), now: now) == nil)

        // Two equal-count groups (3 receipts -> Finance, 3 memos -> Archive) from Scans
        for i in 1...3 {
            let srcA = scansDir.appendingPathComponent("receipt-\(i).pdf")
            let dstA = finDir.appendingPathComponent("receipt-\(i).pdf")
            try touch(srcA, contents: "r-\(i)")
            try insertFile(db: db, id: "rec-\(i)", path: srcA.path, createdAt: now.timeIntervalSince1970, category: "invoice_receipt")
            _ = try ledger.executeMoves([MovePlan(source: srcA, destination: dstA)], intentDescription: "Move receipt-\(i).pdf")
            try db.write { d in try d.execute(sql: "UPDATE files SET current_path = ? WHERE id = ?", arguments: [dstA.path, "rec-\(i)"]) }

            let srcB = scansDir.appendingPathComponent("memo-\(i).pdf")
            let dstB = archDir.appendingPathComponent("memo-\(i).pdf")
            try touch(srcB, contents: "m-\(i)")
            try insertFile(db: db, id: "mem-\(i)", path: srcB.path, createdAt: now.timeIntervalSince1970)
            _ = try ledger.executeMoves([MovePlan(source: srcB, destination: dstB)], intentDescription: "Move memo-\(i).pdf")
            try db.write { d in try d.execute(sql: "UPDATE files SET current_path = ? WHERE id = ?", arguments: [dstB.path, "mem-\(i)"]) }
        }

        let first = try #require(engine.suggest(from: engine.buildMoveRecords(now: now), now: now))
        let second = try #require(engine.suggest(from: engine.buildMoveRecords(now: now), now: now))
        // Equal counts deterministically pick the same suggestion.
        #expect(first.signature == second.signature)
        #expect(first.sourceFolder == scansDir.path)
        // Never use internal category string "invoice receipt" as Contains text.
        #expect(first.sharedKeyword != "invoice receipt")

        // Pressing Not Now suppresses ALL new suggestions for 24h (even after reopening DB).
        engine.dismiss(signature: first.signature, reason: "not_now", now: now)
        let reopened = try BrainDatabase(path: root.appendingPathComponent("brain.sqlite").path)
        let rEngine = RuleSuggestionEngine(database: reopened)
        #expect(rEngine.suggest(from: rEngine.buildMoveRecords(now: now), now: now) == nil)
        #expect(rEngine.suggest(from: rEngine.buildMoveRecords(now: now.addingTimeInterval(25 * 3600)), now: now.addingTimeInterval(25 * 3600)) != nil)
    }

    // MARK: - Review Fix #6: Cleanup totals exclude Keep verdict files

    @Test("Review #6: Cleanup totalReclaimableBytes leaves out Keep verdict files")
    func reviewFixCleanupTotalsExcludeKeep() {
        let now = Date().timeIntervalSince1970 - 100 * 86_400
        let passportShot = CleanupAnalyzer.CleanupFile(id: "s1", path: "/tmp/Screenshot passport.png", fileName: "Screenshot passport.png", byteSize: 5_000, modifiedAt: now, createdAt: now, category: "id_proof")
        let normalShot = CleanupAnalyzer.CleanupFile(id: "s2", path: "/tmp/Screenshot 2025-01-01.png", fileName: "Screenshot 2025-01-01.png", byteSize: 2_000, modifiedAt: now, createdAt: now)
        let findings = CleanupAnalyzer.Findings(duplicateGroups: [], redundantInstallers: [], oldScreenshots: [passportShot, normalShot])
        #expect(findings.totalReclaimableBytes == 2_000)
    }

    // MARK: - Review Fix #7: added_at drives cooldown instead of file creation date

    @Test("Review #7: old file downloaded today is held by cooldown using added_at")
    func reviewFixAddedAtCooldown() throws {
        let (root, db, _) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let oneYearAgo = now.timeIntervalSince1970 - 365 * 86_400
        let tenDaysAgo = now.timeIntervalSince1970 - 10 * 86_400
        let today = now.timeIntervalSince1970

        let downloadedToday = root.appendingPathComponent("Downloads/old-report-today.pdf")
        let downloadedEarlier = root.appendingPathComponent("Downloads/old-report-earlier.pdf")
        try touch(downloadedToday); try touch(downloadedEarlier)

        try insertFile(db: db, id: "today", path: downloadedToday.path, createdAt: oneYearAgo, modifiedAt: oneYearAgo, category: "invoice_receipt")
        try insertFile(db: db, id: "earlier", path: downloadedEarlier.path, createdAt: oneYearAgo, modifiedAt: oneYearAgo, category: "invoice_receipt")
        try db.write { d in
            try d.execute(sql: "UPDATE files SET added_at = ? WHERE id = 'today'", arguments: [today])
            try d.execute(sql: "UPDATE files SET added_at = ? WHERE id = 'earlier'", arguments: [tenDaysAgo])
        }

        let triage = ProactiveEngine(database: db).inboxTriageSuggestions(cooldownDays: 3, now: now)
        #expect(triage.map(\.fileID) == ["earlier"])
    }
}
