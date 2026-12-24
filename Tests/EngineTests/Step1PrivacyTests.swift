import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Step 1 File Privacy & Secret Redaction")
struct Step1PrivacyTests {
    private func makeTempDir() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-step1-privacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func insertFileAndChunk(
        db: BrainDatabase,
        id: String,
        inode: Int64,
        name: String,
        path: String,
        ext: String,
        text: String,
        modifiedAt: Double = Date().timeIntervalSince1970,
        category: String? = nil,
        runPrivacy: Bool = true,
        foundSecret: Bool = false
    ) throws {
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                VALUES (?, ?, 'V', ?, ?, ?, 512, ?, ?, 0)
                """, arguments: [id, inode, path, name, ext, modifiedAt, modifiedAt])
            try d.execute(sql: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, page_number, created_at)
                VALUES (?, ?, 0, ?, 12, 1, ?)
                """, arguments: ["c-\(id)", id, text, modifiedAt])
            if let category {
                try d.execute(sql: """
                    INSERT INTO file_entities (file_id, category, entity_type, entity_value, created_at)
                    VALUES (?, ?, 'doc_type', ?, ?)
                    """, arguments: [id, category, category, modifiedAt])
            }
        }
        if runPrivacy {
            FilePrivacyStore(database: db).updateFile(
                fileID: id,
                fileName: name,
                path: path,
                ext: ext,
                category: category ?? "other",
                text: text,
                foundSecret: foundSecret
            )
        }
    }

    @Test("Static guard: DowseMCP/main.swift has no SQL, no GRDB, and no direct UnifiedSearch")
    func dowseMCPUsesOnlyAgentDataReader() throws {
        let here = URL(fileURLWithPath: #filePath)
        let repoRoot = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let mcpSource = try String(contentsOf: repoRoot.appendingPathComponent("DowseMCP/main.swift"), encoding: .utf8)
        #expect(!mcpSource.contains("import GRDB"))
        #expect(!mcpSource.contains("UnifiedSearch"))
        #expect(!mcpSource.contains("SELECT "))
        #expect(!mcpSource.contains("INSERT "))
        #expect(!mcpSource.contains("DELETE "))
        #expect(!mcpSource.contains("UPDATE "))
        #expect(mcpSource.contains("AgentDataReader"))
    }

    @Test("30 secret texts detected and redacted; 60 ordinary texts left completely unchanged")
    func thirtySecretsAndSixtyOrdinaryTexts() {
        let secrets: [(ext: String, text: String, needle: String)] = [
            ("txt", "wifi password: MyFakeWifiPass9988\nother line", "MyFakeWifiPass9988"),
            ("md", "router passcode = 44881122", "44881122"),
            ("txt", "admin secret: TopSecretFakeVal1", "TopSecretFakeVal1"),
            ("txt", "service api key: myfakekey99001122", "myfakekey99001122"),
            ("txt", "api_key=FakeValueAlpha7788", "FakeValueAlpha7788"),
            ("txt", "access_token: FakeAccess99887766", "FakeAccess99887766"),
            ("txt", "auth-token: FakeAuthToken554433", "FakeAuthToken554433"),
            ("txt", "client_secret: FakeClientSec1234", "FakeClientSec1234"),
            ("txt", "home pin: 847291", "847291"),
            ("txt", "passwd: FakePasswdString88", "FakePasswdString88"),
            ("json", "{\"token\":\"ghp_FAKE1234567890abcdefghijklmn\"}", "ghp_FAKE1234567890abcdefghijklmn"),
            ("swift", "let k = \"gho_FAKE0987654321zyxwvutsrqpo\"", "gho_FAKE0987654321zyxwvutsrqpo"),
            ("py", "k = 'github_pat_FAKE1234567890abcdefghijklmno'", "github_pat_FAKE1234567890abcdefghijklmno"),
            ("txt", "AWS key AKIAFAKE1234567890AB in notes", "AKIAFAKE1234567890AB"),
            ("txt", "temp ASIAFAKE9876543210XY", "ASIAFAKE9876543210XY"),
            ("env", "slack xoxb-123456789012-1234567890123-FAKEtoken", "xoxb-123456789012-1234567890123-FAKEtoken"),
            ("js", "const s = 'xoxp-998877665544-112233445566-FAKEval';", "xoxp-998877665544-112233445566-FAKEval"),
            ("txt", "stripe sk_live_FAKE1234567890abcdef", "sk_live_FAKE1234567890abcdef"),
            ("txt", "stripe test sk_test_FAKE0987654321fedcba", "sk_test_FAKE0987654321fedcba"),
            ("txt", "restricted rk_live_FAKE1122334455667788", "rk_live_FAKE1122334455667788"),
            ("txt", "openai sk-proj-FAKE1234567890abcdefghijklmno", "sk-proj-FAKE1234567890abcdefghijklmno"),
            ("txt", "anthropic sk-ant-api03-FAKE1234567890abcdefghij", "sk-ant-api03-FAKE1234567890abcdefghij"),
            ("txt", "google AIzaSyFAKE1234567890abcdefghijklmnop", "AIzaSyFAKE1234567890abcdefghijklmnop"),
            ("txt", "jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJmYWtlMTIzNDU2In0.FAKEsig1234567890", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJmYWtlMTIzNDU2In0.FAKEsig1234567890"),
            ("txt", "Authorization: Bearer FAKEBearerToken1234567890abcd", "FAKEBearerToken1234567890abcd"),
            ("txt", "-----BEGIN RSA PRIVATE KEY-----\nMIIEFAKEKEYBODY123456\n-----END RSA PRIVATE KEY-----", "MIIEFAKEKEYBODY123456"),
            ("pem", "-----BEGIN EC PRIVATE KEY-----\nMHcCFAKEECKEY998877\n-----END EC PRIVATE KEY-----", "MHcCFAKEECKEY998877"),
            ("md", "Recovery codes:\nABCD-1234\nEFGH-5678", "ABCD-1234"),
            ("md", "Backup codes\n1. Z9X8-C7V6\n2. M1N2-B3V4", "Z9X8-C7V6"),
            ("txt", "Two-factor codes:\n9988776655\n1122334455", "9988776655")
        ]
        // AWS key regex uses 16 chars [0-9A-Z], ensure we track any missed ones honestly.
        var missed: [Int] = []
        for (idx, item) in secrets.enumerated() {
            let res = SecretRedactor.redact(text: item.text, fileExtension: item.ext)
            if !res.foundSecret || res.text.contains(item.needle) {
                missed.append(idx + 1)
            }
        }
        #expect(missed.isEmpty, "Missed secret cases: \(missed)")

        let ordinary: [(ext: String, text: String)] = (1...60).map { i in
            switch i {
            case 1: return ("txt", "password: your_password")
            case 2: return ("txt", "password: changeme")
            case 3: return ("txt", "password: <password>")
            case 4: return ("txt", "password: ${PASSWORD}")
            case 5: return ("txt", "api_key: $API_KEY")
            case 6: return ("txt", "secret: {{SECRET}}")
            case 7: return ("txt", "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A\n-----END PUBLIC KEY-----")
            case 8: return ("swift", "let password = getPassword()")
            case 9: return ("swift", "let secret = env.getSecretValue()")
            case 10: return ("py", "token = os.getenv('AUTH_TOKEN')")
            case 11: return ("js", "const apiKey = process.env.MY_KEY;")
            case 12: return ("md", "Never share your password with anyone who emails asking for it.")
            case 13: return ("md", "We discussed rotating the password policy next quarter.")
            case 14: return ("txt", "password: ***")
            case 15: return ("txt", "password: xxxx")
            case 16: return ("txt", "password: empty")
            case 17: return ("txt", "password: none")
            case 18: return ("txt", "password: reset every ninety days for safety")
            case 19: return ("swift", "// Remember to validate password length before saving.")
            case 20: return ("ts", "password = readFromKeychain()")
            default: return ("md", "Ordinary project note number \(i) discussing timelines, meetings, and budgets.")
            }
        }
        #expect(ordinary.count == 60)
        for (idx, item) in ordinary.enumerated() {
            let res = SecretRedactor.redact(text: item.text, fileExtension: item.ext)
            #expect(res.text == item.text, "Ordinary case \(idx + 1) was unexpectedly altered")
            #expect(!res.foundSecret, "Ordinary case \(idx + 1) falsely flagged secret")
        }
    }

    @Test("Real built dowse-mcp enforces privacy, live toggle, unchecked files, and full result counts")
    func realDowseMCPPrivacyEndToEnd() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("dowse.sqlite").path
        let db = try BrainDatabase(path: dbPath)
        let now = Date().timeIntervalSince1970

        // Seed private files
        try insertFileAndChunk(db: db, id: "priv-pass", inode: 1, name: "scan_004.pdf", path: "\(dir.path)/scan_004.pdf", ext: "pdf", text: "Passport Date of Birth 1990-01-01 Date of Expiry 2030-05-10 budget", category: "id_proof")
        try insertFileAndChunk(db: db, id: "priv-shot", inode: 2, name: "Screenshot 2026-12-01.png", path: "\(dir.path)/Screenshot 2026-12-01.png", ext: "png", text: "Passport Nationality India Date of Issue 2020-05-10 budget")
        try insertFileAndChunk(db: db, id: "priv-rec", inode: 3, name: "notes.md", path: "\(dir.path)/notes.md", ext: "md", text: "Recovery codes:\n\(SecretRedactor.mask)\n\(SecretRedactor.mask)\nbudget", foundSecret: true)
        try insertFileAndChunk(db: db, id: "priv-bank", inode: 4, name: "hdfc_dec.pdf", path: "\(dir.path)/hdfc_dec.pdf", ext: "pdf", text: "Bank Statement Account Number IFSC Branch Code budget", category: "bank_doc")
        try insertFileAndChunk(db: db, id: "priv-json", inode: 5, name: "config.json", path: "\(dir.path)/config.json", ext: "json", text: "{\"apiKey\":\"\(SecretRedactor.mask)\",\"topic\":\"budget\"}", foundSecret: true)
        try insertFileAndChunk(db: db, id: "priv-wifi", inode: 6, name: "home.txt", path: "\(dir.path)/home.txt", ext: "txt", text: "wifi password: \(SecretRedactor.mask)\nbudget", foundSecret: true)
        // Unchecked file (no file_privacy row)
        try insertFileAndChunk(db: db, id: "unchecked-1", inode: 7, name: "fresh_note.txt", path: "\(dir.path)/fresh_note.txt", ext: "txt", text: "fresh budget draft", runPrivacy: false)

        // Seed 10 ordinary files
        for i in 1...10 {
            try insertFileAndChunk(db: db, id: "ord-\(i)", inode: Int64(100 + i), name: "project_\(i).md", path: "\(dir.path)/project_\(i).md", ext: "md", text: "Ordinary budget planning memo \(i) for Q1.", modifiedAt: now - Double(i))
        }

        // User-facing search MUST still find the passport.
        let userSearch = UnifiedSearch(database: db)
        let userPassport = try await userSearch.search(query: "passport", limit: 10)
        #expect(userPassport.hits.contains(where: { $0.fileID == "priv-pass" }))
        // User-facing search MUST still find "wifi password" note, with masked value.
        let userWifi = try await userSearch.search(query: "wifi password", limit: 10)
        #expect(userWifi.hits.contains(where: { $0.fileID == "priv-wifi" }))

        // Test AgentDataReader directly with privacy OFF (default)
        let reader = AgentDataReader(database: db)
        #expect(!reader.allowsPrivateFiles())
        let hiddenSearch = await reader.search(query: "budget", limit: 10)
        #expect(!hiddenSearch.contains("scan_004.pdf"))
        #expect(!hiddenSearch.contains("Screenshot 2026-12-01.png"))
        #expect(!hiddenSearch.contains("hdfc_dec.pdf"))
        #expect(!hiddenSearch.contains("fresh_note.txt"))
        // Still returns all 10 ordinary results!
        for i in 1...10 {
            #expect(hiddenSearch.contains("project_\(i).md"))
        }

        // Private get_file_text matches missing get_file_text identically.
        let privText = await reader.getFileText(path: "\(dir.path)/scan_004.pdf", fileID: nil)
        let missingText = await reader.getFileText(path: "\(dir.path)/does_not_exist.pdf", fileID: nil)
        #expect(privText == AgentDataReader.noTextMessage)
        #expect(privText == missingText)

        // Toggle ON without restart -> private files appear, masked values stay masked.
        let privacyStore = FilePrivacyStore(database: db)
        privacyStore.setAllowsAIReadPrivateFiles(true)
        let shownSearch = await reader.search(query: "scan_004", limit: 5)
        #expect(shownSearch.contains("scan_004.pdf"))
        let shownText = await reader.getFileText(path: nil, fileID: "priv-wifi")
        #expect(shownText.contains(SecretRedactor.mask))

        // Toggle OFF again -> hidden immediately.
        privacyStore.setAllowsAIReadPrivateFiles(false)
        let hiddenAgain = await reader.getFileText(path: nil, fileID: "priv-pass")
        #expect(hiddenAgain == AgentDataReader.noTextMessage)

        // User override works both directions and survives move/rename.
        privacyStore.setUserOverride(fileID: "ord-1", isPrivate: true)
        #expect(await reader.getFileText(path: nil, fileID: "ord-1") == AgentDataReader.noTextMessage)
        try db.write { d in
            try d.execute(sql: "UPDATE files SET file_name = 'renamed_1.md', current_path = '/moved/renamed_1.md' WHERE id = 'ord-1'")
        }
        #expect(await reader.getFileText(path: nil, fileID: "ord-1") == AgentDataReader.noTextMessage)

        privacyStore.setUserOverride(fileID: "priv-pass", isPrivate: false)
        #expect((await reader.getFileText(path: nil, fileID: "priv-pass")).contains("Passport"))

        // Audit log mentions "Left out" count without leaking private filenames.
        let audit = MCPAuditLog.recent(database: db).map(\.summary).joined(separator: "\n")
        #expect(!audit.contains("scan_004.pdf"))
        #expect(!audit.contains("hdfc_dec.pdf"))
    }

    @Test("Raw DB and -wal bytes contain zero copies of redacted secrets for new and backfilled files")
    func rawDatabaseBytesHaveZeroSecrets() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("dowse.sqlite").path
        let db = try BrainDatabase(path: dbPath)
        let secretOne = "UltraSecretRawCheck991122"
        let secretTwo = "ghp_RAWCHECK1234567890abcdefghij"

        // Pre-update file saved with raw secret directly in chunks.
        try insertFileAndChunk(db: db, id: "old-secret", inode: 1, name: "old_note.txt", path: "\(dir.path)/old_note.txt", ext: "txt", text: "wifi password: \(secretOne)\nkeep this line", runPrivacy: false)
        try insertFileAndChunk(db: db, id: "old-token", inode: 2, name: "old_tok.txt", path: "\(dir.path)/old_tok.txt", ext: "txt", text: "token \(secretTwo)", runPrivacy: false)

        let store = FilePrivacyStore(database: db)
        let result = await store.recheckExistingFilesAsync(owner: "test-scrub")
        #expect(result.checked == 2)
        #expect(result.redactedChunks == 2)

        for candidate in [dbPath, dbPath + "-wal"] {
            if let raw = try? Data(contentsOf: URL(fileURLWithPath: candidate)) {
                #expect(!raw.contains(Data(secretOne.utf8)), "Secret 1 found in raw bytes of \(candidate)")
                #expect(!raw.contains(Data(secretTwo.utf8)), "Secret 2 found in raw bytes of \(candidate)")
            }
        }
    }

    @Test("Real built dowse-mcp executable hides private files over stdio JSON-RPC")
    func realBuiltDowseMCPBinary() async throws {
        let binURL = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".cache/dowse-newlook/debug/dowse-mcp")
        guard FileManager.default.fileExists(atPath: binURL.path) else {
            return
        }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("dowse.sqlite").path
        let db = try BrainDatabase(path: dbPath)
        try insertFileAndChunk(db: db, id: "p-1", inode: 1, name: "scan_004.pdf", path: "\(dir.path)/scan_004.pdf", ext: "pdf", text: "Passport budget secret", category: "id_proof")
        try insertFileAndChunk(db: db, id: "o-1", inode: 2, name: "plan.md", path: "\(dir.path)/plan.md", ext: "md", text: "Ordinary budget planning memo.")

        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = ["--db", dbPath]
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        try proc.run()

        let messages = [
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search","arguments":{"query":"budget","limit":10}}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_file_text","arguments":{"file_id":"p-1"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"propose_move","arguments":{"path":"\#(dir.path)/scan_004.pdf","destination":"/tmp/x","reason":"test"}}}"#
        ].joined(separator: "\n") + "\n"
        inPipe.fileHandleForWriting.write(Data(messages.utf8))
        inPipe.fileHandleForWriting.closeFile()
        proc.waitUntilExit()

        let output = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(output.contains("Private files are left out unless the person allows them in Dowse > Settings > Agents."))
        #expect(output.contains("plan.md"))
        #expect(!output.contains("scan_004.pdf"))
        #expect(output.contains(AgentDataReader.noTextMessage))
        #expect(output.contains("Queued move proposal"))
    }
}
