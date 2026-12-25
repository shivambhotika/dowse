import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Step 1B Privacy Repair")
struct Step1BPrivacyRepairTests {

    // MARK: - Helper

    private func makeTempDB() throws -> (BrainDatabase, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-step1b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try BrainDatabase(path: dir.appendingPathComponent("dowse.sqlite").path)
        return (db, dir)
    }

    private func registerFile(db: BrainDatabase, dir: URL, name: String, content: String = "hello world") throws -> (FileRecord, URL) {
        let url = dir.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        let rec = try FileIdentityStore(database: db).registerFile(at: url)
        return (rec, url)
    }

    // MARK: - B1: Held-out list (45 cases, written BEFORE changing SecretRedactor.swift)
    // Do NOT tune SecretRedactor against these specific strings.

    @Test("B1 held-out 45-case secret & ordinary suite")
    func b1HeldOutSuite() {
        struct Case {
            let id: String
            let text: String
            let ext: String
            let valueToHide: String? // nil means ordinary text that MUST stay untouched
        }

        let cases: [Case] = [
            // Secrets (28 cases across diverse real-world layouts, synthetic values only)
            Case(id: "H01", text: "Router setup\nmy home wifi password: K9m!pQ2vX7zL", ext: "txt", valueToHide: "K9m!pQ2vX7zL"),
            Case(id: "H02", text: "Streaming login\nNetflix account password: W4r@tY8nB1qZ", ext: "txt", valueToHide: "W4r@tY8nB1qZ"),
            Case(id: "H03", text: "- password: H7x#dF3jK9wP", ext: "md", valueToHide: "H7x#dF3jK9wP"),
            Case(id: "H04", text: "**Password:** M2v$gN6cR8tQ", ext: "md", valueToHide: "M2v$gN6cR8tQ"),
            Case(id: "H05", text: "DB_PASSWORD=P5k!zS9mL4qX", ext: "env", valueToHide: "P5k!zS9mL4qX"),
            Case(id: "H06", text: "service:\n  db_password: T8w%hJ2nV6cB", ext: "yaml", valueToHide: "T8w%hJ2nV6cB"),
            Case(id: "H07", text: "{\n  \"password\": \"G3y&rU7pD9xN\"\n}", ext: "json", valueToHide: "G3y&rU7pD9xN"),
            Case(id: "H08", text: "{\"user\":\"alice\",\"password\":\"Q6b*mK4wZ2fS\"}", ext: "json", valueToHide: "Q6b*mK4wZ2fS"),
            Case(id: "H09", text: "Username: alice  Password: V9d!sL5tR3kM", ext: "txt", valueToHide: "V9d!sL5tR3kM"),
            Case(id: "H10", text: "site,username,password\nexample.org,alice,J4n@xP8qW1zC", ext: "csv", valueToHide: "J4n@xP8qW1zC"),
            Case(id: "H11", text: "Password\nR7m#kY3vN9tG", ext: "txt", valueToHide: "R7m#kY3vN9tG"),
            Case(id: "H12", text: "Password F2w$jB6pX8hQ", ext: "txt", valueToHide: "F2w$jB6pX8hQ"),
            Case(id: "H13", text: "The wifi password is L5q!cT9vM3nR", ext: "txt", valueToHide: "L5q!cT9vM3nR"),
            Case(id: "H14", text: "postgres://alice:N8z&wK4mP2vX@db.example.org:5432/prod", ext: "swift", valueToHide: "N8z&wK4mP2vX"),
            Case(id: "H15", text: "aws_secret_access_key = B3k!yT7rQ9wM2xZ5cV8n", ext: "py", valueToHide: "B3k!yT7rQ9wM2xZ5cV8n"),
            Case(id: "H16", text: "password: amber kettle forest river", ext: "txt", valueToHide: "amber kettle forest river"),
            Case(id: "H17", text: "| Field | Value |\n| --- | --- |\n| Password | X6p#mR2nK8vW |", ext: "md", valueToHide: "X6p#mR2nK8vW"),
            Case(id: "H18", text: "EMAIL_APP_PASSWORD = \"C9t!vB4nM7qW\"", ext: "txt", valueToHide: "C9t!vB4nM7qW"),
            Case(id: "H19", text: "mysql://root:S4d@fG8hJ2kL@10.0.0.5/app", ext: "txt", valueToHide: "S4d@fG8hJ2kL"),
            Case(id: "H20", text: "redis://:Z8x!cV2bN6mQ@cache.example.org:6379", ext: "yml", valueToHide: "Z8x!cV2bN6mQ"),
            Case(id: "H21", text: "clientSecret: \"D7f#gH3jK9lZ\"", ext: "json", valueToHide: "D7f#gH3jK9lZ"),
            Case(id: "H22", text: "Master Password\nmaple-violin-cobalt-9", ext: "md", valueToHide: "maple-violin-cobalt-9"),
            Case(id: "H23", text: "Our staging admin passcode is 84920173", ext: "txt", valueToHide: "84920173"),
            Case(id: "H24", text: "host,user,pass\nmail.example.com,ops,U2i@oP6aS9dF", ext: "csv", valueToHide: "U2i@oP6aS9dF"),
            Case(id: "H25", text: "Backup codes:\n1. ab12-cd34\n2. ef56-gh78", ext: "txt", valueToHide: "ab12-cd34"),
            Case(id: "H26", text: "| API Token | E5r%tY9uI3oP |\n| Notes | internal |", ext: "md", valueToHide: "E5r%tY9uI3oP"),
            Case(id: "H27", text: "export STRIPE_SECRET=K2l!zX6cV9bN", ext: "env", valueToHide: "K2l!zX6cV9bN"),
            Case(id: "H28", text: "Login password for NAS: Y4u#iO8pA2sD", ext: "txt", valueToHide: "Y4u#iO8pA2sD"),

            // Ordinary texts (17 cases that MUST stay completely unchanged)
            Case(id: "O01", text: "Address: Bengaluru, Pin: 560001", ext: "txt", valueToHide: nil),
            Case(id: "O02", text: "Mumbai office PIN: 400 001", ext: "txt", valueToHide: nil),
            Case(id: "O03", text: "secret: Santa list", ext: "txt", valueToHide: nil),
            Case(id: "O04", text: "Password: Required field", ext: "txt", valueToHide: nil),
            Case(id: "O05", text: "api key: see the wiki", ext: "txt", valueToHide: nil),
            Case(id: "O06", text: "Backup codes\nMeeting2026notes", ext: "txt", valueToHide: nil),
            Case(id: "O07", text: "We should rotate the password policy every quarter.", ext: "md", valueToHide: nil),
            Case(id: "O08", text: "The api key must be stored safely by each team.", ext: "txt", valueToHide: nil),
            Case(id: "O09", text: "password = getPassword()", ext: "swift", valueToHide: nil),
            Case(id: "O10", text: "password: your_password", ext: "txt", valueToHide: nil),
            Case(id: "O11", text: "TOKEN=${API_TOKEN}", ext: "env", valueToHide: nil),
            Case(id: "O12", text: "password: <enter password here>", ext: "txt", valueToHide: nil),
            Case(id: "O13", text: "Secret: none", ext: "txt", valueToHide: nil),
            Case(id: "O14", text: "PIN code 110001 New Delhi", ext: "txt", valueToHide: nil),
            Case(id: "O15", text: "Reset password link expires in 15 minutes.", ext: "txt", valueToHide: nil),
            Case(id: "O16", text: "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A\n-----END PUBLIC KEY-----", ext: "pem", valueToHide: nil),
            Case(id: "O17", text: "Password: optional", ext: "txt", valueToHide: nil)
        ]

        var secretPassed = 0
        var secretMissed: [String] = []
        var ordinaryPassed = 0
        var ordinaryFailed: [String] = []

        for c in cases {
            let res = SecretRedactor.redact(text: c.text, fileExtension: c.ext)
            if let value = c.valueToHide {
                if !res.text.contains(value) && res.foundSecret {
                    secretPassed += 1
                } else {
                    secretMissed.append(c.id)
                }
            } else {
                if res.text == c.text && !res.foundSecret {
                    ordinaryPassed += 1
                } else {
                    ordinaryFailed.append(c.id)
                }
            }
        }

        print("B1_HELDOUT secrets=\(secretPassed)/28 missed=\(secretMissed) ordinary=\(ordinaryPassed)/17 failed=\(ordinaryFailed)")
        #expect(secretMissed.isEmpty, "Held-out secrets missed: \(secretMissed)")
        #expect(ordinaryFailed.isEmpty, "Held-out ordinary texts changed: \(ordinaryFailed)")
    }

