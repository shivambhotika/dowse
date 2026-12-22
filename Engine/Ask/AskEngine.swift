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
        public var fileName: String
        public var path: String
        public var pageNumber: Int?
        public var mediaTimestampMs: Int?
        public var lineStart: Int?
    }

    /// A verified answer: every sentence kept carries at least one citation that
    /// resolves to a real retrieved chunk.
    public struct Answer: Sendable, Equatable {
        public var sentences: [Sentence]
        public var sources: [Source]
    }

    public enum Outcome: Sendable, Equatable {
        case answered(Answer)
        /// "I couldn't find that" plus the closest files retrieval could offer.
        case abstained(closestFiles: [String])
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
            return AskResponse(outcome: .abstained(closestFiles: []))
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
            return AskResponse(outcome: .abstained(closestFiles: chunks.prefix(3).map(\.fileName)))
        }

        let rawOutput: String
        do {
            rawOutput = try await answerer.answer(question: question, chunks: chunks)
        } catch {
            return AskResponse(outcome: .abstained(closestFiles: chunks.prefix(3).map(\.fileName)))
        }

        let sentences = Self.splitSentences(rawOutput)
        var kept: [AskResponse.Sentence] = []
        for sentence in sentences {
            let citations = Self.citationIndices(in: sentence)
            // Verification: every citation must map to a chunk that was actually
            // retrieved. Invented citations drop the sentence exactly like missing ones.
            let valid = Array(Set(citations.filter { $0 >= 1 && $0 <= chunks.count })).sorted()
            guard !valid.isEmpty else { continue }
            let text = Self.stripCitations(from: sentence)
            let citedChunks = valid.map { chunks[$0 - 1] }
            guard Self.sentenceNumbersSupported(sentence: text, citedChunks: citedChunks) else { continue }
            kept.append(AskResponse.Sentence(text: text, citations: valid))
        }

        guard !kept.isEmpty else {
            return AskResponse(outcome: .unanswerable)
        }

        let sources = chunks.enumerated().map { index, chunk in
            AskResponse.Source(
                index: index + 1,
                chunkID: chunk.chunkID,
                fileName: chunk.fileName,
                path: chunk.path,
                pageNumber: chunk.pageNumber,
                mediaTimestampMs: chunk.mediaTimestampMs,
                lineStart: chunk.lineStart
            )
        }
        return AskResponse(outcome: .answered(AskResponse.Answer(sentences: kept, sources: sources)))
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

    /// Checks that every numeric token, date number, or currency amount in a generated sentence
    /// actually appears in at least one of its cited passages (normalizing commas & currency symbols).
    static func sentenceNumbersSupported(sentence: String, citedChunks: [RetrievedChunk]) -> Bool {
        let numericTokens = extractNormalizedNumbers(from: sentence)
        guard !numericTokens.isEmpty else { return true }
        let evidence = citedChunks.map { $0.fileName + " " + $0.text }.joined(separator: " ")
        let evidenceNumbers = Set(extractNormalizedNumbers(from: evidence))
        return numericTokens.allSatisfy { token in
            if evidenceNumbers.contains(token) { return true }
            // Also accept integer-stripped trailing zeros (e.g. "999.00" vs "999", "24800.50" vs "24800.5")
            if let value = Double(token) {
                return evidenceNumbers.contains { Double($0) == value }
            }
            return false
        }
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
