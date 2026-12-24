import Foundation

/// Grounded answering (SPEC: answer using only the retrieved chunks; every sentence
/// carries a citation; the app checks each cited chunk exists and drops uncited
/// sentences; abstain with the closest files when retrieval confidence is low).
///
/// The language model is one protocol implementation behind `AnswerGenerating` —
/// Tier 0/2 when the inference service ships, scripted in tests — because everything
/// that makes Ask *correct* lives here, not in the model.
public protocol AnswerGenerating: Sendable {
    /// Raw model output. The contract given to the model: cite sources as [n] where n
    /// is the 1-based index into the chunks it was shown. Output is never trusted —
    /// verification happens in AskEngine regardless of which model produced it.
    func answer(question: String, chunks: [RetrievedChunk]) async throws -> String
}

/// A chunk shown to the model: its text plus the citation target.
public struct RetrievedChunk: Sendable, Equatable {
    public var chunkID: String
    public var fileID: String
    public var fileName: String
    public var path: String
    public var text: String
    public var pageNumber: Int?
    public var mediaTimestampMs: Int?
    public var lineStart: Int?
    public var lineEnd: Int?

    public init(chunkID: String, fileID: String, fileName: String, path: String, text: String, pageNumber: Int? = nil, mediaTimestampMs: Int? = nil, lineStart: Int? = nil, lineEnd: Int? = nil) {
        self.chunkID = chunkID
        self.fileID = fileID
        self.fileName = fileName
        self.path = path
        self.text = text
        self.pageNumber = pageNumber
        self.mediaTimestampMs = mediaTimestampMs
        self.lineStart = lineStart
        self.lineEnd = lineEnd
    }
}

public struct AskResponse: Sendable, Equatable {
    public struct Sentence: Sendable, Equatable {
        public var text: String
        /// 1-based indices into `sources`, verified against retrieval.
        public var citations: [Int]
    }
    public struct Source: Sendable, Equatable, Identifiable {
        public var id: String { chunkID }
        public var index: Int
        public var chunkID: String
        public var fileID: String
        public var fileName: String
        public var path: String
        public var pageNumber: Int?
        public var mediaTimestampMs: Int?
        public var lineStart: Int?
        public var passage: String = ""

        public init(
            index: Int,
            chunkID: String,
            fileID: String = "",
            fileName: String,
            path: String,
            pageNumber: Int? = nil,
            mediaTimestampMs: Int? = nil,
            lineStart: Int? = nil,
            passage: String = ""
        ) {
            self.index = index
            self.chunkID = chunkID
            self.fileID = fileID
            self.fileName = fileName
            self.path = path
            self.pageNumber = pageNumber
            self.mediaTimestampMs = mediaTimestampMs
            self.lineStart = lineStart
            self.passage = passage
        }
    }

    public struct ConflictValue: Sendable, Equatable, Identifiable {
        public var id: String { "\(sourceIndex)-\(value)" }
        public var value: String
        public var fileName: String
        public var sourceIndex: Int
    }

    /// A verified answer: every sentence kept carries at least one citation that
    /// resolves to a real retrieved chunk. Only cited chunks appear in `sources`.
    public struct Answer: Sendable, Equatable {
        public var sentences: [Sentence]
        public var sources: [Source]
        public var searchedFileCount: Int = 0
        public var conflicts: [ConflictValue] = []
    }

    public enum Outcome: Sendable, Equatable {
        case answered(Answer)
        /// "I couldn't find that" plus the closest files retrieval could offer.
        /// `closestFileIDs` runs parallel to `closestFiles` so duplicate names still open
        /// the exact file retrieval saw.
        case abstained(closestFiles: [String], closestFileIDs: [String] = [])
        /// The model produced nothing verifiable — retrieval was fine, generation wasn't.
        case unanswerable
    }

    public var outcome: Outcome

    public init(outcome: Outcome) {
        self.outcome = outcome
    }
}

public struct AskEngine: Sendable {
    /// Retrieval confidence is a retrieval-side signal, not a model one: how many
    /// chunks came back and whether the top result meaningfully separated from the
    /// pack. The threshold is deliberately low — false abstentions frustrate, false
    /// confident answers mislead, and the citation check is the hard backstop.
    public var minimumChunks = 1
    public var minimumTopScoreRatio = 1.0

    private let answerer: any AnswerGenerating

