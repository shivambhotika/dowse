import Foundation
import NaturalLanguage
import GRDB

/// Phase A — Concept synonym graph, document classification, and structured entity extraction.
/// Zero downloads, zero network, safe on arbitrary files AND iCloud `dataless` metadata.
public enum DocumentCategory: String, Sendable, CaseIterable {
    case idProof = "id_proof"
    case taxReturn = "tax_return"
    case bankDoc = "bank_doc"
    case invoiceReceipt = "invoice_receipt"
    case resume = "resume"
    case contract = "contract"
    case credentials = "credentials"
    case travel = "travel"
    case designBook = "design_book"
    case screenshot = "screenshot"
    case code = "code"
    case note = "note"
    case media = "media"
    case other = "other"

    public var displayLabel: String {
        switch self {
        case .idProof: return "ID Proof"
        case .taxReturn: return "Tax Return"
        case .bankDoc: return "Bank Document"
        case .invoiceReceipt: return "Invoice / Receipt"
        case .resume: return "Resume / CV"
        case .contract: return "Contract"
        case .credentials: return "Credentials"
        case .travel: return "Travel"
        case .designBook: return "Book / Design"
        case .screenshot: return "Screenshot"
        case .code: return "Code"
        case .note: return "Note"
        case .media: return "Media"
        case .other: return "Document"
        }
    }
}

public struct ExtractedEntity: Sendable, Equatable, Hashable {
    public let type: String  // "doc_type", "vendor", "month", "year", "concept"
    public let value: String // lowercase normalized
}

public enum SemanticConcepts {
    /// Bidirectional concept synonym graph connecting everyday human intent to real filenames.
    public static let conceptGroups: [String: [String]] = [
        "kyc": ["aadhaar", "aadhar", "adhar", "pan", "passport", "license", "licence", "voter", "cheque", "cheq", "ekyc"],
        "id": ["aadhaar", "aadhar", "adhar", "pan", "passport", "license", "licence", "voter", "idproof", "identity"],
        "identity": ["aadhaar", "aadhar", "adhar", "pan", "passport", "license", "licence", "voter"],
        "tax": ["gst", "gstr", "gstr3b", "gstr1", "itr", "tds", "form16", "tax", "challan", "26as"],
        "filing": ["gst", "gstr", "gstr3b", "gstr1", "itr", "tds", "form16", "return", "filing"],
        "bank": ["hdfc", "icici", "sbi", "axis", "kotak", "cheque", "check", "statement", "passbook", "ifsc", "bank"],
        "proof": ["cheque", "aadhaar", "aadhar", "passport", "license", "licence", "statement", "bill", "utility"],
        "salary": ["payslip", "salary", "payroll", "ctc", "offer", "compensation", "form16", "appraisal"],
        "payslip": ["payslip", "salary", "payroll", "wage"],
        "password": ["1password", "emergency", "kit", "recovery", "backup", "key", "passkey", "credential"],
        "recovery": ["1password", "emergency", "kit", "recovery", "seed", "backup"],
        "secret": ["1password", "emergency", "kit", "recovery", "credential"],
        "cv": ["resume", "cv", "biodata", "curriculum"],
        "resume": ["resume", "cv", "biodata"],
        "invoice": ["invoice", "bill", "receipt", "gst", "payment", "order"],
        "receipt": ["receipt", "invoice", "bill", "payment"],
        "bill": ["bill", "invoice", "receipt", "electricity", "broadband", "utility"],
        "travel": ["flight", "ticket", "boarding", "pnr", "itinerary", "hotel", "visa", "passport", "indigo", "airindia"],
        "flight": ["flight", "ticket", "boarding", "pnr", "itinerary", "airline"],
        "visa": ["visa", "passport", "itinerary", "flight", "embassy"],
        "contract": ["contract", "agreement", "nda", "msa", "mou", "lease", "rent", "deed"],
        "agreement": ["agreement", "contract", "nda", "msa", "mou", "lease", "rent"],
        "rent": ["rent", "lease", "agreement", "landlord", "deposit"],
        "medical": ["medical", "health", "insurance", "policy", "hospital", "prescription", "report", "lab", "claim"],
        "insurance": ["insurance", "policy", "claim", "premium", "health", "motor"],
        "hierarchy": ["refactoring", "laws", "ux", "design", "typography", "layout"],
        "typography": ["refactoring", "ux", "design", "font", "type"],
        "ux": ["ux", "laws", "refactoring", "design", "interface", "usability"]
    ]

