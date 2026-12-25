import Foundation
import GRDB

/// Extracts and stores strictly-verified dated facts (`expires`, `renews`, `payment_due`, `ends`)
/// for the "Coming Up" Document Radar. Never guesses a year, rejects ambiguous numeric dates
/// like `03/04/2026`, rejects issue/birth/copyright dates, and drops conflicting dates within a file.
public struct DatedFact: Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case expires
        case renews
        case paymentDue = "payment_due"
        case ends

        public var label: String {
            switch self {
            case .expires: return "Expires"
            case .renews: return "Renews"
            case .paymentDue: return "Payment due"
            case .ends: return "Ends"
            }
        }
    }

    public var id: String
    public var fileID: String
    public var fileName: String
    public var path: String
    public var kind: Kind
    public var isoDate: String // yyyy-MM-dd
    public var pageNumber: Int?
    public var sentence: String
    public var fileMtime: Double

    public init(
        id: String,
        fileID: String,
        fileName: String,
        path: String,
        kind: Kind,
        isoDate: String,
        pageNumber: Int? = nil,
        sentence: String,
        fileMtime: Double
    ) {
        self.id = id
        self.fileID = fileID
        self.fileName = fileName
        self.path = path
        self.kind = kind
        self.isoDate = isoDate
        self.pageNumber = pageNumber
        self.sentence = sentence
        self.fileMtime = fileMtime
    }

    public var parsedDate: Date? {
        Self.isoFormatter.date(from: isoDate)
    }

    public var displayDate: String {
        guard let date = parsedDate else { return isoDate }
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.string(from: date)
    }

    static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}

public enum DatedFactExtractor {
    private static let rejectTerms = [
        "issued on", "issue date", "date of issue", "date of birth", "born on", "dob",
        "copyright", "©", "(c)", "created on", "published on", "effective date"
    ]

    private static let monthMap: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6,
        "jul": 7, "july": 7, "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12
    ]

    // Built once. Building them again for every sentence was slow on a large library.
    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
    private static let isoDate = regex(#"\b(\d{4})-(\d{2})-(\d{2})\b"#)
    private static let dayMonthYear = regex(#"\b(\d{1,2})(?:st|nd|rd|th)?\s+(January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec),?\s+(\d{4})\b"#)
    private static let monthDayYear = regex(#"\b(January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})\b"#)
    private static let longNumber = regex(#"\b\d{4}[\s\-]?\d{4}[\s\-]?\d{4}(?:[\s\-]?\d{4})?\b"#)

    public struct ExtractedCandidate: Equatable, Sendable {
        public let kind: DatedFact.Kind
        public let isoDate: String
        public let pageNumber: Int?
        public let sentence: String
    }

    /// Extracts unambiguous dated facts from a single file's chunks.
    /// Returns only kinds that have a single consistent date across the file.
    public static func extract(chunks: [(text: String, pageNumber: Int?)]) -> [ExtractedCandidate] {
        var byKind: [DatedFact.Kind: [ExtractedCandidate]] = [:]

        for chunk in chunks {
            let sentences = splitSentences(chunk.text)
            for sentence in sentences {
                let lower = sentence.lowercased()
                if rejectTerms.contains(where: { lower.contains($0) }) { continue }
                guard let kind = classifyKind(lower) else { continue }
                guard let iso = extractUnambiguousDate(from: sentence) else { continue }
                // Never store ID/card/account numbers inside the displayed snippet.
                let redacted = redactNumbers(in: sentence.trimmingCharacters(in: .whitespacesAndNewlines))
                byKind[kind, default: []].append(
                    ExtractedCandidate(kind: kind, isoDate: iso, pageNumber: chunk.pageNumber, sentence: String(redacted.prefix(240)))
                )
            }
        }

        // Drop conflicting dates for the same kind within a file.
        var results: [ExtractedCandidate] = []
        for (kind, list) in byKind.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let uniqueDates = Set(list.map(\.isoDate))
            if uniqueDates.count == 1, let first = list.first {
                results.append(first)
            }
            _ = kind
        }
        return results
    }

    private static func classifyKind(_ lower: String) -> DatedFact.Kind? {
        if lower.contains("expir") || lower.contains("valid until") || lower.contains("valid thru") {
            return .expires
        }
        if lower.contains("renew") || lower.contains("notice due") {
            return .renews
        }
        if lower.contains("payment due") || lower.contains("payment is due") || lower.contains("amount due") || lower.contains("due date") || lower.contains("pay by") || lower.contains("bill due") {
            return .paymentDue
        }
        if lower.contains("lease ends") || lower.contains("contract ends") || lower.contains("term ends") || lower.contains("ends on") {
            return .ends
        }
        return nil
    }

    private static func splitSentences(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: "\n;"))
            .flatMap { line in
                line.components(separatedBy: ". ")
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Accepts only ISO (`YYYY-MM-DD`) and written-month dates (`14 Mar 2027`, `March 14, 2027`).
    /// Deliberately rejects ambiguous numeric slash/dash dates like `03/04/2026`.
    static func extractUnambiguousDate(from text: String) -> String? {
        // ISO: 2027-03-14
        if let m = firstMatch(text, isoDate),
           let y = Int(m[1]), let mo = Int(m[2]), let d = Int(m[3]),
           isValidDate(year: y, month: mo, day: d) {
            return String(format: "%04d-%02d-%02d", y, mo, d)
        }
        // Day Month Year: 14 March 2027 / 14th Mar 2027
        if let m = firstMatch(text, dayMonthYear),
           let d = Int(m[1]), let mo = monthMap[m[2].lowercased()], let y = Int(m[3]),
           isValidDate(year: y, month: mo, day: d) {
            return String(format: "%04d-%02d-%02d", y, mo, d)
        }
        // Month Day Year: March 14, 2027
        if let m = firstMatch(text, monthDayYear),
           let mo = monthMap[m[1].lowercased()], let d = Int(m[2]), let y = Int(m[3]),
           isValidDate(year: y, month: mo, day: d) {
            return String(format: "%04d-%02d-%02d", y, mo, d)
        }
        return nil
    }

    private static func isValidDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1990...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return false }
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day
        let cal = Calendar(identifier: .gregorian)
        guard let date = cal.date(from: comps) else { return false }
        let back = cal.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day
    }

    private static func firstMatch(_ text: String, _ regex: NSRegularExpression) -> [String]? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (0..<match.numberOfRanges).compactMap { idx in
            guard let r = Range(match.range(at: idx), in: text) else { return nil }
            return String(text[r])
        }
    }

    private static func redactNumbers(in text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return longNumber.stringByReplacingMatches(in: text, range: range, withTemplate: "••••")
    }
}