    public init(answerer: any AnswerGenerating) {
        self.answerer = answerer
    }

    /// - Parameter retrieve: injected so tests control retrieval exactly and production
    ///   wires HybridSearch. Returns chunks in rank order with a 0-1 confidence scale
    ///   per chunk derived from RRF position.
    public func ask(
        question: String,
        retrieve: @Sendable (String) async throws -> [RetrievedChunk]
    ) async throws -> AskResponse {
        let chunks = (try? await retrieve(question)) ?? []

        // Low confidence: nothing retrieved, or barely anything. Abstain honestly
        // with the closest file names there were.
        if chunks.count < minimumChunks {
            return AskResponse(outcome: .abstained(closestFiles: [], closestFileIDs: []))
        }

        // Retrieval confidence as term coverage: if the question's significant terms
        // are absent from the top chunks, retrieval found nothing real and the honest
        // answer is abstention — no matter how confident a generation model might sound.
        // This works independent of embedding quality, which matters while embeddings
        // are fixture-grade.
        let coverage = Self.termCoverage(question: question, chunks: Array(chunks.prefix(3)))
        let terms = Self.significantTerms(in: question)
        // Strict honesty gate: for short queries (1–3 terms like "aadhar card"), EVERY
        // significant term must appear somewhere in the top chunks or filenames — otherwise
        // abstain immediately instead of hallucinating on a single common word like "card".
        let requiredCoverage: Double = terms.count <= 3 ? 0.99 : 0.60
        if coverage < requiredCoverage {
            return AskResponse(outcome: .abstained(
                closestFiles: chunks.prefix(3).map(\.fileName),
                closestFileIDs: chunks.prefix(3).map(\.fileID)
            ))
        }

        let rawOutput: String
        do {
            rawOutput = try await answerer.answer(question: question, chunks: chunks)
        } catch {
            return AskResponse(outcome: .abstained(
                closestFiles: chunks.prefix(3).map(\.fileName),
                closestFileIDs: chunks.prefix(3).map(\.fileID)
            ))
        }

        let sentences = Self.splitSentences(rawOutput)
        var kept: [AskResponse.Sentence] = []
        for sentence in sentences {
            let citations = Self.citationIndices(in: sentence)
            // Verification: every citation must map to a chunk that was actually
            // retrieved. Invented citations drop the sentence exactly like missing ones.
            let valid = Array(Set(citations.filter { $0 >= 1 && $0 <= chunks.count })).sorted()
            guard !valid.isEmpty else { continue }
            let rawText = Self.stripCitations(from: sentence)
            let citedChunks = valid.map { chunks[$0 - 1] }
            guard Self.sentenceNumbersSupported(sentence: rawText, citedChunks: citedChunks) else { continue }
            let text = Self.stripLeadingTitle(from: rawText, fileName: citedChunks.first?.fileName ?? "")
            kept.append(AskResponse.Sentence(text: text.isEmpty ? rawText : text, citations: valid))
        }

        guard !kept.isEmpty else {
            return AskResponse(outcome: .unanswerable)
        }

        // Show ONLY cited sources in `answer.sources`, preserving their exact citation numbers.
        let citedIndices = Set(kept.flatMap(\.citations))
        let sources = chunks.enumerated().compactMap { index, chunk -> AskResponse.Source? in
            let oneBased = index + 1
            guard citedIndices.contains(oneBased) else { return nil }
            return AskResponse.Source(
                index: oneBased,
                chunkID: chunk.chunkID,
                fileID: chunk.fileID,
                fileName: chunk.fileName,
                path: chunk.path,
                pageNumber: chunk.pageNumber,
                mediaTimestampMs: chunk.mediaTimestampMs,
                lineStart: chunk.lineStart,
                passage: FactFinder.excerpt(from: chunk.text, matching: terms)
            )
        }

        let conflicts = Self.detectConflicts(question: question, sources: sources.map { ($0, chunks[$0.index - 1].text) })
        return AskResponse(outcome: .answered(AskResponse.Answer(sentences: kept, sources: sources, conflicts: conflicts)))
    }

