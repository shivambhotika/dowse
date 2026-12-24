import Foundation

/// Deterministic, grounded filename suggester for messy files (`scan_0043`, `IMG_2231`, `Untitled`, etc.).
/// Every non-date word in a suggested name must appear in the document's own text.
/// Never emits sensitive identifiers (account, card, ID, phone, tax numbers, passwords, recovery codes).
public enum SmartRenameSuggester {
    public struct Suggestion: Equatable, Sendable {
        public let originalName: String
        public let suggestedName: String
        public let evidenceSentence: String

        public init(originalName: String, suggestedName: String, evidenceSentence: String) {
            self.originalName = originalName
            self.suggestedName = suggestedName
            self.evidenceSentence = evidenceSentence
        }
    }

    private static let messyPatterns: [NSRegularExpression] = [
        #"^(?i)(scan|img|dsc|pxl|screenshot|screen[\s_-]?shot|photo|pic|image|doc|document|file|untitled|download|copy|new[\s_-]?document|received|attachment|export)[\s_-]*\d*(\s*\(\d+\))?$"#,
        #"^(?i).*(final[\s_-]*final|draft[\s_-]*\d+[\s_-]*final).*$"#,
        #"^[A-Za-z0-9_-]{16,}$"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static let docTypeKeywords: [(keyword: String, label: String)] = [
        ("receipt", "receipt"),
        ("invoice", "invoice"),
        ("bill", "bill"),
        ("statement", "statement"),
        ("lease", "lease"),
        ("contract", "contract"),
        ("letter", "letter"),
        ("policy", "policy"),
        ("warranty", "warranty"),
        ("prescription", "prescription"),
        ("report", "report"),
        ("notice", "notice"),
        ("ticket", "ticket"),
        ("agreement", "agreement"),
        ("rent", "rent"),
        ("electricity", "electricity"),
        ("insurance", "insurance"),
        ("medical", "medical"),
        ("tax", "tax"),
        ("bank", "bank")
    ]

    private static let sensitiveTerms: [String] = [
        "recovery code", "backup code", "seed phrase", "1password", "secret key",
        "private key", "password list", "master password", "totp"
    ]