/// Decides which files may put a date in Coming Up: papers, letters, sheets and pictures of them.
/// Code, web pages, Markdown notes and anything inside a software project are left out, because
/// their dates belong to someone's sample data and not to the owner's life.
public enum DatedFactSource {
    static let extensions = [
        "pdf", "doc", "docx", "pages", "rtf", "rtfd", "odt", "txt", "eml", "emlx",
        "xls", "xlsx", "numbers", "csv", "jpg", "jpeg", "png", "heic", "webp", "tif", "tiff"
    ]
    /// Folders made by build and AI coding tools.
    static let toolFolders = ["codex", "node_modules", "intermediates", "site-packages", "fixtures", "testdata"]
    static let projectMarkers = [
        ".git", "package.json", "Package.swift", "Cargo.toml", "pyproject.toml", "go.mod",
        "build.gradle", "build.gradle.kts", "pubspec.yaml"
    ]

    /// Applies to a `files` table with the alias `f`. Holds only the fixed words above.
    static let sqlFilter: String = {
        let kinds = extensions.map { "'\($0)'" }.joined(separator: ", ")
        let folders = toolFolders.map { "LOWER(f.current_path) NOT LIKE '%/\($0)/%'" }.joined(separator: " AND ")
        return "(LOWER(COALESCE(f.file_extension, '')) IN (\(kinds)) AND \(folders))"
    }()

    /// Remembers each folder's answer, so a folder of 500 papers is checked once.
    struct FolderCheck {
        private var known: [String: Bool] = [:]
        private let home = NSHomeDirectory()

        mutating func isProject(path: String) -> Bool {
            check(folder: (path as NSString).deletingLastPathComponent)
        }

        private mutating func check(folder: String) -> Bool {
            // The home folder and its main folders are never a project themselves.
            if folder.isEmpty || folder == "/" || folder == home { return false }
            let parent = (folder as NSString).deletingLastPathComponent
            if parent == home { return false }
            if let answer = known[folder] { return answer }
            let base = folder as NSString
            let answer = DatedFactSource.projectMarkers.contains { FileManager.default.fileExists(atPath: base.appendingPathComponent($0)) }
                || check(folder: parent)
            known[folder] = answer
            return answer
        }
    }
}

