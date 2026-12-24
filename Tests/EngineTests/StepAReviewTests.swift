import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Step A Review Fixes")
struct StepAReviewTests {
    private func makeTempDB() throws -> (root: URL, db: BrainDatabase) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-stepa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: root.appendingPathComponent("brain.sqlite").path)
        return (root, db)
    }

    private func insertFileAndChunk(db: BrainDatabase, id: String, name: String, ext: String, text: String) throws {
        let now = Date().timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES (?, ?, 'V', ?, ?, ?, 100, ?, ?, 0)
                """, arguments: [id, abs(id.hashValue), "/tmp/\(name)", name, ext, now, now])
            try d.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, page_number, created_at)
                VALUES (?, ?, 0, ?, 10, 1, ?)
                """, arguments: ["\(id)-c0", id, text, now])
        }
    }

    // MARK: - #3 EntityIndexer.classifyFile precision & replacement

    @Test("#3 False positives rejected; real invoice/passport classified; changing text replaces doc_type")
    func classifyFilePrecisionAndReplacement() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        try insertFileAndChunk(db: db, id: "note-1", name: "packing-list.txt", ext: "txt", text: "Remember to carry your passport and charger.")
        try insertFileAndChunk(db: db, id: "code-1", name: "Auth.swift", ext: "swift", text: "let secretKey = \"secret key placeholder\"")
        try insertFileAndChunk(db: db, id: "res-1", name: "Alex-Resume.pdf", ext: "pdf", text: "Experience: Built an invoice tool for small teams.")
        try insertFileAndChunk(db: db, id: "inv-1", name: "scan_101.pdf", ext: "pdf", text: "Tax Invoice\nInvoice No: INV-42\nTotal Amount: 1200")
        try insertFileAndChunk(db: db, id: "pass-1", name: "scan_102.pdf", ext: "pdf", text: "Republic of India\nPassport No: Z123456\nDate of Expiry: 2030-01-01")

        let indexer = EntityIndexer(database: db)
        for id in ["note-1", "code-1", "res-1", "inv-1", "pass-1"] {
            indexer.classifyFile(id: id)
        }

        func docTypes(_ id: String) throws -> [String] {
            try db.queue.read { d in
                try String.fetchAll(d, sql: "SELECT category FROM file_entities WHERE file_id = ? AND entity_type = 'doc_type'", arguments: [id])
            }
        }

        #expect(try docTypes("note-1") == ["note"])
        #expect(try docTypes("code-1") == ["code"])
        #expect(try docTypes("res-1") == ["resume"])
        #expect(try docTypes("inv-1") == ["invoice_receipt"])
        #expect(try docTypes("pass-1") == ["id_proof"])

        // Change inv-1 text to plain notes -> replaces old doc_type and keeps exactly 1 row.
        try db.write { d in
            try d.execute(sql: "UPDATE chunks SET text_content = 'Quarterly team retrospective notes.' WHERE file_id = 'inv-1'")
        }
        indexer.classifyFile(id: "inv-1")
        #expect(try docTypes("inv-1") == ["other"])
    }

    // MARK: - #4 Notification scheduler behind protocol

    private final class FakeNotificationSender: NotificationDelivering, @unchecked Sendable {
        var cancelCount = 0
        var scheduled: [PlannedNotification] = []
        func cancelAll() { cancelCount += 1; scheduled.removeAll() }
        func schedule(_ notifications: [PlannedNotification]) { scheduled = notifications }
    }

    @Test("#4 Notification scheduler hides names by default, respects snooze/dismiss, cancels when off")
    func notificationScheduler() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        let ts = now.timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('lease-1', 1, 'V', '/tmp/lease.pdf', 'Apartment Lease.pdf', 'pdf', 100, ?, ?, 0),
                       ('bill-2', 2, 'V', '/tmp/bill.pdf', 'Water Bill.pdf', 'pdf', 100, ?, ?, 0),
                       ('hidden-3', 3, 'V', '/tmp/hid.pdf', 'Hidden.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [ts, ts, ts, ts, ts, ts])
            try d.execute(sql: """
                INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                VALUES ('df-1', 'lease-1', 'renews', '2027-01-10', 4, 'Lease renews 10 Jan 2027', ?, ?),
                       ('df-2', 'bill-2', 'payment_due', '2026-12-23', 1, 'Water bill due 23 Dec 2026', ?, ?),
                       ('df-3', 'hidden-3', 'expires', '2027-01-05', 1, 'Expires 5 Jan 2027', ?, ?)
                """, arguments: [ts, ts, ts, ts, ts, ts])
        }

        let store = DatedFactStore(database: db)
        store.dismiss(fileID: "hidden-3", kind: .expires, isoDate: "2027-01-05", reason: "hide_document")

        let sender = FakeNotificationSender()
        let scheduler = DatedFactNotificationScheduler(store: store)

        // Default: hide document names
        let hidden = scheduler.sync(enabled: true, showDocumentNames: false, sender: sender, now: now, calendar: cal)
        #expect(hidden.count == 2)
        #expect(hidden.allSatisfy { !$0.title.contains("Apartment") && !$0.title.contains("Water") })
        // lease-1 is 21 days out -> 7 days before (2027-01-03 09:00)
        let leaseNotif = try #require(hidden.first { $0.fileID == "lease-1" })
        #expect(cal.component(.day, from: leaseNotif.fireDate) == 3)
        // bill-2 is 3 days out -> next morning (2026-12-21 09:00)
        let billNotif = try #require(hidden.first { $0.fileID == "bill-2" })
        #expect(cal.component(.day, from: billNotif.fireDate) == 21)

        // With names allowed
        let named = scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: now, calendar: cal)
        #expect(named.contains { $0.title == "Apartment Lease.pdf" })

        // Snooze bill-2 -> omitted
        store.snooze(fileID: "bill-2", kind: .paymentDue, isoDate: "2026-12-23", until: cal.date(byAdding: .day, value: 2, to: now)!, now: now)
        let snoozed = scheduler.sync(enabled: true, showDocumentNames: false, sender: sender, now: now, calendar: cal)
        #expect(snoozed.map(\.fileID) == ["lease-1"])

        // Turn off -> cancels all
        let off = scheduler.sync(enabled: false, showDocumentNames: false, sender: sender, now: now, calendar: cal)
        #expect(off.isEmpty)
        #expect(sender.scheduled.isEmpty)
    }

    // MARK: - #5 Natural date query false positives

    @Test("#5 Normal searches never trigger the date list")
    func normalSearchesBypassDateList() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20))!
        let ts = now.timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('p1', 1, 'V', '/tmp/pass.pdf', 'passport.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [ts, ts])
            try d.execute(sql: """
                INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                VALUES ('df-p1', 'p1', 'expires', '2026-12-28', 1, 'Expires 28 Dec 2026', ?, ?)
                """, arguments: [ts, ts])
        }
        let store = DatedFactStore(database: db)
        #expect(store.facts(forNaturalQuery: "expired passport", now: now).isEmpty)
        #expect(store.facts(forNaturalQuery: "car insurance renewal", now: now).isEmpty)
        #expect(store.facts(forNaturalQuery: "expired-licence.pdf", now: now).isEmpty)
        #expect(store.facts(forNaturalQuery: "what expires soon", now: now).map(\.fileID) == ["p1"])
        #expect(store.facts(forNaturalQuery: "expiring this month", now: now).map(\.fileID) == ["p1"])
    }

    // MARK: - #19 ShelfDropParser handles both multi-row JSON and plain file URLs

    @Test("#19 ShelfDropParser accepts dowse-paths JSON, file:// URLs, and raw paths")
    func shelfDropParser() {
        #expect(ShelfDropParser.parsePaths(fromString: "dowse-paths:[\"/tmp/a.pdf\",\"/tmp/b.pdf\"]") == ["/tmp/a.pdf", "/tmp/b.pdf"])
        #expect(ShelfDropParser.parsePaths(fromString: "file:///tmp/from-finder.pdf") == ["/tmp/from-finder.pdf"])
        #expect(ShelfDropParser.parsePaths(fromString: "/tmp/plain.txt") == ["/tmp/plain.txt"])
        #expect(ShelfDropParser.parsePaths(fromString: "not-a-path").isEmpty)
    }

    // MARK: - #20 Notification scheduler skips past due dates and remembers sent reminders

    @Test("#20 Scheduler never reminds after due date and never repeats sent IDs")
    func notificationSchedulerNoPastNoRepeat() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        let ts = now.timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('past', 1, 'V', '/tmp/past.pdf', 'Past.pdf', 'pdf', 100, ?, ?, 0),
                       ('future', 2, 'V', '/tmp/future.pdf', 'Future.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [ts, ts, ts, ts])
            try d.execute(sql: """
                INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                VALUES ('df-past', 'past', 'payment_due', '2026-12-18', 1, 'Due 18 Dec 2026', ?, ?),
                       ('df-future', 'future', 'payment_due', '2027-01-10', 1, 'Due 10 Jan 2027', ?, ?)
                """, arguments: [ts, ts, ts, ts])
        }

        let store = DatedFactStore(database: db)
        let sender = FakeNotificationSender()
        let scheduler = DatedFactNotificationScheduler(store: store, database: db)

        let first = scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: now, calendar: cal)
        #expect(first.map(\.fileID) == ["future"])

        scheduler.markSent(identifier: first[0].identifier)
        let second = scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: now, calendar: cal)
        #expect(second.isEmpty)
    }


    // MARK: - Round 2: reminders fire once even without a click

    @Test("Reminder planned for a future day becomes sent when that day passes without a click")
    func reminderFiresExactlyOnceAcrossDaysWithoutClick() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        let ts = now.timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('bill-once', 1, 'V', '/tmp/bill.pdf', 'Bill.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [ts, ts])
            try d.execute(sql: """
                INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                VALUES ('df-once', 'bill-once', 'payment_due', '2026-12-23', 1, 'Due 23 Dec 2026', ?, ?)
                """, arguments: [ts, ts])
        }

        let store = DatedFactStore(database: db)
        let sender = FakeNotificationSender()
        let scheduler = DatedFactNotificationScheduler(store: store, database: db)

        // First sync plans tomorrow morning's reminder and persists its fire date.
        let first = scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: now, calendar: cal)
        #expect(first.count == 1)
        #expect(cal.component(.day, from: first[0].fireDate) == 21)
        #expect(try db.setting(forKey: DatedFactNotificationScheduler.plannedFireDatesKey) != nil)

        // Advance one day at a time without clicking the notification. Exactly one reminder
        // is ever planned; after its fire time passes the identifier is treated as sent.
        var totalReminders = first.count
        for day in 1...4 {
            let later = cal.date(byAdding: .day, value: day, to: now)!
            let planned = scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: later, calendar: cal)
            totalReminders += planned.count
        }
        #expect(totalReminders == 1)

        let sentRaw = try #require(try db.setting(forKey: DatedFactNotificationScheduler.sentIDsKey))
        #expect(sentRaw.contains(first[0].identifier))
        let plannedRaw = try #require(try db.setting(forKey: DatedFactNotificationScheduler.plannedFireDatesKey))
        #expect(!plannedRaw.contains(first[0].identifier))
    }

    @Test("Snoozing or moving a due date allows a fresh reminder")
    func snoozeAndMovedDateAllowNewReminder() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        let ts = now.timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('lease-move', 1, 'V', '/tmp/lease.pdf', 'Lease.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [ts, ts])
            try d.execute(sql: """
                INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                VALUES ('df-move', 'lease-move', 'renews', '2027-01-10', 4, 'Renews 10 Jan 2027', ?, ?)
                """, arguments: [ts, ts])
        }

        let store = DatedFactStore(database: db)
        let sender = FakeNotificationSender()
        let scheduler = DatedFactNotificationScheduler(store: store, database: db)

        let first = scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: now, calendar: cal)
        #expect(first.count == 1)
        let id = first[0].identifier

        // Simulate the reminder having been sent / planned before the snooze.
        scheduler.markSent(identifier: id)
        #expect(scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: now, calendar: cal).isEmpty)

        // Snoozing clears the sent/planned record, so once the snooze ends it can remind again.
        store.snooze(fileID: "lease-move", kind: .renews, isoDate: "2027-01-10", until: cal.date(byAdding: .day, value: 1, to: now)!, now: now)
        let afterSnoozeEnds = cal.date(byAdding: .day, value: 2, to: now)!
        let afterSnooze = scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: afterSnoozeEnds, calendar: cal)
        #expect(afterSnooze.count == 1)

        // Moving the due date changes the identifier, so a new reminder is scheduled even if
        // the old identifier was sent.
        scheduler.markSent(identifier: afterSnooze[0].identifier)
        try db.write { d in
            try d.execute(sql: "UPDATE dated_facts SET fact_date = '2027-01-20' WHERE id = 'df-move'")
        }
        let moved = scheduler.sync(enabled: true, showDocumentNames: true, sender: sender, now: cal.date(byAdding: .day, value: 3, to: now)!, calendar: cal)
        #expect(moved.count == 1)
        #expect(moved[0].identifier != id)
        #expect(moved[0].identifier == DatedFactNotificationScheduler.identifier(fileID: "lease-move", kind: .renews, isoDate: "2027-01-20"))
    }

    @Test("documentRadar returns one row per file even with multiple month entries")
    func documentRadarDeduplicatesMultipleMonths() throws {
        let (root, db) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date().timeIntervalSince1970
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES ('id-1', 1, 'V', '/tmp/docs/passport.pdf', 'passport.pdf', 'pdf', 100, ?, ?, 0),
                       ('id-2', 2, 'V', '/tmp/docs/license.pdf', 'license.pdf', 'pdf', 100, ?, ?, 0)
                """, arguments: [now, now, now - 10, now - 10])
            try d.execute(sql: """
                INSERT INTO file_entities (id, file_id, entity_type, entity_value, category, created_at)
                VALUES ('e-dt-1', 'id-1', 'doc_type', 'id_proof', 'id_proof', ?),
                       ('e-m-1', 'id-1', 'month', '2026-01', 'id_proof', ?),
                       ('e-m-2', 'id-1', 'month', '2026-06', 'id_proof', ?),
                       ('e-m-3', 'id-1', 'month', '2027-03', 'id_proof', ?),
                       ('e-dt-2', 'id-2', 'doc_type', 'id_proof', 'id_proof', ?)
                """, arguments: [now, now, now, now, now - 10])
        }

        let items = ProactiveEngine(database: db).documentRadar(limit: 2)
        #expect(items.count == 2)
        #expect(items.map(\.fileID) == ["id-1", "id-2"])
    }
}
