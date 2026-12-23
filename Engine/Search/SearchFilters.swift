import Foundation

/// Parses filter tokens out of Command Bar queries: `kind:pdf`, `in:Downloads`,
/// date phrases ("last week", "today"). The remainder is the free-text query.
/// Filters compile to SQL fragments — never string-interpolated user input.
public struct ParsedQuery: Sendable, Equatable {
    public var freeText: String
    public var kindFilter: String?
    public var folderFilter: String?
    public var modifiedAfter: TimeInterval?
    public var modifiedBefore: TimeInterval?

    public var isEmptySearch: Bool {
        freeText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public init(
        freeText: String,
        kindFilter: String? = nil,
        folderFilter: String? = nil,
        modifiedAfter: TimeInterval? = nil,
        modifiedBefore: TimeInterval? = nil
    ) {
        self.freeText = freeText
        self.kindFilter = kindFilter
        self.folderFilter = folderFilter
        self.modifiedAfter = modifiedAfter
        self.modifiedBefore = modifiedBefore
    }
}

public enum QueryFilterParser {
    /// Splits on spaces, except inside a quoted filter value such as `in:"March invoice.pdf"`.
    /// The quotes are dropped. Quotes anywhere else are ordinary characters.
    static func tokens(in query: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotedValue = false
        for character in query {
            if inQuotedValue {
                if character == "\"" { inQuotedValue = false } else { current.append(character) }
            } else if character == "\"", current == "in:" || current == "kind:" {
                inQuotedValue = true
            } else if character == " " {
                if !current.isEmpty { tokens.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// The query with one filter removed. Works on whole tokens, so dropping `today` never
    /// eats part of another word and a quoted `in:"…"` value goes in one piece.
    public static func removing(filter rawText: String, from query: String) -> String {
        let removed = rawText.lowercased().split(separator: " ").map(String.init)
        let isPrefixFilter = rawText.lowercased().hasPrefix("in:") || rawText.lowercased().hasPrefix("kind:")
        let all = tokens(in: query)
        let target = isPrefixFilter ? [rawText.lowercased()] : removed
        guard !target.isEmpty, all.count >= target.count else { return query }
        for start in 0...(all.count - target.count)
        where all[start..<(start + target.count)].map({ $0.lowercased() }) == target {
            var kept = all
            kept.removeSubrange(start..<(start + target.count))
            return kept.map(quotedFilter).joined(separator: " ")
        }
        return query
    }

    /// Builds an `in:` filter, quoting the value when it contains spaces.
    public static func folderFilter(_ value: String) -> String {
        quotedFilter("in:" + value)
    }

    static func quotedFilter(_ token: String) -> String {
        for prefix in ["in:", "kind:"] where token.hasPrefix(prefix) && token.contains(" ") {
            return "\(prefix)\"\(token.dropFirst(prefix.count))\""
        }
        return token
    }

    /// Parses only explicit `kind:` and `in:` filters without turning words like
    /// "today" or "last week" into file-date filters (used for `?` Ask questions).
    public static func parseExplicitFiltersOnly(_ query: String) -> ParsedQuery {
        var result = ParsedQuery(freeText: "")
        var remaining: [String] = []
        for token in tokens(in: query) {
            if token.hasPrefix("kind:"), token.count > 5 {
                result.kindFilter = String(token.dropFirst(5)).lowercased()
            } else if token.hasPrefix("in:"), token.count > 3 {
                result.folderFilter = String(token.dropFirst(3))
            } else {
                remaining.append(token)
            }
        }
        result.freeText = remaining.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return result
    }

    /// Prefix operators first, then date phrases anywhere. Unknown `word:` tokens stay
    /// as free text rather than silently vanishing.
    public static func parse(_ query: String, now: Date = Date()) -> ParsedQuery {
        var result = ParsedQuery(freeText: "")
        var remaining: [String] = []
        let tokens = tokens(in: query)
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.hasPrefix("kind:"), token.count > 5 {
                result.kindFilter = String(token.dropFirst(5)).lowercased()
            } else if token.hasPrefix("in:"), token.count > 3 {
                result.folderFilter = String(token.dropFirst(3))
            } else {
                remaining.append(token)
            }
            index += 1
        }
        // Date phrases span multiple tokens, so they match on the rejoined text.
        var freeText = remaining.joined(separator: " ")
        let lowered = freeText.lowercased()
        let calendar = Calendar.current
        if let range = lowered.range(of: #"\blast week\b"#, options: .regularExpression) {
            freeText.removeSubrange(range)
            result.modifiedAfter = calendar.date(byAdding: .weekOfYear, value: -1, to: now)?.timeIntervalSince1970
        } else if let range = lowered.range(of: #"\blast month\b"#, options: .regularExpression) {
            freeText.removeSubrange(range)
            result.modifiedAfter = calendar.date(byAdding: .month, value: -1, to: now)?.timeIntervalSince1970
        } else if let range = lowered.range(of: #"\btoday\b"#, options: .regularExpression) {
            freeText.removeSubrange(range)
            result.modifiedAfter = calendar.startOfDay(for: now).timeIntervalSince1970
        } else if let range = lowered.range(of: #"\byesterday\b"#, options: .regularExpression) {
            freeText.removeSubrange(range)
            let startToday = calendar.startOfDay(for: now).timeIntervalSince1970
            result.modifiedAfter = startToday - 86_400
            result.modifiedBefore = startToday
        }
        result.freeText = freeText.trimmingCharacters(in: .whitespaces)
        return result
    }
}