    /// Finds cited files that give different answers to the question asked. Each file is read
    /// only where it talks about the question, and only when it states a single value there:
    /// two files that merely mention unrelated dates are not in conflict.
    static func detectConflicts(question: String, sources: [(source: AskResponse.Source, text: String)]) -> [AskResponse.ConflictValue] {
        let terms = Set(significantTerms(in: question).filter { $0.count > 2 })
        guard !terms.isEmpty else { return [] }
        let needed = min(2, terms.count)

        for kind in [TextFact.Kind.date, .amount] {
            var found: [(fact: TextFact, source: AskResponse.Source)] = []
            for (source, text) in sources {
                let nameTerms = terms.intersection(UnifiedSearch.tokenize(source.fileName))
                var best = 0
                var values: [TextFact] = []
                for sentence in FactFinder.sentences(in: text) {
                    let facts = FactFinder.facts(inSentence: sentence, kinds: [kind])
                    guard !facts.isEmpty else { continue }
                    let sentenceTerms = terms.intersection(FactFinder.words(in: sentence))
                    let overlap = sentenceTerms.union(nameTerms).count
                    guard !sentenceTerms.isEmpty, overlap >= needed else { continue }
                    if overlap > best { best = overlap; values = facts } else if overlap == best { values += facts }
                }
                if Set(values.map(\.normalized)).count == 1, let value = values.first {
                    found.append((value, source))
                }
            }
            let files = Set(found.map(\.source.path))
            if files.count > 1, Set(found.map(\.fact.normalized)).count > 1 {
                return found.map { AskResponse.ConflictValue(value: $0.fact.text, fileName: $0.source.fileName, sourceIndex: $0.source.index) }
            }
        }
        return []
    }