    private static let knownVendors: Set<String> = [
        "hdfc", "icici", "sbi", "axis", "kotak", "amex", "stripe", "razorpay",
        "apple", "google", "amazon", "aws", "vercel", "supabase", "notion",
        "figma", "openai", "anthropic", "1password", "indigo", "uber", "swiggy",
        "zomato", "airtel", "jio", "zerodha", "groww", "upstox"
    ]

    private static let codeExts: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "py", "cpp", "c", "h", "xml",
        "json", "jar", "kt", "rs", "go", "css", "html", "sql", "sh", "lock"
    ]

    private static let mediaExts: Set<String> = [
        "mp4", "mov", "m4v", "mp3", "m4a", "wav", "flac", "aac"
    ]

    /// Expands query tokens through the concept synonym graph (preserving original tokens first).
    public static func expandConcepts(tokens: [String]) -> (expandedTerms: [String], matchedConceptKeys: [String]) {
        var expanded = Set<String>()
        var conceptKeys: [String] = []
        for token in tokens {
            expanded.insert(token)
            if let synonyms = conceptGroups[token] {
                conceptKeys.append(token)
                for s in synonyms { expanded.insert(s) }
            }
        }
        return (Array(expanded), conceptKeys)
    }

    /// Classifies a document safely using filename tokens, path, extension, and optional text snippet.
    public static func classify(fileName: String, path: String, ext: String, textSnippet: String = "") -> DocumentCategory {
        let lowerName = fileName.lowercased()
        let lowerPath = path.lowercased()
        let tokens = Set(UnifiedSearch.tokenize(fileName + " " + path))
        let snippetLower = textSnippet.lowercased()

        if lowerName.hasPrefix("screenshot") || lowerName.hasPrefix("screen shot") || lowerName.hasPrefix("cleanshot") {
            return .screenshot
        }
        if codeExts.contains(ext) {
            return .code
        }
        if mediaExts.contains(ext) {
            return .media
        }
        if tokens.contains("resume") || tokens.contains("cv") || tokens.contains("biodata") {
            return .resume
        }
        if tokens.contains("1password") || (tokens.contains("emergency") && tokens.contains("kit")) || tokens.contains("recovery") || tokens.contains("passkey") {
            return .credentials
        }
        let isDriversLicense = (tokens.contains("license") || tokens.contains("licence"))
            && (tokens.contains("driver") || tokens.contains("drivers") || tokens.contains("driving") || tokens.contains("dl"))
        let isNationalID = tokens.contains("aadhaar") || tokens.contains("aadhar") || tokens.contains("adhar")
            || tokens.contains("passport") || tokens.contains("voter")
            || (tokens.contains("pan") && tokens.contains("card"))
        if isNationalID || isDriversLicense {
            return .idProof
        }
        if tokens.contains(where: { $0.hasPrefix("gstr") || $0 == "gst" || $0 == "itr" || $0 == "tds" || $0 == "form16" || $0 == "26as" }) {
            return .taxReturn
        }
        if tokens.contains("cheque") || tokens.contains("passbook") || tokens.contains("ifsc")
            || (tokens.contains("bank") && tokens.contains("statement")) {
            return .bankDoc
        }
        if tokens.contains("invoice") || tokens.contains("receipt") || tokens.contains("bill") {
            return .invoiceReceipt
        }
        if tokens.contains("contract") || tokens.contains("agreement") || tokens.contains("nda")
            || tokens.contains("lease") || tokens.contains("msa") || tokens.contains("mou") {
            return .contract
        }
        if tokens.contains("flight") || tokens.contains("boarding") || tokens.contains("itinerary")
            || tokens.contains("pnr") || tokens.contains("visa") || tokens.contains("ticket") {
            return .travel
        }
        if lowerPath.contains("z-library") || tokens.contains("ux") || tokens.contains("refactoring") || tokens.contains("typography") {
            return .designBook
        }
        if ext == "md" || ext == "txt" || ext == "rtf" {
            return .note
        }
        // Body-text classification ONLY applies to non-code, non-note, non-resume documents
        // and requires at least TWO strong independent signals.
        if !snippetLower.isEmpty {
            let idSigns = [
                "passport no", "passport number", "date of expiry", "date of issue", "republic of",
                "given name", "surname", "aadhaar", "uidai", "date of birth", "dob:",
                "driving licence", "driver license", "permanent account number", "income tax department"
            ]
            if idSigns.filter({ snippetLower.contains($0) }).count >= 2 {
                return .idProof
            }
            let credSigns = [
                "recovery code", "emergency kit", "secret key", "master password",
                "backup code", "two-factor", "1password", "setup key"
            ]
            if credSigns.filter({ snippetLower.contains($0) }).count >= 2 {
                return .credentials
            }
            let invoiceSigns = [
                "tax invoice", "invoice number", "invoice no", "invoice #", "bill to",
                "total amount", "amount due", "amount paid", "subtotal", "gstin", "grand total"
            ]
            if invoiceSigns.filter({ snippetLower.contains($0) }).count >= 2 {
                return .invoiceReceipt
            }
        }
        return .other
    }

    /// Extracts structured entities (doc types, vendors/banks, dates, concepts) safely with zero crashes.
    public static func extractEntities(
        fileName: String,
        path: String,
        ext: String,
        textSnippet: String = "",
        modifiedAt: Double = 0
    ) -> (category: DocumentCategory, entities: [ExtractedEntity]) {
        let category = classify(fileName: fileName, path: path, ext: ext, textSnippet: textSnippet)
        let combined = "\(fileName) \(path) \(textSnippet.prefix(600))"
        let tokens = Set(UnifiedSearch.tokenize(combined))
        var entities = Set<ExtractedEntity>()

        entities.insert(ExtractedEntity(type: "doc_type", value: category.rawValue))

        // Vendors / banks
        for vendor in knownVendors where tokens.contains(vendor) {
            entities.insert(ExtractedEntity(type: "vendor", value: vendor))
        }

        // Concept tags mapped from tokens present in filename/path/text
        for (concept, synonyms) in conceptGroups {
            if tokens.contains(concept) || synonyms.contains(where: { syn in tokens.contains(syn) || (syn.count >= 4 && tokens.contains(where: { $0.hasPrefix(syn) })) }) {
                entities.insert(ExtractedEntity(type: "concept", value: concept))
            }
        }

        // Structured Indian/global document identifiers inside OCR/PDF text
        if let gstinRange = combined.range(of: #"\b[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}\b"#, options: .regularExpression) {
            entities.insert(ExtractedEntity(type: "gstin", value: String(combined[gstinRange]).lowercased()))
            entities.insert(ExtractedEntity(type: "concept", value: "tax"))
        }
        if let ifscRange = combined.range(of: #"\b[A-Z]{4}0[A-Z0-9]{6}\b"#, options: .regularExpression) {
            entities.insert(ExtractedEntity(type: "ifsc", value: String(combined[ifscRange]).lowercased()))
            entities.insert(ExtractedEntity(type: "concept", value: "bank"))
        }

        // Dates inside filename or OCR text (e.g. _032026, 2026-03, January2026)
        if let ym = extractYearMonth(from: fileName) ?? extractYearMonth(from: String(textSnippet.prefix(400))) {
            entities.insert(ExtractedEntity(type: "month", value: ym))
            entities.insert(ExtractedEntity(type: "year", value: String(ym.prefix(4))))
        } else if modifiedAt > 0 {
            let cal = Calendar(identifier: .gregorian)
            let date = Date(timeIntervalSince1970: modifiedAt)
            let y = cal.component(.year, from: date)
            let m = cal.component(.month, from: date)
            entities.insert(ExtractedEntity(type: "year", value: "\(y)"))
            entities.insert(ExtractedEntity(type: "month", value: String(format: "%04d-%02d", y, m)))
        }

        return (category, Array(entities))
    }

    /// Builds a contextual metadata header suitable for semantic embedding — works even on iCloud dataless files.
    public static func contextualHeader(
        fileName: String,
        path: String,
        ext: String,
        category: DocumentCategory,
        entities: [ExtractedEntity],
        modifiedAt: Double
    ) -> String {
        let folder = (path as NSString).deletingLastPathComponent
            .split(separator: "/").suffix(3).joined(separator: "/")
        let nameWords = UnifiedSearch.tokenize(fileName).joined(separator: " ")
        let entityWords = entities.map(\.value).sorted().prefix(12).joined(separator: " ")
        let monthStr = entities.first(where: { $0.type == "month" })?.value ?? ""
        return "File: \(nameWords) | Folder: \(folder) | Type: \(category.displayLabel) | Ext: \(ext) | Tags: \(entityWords) | Date: \(monthStr)"
    }

    private static let monthNames: [String: String] = [
        "january": "01", "jan": "01", "february": "02", "feb": "02", "march": "03", "mar": "03",
        "april": "04", "apr": "04", "may": "05", "june": "06", "jun": "06",
        "july": "07", "jul": "07", "august": "08", "aug": "08", "september": "09", "sep": "09", "sept": "09",
        "october": "10", "oct": "10", "november": "11", "nov": "11", "december": "12", "dec": "12"
    ]

    public static func extractYearMonth(from text: String) -> String? {
        let lower = text.lowercased()
        // Pattern 1: YYYY-MM or YYYY_MM
        if let r = lower.range(of: #"(20\d{2})[-_](0[1-9]|1[0-2])"#, options: .regularExpression) {
            return String(lower[r]).replacingOccurrences(of: "_", with: "-")
        }
        // Pattern 2: MMYYYY (common in GST returns like GSTR3B_..._032026.pdf)
        if let r = lower.range(of: #"(?<!\d)(0[1-9]|1[0-2])(20\d{2})(?!\d)"#, options: .regularExpression) {
            let s = String(lower[r])
            let mm = s.prefix(2)
            let yyyy = s.suffix(4)
            return "\(yyyy)-\(mm)"
        }
        // Pattern 3: MonthName + YYYY (e.g. January2026)
        for (name, mm) in monthNames {
            if lower.contains(name), let yr = lower.range(of: #"20\d{2}"#, options: .regularExpression) {
                return "\(lower[yr])-\(mm)"
            }
        }
        return nil
    }
}

