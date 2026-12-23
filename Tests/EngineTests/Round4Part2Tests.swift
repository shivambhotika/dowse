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
        let inTenDays = cal.date(byAdding: .day, value: 10, to: now)!
        let isoDue = DatedFact.isoFormatter.string(from: inTenDays)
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
}