    static func significantTerms(in text: String) -> [String] {
        let stopwords: Set<String> = ["what", "when", "where", "which", "does", "did", "were", "was", "are", "the", "and", "for", "with", "that", "this", "from", "have", "has", "about", "tell", "show", "find", "much", "many", "into", "there", "their", "give", "file", "files"]
        return text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 2 && !stopwords.contains($0) }
    }

    /// Fraction of the question's significant terms appearing in the chunks or filenames.
    static func termCoverage(question: String, chunks: [RetrievedChunk]) -> Double {
        let terms = Set(significantTerms(in: question))
        guard !terms.isEmpty else {
            return 1
        }
        let haystack = chunks.map { ($0.fileName + " " + $0.text).lowercased() }.joined(separator: " ")
        let hits = terms.filter { haystack.contains($0) }.count
        return Double(hits) / Double(terms.count)
    }

    /// Sentence splitting that respects citation brackets, decimal amounts (`$1,234.50`),
    /// common abbreviations (`Dr.`, `Mr.`, `p.`, `e.g.`, `i.e.`, `vs.`), and filenames (`Lease.pdf`).
    static func splitSentences(_ text: String) -> [String] {
        let chars = Array(text)
        var sentences: [String] = []
        var current = ""
        var bracketDepth = 0
        let abbreviations: Set<String> = [
            "dr", "mr", "mrs", "ms", "prof", "sr", "jr", "st", "vs", "no", "inc", "ltd",
            "co", "corp", "p", "pp", "vol", "fig", "sec", "art", "approx", "est", "e.g", "i.e"
        ]
        let fileExtensions: Set<String> = [
            "pdf", "txt", "md", "doc", "docx", "xls", "xlsx", "csv", "png", "jpg", "jpeg",
            "heic", "webp", "gif", "swift", "py", "js", "ts", "json", "m4a", "mp3", "mp4", "mov", "zip"
        ]

        func shouldSplitAtPeriod(at index: Int) -> Bool {
            let prev = index > 0 ? chars[index - 1] : " "
            let next = index + 1 < chars.count ? chars[index + 1] : " "
            // Decimal / version number: digit.digit (e.g. 1,234.50 or 1.3.0)
            if prev.isNumber && next.isNumber { return false }
            // Look at the word immediately before the dot
            var start = index - 1
            while start >= 0 && (chars[start].isLetter || chars[start].isNumber || chars[start] == ".") {
                start -= 1
            }
            let wordBefore = String(chars[(start + 1)..<index]).lowercased()
            if abbreviations.contains(wordBefore) { return false }
            // Filename dot: `Lease.pdf` where the token immediately following the dot is a file extension
            if next.isLetter {
                var end = index + 1
                while end < chars.count && chars[end].isLetter {
                    end += 1
                }
                let extAfter = String(chars[(index + 1)..<end]).lowercased()
                if fileExtensions.contains(extAfter) { return false }
            }
            // Single uppercase initial followed by space (e.g. "J. Smith")
            if wordBefore.count == 1 && prev.isUppercase && next.isWhitespace { return false }
            // Next non-space character should be whitespace/end-of-string (or punctuation)
            if !next.isWhitespace && index + 1 < chars.count && next != "\"" && next != ")" && next != "]" {
                return false
            }
            return true
        }

        for i in 0..<chars.count {
            let character = chars[i]
            if character == "[" {
                bracketDepth += 1
            } else if character == "]" {
                bracketDepth = max(0, bracketDepth - 1)
            }
            current.append(character)
            let isTerminator = (character == "!" || character == "?") || (character == "." && shouldSplitAtPeriod(at: i))
            if isTerminator && bracketDepth == 0 {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    sentences.append(trimmed)
                }
                current = ""
            }
        }
        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty {
            sentences.append(trailing)
        }
        return sentences
    }

    /// Checks that every explicit date (day/month/year together) and numeric amount
    /// in a generated sentence actually appears in at least one of its cited passages.
    /// - Rejects wrong month/day/year (e.g. "5 March 2027" when source says "5 January 2027").
    /// - Accepts equivalent unambiguous formats (e.g. "2027-01-05" for "5 January 2027").
    /// - Refuses to guess ambiguous slash/dash dates (e.g. "05/01/2027") unless verbatim in source.
    static func sentenceNumbersSupported(sentence: String, citedChunks: [RetrievedChunk]) -> Bool {
        let evidence = citedChunks.map { $0.fileName + " " + $0.text }.joined(separator: " ")
        let evidenceDates = extractDateFacts(from: evidence)
        let evidenceTriples = Set(evidenceDates.unambiguous)
        let evidenceDayMonths = Set(evidenceDates.dayMonths)
        let evidenceMonthYears = Set(evidenceDates.monthYears)

        // 1. Check explicit dates first (full AND partial dates, never cross-combining!)
        let sentenceDates = extractDateFacts(from: sentence)
        for fact in sentenceDates.ambiguous {
            if !evidence.lowercased().contains(fact.lowercased()) {
                return false
            }
        }
        if !sentenceDates.unambiguous.allSatisfy({ evidenceTriples.contains($0) }) {
            return false
        }
        // Each partial Day+Month ("5 January", "Jan 5", "July 31") must match an exact
        // partial date OR a single full date in evidence (never cross-combined).
        for dm in sentenceDates.dayMonths {
            if !evidenceDayMonths.contains(dm) && !evidenceTriples.contains(where: { $0.day == dm.day && $0.month == dm.month }) {
                return false
            }
        }
        // Each partial Month+Year ("January 2027") must match an exact partial date OR
        // a single full date in evidence (never cross-combined).
        for my in sentenceDates.monthYears {
            if !evidenceMonthYears.contains(my) && !evidenceTriples.contains(where: { $0.month == my.month && $0.year == my.year }) {
                return false
            }
        }

        // 2. Check all remaining numeric tokens / amounts (excluding digits inside verified dates)
        let strippedSentence = stripMatchedDates(from: sentence)
        let numericTokens = extractNormalizedNumbers(from: strippedSentence)
        guard !numericTokens.isEmpty else { return true }
        let evidenceNumbers = Set(extractNormalizedNumbers(from: evidence))
        return numericTokens.allSatisfy { token in
            if evidenceNumbers.contains(token) { return true }
            if let value = Double(token) {
                return evidenceNumbers.contains { Double($0) == value }
            }
            return false
        }
    }

    private struct DateTriple: Hashable {
        let year: Int
        let month: Int
        let day: Int
    }

    private struct DayMonth: Hashable {
        let day: Int
        let month: Int
    }

    private struct MonthYear: Hashable {
        let month: Int
        let year: Int
    }

    private struct ExtractedDates {
        var unambiguous: [DateTriple] = []
        var dayMonths: [DayMonth] = []
        var monthYears: [MonthYear] = []
        var ambiguous: [String] = []
    }

    private static let monthLookup: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3,
        "april": 4, "apr": 4, "may": 5, "june": 6, "jun": 6,
        "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9, "sep": 9, "sept": 9,
        "october": 10, "oct": 10, "november": 11, "nov": 11, "december": 12, "dec": 12
    ]

    private static let monthAlternation = "january|jan|february|feb|march|mar|april|apr|may|june|jun|july|jul|august|aug|september|sept|sep|october|oct|november|nov|december|dec"

    private static let datePatterns: [String] = [
        #"\b(\d{4})-(\d{2})-(\d{2})\b"#,
        #"\b(\d{1,2})(?:st|nd|rd|th)?\s+(\#(monthAlternation))\s+(\d{4})\b"#,
        #"\b(\#(monthAlternation))\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})\b"#,
        #"\b(\d{1,2})[/-](\d{1,2})[/-](\d{4})\b"#,
        #"\b(\d{1,2})(?:st|nd|rd|th)?\s+(\#(monthAlternation))\b"#,
        #"\b(\#(monthAlternation))\s+(\d{1,2})(?:st|nd|rd|th)?\b"#,
        #"\b(\#(monthAlternation))\s+(\d{4})\b"#
    ]

    private static func extractDateFacts(from text: String) -> ExtractedDates {
        var out = ExtractedDates()
        // Consume full dates first so partial regexes never re-match fragments of a full date!
        var remainder = text

        func consume(_ pattern: String, options: NSRegularExpression.Options = [.caseInsensitive], handler: (NSTextCheckingResult, NSString) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            let ns = remainder as NSString
            let matches = re.matches(in: remainder, range: NSRange(location: 0, length: ns.length))
            for m in matches {
                handler(m, ns)
            }
            remainder = re.stringByReplacingMatches(in: remainder, range: NSRange(location: 0, length: (remainder as NSString).length), withTemplate: " ")
        }

        // 1. ISO YYYY-MM-DD
        consume(datePatterns[0]) { m, ns in
            if let y = Int(ns.substring(with: m.range(at: 1))),
               let mo = Int(ns.substring(with: m.range(at: 2))),
               let d = Int(ns.substring(with: m.range(at: 3))),
               (1...12).contains(mo), (1...31).contains(d) {
                out.unambiguous.append(DateTriple(year: y, month: mo, day: d))
            }
        }
        // 2. D(th) Month YYYY
        consume(datePatterns[1]) { m, ns in
            if let d = Int(ns.substring(with: m.range(at: 1))),
               let mo = monthLookup[ns.substring(with: m.range(at: 2)).lowercased()],
               let y = Int(ns.substring(with: m.range(at: 3))) {
                out.unambiguous.append(DateTriple(year: y, month: mo, day: d))
            }
        }
        // 3. Month D(th), YYYY
        consume(datePatterns[2]) { m, ns in
            if let mo = monthLookup[ns.substring(with: m.range(at: 1)).lowercased()],
               let d = Int(ns.substring(with: m.range(at: 2))),
               let y = Int(ns.substring(with: m.range(at: 3))) {
                out.unambiguous.append(DateTriple(year: y, month: mo, day: d))
            }
        }
        // 4. Slash/dash A/B/YYYY
        consume(datePatterns[3]) { m, ns in
            let raw = ns.substring(with: m.range)
            if let a = Int(ns.substring(with: m.range(at: 1))),
               let b = Int(ns.substring(with: m.range(at: 2))),
               let y = Int(ns.substring(with: m.range(at: 3))) {
                if a <= 12 && b <= 12 && a != b {
                    out.ambiguous.append(raw)
                } else if a > 12 && b <= 12 {
                    out.unambiguous.append(DateTriple(year: y, month: b, day: a))
                } else if b > 12 && a <= 12 {
                    out.unambiguous.append(DateTriple(year: y, month: a, day: b))
                } else if a == b && a <= 12 {
                    out.unambiguous.append(DateTriple(year: y, month: a, day: a))
                }
            }
        }
        // 5. Partial: Month YYYY (must match BEFORE "Month D" so "January 2027" isn't read as day 20!)
        consume(datePatterns[6]) { m, ns in
            if let mo = monthLookup[ns.substring(with: m.range(at: 1)).lowercased()],
               let y = Int(ns.substring(with: m.range(at: 2))) {
                out.monthYears.append(MonthYear(month: mo, year: y))
            }
        }
        // 6. Partial: D(th) Month
        consume(datePatterns[4]) { m, ns in
            if let d = Int(ns.substring(with: m.range(at: 1))),
               let mo = monthLookup[ns.substring(with: m.range(at: 2)).lowercased()],
               (1...31).contains(d) {
                out.dayMonths.append(DayMonth(day: d, month: mo))
            }
        }
        // 7. Partial: Month D(th)
        consume(datePatterns[5]) { m, ns in
            if let mo = monthLookup[ns.substring(with: m.range(at: 1)).lowercased()],
               let d = Int(ns.substring(with: m.range(at: 2))),
               (1...31).contains(d) {
                out.dayMonths.append(DayMonth(day: d, month: mo))
            }
        }
        return out
    }

    private static func stripMatchedDates(from text: String) -> String {
        var result = text
        for pattern in datePatterns {
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                result = re.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: " ")
            }
        }
        return result
    }

    private static func extractNormalizedNumbers(from text: String) -> [String] {
        // Match amounts/numbers with optional commas and decimals, ignoring stray punctuation
        let pattern = #"\d[\d,]*(?:\.\d+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.map { match in
            ns.substring(with: match.range).replacingOccurrences(of: ",", with: "")
        }
    }

    /// Removes a repeated document title from the start of an answer sentence while leaving
    /// the cited body sentence intact (handles newline headers, `# ` markdown titles, and `Title — body` / `Title: body`).
    public static func stripLeadingTitle(from sentence: String, fileName: String) -> String {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let stem = (fileName as NSString).deletingPathExtension
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stemLower = stem.lowercased()
        guard stemLower.count >= 4 else { return trimmed }

        // Layout 1: multi-line where line 1 is `# Title` or `Title` matching fileName stem.
        let lines = trimmed.components(separatedBy: .newlines)
        if lines.count >= 2 {
            let first = lines[0].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#")))
            if first.lowercased() == stemLower || (first.count >= 4 && first.lowercased().contains(stemLower)) {
                let rest = lines.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if rest.count >= 10 { return rest }
            }
        }

        // Layout 2 & 3: `Title: body`, `Title — body`, `Title - body`
        for sep in [" — ", " - ", ": "] {
            if let range = trimmed.range(of: sep) {
                let head = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#")))
                let tail = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if head.lowercased() == stemLower && tail.count >= 10 {
                    return tail
                }
            }
        }
        return trimmed
    }

    static func citationIndices(in sentence: String) -> [Int] {
        var indices: [Int] = []
        var searchStart = sentence.startIndex
        while let open = sentence.range(of: "[", range: searchStart..<sentence.endIndex),
              let close = sentence.range(of: "]", range: open.upperBound..<sentence.endIndex) {
            let content = sentence[open.upperBound..<close.lowerBound]
            // Multi-citation brackets like [1, 3] split on commas.
            for part in content.split(separator: ",") {
                if let index = Int(part.trimmingCharacters(in: .whitespaces)) {
                    indices.append(index)
                }
            }
            searchStart = close.upperBound
        }
        return indices
    }

    static func stripCitations(from sentence: String) -> String {
        var result = sentence
        while let range = result.range(of: #"\s*\[\d+(?:\s*,\s*\d+)*\]"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        return result.trimmingCharacters(in: .whitespaces)
    }
}