    // MARK: - B1: Generated combinations (17 prompt layouts × labels × 10+ value shapes + 6 ordinary)

    @Test("B1 generated 17 layouts across labels and 10 value shapes")
    func b1GeneratedLayouts() {
        let values = [
            "Zq7fakeVal9x",
            "Kp3!mR8#vN2w",
            "9f8e7d6c5b4a3210",
            "X1a2B3c4D5e6F7g8",
            "Tr4$yU8&iO2p",
            "mN9bV6cX3zL1qW",
            "4829103847",
            "vP5_qR9-sT3uW7",
            "AbC123!@#dEf",
            "Hj8+kL2=mN6/pQ"
        ]
        let labels = ["password", "Password", "db_password", "passcode"]

        var total = 0
        var passed = 0
        var missed: [String] = []

        for (vi, val) in values.enumerated() {
            for label in labels {
                let layouts: [(String, String, String)] = [
                    ("L01-bullet", "- \(label): \(val)", "md"),
                    ("L02-prefix-wifi", "my home wifi \(label): \(val)", "txt"),
                    ("L03-prefix-acct", "Netflix account \(label): \(val)", "txt"),
                    ("L04-bold", "**\(label):** \(val)", "md"),
                    ("L05-env", "DB_\(label.uppercased())=\(val)", "env"),
                    ("L06-yaml", "db_\(label.lowercased()): \(val)", "yaml"),
                    ("L07-json-line", "{\n  \"\(label)\": \"\(val)\"\n}", "json"),
                    ("L08-json-inline", "{\"user\":\"a\",\"\(label)\":\"\(val)\"}", "json"),
                    ("L09-same-line", "Username: bob  \(label): \(val)", "txt"),
                    ("L10-csv", "site,username,\(label)\nexample.com,bob,\(val)", "csv"),
                    ("L11-next-line", "\(label)\n\(val)", "txt"),
                    ("L12-no-colon", "\(label) \(val)", "txt"),
                    ("L13-prose-is", "The wifi \(label) is \(val)", "txt"),
                    ("L14-url", "postgres://bob:\(val)@db.example.com/app", "txt"),
                    ("L15-aws-secret", "aws_secret_access_key = \(val)", "txt"),
                    ("L16-passphrase", "\(label): correct horse battery staple", "txt"),
                    ("L17-table", "| \(label) | \(val) |", "md")
                ]
                for (name, text, ext) in layouts {
                    total += 1
                    let expectedHidden = (name == "L16-passphrase") ? "correct horse battery staple" : val
                    let res = SecretRedactor.redact(text: text, fileExtension: ext)
                    if !res.text.contains(expectedHidden) && res.foundSecret {
                        passed += 1
                    } else {
                        missed.append("\(name)/\(label)/v\(vi)")
                    }
                }
            }
        }

        // Exact 6 ordinary texts from prompt
        let ordinaryTexts = [
            "Pin: 560001",
            "PIN: 400 001",
            "secret: Santa list",
            "Password: Required field",
            "api key: see the wiki",
            "Backup codes\nMeeting2026notes"
        ]
        var ordinaryFailed: [String] = []
        for text in ordinaryTexts {
            let res = SecretRedactor.redact(text: text, fileExtension: "txt")
            if res.text != text || res.foundSecret {
                ordinaryFailed.append(text)
            }
        }

        print("B1_GENERATED secret=\(passed)/\(total) missedCount=\(missed.count) ordinaryFailed=\(ordinaryFailed.count)")
        if !missed.isEmpty { print("B1_GENERATED_SAMPLE_MISSES \(missed.prefix(10))") }
        #expect(missed.isEmpty, "Generated secret cases missed: \(missed.count) e.g. \(missed.prefix(5))")
        #expect(ordinaryFailed.isEmpty, "Ordinary texts modified: \(ordinaryFailed)")
    }