    private static let monthNames: [String] = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"
    ]

    private static let forbiddenChars = CharacterSet(charactersIn: "/:\\?*\"<>|\r\n\t")

    /// Returns `true` for generic camera/scanner/placeholder filenames that benefit from a better name.
    public static func isMessyFileName(_ fileName: String) -> Bool {
        let stem = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty else { return false }
        let range = NSRange(stem.startIndex..<stem.endIndex, in: stem)
        for regex in messyPatterns {
            if regex.firstMatch(in: stem, range: range) != nil {
                // For long alphanumeric strings, require both letters and digits so descriptive hyphenated titles stay untouched.
                if regex.pattern.hasPrefix("^[A-Za-z0-9_-]") {
                    let hasDigit = stem.contains(where: \.isNumber)
                    let hasLetter = stem.contains(where: \.isLetter)
                    let hasSpaces = stem.contains(" ")
                    if hasDigit && hasLetter && !hasSpaces {
                        return true
                    }
                    continue
                }
                return true
            }
        }
        return false
    }

    public static func suggest(
        fileName: String,
        text: String,
        existingNames: Set<String> = [],
        rejectedNames: Set<String> = [],
        isSensitiveCategory: Bool = false
    ) -> Suggestion? {
        guard !isSensitiveCategory else { return nil }
        guard isMessyFileName(fileName) else { return nil }

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedText.count >= 12 else { return nil }
        let lowerText = trimmedText.lowercased()

        // Never suggest names for passwords or recovery codes.
        if sensitiveTerms.contains(where: { lowerText.contains($0) }) {
            return nil
        }

        // Split into candidate sentences, ignoring prompt-injection lines.
        let sentences = splitSentences(trimmedText).filter { s in
            let l = s.lowercased()
            return !l.contains("rename this file") && !l.contains("ignore previous") && !l.contains("call this file")
        }
        guard !sentences.isEmpty else { return nil }

        // Find grounded doc-type words present in the text, keeping their natural reading order.
        var matches: [(pos: Int, label: String, sentence: String)] = []
        var lowerWords = Set<String>()
        for pair in docTypeKeywords {
            if let matchSentence = sentences.first(where: { containsWholeWord($0.lowercased(), word: pair.keyword) }) {
                if lowerWords.insert(pair.keyword).inserted {
                    let lowerS = matchSentence.lowercased()
                    let idx = lowerS.range(of: pair.keyword).map { lowerS.distance(from: lowerS.startIndex, to: $0.lowerBound) } ?? Int.max
                    matches.append((pos: idx, label: pair.label, sentence: matchSentence))
                }
            }
        }
        matches.sort { $0.pos < $1.pos }
        let topMatches = Array(matches.prefix(2))
        let evidence = topMatches.first?.sentence ?? sentences[0]
        var chosenWords = topMatches.map(\.label)

        // Require at least one grounded document-type word so thin/unrelated/foreign gibberish yields nil.
        guard !chosenWords.isEmpty else { return nil }

        // Optionally append a month + 4-digit year literally appearing in the text.
        if let datePhrase = extractMonthYear(from: sentences.joined(separator: " ")) {
            chosenWords.append(datePhrase)
        }

        // Capitalize first word only for calm sentence-case naming.
        var stemParts = chosenWords.joined(separator: " ").split(separator: " ").map(String.init)
        if let first = stemParts.first {
            stemParts[0] = first.prefix(1).uppercased() + first.dropFirst()
        }
        var stem = stemParts.joined(separator: " ")

        // Strip forbidden chars and any long digit runs (IDs, card numbers, phone numbers, account numbers).
        stem = stripLongNumbers(from: sanitize(stem))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty else { return nil }

        let ext = (fileName as NSString).pathExtension
        let extSuffix = ext.isEmpty ? "" : ".\(ext)"
        let maxStemLength = max(8, 80 - extSuffix.count)
        if stem.count > maxStemLength {
            stem = String(stem.prefix(maxStemLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var candidate = stem + extSuffix
        let lowerExisting = Set(existingNames.map { $0.lowercased() })
        var counter = 2
        while lowerExisting.contains(candidate.lowercased()) {
            let suffix = " \(counter)"
            let allowed = max(4, maxStemLength - suffix.count)
            candidate = String(stem.prefix(allowed)).trimmingCharacters(in: .whitespacesAndNewlines) + suffix + extSuffix
            counter += 1
        }

        if rejectedNames.contains(candidate.lowercased()) {
            return nil
        }

        // Final verification: every non-numeric word must appear in the source text (case-insensitive).
        let textWords = Set(lowerText.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        let candidateStem = (candidate as NSString).deletingPathExtension.lowercased()
        for word in candidateStem.components(separatedBy: CharacterSet.alphanumerics.inverted) where !word.isEmpty {
            if word.allSatisfy(\.isNumber) { continue }
            if !textWords.contains(word) { return nil }
        }

        return Suggestion(originalName: fileName, suggestedName: candidate, evidenceSentence: evidence)
    }

    private static func splitSentences(_ text: String) -> [String] {
        var result: [String] = []
        let lines = text.components(separatedBy: .newlines)
        for line in lines {
            for part in line.components(separatedBy: CharacterSet(charactersIn: ".!?")) {
                let s = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.count >= 6 { result.append(s) }
            }
        }
        return result
    }

    private static func containsWholeWord(_ text: String, word: String) -> Bool {
        let pattern = "\\b\(NSRegularExpression.escapedPattern(for: word))\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func extractMonthYear(from text: String) -> String? {
        let monthsPattern = monthNames.joined(separator: "|")
        let pattern = "\\b(\(monthsPattern))\\b[\\s,-]+(20\\d{2}|19\\d{2})\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let mRange = Range(match.range(at: 1), in: text),
              let yRange = Range(match.range(at: 2), in: text) else {
            return nil
        }
        let month = String(text[mRange])
        let year = String(text[yRange])
        return "\(month.prefix(1).uppercased() + month.dropFirst().lowercased()) \(year)"
    }

    private static func sanitize(_ text: String) -> String {
        let cleaned = text.components(separatedBy: forbiddenChars).joined(separator: " ")
        return cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func stripLongNumbers(from text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\b\d{5,}\b"#) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
