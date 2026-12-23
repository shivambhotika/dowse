import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Round 4 Part 2 Verification")
struct Round4Part2Tests {
    private func makeTempDB() throws -> (root: URL, db: BrainDatabase) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-r4p2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: root.appendingPathComponent("brain.sqlite").path)
        return (root, db)
    }

    @Test("2.1 Onboarding step persists across reopen for steps 1 through 5")
    func onboardingStepPersistence() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        for step in 1...5 {
            try db.setSetting(String(step), forKey: "firstRunStep")
            let reopened = try BrainDatabase(path: root.appendingPathComponent("brain.sqlite").path)
            #expect((try reopened.setting(forKey: "firstRunStep")) == String(step))
        }
        try db.setSetting("1", forKey: "hasCompletedFirstRun")
        let final = try BrainDatabase(path: root.appendingPathComponent("brain.sqlite").path)
        #expect((try final.setting(forKey: "hasCompletedFirstRun")) == "1")
    }

    @Test("2.2 Remind Me Later snoozes a dated fact until the chosen time and reappears after")
    func datedFactSnoozeAndNaturalQuery() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 23))!
        let ts = now.timeIntervalSince1970
        let inFiveDays = cal.date(byAdding: .day, value: 5, to: now)!
        let isoDue = DatedFact.isoFormatter.string(from: inFiveDays)
        let inSixtyDays = cal.date(byAdding: .day, value: 60, to: now)!
        let isoExpiry = DatedFact.isoFormatter.string(from: inSixtyDays)

        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('bill-1', 1, 'V', '/tmp/bill.pdf', 'electricity-bill.pdf', 'pdf', 100, ?, ?, 0),
                       ('pass-1', 2, 'V', '/tmp/pass.pdf', 'passport.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [ts, ts, ts, ts])
            try d.execute(sql: """
                INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                VALUES ('df-1', 'bill-1', 'payment_due', ?, 1, 'Amount due on \(isoDue)', ?, ?),
                       ('df-2', 'pass-1', 'expires', ?, 2, 'Expires on \(isoExpiry)', ?, ?)
                """, arguments: [isoDue, ts, ts, isoExpiry, ts, ts])
        }

        let store = DatedFactStore(database: db)
        #expect(store.facts(forNaturalQuery: "what expires soon", now: now).map(\.fileID) == ["pass-1"])
        #expect(store.facts(forNaturalQuery: "bills due this month", now: now).map(\.fileID) == ["bill-1"])

        // Snooze bill until tomorrow -> hidden today, visible in 2 days.
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now)!
        let twoDays = cal.date(byAdding: .day, value: 2, to: now)!
        store.snooze(fileID: "bill-1", kind: .paymentDue, isoDate: isoDue, until: tomorrow, now: now)
        #expect(store.upcoming(now: now).map(\.fileID) == ["pass-1"])
        #expect(Set(store.upcoming(now: twoDays).map(\.fileID)) == ["bill-1", "pass-1"])
    }

    @Test("Part 2 review #1: onboarding folder choices persist across steps 2-5 reopen")
    func onboardingFoldersPersistAcrossReopen() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let snaps = [
            OnboardingFolderSnapshot(name: "Downloads", path: "~/Downloads", isIncluded: true, isSkipped: false),
            OnboardingFolderSnapshot(name: "Desktop", path: "~/Desktop", isIncluded: false, isSkipped: false),
            OnboardingFolderSnapshot(name: "Documents", path: "~/Documents", isIncluded: false, isSkipped: true),
            OnboardingFolderSnapshot(name: "Work", path: "~/Work", isIncluded: true, isSkipped: false)
        ]
        for step in 2...5 {
            OnboardingStateStore.save(step: step, folders: snaps, database: db)
            let reopened = try BrainDatabase(path: root.appendingPathComponent("brain.sqlite").path)
            #expect((try reopened.setting(forKey: OnboardingStateStore.stepKey)) == String(step))
            let loaded = try #require(OnboardingStateStore.loadFolders(database: reopened))
            #expect(loaded == snaps)
        }
    }

    @Test("Part 2 review #6/#7: category rule carries docCategory and Don't Suggest Again waits 24h")
    func categoryRuleAndDontSuggestDailyWait() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let engine = RuleSuggestionEngine(database: db)
        let moves: [RuleSuggestionEngine.MoveRecord] = [
            .init(fileName: "amazon-1.pdf", sourcePath: "/tmp/Downloads/amazon-1.pdf", destinationPath: "/tmp/Finance/amazon-1.pdf", movedAt: now.timeIntervalSince1970, docCategory: "invoice_receipt"),
            .init(fileName: "uber-2.pdf", sourcePath: "/tmp/Downloads/uber-2.pdf", destinationPath: "/tmp/Finance/uber-2.pdf", movedAt: now.timeIntervalSince1970, docCategory: "invoice_receipt"),
            .init(fileName: "electricity.pdf", sourcePath: "/tmp/Downloads/electricity.pdf", destinationPath: "/tmp/Finance/electricity.pdf", movedAt: now.timeIntervalSince1970, docCategory: "invoice_receipt"),
            .init(fileName: "report-1.pdf", sourcePath: "/tmp/Downloads/report-1.pdf", destinationPath: "/tmp/Archive/report-1.pdf", movedAt: now.timeIntervalSince1970),
            .init(fileName: "report-2.pdf", sourcePath: "/tmp/Downloads/report-2.pdf", destinationPath: "/tmp/Archive/report-2.pdf", movedAt: now.timeIntervalSince1970),
            .init(fileName: "report-3.pdf", sourcePath: "/tmp/Downloads/report-3.pdf", destinationPath: "/tmp/Archive/report-3.pdf", movedAt: now.timeIntervalSince1970)
        ]
        let first = try #require(engine.suggest(from: moves, now: now))
        #expect(first.docCategory == "invoice_receipt")
        #expect(first.sharedKeyword == nil)

        // Don't Suggest Again hides ALL suggestions until the next day.
        engine.dismiss(signature: first.signature, reason: "dont_suggest", now: now)
        #expect(engine.suggest(from: moves, now: now) == nil)
        let nextDay = now.addingTimeInterval(25 * 3600)
        let second = try #require(engine.suggest(from: moves, now: nextDay))
        #expect(second.signature != first.signature)
    }

    @Test("Part 2 review #10: natural date queries ignore normal searches and respect calendar month")
    func naturalDateQueriesStrict() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20))!
        let ts = now.timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('b-dec', 1, 'V', '/tmp/dec.pdf', 'dec-bill.pdf', 'pdf', 100, ?, ?, 0),
                       ('b-jan', 2, 'V', '/tmp/jan.pdf', 'jan-bill.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [ts, ts, ts, ts])
            try d.execute(sql: """
                INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                VALUES ('df-dec', 'b-dec', 'payment_due', '2026-12-28', 1, 'Due 28 Dec 2026', ?, ?),
                       ('df-jan', 'b-jan', 'payment_due', '2027-01-05', 1, 'Due 5 Jan 2027', ?, ?)
                """, arguments: [ts, ts, ts, ts])
        }
        let store = DatedFactStore(database: db)
        #expect(store.facts(forNaturalQuery: "invoice acme", now: now).isEmpty)
        #expect(store.facts(forNaturalQuery: "bills due this month", now: now).map(\.fileID) == ["b-dec"])
    }

    @Test("Part 2 review #12: backfillAddedAt fills NULL added_at for existing files")
    func backfillAddedAtPopulatesExisting() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("old.pdf")
        try Data("hello".utf8).write(to: fileURL)
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, added_at, is_deleted)
                VALUES ('old-1', 1, 'V', ?, 'old.pdf', 'pdf', 5, 1000, 1000, NULL, 0)
                """, arguments: [fileURL.path])
        }
        let identity = FileIdentityStore(database: db)
        #expect(identity.backfillAddedAt(batchSize: 50) == 1)
        let filled: Double? = try db.queue.read { d in
            try Double.fetchOne(d, sql: "SELECT added_at FROM files WHERE id = 'old-1'")
        }
        #expect(filled != nil)
    }

    @Test("Part 2 review #8/#9: refreshFile and classifyFile work immediately after chunk save")
    func refreshFileAndClassifyImmediately() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date().timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('new-id', 1, 'V', '/tmp/scan_999.pdf', 'scan_999.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [now, now])
            try d.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, page_number, created_at)
                VALUES ('c1', 'new-id', 0, 'Passport No: X123456. Date of Expiry: 14 March 2028', 8, 2, ?)
                """, arguments: [now])
        }
        EntityIndexer(database: db).classifyFile(id: "new-id")
        let cat: String? = try db.queue.read { d in
            try String.fetchOne(d, sql: "SELECT category FROM file_entities WHERE file_id = 'new-id' AND entity_type = 'doc_type' LIMIT 1")
        }
        #expect(cat == "id_proof")

        let added = DatedFactStore(database: db).refreshFile(id: "new-id")
        #expect(added == 1)
        let facts = DatedFactStore(database: db).upcoming()
        #expect(facts.first?.fileID == "new-id")
        #expect(facts.first?.pageNumber == 2)
    }
}
