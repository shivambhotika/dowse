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
        if lower.contains("payment due") || lower.contains("amount due") || lower.contains("due date") || lower.contains("pay by") || lower.contains("bill due") {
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
        if let m = firstMatch(text, pattern: #"\b(\d{4})-(\d{2})-(\d{2})\b"#),
           let y = Int(m[1]), let mo = Int(m[2]), let d = Int(m[3]),
           isValidDate(year: y, month: mo, day: d) {
            return String(format: "%04d-%02d-%02d", y, mo, d)
        }
        // Day Month Year: 14 March 2027 / 14th Mar 2027
        if let m = firstMatch(text, pattern: #"\b(\d{1,2})(?:st|nd|rd|th)?\s+(January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec),?\s+(\d{4})\b"#),
           let d = Int(m[1]), let mo = monthMap[m[2].lowercased()], let y = Int(m[3]),
           isValidDate(year: y, month: mo, day: d) {
            return String(format: "%04d-%02d-%02d", y, mo, d)
        }
        // Month Day Year: March 14, 2027
        if let m = firstMatch(text, pattern: #"\b(January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})\b"#),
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

    private static func firstMatch(_ text: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (0..<match.numberOfRanges).compactMap { idx in
            guard let r = Range(match.range(at: idx), in: text) else { return nil }
            return String(text[r])
        }
    }

    private static func redactNumbers(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\b\d{4}[\s\-]?\d{4}[\s\-]?\d{4}(?:[\s\-]?\d{4})?\b"#) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "••••")
    }
}

/// Persistent store for Document Radar facts backed by `dated_facts` and `dated_fact_dismissals`.
public struct DatedFactStore: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Re-extracts facts for files whose mtime changed (or never scanned), and deletes facts
    /// for deleted files. Preserves user dismissals across reindexing.
    @discardableResult
    public func refresh(limit: Int = 500) -> Int {
        let now = Date().timeIntervalSince1970
        let updated: Int = (try? database.write { db in
            // Remove facts for deleted files.
            try db.execute(sql: """
                DELETE FROM dated_facts
                WHERE file_id IN (SELECT id FROM files WHERE is_deleted = 1)
                """)

            let files = try Row.fetchAll(db, sql: """
                SELECT f.id, f.modified_at
                FROM files f
                WHERE f.is_deleted = 0
                  AND EXISTS (SELECT 1 FROM chunks c WHERE c.file_id = f.id)
                  AND (
                    NOT EXISTS (SELECT 1 FROM dated_facts df WHERE df.file_id = f.id)
                    OR EXISTS (SELECT 1 FROM dated_facts df WHERE df.file_id = f.id AND df.file_mtime != f.modified_at)
                  )
                ORDER BY f.modified_at DESC
                LIMIT ?
                """, arguments: [limit])

            var count = 0
            for f in files {
                let fileID: String = f["id"]
                let mtime: Double = f["modified_at"]
                let chunks = try Row.fetchAll(db, sql: """
                    SELECT text_content, page_number FROM chunks WHERE file_id = ? ORDER BY chunk_index
                    """, arguments: [fileID]).map { row in
                    (text: (row["text_content"] as String?) ?? "", pageNumber: row["page_number"] as Int?)
                }
                try db.execute(sql: "DELETE FROM dated_facts WHERE file_id = ?", arguments: [fileID])
                let extracted = DatedFactExtractor.extract(chunks: chunks)
                for cand in extracted {
                    try db.execute(sql: """
                        INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [
                            UUID().uuidString, fileID, cand.kind.rawValue, cand.isoDate,
                            cand.pageNumber, cand.sentence, mtime, now
                        ])
                    count += 1
                }
            }
            return count
        }) ?? 0
        return updated
    }

    public func upcoming(limit: Int = 50) -> [DatedFact] {
        (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT df.id, df.file_id, f.file_name, f.current_path, df.fact_kind,
                       df.fact_date, df.page_number, df.sentence, df.file_mtime
                FROM dated_facts df
                JOIN files f ON f.id = df.file_id AND f.is_deleted = 0
                WHERE NOT EXISTS (
                    SELECT 1 FROM dated_fact_dismissals d
                    WHERE d.file_id = df.file_id
                      AND (
                        (d.reason = 'hide_document')
                        OR (d.fact_kind = df.fact_kind AND d.fact_date = df.fact_date)
                      )
                )
                ORDER BY df.fact_date ASC
                LIMIT ?
                """, arguments: [limit]).compactMap { row in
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
                INSERT OR REPLACE INTO dated_fact_dismissals (file_id, fact_kind, fact_date, reason, created_at)
                VALUES (?, ?, ?, ?, ?)
                """, arguments: [fileID, kind.rawValue, isoDate, reason, now])
        }
    }
}