/// Builds the exact JSON object served by `/api/ask`. Keeping this in Engine lets tests
/// verify the wire contract, including real file IDs for duplicate file names.
public enum AskAPISerializer {
    public static func object(from response: AskResponse, latencyMs: Double? = nil) -> [String: Any] {
        var payload: [String: Any] = [:]
        if let latencyMs {
            payload["latencyMs"] = (latencyMs * 10).rounded() / 10
        }
        switch response.outcome {
        case .answered(let answer):
            payload["outcome"] = "answered"
            payload["sentences"] = answer.sentences.map { ["text": $0.text, "citations": $0.citations] }
            payload["sources"] = answer.sources.map { src -> [String: Any] in
                var row: [String: Any] = [
                    "index": src.index,
                    "fileID": src.fileID,
                    "fileName": src.fileName,
                    "path": src.path,
                    "passage": src.passage
                ]
                if let pageNumber = src.pageNumber { row["pageNumber"] = pageNumber }
                if let lineStart = src.lineStart { row["lineStart"] = lineStart }
                return row
            }
        case .abstained(let closestFiles, let closestFileIDs):
            payload["outcome"] = "abstained"
            payload["closestFiles"] = closestFiles
            payload["closestFileItems"] = closestFiles.enumerated().map { index, name in
                [
                    "fileID": closestFileIDs.indices.contains(index) ? closestFileIDs[index] : "",
                    "fileName": name
                ]
            }
        case .unanswerable:
            payload["outcome"] = "unanswerable"
        }
        return payload
    }
}
