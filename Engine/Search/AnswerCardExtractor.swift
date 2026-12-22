import Foundation

/// A verified fact surfaced directly above Command Bar search results when an indexed
/// passage explicitly contains a matching date, amount, or reference number.
/// Never guesses — returns `nil` when uncertain.
public struct AnswerCard: Sendable, Equatable {
    public let label: String
    public let value: String
    public let fileID: String
    public let fileName: String
    public let path: String
    public let pageNumber: Int?
    public let lineStart: Int?
    public let mediaTimestampMs: Int?
    public let passage: String
    public let isSensitive: Bool

    public init(
        label: String,
        value: String,
        fileID: String,
        fileName: String,
        path: String,
        pageNumber: Int? = nil,
        lineStart: Int? = nil,
        mediaTimestampMs: Int? = nil,
        passage: String,
        isSensitive: Bool = false
    ) {
        self.label = label
        self.value = value
        self.fileID = fileID
        self.fileName = fileName
        self.path = path
        self.pageNumber = pageNumber
        self.lineStart = lineStart
        self.mediaTimestampMs = mediaTimestampMs
        self.passage = passage
        self.isSensitive = isSensitive
    }
}

public enum AnswerCardExtractor {
    private static let sensitiveCategories: Set<String> = [
        "id_proof", "credentials", "bank_doc", "tax_return"
    ]
    private static let sensitiveKeywords: [String] = [
        "aadhaar", "aadhar", "adhar", "passport", "driverslicense", "driver license",
        "1password", "emergency kit", "recovery", "password", "passkey", "cheque",
        "gstr", "gst", "itr", "form16", "bank statement", "account number"
    ]

    /// True when a file should be excluded from opening-state recents and redacted
    /// behind "Hidden for privacy" with an explicit Reveal button.
    public static func isSensitiveDocument(fileName: String, path: String = "", category: String? = nil) -> Bool {
        if let cat = category?.lowercased(), sensitiveCategories.contains(cat) {
            return true
        }
        let haystack = (fileName + " " + path).lowercased()
        return sensitiveKeywords.contains { haystack.contains($0) }
    }

    private static let sensitiveValueTerms: [String] = [
        "password", "account number", "account no", "routing", "ifsc", "recovery code",
        "secret", "passcode", "pin ", "ssn", "passport number", "aadhaar number", "aadhar number"
    ]