/// Persistent store for Document Radar facts backed by `dated_facts` and `dated_fact_dismissals`.
public struct DatedFactStore: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Extracts and saves dated facts for a single newly extracted or modified file.
    @discardableResult
    public func refreshFile(id fileID: String) -> Int {
        let now = Date().timeIntervalSince1970
        guard let file: (mtime: Double, path: String, allowed: Bool) = try? database.queue.read({ db in
            try Row.fetchOne(db, sql: """
                SELECT f.modified_at, f.current_path, (\(DatedFactSource.sqlFilter)) AS allowed
                FROM files f WHERE f.id = ? AND f.is_deleted = 0
                """, arguments: [fileID]).map { ($0["modified_at"], $0["current_path"], $0["allowed"]) }
        }) else { return 0 }
        let mtime = file.mtime
        var folders = DatedFactSource.FolderCheck()
        let isSource = file.allowed && !folders.isProject(path: file.path)
        let chunks: [(text: String, pageNumber: Int?)] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT text_content, page_number FROM chunks WHERE file_id = ? ORDER BY chunk_index
                """, arguments: [fileID]).map { row in
                (text: (row["text_content"] as String?) ?? "", pageNumber: row["page_number"] as Int?)
            }
        }) ?? []
        let extracted = isSource ? DatedFactExtractor.extract(chunks: chunks) : []
        let wrote: Int = (try? database.write { db in
            try db.execute(sql: "DELETE FROM dated_facts WHERE file_id = ?", arguments: [fileID])
            for cand in extracted {
                try db.execute(sql: """
                    INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [
                        UUID().uuidString, fileID, cand.kind.rawValue, cand.isoDate,
                        cand.pageNumber, cand.sentence, mtime, now
                    ])
            }
            try db.execute(sql: """
                INSERT OR REPLACE INTO dated_fact_scans (file_id, file_mtime, scanned_at)
                VALUES (?, ?, ?)
                """, arguments: [fileID, mtime, now])
            return extracted.count
        }) ?? 0
        return wrote
    }

    /// Scans up to `limit` unscanned or modified files in small per-file write transactions.
    /// Records every scanned file in `dated_fact_scans` even when no dates are found so older
    /// files are always reached. Returns `(scannedFiles, factsAdded)`.
    @discardableResult
    public func refresh(limit: Int = 200, isPaused: () -> Bool = { false }) -> Int {
        guard !isPaused() else { return 0 }
        prepareScan()
        return scan(pendingFiles(limit: limit), isPaused: isPaused).factsAdded
    }

    private func prepareScan() {
        // Remove facts and scan markers for deleted files.
        _ = try? database.write { db in
            try db.execute(sql: """
                DELETE FROM dated_facts WHERE file_id IN (SELECT id FROM files WHERE is_deleted = 1);
                DELETE FROM dated_fact_scans WHERE file_id IN (SELECT id FROM files WHERE is_deleted = 1);
                """)
        }

        removeFactsFromOtherSources()
    }

    /// Reads each file and saves its dates in its own small transaction.
    private func scan(_ files: [(id: String, path: String, mtime: Double)], isPaused: () -> Bool) -> (saved: Int, factsAdded: Int) {
        let now = Date().timeIntervalSince1970
        var saved = 0
        var folders = DatedFactSource.FolderCheck()
        var factsAdded = 0
        for f in files {
            if isPaused() { break }
            let chunks: [(text: String, pageNumber: Int?)] = (try? database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT text_content, page_number FROM chunks WHERE file_id = ? ORDER BY chunk_index
                    """, arguments: [f.id]).map { row in
                    (text: (row["text_content"] as String?) ?? "", pageNumber: row["page_number"] as Int?)
                }
            }) ?? []
            let extracted = folders.isProject(path: f.path) ? [] : DatedFactExtractor.extract(chunks: chunks)
            let wrote: Int? = try? database.write { db in
                try db.execute(sql: "DELETE FROM dated_facts WHERE file_id = ?", arguments: [f.id])
                for cand in extracted {
                    try db.execute(sql: """
                        INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [
                            UUID().uuidString, f.id, cand.kind.rawValue, cand.isoDate,
                            cand.pageNumber, cand.sentence, f.mtime, now
                        ])
                }
                try db.execute(sql: """
                    INSERT OR REPLACE INTO dated_fact_scans (file_id, file_mtime, scanned_at)
                    VALUES (?, ?, ?)
                    """, arguments: [f.id, f.mtime, now])
                return extracted.count
            }
            if let wrote {
                saved += 1
                factsAdded += wrote
            }
        }
        return (saved, factsAdded)
    }

    /// Continues in batches until every indexed file is scanned, `isPaused()` returns true,
    /// or a batch makes no progress (preventing infinite loops if SQLite writes fail).
    @discardableResult
    public func refreshAll(batchSize: Int = 200, isPaused: () -> Bool = { false }) -> Int {
        guard !isPaused() else { return 0 }
        prepareScan()
        // Each look at the waiting list reads the whole library, so take many files at a time.
        // Files are still saved one by one, and `isPaused` is checked before each.
        var total = 0
        while !isPaused() {
            let files = pendingFiles(limit: max(batchSize, 5_000))
            guard !files.isEmpty else { break }
            let result = scan(files, isPaused: isPaused)
            total += result.factsAdded
            if result.saved == 0 { break }
        }
        return total
    }

    private func pendingFiles(limit: Int) -> [(id: String, path: String, mtime: Double)] {
        (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.id, f.current_path, f.modified_at
                FROM files f
                LEFT JOIN dated_fact_scans s ON s.file_id = f.id
                WHERE f.is_deleted = 0
                  AND \(DatedFactSource.sqlFilter)
                  AND (s.file_id IS NULL OR s.file_mtime != f.modified_at)
                  AND EXISTS (SELECT 1 FROM chunks c WHERE c.file_id = f.id)
                ORDER BY f.modified_at DESC
                LIMIT ?
                """, arguments: [limit]).map { ($0["id"], $0["current_path"], $0["modified_at"]) }
        }) ?? []
    }

    /// Clears dates that an older version took from code, notes and project folders.
    private func removeFactsFromOtherSources() {
        let sources: [(id: String, path: String, allowed: Bool)] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT DISTINCT f.id, f.current_path, (\(DatedFactSource.sqlFilter)) AS allowed
                FROM dated_facts df JOIN files f ON f.id = df.file_id
                """).map { ($0["id"], $0["current_path"], $0["allowed"]) }
        }) ?? []
        var folders = DatedFactSource.FolderCheck()
        let unwanted = sources.filter { !$0.allowed || folders.isProject(path: $0.path) }.map(\.id)
        guard !unwanted.isEmpty else { return }
        _ = try? database.write { db in
            for id in unwanted { try db.execute(sql: "DELETE FROM dated_facts WHERE file_id = ?", arguments: [id]) }
        }
    }

    public struct GroupedFacts: Equatable, Sendable {
        public let overdue: [DatedFact]
        public let next30Days: [DatedFact]
        public let later: [DatedFact]

        public init(overdue: [DatedFact], next30Days: [DatedFact], later: [DatedFact]) {
            self.overdue = overdue
            self.next30Days = next30Days
            self.later = later
        }

        public var isEmpty: Bool { overdue.isEmpty && next30Days.isEmpty && later.isEmpty }
    }

    /// Returns Overdue (last 90 days only), Next 30 days, and Later separately so very old
    /// dates never bury upcoming ones.
    public func upcomingGrouped(now: Date = Date(), limitPerGroup: Int = 25) -> GroupedFacts {
        let fmt = DatedFact.isoFormatter
        let today = fmt.string(from: now)
        let cal = Calendar(identifier: .gregorian)
        let ninetyAgo = fmt.string(from: cal.date(byAdding: .day, value: -90, to: now) ?? now)
        let thirtyAhead = fmt.string(from: cal.date(byAdding: .day, value: 30, to: now) ?? now)

        let nowTs = now.timeIntervalSince1970
        func fetch(whereClause: String, args: [DatabaseValueConvertible]) -> [DatedFact] {
            (try? database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT df.id, df.file_id, f.file_name, f.current_path, df.fact_kind,
                           df.fact_date, df.page_number, df.sentence, df.file_mtime
                    FROM dated_facts df
                    JOIN files f ON f.id = df.file_id AND f.is_deleted = 0 AND \(DatedFactSource.sqlFilter)
                    WHERE NOT EXISTS (
                        SELECT 1 FROM dated_fact_dismissals d
                        WHERE d.file_id = df.file_id
                          AND (
                            (d.reason = 'hide_document' AND (d.snooze_until IS NULL OR d.snooze_until > ?))
                            OR (d.fact_kind = df.fact_kind AND d.fact_date = df.fact_date AND (d.snooze_until IS NULL OR d.snooze_until > ?))
                          )
                    )
                    AND \(whereClause)
                    ORDER BY df.fact_date ASC
                    LIMIT ?
                    """, arguments: StatementArguments([nowTs, nowTs] + args + [limitPerGroup])).compactMap { row in
                    guard let kindRaw = row["fact_kind"] as String?,
                          let kind = DatedFact.Kind(rawValue: kindRaw) else { return nil }
                    return DatedFact(
                        id: row["id"],
                        fileID: row["file_id"],
                        fileName: row["file_name"],
                        path: row["current_path"],
                        kind: kind,
                        isoDate: row["fact_date"],
                        pageNumber: row["page_number"],
                        sentence: row["sentence"],
                        fileMtime: row["file_mtime"]
                    )
                }
            }) ?? []
        }

        let overdue = fetch(whereClause: "df.fact_date >= ? AND df.fact_date < ?", args: [ninetyAgo, today])
        let next30 = fetch(whereClause: "df.fact_date >= ? AND df.fact_date <= ?", args: [today, thirtyAhead])
        let later = fetch(whereClause: "df.fact_date > ?", args: [thirtyAhead])
        return GroupedFacts(overdue: overdue, next30Days: next30, later: later)
    }

    public func upcoming(limit: Int = 50, now: Date = Date()) -> [DatedFact] {
        let nowTs = now.timeIntervalSince1970
        return (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT df.id, df.file_id, f.file_name, f.current_path, df.fact_kind,
                       df.fact_date, df.page_number, df.sentence, df.file_mtime
                FROM dated_facts df
                JOIN files f ON f.id = df.file_id AND f.is_deleted = 0 AND \(DatedFactSource.sqlFilter)
                WHERE NOT EXISTS (
                    SELECT 1 FROM dated_fact_dismissals d
                    WHERE d.file_id = df.file_id
                      AND (
                        (d.reason = 'hide_document' AND (d.snooze_until IS NULL OR d.snooze_until > ?))
                        OR (d.fact_kind = df.fact_kind AND d.fact_date = df.fact_date AND (d.snooze_until IS NULL OR d.snooze_until > ?))
                      )
                )
                ORDER BY df.fact_date ASC
                LIMIT ?
                """, arguments: [nowTs, nowTs, limit]).compactMap { row in
                guard let kindRaw = row["fact_kind"] as String?,
                      let kind = DatedFact.Kind(rawValue: kindRaw) else { return nil }
                return DatedFact(
                    id: row["id"],
                    fileID: row["file_id"],
                    fileName: row["file_name"],
                    path: row["current_path"],
                    kind: kind,
                    isoDate: row["fact_date"],
                    pageNumber: row["page_number"],
                    sentence: row["sentence"],
                    fileMtime: row["file_mtime"]
                )
            }
        }) ?? []
    }

    public func dismiss(fileID: String, kind: DatedFact.Kind, isoDate: String, reason: String) {
        let now = Date().timeIntervalSince1970
        try? database.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO dated_fact_dismissals (file_id, fact_kind, fact_date, reason, created_at, snooze_until)
                VALUES (?, ?, ?, ?, ?, NULL)
                """, arguments: [fileID, kind.rawValue, isoDate, reason, now])
        }
    }

    /// Hides a dated fact until `until` (used by "Remind Me Later": tomorrow, next week, or 1 week before the date).
    public func snooze(fileID: String, kind: DatedFact.Kind, isoDate: String, until: Date, now: Date = Date()) {
        try? database.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO dated_fact_dismissals (file_id, fact_kind, fact_date, reason, created_at, snooze_until)
                VALUES (?, ?, ?, 'snooze', ?, ?)
                """, arguments: [fileID, kind.rawValue, isoDate, now.timeIntervalSince1970, until.timeIntervalSince1970])
        }
        // Snoozing asks for a fresh reminder after the snooze ends, even if the old
        // reminder was already planned or delivered before the snooze was set.
        DatedFactNotificationScheduler.clearRecords(
            for: fileID, kind: kind, isoDate: isoDate, database: database
        )
    }

    /// Matches ONLY clear natural date questions so normal searches like "expired passport",
    /// "car insurance renewal", "expired-licence.pdf", or "invoice acme" go to `UnifiedSearch`.
    public func facts(forNaturalQuery query: String, now: Date = Date()) -> [DatedFact] {
        let q = query
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?!")))
            .lowercased()
            .replacingOccurrences(of: "  ", with: " ")
        let expiryQuestions: Set<String> = [
            "what expires soon", "whats expiring", "what's expiring", "expiring soon",
            "expiring this month", "what expires this month", "what renews soon",
            "renewals soon", "renewals this month", "renews this month", "what is expiring"
        ]
        let billsQuestions: Set<String> = [
            "bills due", "bills due soon", "bills due this month", "what bills are due",
            "what bills are due this month", "payments due", "payments due this month",
            "due this month", "what is due this month", "what's due this month"
        ]
        let isExpiryQuery = expiryQuestions.contains(q)
        let isBillsQuery = billsQuestions.contains(q)
        guard isExpiryQuery || isBillsQuery else { return [] }
        let cal = Calendar(identifier: .gregorian)
        let currentYear = cal.component(.year, from: now)
        let currentMonth = cal.component(.month, from: now)
        let wantsThisMonth = q.contains("this month")
        let grouped = upcomingGrouped(now: now, limitPerGroup: 50)
        let pool = grouped.overdue + grouped.next30Days + grouped.later
        return pool.filter { fact in
            if isExpiryQuery && (fact.kind == .expires || fact.kind == .renews) {
                if wantsThisMonth, let d = fact.parsedDate {
                    return cal.component(.year, from: d) == currentYear && cal.component(.month, from: d) == currentMonth
                }
                return true
            }
            if isBillsQuery && fact.kind == .paymentDue {
                if wantsThisMonth, let d = fact.parsedDate {
                    return cal.component(.year, from: d) == currentYear && cal.component(.month, from: d) == currentMonth
                }
                return true
            }
            return false
        }
    }
}