/// Persists extracted document categories & entities in SQLite (`file_entities`).
public struct EntityIndexer: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Classifies a single file immediately after its text is saved using `SemanticConcepts.extractEntities`.
    /// Replaces any prior `doc_type` row so each file keeps exactly one up-to-date document type.
    public func classifyFile(id fileID: String) {
        struct Meta: Sendable { let name: String; let path: String; let ext: String; let modifiedAt: Double }
        guard let meta: Meta = try? database.queue.read({ db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT file_name, current_path, COALESCE(file_extension, '') AS ext, modified_at
                FROM files WHERE id = ? AND is_deleted = 0
                """, arguments: [fileID]) else { return nil }
            return Meta(name: row["file_name"], path: row["current_path"], ext: (row["ext"] as String).lowercased(), modifiedAt: row["modified_at"])
        }) else { return }
        let sampleText: String = (try? database.queue.read { db in
            try String.fetchAll(db, sql: "SELECT text_content FROM chunks WHERE file_id = ? ORDER BY chunk_index LIMIT 3", arguments: [fileID]).joined(separator: " ")
        }) ?? ""
        let extracted = SemanticConcepts.extractEntities(
            fileName: meta.name,
            path: meta.path,
            ext: meta.ext,
            textSnippet: sampleText,
            modifiedAt: meta.modifiedAt
        )
        let now = Date().timeIntervalSince1970
        try? database.write { db in
            // Keep one doc_type per file and replace stale labels when text changes.
            try db.execute(sql: "DELETE FROM file_entities WHERE file_id = ? AND entity_type = 'doc_type'", arguments: [fileID])
            for entity in extracted.entities {
                try db.execute(sql: """
                    INSERT OR REPLACE INTO file_entities (file_id, category, entity_type, entity_value, created_at)
                    VALUES (?, ?, ?, ?, ?)
                    """, arguments: [fileID, extracted.category.rawValue, entity.type, entity.value, now])
            }
        }
    }

    /// Bump whenever `SemanticConcepts.extractEntities` rules change so previously read
    /// files are refreshed incrementally on next launch.
    public static let rulesVersion: Int = 1

    /// Backfills `file_entities` for any indexed file that is new, changed, or read by an older rule version.
    /// Processes in batches of at most `batchSize` (<= 100) so searches can run between batches.
    @discardableResult
    public func backfillMissing(limit: Int = 5_000, batchSize: Int = 100) -> Int {
        struct PendingRow: Sendable {
            let id: String
            let fileName: String
            let path: String
            let ext: String
            let modifiedAt: Double
        }
        let step = max(1, min(batchSize, 100))
        var total = 0
        while total < limit {
            let remaining = min(step, limit - total)
            let rows: [PendingRow] = (try? database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext, f.modified_at
                    FROM files f
                    WHERE f.is_deleted = 0
                      AND (
                        f.entity_rules_version < ?
                        OR f.entity_source_mtime != f.modified_at
                        OR NOT EXISTS (SELECT 1 FROM file_entities e WHERE e.file_id = f.id)
                      )
                    ORDER BY f.modified_at DESC
                    LIMIT ?
                    """, arguments: [Self.rulesVersion, remaining]).map { row in
                    PendingRow(
                        id: row["id"],
                        fileName: row["file_name"],
                        path: row["current_path"],
                        ext: (row["ext"] as String).lowercased(),
                        modifiedAt: row["modified_at"]
                    )
                }
            }) ?? []
            guard !rows.isEmpty else { break }

            let now = Date().timeIntervalSince1970
            try? database.write { db in
                for row in rows {
                    let extracted = SemanticConcepts.extractEntities(
                        fileName: row.fileName,
                        path: row.path,
                        ext: row.ext,
                        modifiedAt: row.modifiedAt
                    )
                    try db.execute(sql: "DELETE FROM file_entities WHERE file_id = ? AND entity_type = 'doc_type'", arguments: [row.id])
                    for entity in extracted.entities {
                        try db.execute(sql: """
                            INSERT OR REPLACE INTO file_entities (file_id, category, entity_type, entity_value, created_at)
                            VALUES (?, ?, ?, ?, ?)
                            """, arguments: [row.id, extracted.category.rawValue, entity.type, entity.value, now])
                    }
                    try db.execute(sql: """
                        UPDATE files SET entity_rules_version = ?, entity_source_mtime = ? WHERE id = ?
                        """, arguments: [Self.rulesVersion, row.modifiedAt, row.id])
                }
            }
            total += rows.count
            if rows.count < remaining { break }
        }
        return total
    }

    /// Queries `file_entities` for candidate files matching any of the supplied concept/entity values.
    public func findFileIDs(matchingEntities values: [String], categoryFilter: String? = nil, limit: Int = 60, excludePrivateForAI: Bool = false) -> [String: (category: String, matchedEntities: [String])] {
        let normalized = Array(Set(values.map { $0.lowercased() }.filter { !$0.isEmpty }))
        guard !normalized.isEmpty else { return [:] }
        let placeholders = normalized.map { _ in "?" }.joined(separator: ",")
        var args: StatementArguments = StatementArguments(normalized)
        var sql = """
            SELECT file_entities.file_id, file_entities.category, file_entities.entity_value
            FROM file_entities
            WHERE file_entities.entity_value IN (\(placeholders))
            """
        if let cat = categoryFilter, !cat.isEmpty {
            sql += " AND file_entities.category = ?"
            args += [cat]
        }
        if excludePrivateForAI {
            sql += """
                AND EXISTS (
                    SELECT 1 FROM file_privacy fp
                    WHERE fp.file_id = file_entities.file_id
                      AND (fp.user_override = 0 OR (fp.user_override IS NULL AND fp.is_private = 0 AND fp.rules_version >= ?))
                )
                """
            args += [FilePrivacy.rulesVersion]
        }
        sql += " LIMIT ?"
        args += [limit * 4]

        return (try? database.queue.read { db in
            var map: [String: (String, [String])] = [:]
            let rows = try Row.fetchAll(db, sql: sql, arguments: args)
            for row in rows {
                let fid: String = row["file_id"]
                let cat: String = row["category"]
                let val: String = row["entity_value"]
                var entry = map[fid] ?? (cat, [])
                if !entry.1.contains(val) {
                    entry.1.append(val)
                }
                map[fid] = entry
            }
            return map
        }) ?? [:]
    }

    /// One batched read of precomputed `category` + `entity_value`s for candidate IDs.
    /// Avoids re-running regexes/tokenizers on every search query.
    public func fetchEntities(forFileIDs ids: [String]) -> [String: (category: String, entities: [String])] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [:] }
        let placeholders = unique.map { _ in "?" }.joined(separator: ",")
        return (try? database.queue.read { db in
            var map: [String: (String, [String])] = [:]
            let rows = try Row.fetchAll(db, sql: """
                SELECT file_id, category, entity_value
                FROM file_entities
                WHERE file_id IN (\(placeholders))
                """, arguments: StatementArguments(unique))
            for row in rows {
                let fid: String = row["file_id"]
                let cat: String = row["category"]
                let val: String = row["entity_value"]
                var entry = map[fid] ?? (cat, [])
                entry.1.append(val)
                map[fid] = entry
            }
            return map
        }) ?? [:]
    }

    /// Enriches `file_entities` using extracted OCR/PDF text chunks in batches of at most 100.
    /// Only reads files that are new, changed, or were read by an older rule version.
    @discardableResult
    public func backfillFromChunks(limit: Int = 4_000, batchSize: Int = 100) -> Int {
        struct ChunkMetaRow: Sendable {
            let id: String
            let fileName: String
            let path: String
            let ext: String
            let modifiedAt: Double
            let text: String
        }
        let step = max(1, min(batchSize, 100))
        var total = 0
        while total < limit {
            let remaining = min(step, limit - total)
            let rows: [ChunkMetaRow] = (try? database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                           f.modified_at, c.text_content
                    FROM files f
                    JOIN chunks c ON c.file_id = f.id AND c.chunk_index = 0
                    WHERE f.is_deleted = 0
                      AND (f.entity_rules_version < ? OR f.entity_source_mtime != f.modified_at)
                    ORDER BY f.modified_at DESC
                    LIMIT ?
                    """, arguments: [Self.rulesVersion, remaining]).map { row in
                    ChunkMetaRow(
                        id: row["id"],
                        fileName: row["file_name"],
                        path: row["current_path"],
                        ext: (row["ext"] as String).lowercased(),
                        modifiedAt: row["modified_at"],
                        text: row["text_content"]
                    )
                }
            }) ?? []
            guard !rows.isEmpty else { break }

            let now = Date().timeIntervalSince1970
            try? database.write { db in
                for row in rows {
                    let extracted = SemanticConcepts.extractEntities(
                        fileName: row.fileName,
                        path: row.path,
                        ext: row.ext,
                        textSnippet: String(row.text.prefix(1200)),
                        modifiedAt: row.modifiedAt
                    )
                    try db.execute(sql: "DELETE FROM file_entities WHERE file_id = ? AND entity_type = 'doc_type'", arguments: [row.id])
                    for entity in extracted.entities {
                        try db.execute(sql: """
                            INSERT OR REPLACE INTO file_entities (file_id, category, entity_type, entity_value, created_at)
                            VALUES (?, ?, ?, ?, ?)
                            """, arguments: [row.id, extracted.category.rawValue, entity.type, entity.value, now])
                    }
                    try db.execute(sql: """
                        UPDATE files SET entity_rules_version = ?, entity_source_mtime = ? WHERE id = ?
                        """, arguments: [Self.rulesVersion, row.modifiedAt, row.id])
                }
            }
            total += rows.count
            if rows.count < remaining { break }
        }
        return total
    }

    /// Runs chunk-based entity backfill asynchronously in small batches, yielding between batches
    /// so waiting searches can interleave immediately.
    @discardableResult
    public func backfillFromChunksAsync(limit: Int = 4_000, batchSize: Int = 100) async -> Int {
        let step = max(1, min(batchSize, 100))
        var total = 0
        while total < limit {
            if Task.isCancelled { break }
            let count = backfillFromChunks(limit: min(step, limit - total), batchSize: step)
            total += count
            if count < step { break }
            await Task.yield()
        }
        return total
    }

    /// Runs all startup backfills under a short cross-process lease so the Mac app and
    /// `dowse-server` never duplicate startup writes. Yields between batches of 100 and
    /// checkpoints WAL after large updates.
    public func runStartupBackfills(owner: String, maxFiles: Int = 25_000, chunkLimit: Int = 4_000, batchSize: Int = 100) async {
        guard database.tryAcquireLease(name: "startup_backfill", owner: owner, ttlSeconds: 120) else { return }
        defer { database.releaseLease(name: "startup_backfill", owner: owner) }

        let step = max(1, min(batchSize, 100))
        var changed = 0

        var missingDone = 0
        while missingDone < maxFiles && !Task.isCancelled {
            let n = backfillMissing(limit: step, batchSize: step)
            missingDone += n
            changed += n
            if n < step { break }
            await Task.yield()
        }

        let chunkDone = await backfillFromChunksAsync(limit: chunkLimit, batchSize: step)
        changed += chunkDone

        let cloudDone = await refreshICloudCacheAsync(limit: maxFiles, batchSize: step)
        changed += cloudDone

        if changed >= 100 {
            database.checkpointWAL()
        }
    }

    /// Updates cached `files.is_icloud_offloaded` column in batches of at most 100 so searches
    /// never issue synchronous per-hit filesystem/ubiquity `stat` calls.
    @discardableResult
    public func refreshICloudCache(limit: Int = 25_000, batchSize: Int = 100) -> Int {
        let step = max(1, min(batchSize, 100))
        var offset = 0
        var updated = 0
        while offset < limit {
            let remaining = min(step, limit - offset)
            let rows: [(id: String, path: String, current: Int)] = (try? database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT id, current_path, COALESCE(is_icloud_offloaded, 0) AS flag
                    FROM files
                    WHERE is_deleted = 0
                    ORDER BY modified_at DESC
                    LIMIT ? OFFSET ?
                    """, arguments: [remaining, offset]).map { row in
                    (row["id"], row["current_path"], Int((row["flag"] as Int64?) ?? 0))
                }
            }) ?? []
            guard !rows.isEmpty else { break }

            var changes: [(String, Int)] = []
            for row in rows {
                let flag = UnifiedSearch.isICloudOffloaded(path: row.path) ? 1 : 0
                if flag != row.current {
                    changes.append((row.id, flag))
                }
            }
            if !changes.isEmpty {
                try? database.write { db in
                    for (id, flag) in changes {
                        try db.execute(sql: "UPDATE files SET is_icloud_offloaded = ? WHERE id = ?", arguments: [flag, id])
                    }
                }
                updated += changes.count
            }
            offset += rows.count
            if rows.count < remaining { break }
        }
        return updated
    }

    @discardableResult
    public func refreshICloudCacheAsync(limit: Int = 25_000, batchSize: Int = 100) async -> Int {
        let step = max(1, min(batchSize, 100))
        var offset = 0
        var updated = 0
        while offset < limit && !Task.isCancelled {
            let remaining = min(step, limit - offset)
            let currentOffset = offset
            let rows: [(id: String, path: String, current: Int)] = (try? await database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT id, current_path, COALESCE(is_icloud_offloaded, 0) AS flag
                    FROM files
                    WHERE is_deleted = 0
                    ORDER BY modified_at DESC
                    LIMIT ? OFFSET ?
                    """, arguments: [remaining, currentOffset]).map { row in
                    (row["id"], row["current_path"], Int((row["flag"] as Int64?) ?? 0))
                }
            }) ?? []
            guard !rows.isEmpty else { break }

            var changes: [(String, Int)] = []
            for row in rows {
                let flag = UnifiedSearch.isICloudOffloaded(path: row.path) ? 1 : 0
                if flag != row.current {
                    changes.append((row.id, flag))
                }
            }
            if !changes.isEmpty {
                try? database.write { db in
                    for (id, flag) in changes {
                        try db.execute(sql: "UPDATE files SET is_icloud_offloaded = ? WHERE id = ?", arguments: [flag, id])
                    }
                }
                updated += changes.count
            }
            offset += rows.count
            if rows.count < remaining { break }
            await Task.yield()
        }
        return updated
    }
}