    /// Extracts an AnswerCard strictly when a date, currency amount, or reference number
    /// appears directly in a retrieved passage matching the query's intent.
    public static func extract(query: String, passages: [RetrievedChunk]) -> AnswerCard? {
        let qLower = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !qLower.isEmpty, !passages.isEmpty else { return nil }
        let qTokens = Set(UnifiedSearch.tokenize(qLower)).filter { $0.count >= 2 }
        guard !qTokens.isEmpty else { return nil }

        let wantsDate = ["renewal", "expiry", "expire", "expires", "expiration", "due", "deadline", "notice", "when", "date"]
            .contains { qLower.contains($0) }
        let wantsAmount = ["total", "amount", "cost", "price", "rent", "invoice", "due", "paid", "fee", "balance", "bill", "how much"]
            .contains { qLower.contains($0) }
        let wantsRef = ["invoice", "reference", "ref", "order", "policy", "number", "id", "confirmation", "booking", "pnr"]
            .contains { qLower.contains($0) }

        guard wantsDate || wantsAmount || wantsRef else { return nil }

        // Pick the passage with highest query-token overlap.
        let scored: [(chunk: RetrievedChunk, overlap: Int)] = passages.compactMap { chunk in
            let hay = (chunk.fileName + " " + chunk.text).lowercased()
            let overlap = qTokens.filter { hay.contains($0) }.count
            return overlap > 0 ? (chunk, overlap) : nil
        }.sorted { $0.overlap > $1.overlap }

        guard let best = scored.first?.chunk else { return nil }
        let text = best.text
        let lower = text.lowercased()
        let isSensitive = isSensitiveDocument(fileName: best.fileName, path: best.path)
            || sensitiveValueTerms.contains { lower.contains($0) }

        if wantsDate {
            if let dateMatch = firstMatch(in: text, patterns: [
                #"\b\d{1,2}(?:st|nd|rd|th)?\s+(?:January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)\s+\d{4}\b"#,
                #"\b(?:January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)\s+\d{1,2}(?:st|nd|rd|th)?,?\s+\d{4}\b"#,
                #"\b\d{4}-\d{2}-\d{2}\b"#
            ]) {
                let label: String
                if qLower.contains("renewal") || lower.contains("renewal") { label = "Renewal notice due" }
                else if qLower.contains("expir") || lower.contains("expir") { label = "Expires" }
                else if qLower.contains("payment") || lower.contains("payment") { label = "Payment due" }
                else { label = "Due date" }
                return AnswerCard(
                    label: label,
                    value: dateMatch,
                    fileID: best.fileID,
                    fileName: best.fileName,
                    path: best.path,
                    pageNumber: best.pageNumber,
                    lineStart: best.lineStart,
                    mediaTimestampMs: best.mediaTimestampMs,
                    passage: String(text.prefix(320)),
                    isSensitive: isSensitive
                )
            }
        }

        if wantsAmount {
            if let amount = firstMatch(in: text, patterns: [
                #"[₹$€£]\s?\d[\d,]*(?:\.\d{2})?"#
            ]) {
                let label = lower.contains("rent") ? "Monthly rent" : (lower.contains("total") ? "Total due" : "Amount")
                return AnswerCard(
                    label: label,
                    value: amount,
                    fileID: best.fileID,
                    fileName: best.fileName,
                    path: best.path,
                    pageNumber: best.pageNumber,
                    lineStart: best.lineStart,
                    mediaTimestampMs: best.mediaTimestampMs,
                    passage: String(text.prefix(320)),
                    isSensitive: isSensitive
                )
            }
        }

        if wantsRef {
            if let ref = firstMatch(in: text, patterns: [
                #"\b(?:INV|REF|POL|ORD|PNR)[- ]?[A-Z0-9]{4,14}\b"#
            ]) {
                return AnswerCard(
                    label: "Reference",
                    value: ref,
                    fileID: best.fileID,
                    fileName: best.fileName,
                    path: best.path,
                    pageNumber: best.pageNumber,
                    lineStart: best.lineStart,
                    mediaTimestampMs: best.mediaTimestampMs,
                    passage: String(text.prefix(320)),
                    isSensitive: isSensitive
                )
            }
        }

        return nil
    }

    private static func firstMatch(in text: String, patterns: [String]) -> String? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        for pattern in patterns {
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let m = re.firstMatch(in: text, range: range) {
                return ns.substring(with: m.range).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }
}

/// Friendly relative location formatting ("Downloads, yesterday", "Documents, 18 Dec").
public enum FriendlyLocation {
    public static func format(path: String, modifiedAt: TimeInterval, now: Date = Date()) -> String {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
        let folderName = folder.isEmpty ? "Home" : folder
        guard modifiedAt > 0 else { return folderName }

        let date = Date(timeIntervalSince1970: modifiedAt)
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) {
            return "\(folderName), today"
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: yesterday) {
            return "\(folderName), yesterday"
        }
        let days = cal.dateComponents([.day], from: date, to: now).day ?? 999
        if days > 1 && days < 7 {
            return "\(folderName), \(days) days ago"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return "\(folderName), \(formatter.string(from: date))"
    }
}

/// Generates one short, truthful reason for the best match based on real ranking signals.
public enum BestMatchReason {
    public static func describe(hit: UnifiedSearch.Hit, query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let page = hit.pageNumber, !trimmed.isEmpty {
            return "Page \(page) mentions \(trimmed)"
        }
        if let line = hit.lineStart, !trimmed.isEmpty {
            return "Line \(line) mentions \(trimmed)"
        }
        if !hit.matchedConcepts.isEmpty {
            return "Matches \(hit.matchedConcepts[0]) document"
        }
        if !hit.matchRanges.isEmpty {
            return "Filename matches \(trimmed)"
        }
        if hit.matchKind == "content", !trimmed.isEmpty {
            return "Text mentions \(trimmed)"
        }
        return "Closest match in index"
    }
}

/// Pure, testable editing model for `>` Do mode.
/// Ensures users explicitly review/edit files before execution and recalculates conflicts on every edit.
public struct DoChoreEditor: Sendable, Equatable {
    public struct Row: Sendable, Identifiable, Equatable {
        public var id: String { sourceURL.path }
        public let sourceURL: URL
        public var included: Bool
        public var proposedName: String
        public var warning: String?