/// Planned local reminder derived from `DatedFactStore`.
public struct PlannedNotification: Equatable, Sendable {
    public let identifier: String
    public let title: String
    public let body: String
    public let fireDate: Date
    public let fileID: String
    public let path: String
    public let pageNumber: Int?
    public let sentence: String
    public let kind: DatedFact.Kind
    public let isoDate: String

    public init(
        identifier: String,
        title: String,
        body: String,
        fireDate: Date,
        fileID: String,
        path: String,
        pageNumber: Int?,
        sentence: String,
        kind: DatedFact.Kind = .expires,
        isoDate: String = ""
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.fireDate = fireDate
        self.fileID = fileID
        self.path = path
        self.pageNumber = pageNumber
        self.sentence = sentence
        self.kind = kind
        self.isoDate = isoDate
    }
}

public protocol NotificationDelivering: Sendable {
    func cancelAll()
    func schedule(_ notifications: [PlannedNotification])
}

/// Schedules at most one local notification per upcoming date (7 days before, or next morning at 09:00).
/// Never reminds after the due date, remembers already-sent reminder IDs so none repeat,
/// and respects Remind Me Later, Not a Real Date, and Hide This Document via `DatedFactStore.upcoming(now:)`.
public struct DatedFactNotificationScheduler: Sendable {
    public static let sentIDsKey = "sentNotificationIDsJSON"
    public static let plannedFireDatesKey = "plannedNotificationFireDatesJSON"
    private let store: DatedFactStore
    private let database: BrainDatabase?