    // MARK: - B2: Cross-chunk private key & recovery codes

    @Test("B2 cross-chunk private key and recovery codes are removed together")
    func b2CrossChunkCleanup() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (rec, _) = try registerFile(db: db, dir: dir, name: "split-key.txt", content: "placeholder")
        let keyPart1 = "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSj"
        let keyPart2 = "FAKEKEYSEGMENT999888777\n-----END PRIVATE KEY-----"
        let recPart1 = "Recovery codes for example account:"
        let recPart2 = "1234-5678\n9012-3456"

        try db.write { d in
            let now = Date().timeIntervalSince1970
            try d.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                VALUES (?, ?, 0, ?, 10, ?), (?, ?, 1, ?, 10, ?), (?, ?, 2, ?, 10, ?), (?, ?, 3, ?, 10, ?)
                """, arguments: [
                    UUID().uuidString, rec.id, keyPart1, now,
                    UUID().uuidString, rec.id, keyPart2, now,
                    UUID().uuidString, rec.id, recPart1, now,
                    UUID().uuidString, rec.id, recPart2, now
                ])
        }

        let store = FilePrivacyStore(database: db)
        _ = await store.recheckExistingFilesAsync(owner: "test-b2")

        let remaining = try await db.queue.read { d in
            try String.fetchAll(d, sql: "SELECT text_content FROM chunks WHERE file_id = ? ORDER BY chunk_index", arguments: [rec.id])
        }.joined(separator: "\n")

        #expect(!remaining.contains("FAKEKEYSEGMENT999888777"))
        #expect(!remaining.contains("1234-5678"))
        #expect(!remaining.contains("9012-3456"))
        #expect(store.isPrivateForAI(fileID: rec.id) == true)
    }

    // MARK: - B3: Cleaned file keeps protection on re-check

    @Test("B3 re-checking an already-cleaned file keeps it private")
    func b3CleanedFileStaysPrivate() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (rec, _) = try registerFile(db: db, dir: dir, name: "wifi-note.txt")
        try db.write { d in
            let now = Date().timeIntervalSince1970
            try d.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                VALUES (?, ?, 0, 'wifi password: ••••', 4, ?)
                """, arguments: [UUID().uuidString, rec.id, now])
        }

        let store = FilePrivacyStore(database: db)
        store.updateFile(
            fileID: rec.id, fileName: rec.fileName, path: rec.currentPath,
            ext: "txt", category: "note", text: "wifi password: ••••", foundSecret: true
        )
        #expect(store.isPrivateForAI(fileID: rec.id) == true)

        // Simulate a future rules_version bump causing a background re-check.
        try db.write { d in
            try d.execute(sql: "UPDATE file_privacy SET rules_version = 0 WHERE file_id = ?", arguments: [rec.id])
        }
        _ = await store.recheckExistingFilesAsync(owner: "test-b3")
        #expect(store.isPrivateForAI(fileID: rec.id) == true)
    }

    // MARK: - B4: Unread / failed / no-text image or PDF stays private

    @Test("B4 unread PDF stays private; truly text-less installer can be checked")
    func b4NoTextFiles() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (pdfRec, _) = try registerFile(db: db, dir: dir, name: "scan_004.pdf")
        let (dmgRec, _) = try registerFile(db: db, dir: dir, name: "tool-installer.dmg")

        let store = FilePrivacyStore(database: db)
        _ = await store.recheckExistingFilesAsync(owner: "test-b4")

        #expect(store.isPrivateForAI(fileID: pdfRec.id) == true)
        #expect(store.isPrivateForAI(fileID: dmgRec.id) == false)
    }

    // MARK: - B5: File changed while closed resets file_privacy to unchecked

    @Test("B5 registerFiles resets file_privacy in the same write when file changed")
    func b5ChangedFileResetsPrivacy() throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (rec, url) = try registerFile(db: db, dir: dir, name: "notes.txt", content: "ordinary text")
        let privacyStore = FilePrivacyStore(database: db)
        privacyStore.updateFile(
            fileID: rec.id, fileName: rec.fileName, path: rec.currentPath,
            ext: "txt", category: "note", text: "ordinary text", foundSecret: false
        )
        #expect(privacyStore.isPrivateForAI(fileID: rec.id) == false)

        // Modify file while closed.
        try Data("ordinary text plus much more content now".utf8).write(to: url)
        _ = try FileIdentityStore(database: db).registerFiles(at: [url])

        #expect(privacyStore.isPrivateForAI(fileID: rec.id) == true)
    }

    // MARK: - B6: Pending scrub flag, full-text sign scan, re-embed queued

    @Test("B6 redacting a chunk re-enqueues embedChunks and scans signs past 4000 chars")
    func b6ScrubFlagAndReEmbed() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (rec, _) = try registerFile(db: db, dir: dir, name: "long-doc.txt")
        let padding = String(repeating: "ordinary filler paragraph words. ", count: 160) // > 5000 chars
        let latePrivate = padding + "\nPassport\nDate of Birth: 1990-01-01\nNationality: Example"
        let secretChunk = "db_password: Zq7fakeVal9x"

        try db.write { d in
            let now = Date().timeIntervalSince1970
            try d.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                VALUES (?, ?, 0, ?, 100, ?), (?, ?, 1, ?, 10, ?)
                """, arguments: [
                    UUID().uuidString, rec.id, latePrivate, now,
                    UUID().uuidString, rec.id, secretChunk, now
                ])
        }

        let store = FilePrivacyStore(database: db)
        let res = await store.recheckExistingFilesAsync(owner: "test-b6")
        #expect(res.redactedChunks >= 1)
        #expect(store.isPrivateForAI(fileID: rec.id) == true)

        let embedJobs = try await db.queue.read { d in
            try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM jobs WHERE job_type = 'embedChunks'") ?? 0
        }
        #expect(embedJobs >= 1)

        // Pending scrub flag should be cleared after successful scrub.
        let pending = try db.setting(forKey: FilePrivacy.scrubPendingSettingKey)
        #expect(pending == nil || pending == "0")
    }

    // MARK: - B7: ReceivedItemStore two-phase pending/complete

    @Test("B7 unfinished upload is not treated as duplicate and is cleaned at startup")
    func b7TwoPhaseUploadLedger() throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ReceivedItemStore(database: db)

        // Begin upload (pending), simulate crash before complete.
        #expect(store.beginPending(uploadID: "up-1", fileName: "photo.jpg", phoneID: "p1", phoneName: "Test Phone", byteSize: 100) == true)
        #expect(store.existingCompleted(uploadID: "up-1") == nil)

        // Startup cleanup removes pending rows.
        store.cleanupPending()
        #expect(store.existing(uploadID: "up-1") == nil)

        // Full success flow: begin -> markComplete -> duplicate returns existing.
        #expect(store.beginPending(uploadID: "up-2", fileName: "doc.pdf", phoneID: "p1", phoneName: "Test Phone", byteSize: 200) == true)
        store.markComplete(uploadID: "up-2", fileName: "doc.pdf", byteSize: 200)
        #expect(store.existingCompleted(uploadID: "up-2")?.fileName == "doc.pdf")
        #expect(store.beginPending(uploadID: "up-2", fileName: "doc.pdf", phoneID: "p1", phoneName: "Test Phone", byteSize: 200) == false)
    }
}

@Suite("Password layouts found in the last review")
struct PasswordReviewTests {
    static let value = "Zq7fakeVal9x"

    @Test("The value is hidden", arguments: [
        ("Password - Zq7fakeVal9x", "txt"), ("password → Zq7fakeVal9x", "txt"), ("pwd: Zq7fakeVal9x", "txt"),
        ("Wifi pass: Zq7fakeVal9x", "txt"), ("Passwort: Zq7fakeVal9x", "txt"), ("DB_PASS=Zq7fakeVal9x", "env"),
        ("user,pwd\nbob,Zq7fakeVal9x", "csv"), ("name,password\n\"Smith, Bob\",Zq7fakeVal9x", "csv"),
        ("site\tuser\tpassword\nx\tbob\tZq7fakeVal9x", "tsv"),
        ("| Site | User | Password |\n|---|---|---|\n| x | bob | Zq7fakeVal9x |", "md"),
        ("password: Zq7fakeVal9x, user: bob", "txt"), ("Password: Zq7fakeVal9x\r\nnext", "txt")
    ])
    func hidden(text: String, ext: String) {
        let r = SecretRedactor.redact(text: text, fileExtension: ext)
        #expect(r.foundSecret)
        #expect(!r.text.contains(Self.value))
    }

    @Test("Unsure keeps the words and hides the file", arguments: [
        "password: sunshine", "password: my dog Rex", "The admin password is Tiger"
    ])
    func unsure(text: String) {
        let r = SecretRedactor.redact(text: text, fileExtension: "txt")
        #expect(r.text == text)
        #expect(r.shouldMarkPrivate)
    }

    @Test("Ordinary words are left alone", arguments: [
        "Address: 12 Lake Road, Pune, Pin: 411045", "Password reset: https://example.com/help",
        "Password policy: 12 characters or more", "Shipping: 2026-12-25", "Secretary: Asha-Rao",
        "Secret Santa: 25-Dec-2026", "Spinning class: 18:30-19:30", "The password is required.", "Pineapple: 250g/box",
        "Write down your recovery phrase and keep it somewhere safe and never share it with anyone else"
    ])
    func ordinary(text: String) {
        let r = SecretRedactor.redact(text: text, fileExtension: "txt")
        #expect(r.text == text)
        #expect(!r.shouldMarkPrivate)
    }
}