        public var originalName: String { sourceURL.lastPathComponent }
    }

    public let verb: String
    public var destination: URL
    public var rows: [Row]
    public var warnings: [String] = []

    public init(verb: String, destination: URL, rows: [Row]) {
        self.verb = verb
        self.destination = destination
        self.rows = rows
        recalculate()
    }

    public init(preview: ChorePreview) {
        self.verb = preview.verb
        self.destination = URL(fileURLWithPath: preview.outputLocation, isDirectory: true)
        self.rows = preview.rows.map { r in
            let src = URL(fileURLWithPath: r.sourcePath)
            let proposed = URL(fileURLWithPath: r.resultPath).lastPathComponent
            return Row(sourceURL: src, included: true, proposedName: proposed, warning: nil)
        }
        recalculate()
    }

    public var includedRows: [Row] {
        rows.filter(\.included)
    }

    public var includedCount: Int {
        includedRows.count
    }

    public var specificUndoLabel: String {
        let count = includedCount
        let noun = count == 1 ? "file" : "files"
        switch verb.lowercased() {
        case "rename": return "Undo renaming \(count) \(noun)"
        case "move": return "Undo moving \(count) \(noun)"
        case "zip": return "Undo zipping \(count) \(noun)"
        case "merge pdfs": return "Undo merging \(count) \(noun)"
        case "convert images": return "Undo converting \(count) \(noun)"
        case "compress images": return "Undo compressing \(count) \(noun)"
        default: return "Undo \(verb.lowercased()) (\(count) \(noun))"
        }
    }

    public mutating func toggleInclude(id: String) {
        guard let idx = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[idx].included.toggle()
        recalculate()
    }

    public mutating func updateProposedName(id: String, newName: String) {
        guard let idx = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[idx].proposedName = newName
        recalculate()
    }

    public mutating func updateDestination(_ newDestination: URL) {
        self.destination = newDestination
        recalculate()
    }

    public mutating func recalculate() {
        var newWarnings: [String] = []
        var nameCounts: [String: Int] = [:]
        for i in rows.indices {
            rows[i].warning = nil
            guard rows[i].included else { continue }
            let clean = rows[i].proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                rows[i].warning = "Name cannot be empty"
                newWarnings.append("\(rows[i].originalName): empty target name")
                continue
            }
            let targetKey = clean.lowercased()
            nameCounts[targetKey, default: 0] += 1

            let targetURL = destination.appendingPathComponent(clean)
            if targetURL.path != rows[i].sourceURL.path && FileManager.default.fileExists(atPath: targetURL.path) {
                rows[i].warning = "Already exists in destination"
                newWarnings.append("\(clean) already exists in \(destination.lastPathComponent)")
            }
        }
        for i in rows.indices where rows[i].included {
            let key = rows[i].proposedName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if (nameCounts[key] ?? 0) > 1 {
                rows[i].warning = "Duplicate name in this batch"
                if !newWarnings.contains(where: { $0.contains(rows[i].proposedName) }) {
                    newWarnings.append("Duplicate target name: \(rows[i].proposedName)")
                }
            }
        }
        self.warnings = newWarnings
    }
}