    public init(store: DatedFactStore, database: BrainDatabase? = nil) {
        self.store = store
        self.database = database
    }

    public static func identifier(fileID: String, kind: DatedFact.Kind, isoDate: String) -> String {
        "dowse.date.\(fileID).\(kind.rawValue).\(isoDate)"
    }

    private static func readSentIDs(from db: BrainDatabase) -> Set<String> {
        guard let raw = try? db.setting(forKey: Self.sentIDsKey),
              let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(list)
    }

    private static func writeSentIDs(_ ids: Set<String>, to db: BrainDatabase) {
        if let data = try? JSONEncoder().encode(ids.sorted()) {
            try? db.setSetting(String(decoding: data, as: UTF8.self), forKey: Self.sentIDsKey)
        }
    }

    private static func readPlannedFireDates(from db: BrainDatabase) -> [String: Double] {
        guard let raw = try? db.setting(forKey: Self.plannedFireDatesKey),
              let data = raw.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        return map
    }

    private static func writePlannedFireDates(_ map: [String: Double], to db: BrainDatabase) {
        if let data = try? JSONEncoder().encode(map) {
            try? db.setSetting(String(decoding: data, as: UTF8.self), forKey: Self.plannedFireDatesKey)
        }
    }

    /// Allows a fresh reminder after snooze or when the due date moves.
    public static func clearRecords(for fileID: String, kind: DatedFact.Kind, isoDate: String, database: BrainDatabase) {
        let id = identifier(fileID: fileID, kind: kind, isoDate: isoDate)
        var sent = readSentIDs(from: database)
        if sent.remove(id) != nil { writeSentIDs(sent, to: database) }
        var planned = readPlannedFireDates(from: database)
        if planned.removeValue(forKey: id) != nil { writePlannedFireDates(planned, to: database) }
    }

