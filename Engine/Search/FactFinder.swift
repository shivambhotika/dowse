import Foundation

/// A date, money amount or reference number found in text, together with the sentence that
/// gives it meaning. Answer cards and Ask's conflict check both read facts through here, so
/// "31 January 2027", "Jan 31, 2027" and "2027-01-31" compare as the same date everywhere.
struct TextFact: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case date, amount, reference }
    let kind: Kind
    /// Exactly as written in the document.
    let text: String
    /// Comparable form: `2027-01-31` for dates, digits for amounts, uppercase for references.
    let normalized: String
    let sentence: String
    /// UTF-16 offset inside `sentence`, for judging closeness to a term.
    let offset: Int
}

enum FactFinder {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let monthPattern =
        "(January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sept|Sep|Oct|Nov|Dec)"

    private static let dayMonthYear = regex(#"\b(\d{1,2})(?:st|nd|rd|th)?\s+"# + monthPattern + #"\.?,?\s+(\d{4})\b"#)
    private static let monthDayYear = regex(#"\b"# + monthPattern + #"\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})\b"#)
    private static let isoDate = regex(#"\b(\d{4})-(\d{2})-(\d{2})\b"#)
    private static let amount = regex(#"(?:[₹$€£]|\b(?:Rs\.?|INR|USD|EUR|GBP)\s?)\s?\d[\d,]*(?:\.\d{1,2})?"#)
    private static let reference = regex(#"\b(?:INV|REF|POL|ORD|PNR)[-# ]?(?=[A-Z0-9-]*\d)[A-Z0-9][A-Z0-9-]{3,15}\b"#)

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Patterns are compile-time constants covered by tests.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    static func facts(in text: String, kinds: Set<TextFact.Kind> = [.date, .amount, .reference]) -> [TextFact] {
        sentences(in: text).flatMap { facts(inSentence: $0, kinds: kinds) }
    }

    /// Splits text into sentences. Receipts and forms put one fact on each line, while PDFs
    /// break a line in the middle of a sentence ("…is due by ⏎ 31 January 2027"), so a line
    /// is joined to the one before it only when it reads as its continuation.
    static func sentences(in text: String) -> [String] {
        var lines: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let first = line.first else { continue }
            if let previous = lines.last, !(previous.last.map { ".!?".contains($0) } ?? false) {
                let startsMidSentence = first.isLowercase || first.isNumber || "₹$€£".contains(first)
                let previousIsWrapped = previous.count > 45
                if startsMidSentence || previousIsWrapped,
                   facts(inSentence: previous, kinds: [.date, .amount]).isEmpty {
                    lines[lines.count - 1] = previous + " " + line
                    continue
                }
            }
            lines.append(line)
        }
        return lines.flatMap(AskEngine.splitSentences)
    }

    static func facts(inSentence sentence: String, kinds: Set<TextFact.Kind>) -> [TextFact] {
        let ns = sentence as NSString
        var found: [TextFact] = []
        func each(_ regex: NSRegularExpression, _ body: (NSTextCheckingResult) -> (TextFact.Kind, String)?) {
            for match in regex.matches(in: sentence, range: NSRange(location: 0, length: ns.length)) {
                guard let (kind, normalized) = body(match) else { continue }
                found.append(TextFact(
                    kind: kind,
                    text: ns.substring(with: match.range).trimmingCharacters(in: .whitespaces),
                    normalized: normalized,
                    sentence: sentence,
                    offset: match.range.location
                ))
            }
        }
        if kinds.contains(.date) {
            each(dayMonthYear) { m in
                date(day: ns.substring(with: m.range(at: 1)), month: ns.substring(with: m.range(at: 2)), year: ns.substring(with: m.range(at: 3)))
            }
            each(monthDayYear) { m in
                date(day: ns.substring(with: m.range(at: 2)), month: ns.substring(with: m.range(at: 1)), year: ns.substring(with: m.range(at: 3)))
            }
            each(isoDate) { m in
                guard let month = Int(ns.substring(with: m.range(at: 2))), (1...12).contains(month),
                      let day = Int(ns.substring(with: m.range(at: 3))), (1...31).contains(day) else { return nil }
                return (.date, ns.substring(with: m.range))
            }
        }
        if kinds.contains(.amount) {
            each(amount) { m in
                let digits = ns.substring(with: m.range).filter { $0.isNumber || $0 == "." }
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                guard let value = Double(digits) else { return nil }
                return (.amount, String(format: "%.2f", value))
            }
        }
        if kinds.contains(.reference) {
            each(reference) { m in (.reference, ns.substring(with: m.range).uppercased()) }
        }
        return found.sorted { $0.offset < $1.offset }
    }

    private static func date(day: String, month: String, year: String) -> (TextFact.Kind, String)? {
        guard let day = Int(day), (1...31).contains(day),
              let index = months.firstIndex(of: String(month.lowercased().prefix(3))) else { return nil }
        return (.date, String(format: "%@-%02d-%02d", year, index + 1, day))
    }

    /// Whole words only, lowercased: `rent` must not match "current" or "parent".
    static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The part of a passage worth showing as evidence: starts at the sentence sharing the
    /// most words with the question rather than at whatever the passage happens to open with.
    static func excerpt(from text: String, matching terms: [String], limit: Int = 400) -> String {
        guard text.count > limit, !terms.isEmpty else { return String(text.prefix(limit)) }
        let wanted = Set(terms)
        var best: (sentence: String, score: Int) = ("", 0)
        for sentence in sentences(in: text) {
            let score = Set(words(in: sentence)).intersection(wanted).count
            if score > best.score { best = (sentence, score) }
        }
        guard best.score > 0, let range = text.range(of: String(best.sentence.prefix(24))) else { return String(text.prefix(limit)) }
        let start = range.lowerBound
        let body = String(text[start...].prefix(limit))
        return start == text.startIndex ? body : "…" + body
    }
}
