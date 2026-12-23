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
    /// Matched against whole words so "itr" doesn't flag "arbitration".
    private static let sensitiveWords: Set<String> = [
        "aadhaar", "aadhar", "adhar", "passport", "driverslicense", "1password", "recovery",
        "password", "passwords", "passkey", "passkeys", "cheque", "gst", "itr", "form16"
    ]
    private static let sensitivePhrases: [String] = [
        "driver license", "drivers license", "driving license", "emergency kit", "bank statement", "account number"
    ]

    /// True when a file should be excluded from opening-state recents and redacted
    /// behind "Hidden for privacy" with an explicit Reveal button.
    public static func isSensitiveDocument(fileName: String, path: String = "", category: String? = nil) -> Bool {
        if let cat = category?.lowercased(), sensitiveCategories.contains(cat) {
            return true
        }
        let text = fileName + " " + path
        // Both forms: "ShivaDriversLicense" splits into words, "GSTR3B" must stay whole.
        let words = FactFinder.words(in: text) + UnifiedSearch.tokenize(text)
        if words.contains(where: { word in
            sensitiveWords.contains(word)
                || word.hasPrefix("gstr")
                || (word.hasPrefix("itr") && word.dropFirst(3).allSatisfy(\.isNumber))
        }) {
            return true
        }
        let joined = " " + words.joined(separator: " ") + " "
        return sensitivePhrases.contains { joined.contains(" \($0) ") }
    }

    private static let sensitiveValueTerms = [
        "password", "account number", "account no", "routing", "ifsc", "recovery code",
        "secret", "passcode", "pin", "ssn", "passport number", "aadhaar number", "aadhar number"
    ]

    /// What the person is asking for, and which words must sit beside a value before Dowse
    /// presents it as the answer. Entries are word prefixes, so "expir" covers "expires".
    private struct Intent: Sendable {
        let kind: TextFact.Kind
        let asked: [String]
        let evidence: [String]
        /// Words that claim a value for something else: in "ends on 30 April unless a renewal
        /// is agreed" the date belongs to "ends", not to the renewal.
        var claims: [String] = []
        let label: @Sendable (_ sentenceWords: [String]) -> String
    }

    private static let dateClaims = [
        "start", "starts", "started", "begin", "begins", "commences", "end", "ends", "ended", "terminates", "issued", "signed", "dated"
    ]

    private static let intents: [Intent] = [
        Intent(kind: .date, asked: ["renew"], evidence: ["renew", "due"], claims: dateClaims + ["expir"]) { words in
            words.contains("notice") ? "Renewal notice due" : "Renewal date"
        },
        Intent(kind: .date, asked: ["expir", "valid"], evidence: ["expir", "valid"], claims: dateClaims) { _ in "Expires" },
        Intent(kind: .date, asked: ["due", "deadline"], evidence: ["due", "deadline"], claims: dateClaims + ["expir"]) { words in
            words.contains("payment") ? "Payment due" : "Due date"
        },
        Intent(kind: .amount, asked: ["rent"], evidence: ["rent"], claims: ["deposit", "fee", "fees"]) { words in
            words.contains("monthly") || words.contains("month") ? "Monthly rent" : "Rent"
        },
        Intent(kind: .amount, asked: ["total", "amount", "cost", "price", "much", "paid"],
               evidence: ["total", "amount", "cost", "price", "paid"]) { words in
            words.contains("total") ? "Total" : words.contains("paid") ? "Amount paid" : "Amount"
        },
        Intent(kind: .amount, asked: ["balance"], evidence: ["balance"]) { _ in "Balance" },
        Intent(kind: .amount, asked: ["fee", "fees"], evidence: ["fee", "fees"]) { _ in "Fee" },
        Intent(kind: .reference, asked: ["reference", "ref", "number", "policy", "order", "booking", "pnr"], evidence: []) { _ in
            "Reference"
        }
    ]

    /// Words that describe the kind of answer rather than its subject.
    private static let fillerWords: Set<String> = [
        "what", "when", "where", "which", "is", "are", "was", "the", "my", "our", "a", "an", "of", "for", "in", "on",
        "to", "do", "does", "how", "much", "date", "notice", "monthly", "month", "amount", "number", "i", "it", "invoice"
    ]

    /// Extracts an AnswerCard only when a value sits in the same sentence as the thing asked
    /// about, in a passage or file that is about the subject. Two different values that fit
    /// equally well mean the answer is unclear, so no card is shown.
    public static func extract(
        query: String,
        passages: [RetrievedChunk],
        sensitiveFileIDs: Set<String> = []
    ) -> AnswerCard? {
        let queryWords = FactFinder.words(in: query)
        guard !queryWords.isEmpty else { return nil }

        for intent in intents where queryWords.contains(where: { matches($0, any: intent.asked) }) {
            let subject = queryWords.filter { !fillerWords.contains($0) && !matches($0, any: intent.asked) }
            let candidates = passages.compactMap { chunk -> (chunk: RetrievedChunk, fact: TextFact, label: String, score: Int)? in
                let documentWords = FactFinder.words(in: chunk.text) + UnifiedSearch.tokenize(chunk.fileName)
                guard subject.allSatisfy({ word in documentWords.contains { $0.hasPrefix(word) } }),
                      let found = clearFact(for: intent, subject: subject, in: chunk.text) else { return nil }
                return (chunk, found.fact, found.label, found.score)
            }
            // Passages are ranked, so the first file with an answer is the one to use, but all
            // of its pages count: a rival value on another page makes the answer unclear.
            if let fileID = candidates.first?.chunk.fileID {
                let sameFile = candidates.filter { $0.chunk.fileID == fileID }
                let best = sameFile.map(\.score).max() ?? 0
                let top = sameFile.filter { $0.score == best }
                guard let (chunk, fact, label, _) = top.first, Set(top.map(\.fact.normalized)).count == 1 else { return nil }
                let sentence = " " + FactFinder.words(in: fact.sentence).joined(separator: " ") + " "
                let isSensitive = sensitiveFileIDs.contains(chunk.fileID)
                    || isSensitiveDocument(fileName: chunk.fileName, path: chunk.path)
                    || sensitiveValueTerms.contains { sentence.contains(" \($0) ") }
                return AnswerCard(
                    label: label,
                    value: fact.text,
                    fileID: chunk.fileID,
                    fileName: chunk.fileName,
                    path: chunk.path,
                    pageNumber: chunk.pageNumber,
                    lineStart: chunk.lineStart,
                    mediaTimestampMs: chunk.mediaTimestampMs,
                    passage: String(fact.sentence.prefix(320)),
                    isSensitive: isSensitive
                )
            }
        }
        return nil
    }

    private static func matches(_ word: String, any stems: [String]) -> Bool {
        // Short stems match whole words only: "rent" isn't "rental", "due" isn't "duel".
        stems.contains { $0.count >= 5 ? word.hasPrefix($0) : word == $0 }
    }

    private static func clearFact(for intent: Intent, subject: [String], in text: String) -> (fact: TextFact, label: String, score: Int)? {
        var best: (fact: TextFact, label: String, score: Int)?
        var isTied = false
        for sentence in FactFinder.sentences(in: text) {
            let words = FactFinder.words(in: sentence)
            guard intent.evidence.isEmpty || words.contains(where: { matches($0, any: intent.evidence) }) else { continue }
            let facts = FactFinder.facts(inSentence: sentence, kinds: [intent.kind])
                .filter { !isClaimed($0, by: intent, in: sentence) }
            guard let fact = nearest(facts, to: intent.evidence, in: sentence) else { continue }
            let score = Set(subject).intersection(words).count
            if let current = best, score <= current.score {
                if score == current.score, fact.normalized != current.fact.normalized { isTied = true }
            } else {
                best = (fact, intent.label(words), score)
                isTied = false
            }
        }
        return isTied ? nil : best
    }

    /// True when the last relevant word before the value ties it to something not asked about.
    private static func isClaimed(_ fact: TextFact, by intent: Intent, in sentence: String) -> Bool {
        guard !intent.claims.isEmpty else { return false }
        let before = FactFinder.words(in: (sentence as NSString).substring(to: min(fact.offset, (sentence as NSString).length)))
        let last = before.last { matches($0, any: intent.evidence) || matches($0, any: intent.claims) }
        return last.map { !matches($0, any: intent.evidence) } ?? false
    }

    /// "Lease starts 1 February 2026 and expires 31 January 2027": the date wanted is the one
    /// after "expires", so values following the evidence word win over those before it.
    private static func nearest(_ facts: [TextFact], to stems: [String], in sentence: String) -> TextFact? {
        guard facts.count > 1, !stems.isEmpty else { return facts.first }
        let lower = sentence.lowercased() as NSString
        let anchors = stems.map { lower.range(of: $0).location }.filter { $0 != NSNotFound }
        guard let anchor = anchors.min() else { return facts.first }
        return facts.first { $0.offset >= anchor } ?? facts.last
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

/// One short, truthful reason for the best match. It only names words that are really in the
/// matched text: a passage can match on "lease" alone when the query was "lease renewal".
public enum BestMatchReason {
    public static func describe(hit: UnifiedSearch.Hit, query: String) -> String {
        let place = hit.pageNumber.map { "Page \($0)" } ?? hit.lineStart.map { "Line \($0)" } ?? "Text"
        let words = FactFinder.words(in: query)
        if !hit.snippet.isEmpty, !words.isEmpty {
            let phrase = words.joined(separator: " ")
            let snippetWords = FactFinder.words(in: hit.snippet)
            if (" " + snippetWords.joined(separator: " ")).contains(" " + phrase) {
                return "\(place) mentions “\(phrase)”"
            }
            var seen = Set<String>()
            let found = words.filter { word in
                word.count > 2 && seen.insert(word).inserted && snippetWords.contains { $0.hasPrefix(word) }
            }
            if !found.isEmpty {
                return "\(place) mentions " + found.prefix(3).map { "“\($0)”" }.joined(separator: ", ")
            }
        }
        if !hit.matchRanges.isEmpty { return "Filename match" }
        if hit.matchKind == "concept", let concept = hit.matchedConcepts.first {
            return "Related to “\(concept)”"
        }
        return hit.snippet.isEmpty ? "Closest match" : "Match in the text"
    }
}