    public func sync(
        enabled: Bool,
        showDocumentNames: Bool,
        sender: NotificationDelivering,
        now: Date = Date(),
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> [PlannedNotification] {
        sender.cancelAll()
        guard enabled else { return [] }

        // A reminder that was planned and whose fire time has passed counts as sent,
        // whether or not the user clicked it. This prevents daily repeats without clicks.
        var sentIDs: Set<String> = database.map(Self.readSentIDs(from:)) ?? []
        var plannedFireDates: [String: Double] = database.map(Self.readPlannedFireDates(from:)) ?? [:]
        var stateChanged = false
        for (id, fireEpoch) in plannedFireDates where fireEpoch <= now.timeIntervalSince1970 {
            sentIDs.insert(id)
            plannedFireDates.removeValue(forKey: id)
            stateChanged = true
        }
        if stateChanged, let db = database {
            Self.writeSentIDs(sentIDs, to: db)
            Self.writePlannedFireDates(plannedFireDates, to: db)
        }

        let startOfToday = calendar.startOfDay(for: now)
        let upcoming = store.upcoming(limit: 50, now: now)
        let tomorrowMorning: Date = {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
            var comps = calendar.dateComponents([.year, .month, .day], from: nextDay)
            comps.hour = 9
            comps.minute = 0
            comps.second = 0
            return calendar.date(from: comps) ?? nextDay
        }()

        var seen = Set<String>()
        var planned: [PlannedNotification] = []
        for fact in upcoming {
            let id = Self.identifier(fileID: fact.fileID, kind: fact.kind, isoDate: fact.isoDate)
            guard seen.insert(id).inserted, !sentIDs.contains(id), let target = fact.parsedDate else { continue }
            // Never remind after the due date (Bug 20).
            if target < startOfToday { continue }
            guard let sevenBeforeRaw = calendar.date(byAdding: .day, value: -7, to: target) else { continue }
            var comps = calendar.dateComponents([.year, .month, .day], from: sevenBeforeRaw)
            comps.hour = 9
            comps.minute = 0
            comps.second = 0
            let sevenBefore = calendar.date(from: comps) ?? sevenBeforeRaw
            let fireDate = sevenBefore > now ? sevenBefore : tomorrowMorning
            // Also skip if tomorrow morning would fall after the due date.
            if calendar.startOfDay(for: fireDate) > target { continue }

            let title = showDocumentNames ? fact.fileName : "Upcoming date"
            let body = showDocumentNames
                ? "\(fact.kind.label) \(fact.displayDate)"
                : "A document has an upcoming \(fact.kind.label.lowercased()) date (\(fact.displayDate))."

            planned.append(PlannedNotification(
                identifier: id,
                title: title,
                body: body,
                fireDate: fireDate,
                fileID: fact.fileID,
                path: fact.path,
                pageNumber: fact.pageNumber,
                sentence: fact.sentence,
                kind: fact.kind,
                isoDate: fact.isoDate
            ))
            plannedFireDates[id] = fireDate.timeIntervalSince1970
        }
        if let db = database {
            Self.writePlannedFireDates(plannedFireDates, to: db)
        }
        sender.schedule(planned)
        return planned
    }

    public func markSent(identifier: String) {
        guard let db = database else { return }
        var sent = Self.readSentIDs(from: db)
        sent.insert(identifier)
        Self.writeSentIDs(sent, to: db)
        var planned = Self.readPlannedFireDates(from: db)
        if planned.removeValue(forKey: identifier) != nil {
            Self.writePlannedFireDates(planned, to: db)
        }
    }
}
