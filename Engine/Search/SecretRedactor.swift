import Foundation

/// Removes secret values (private keys, well-known API/service tokens, labeled passwords,
/// URL credentials, CSV password columns, markdown tables, and recovery code lists) from
/// extracted text BEFORE chunking, search, dates, or embeddings.
///
/// Uses a two-step decision on the WHOLE text:
///   1. Is there a password/secret label (anywhere in a line, compound name, quotes,
///      bold, table, CSV header, next line, or URL user:pass)?
///   2. Does what follows look like a secret value vs. plainly ordinary text?
///
/// Outcomes:
///   - `.secret`    (sure): replace value with `••••`, mark file private.
///   - `.uncertain` (label present, unsure): leave text untouched, mark file private.
///   - `.ordinary`  (plainly ordinary): leave text untouched, do not mark private.
///
/// Never logs or prints any matched secret value.
public enum SecretRedactor {
    public static let mask = "••••"
    public static let redactedAnswerMessage = "Dowse doesn't keep passwords. Open the file to see it."

    public enum Classification: Equatable, Sendable {
        case ordinary
        case uncertain
        case secret
    }

    public struct Result: Equatable, Sendable {
        public let text: String
        public let foundSecret: Bool
        public let classification: Classification

        public var shouldMarkPrivate: Bool { classification != .ordinary }

        public init(text: String, foundSecret: Bool, classification: Classification? = nil) {
            self.text = text
            self.foundSecret = foundSecret
            self.classification = classification ?? (foundSecret ? .secret : .ordinary)
        }
    }

    private static let codeExtensions: Set<String> = [
        "swift", "py", "js", "jsx", "ts", "tsx", "rs", "go", "kt", "kts", "java",
        "c", "cc", "cpp", "h", "hpp", "m", "mm", "sh", "bash", "zsh", "rb", "php",
        "sql", "html", "css", "scss", "xml", "gradle"
    ]

    // Private key blocks (never matches PUBLIC KEY).
    private static let privateKeyBlockRegex = try! NSRegularExpression(
        pattern: #"-----BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----[\s\S]*?-----END (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----"#
    )

    // Well-known high-confidence token/key formats (apply to ALL files, including code).
    private static let wellKnownKeyRegexes: [NSRegularExpression] = [
        #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,
        #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b"#,
        #"\bgithub_pat_[A-Za-z0-9_]{22,}\b"#,
        #"\bxox[baprs]-[A-Za-z0-9-]{16,}\b"#,
        #"\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}\b"#,
        #"\bsk-(?:proj-|ant-api\d+-)?[A-Za-z0-9_-]{20,}\b"#,
        #"\bAIza[0-9A-Za-z_-]{32,40}\b"#,
        #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
        #"(?i)(?<=\bBearer\s)[A-Za-z0-9._~+/-]{20,}=*"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    // URL embedded credentials: scheme://[user]:PASSWORD@host (apply to ALL files including code).
    private static let urlCredentialRegex = try! NSRegularExpression(
        pattern: #"([a-z][a-z0-9+.-]*://[^:\s/@"']*:)(?!\s|@)([^@\s"']+)@"#,
        options: [.caseInsensitive]
    )

    // Explicit provider secret assignments (apply to ALL files including code).
    private static let codeSecretAssignRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(aws_secret_access_key|stripe_secret_key|openai_api_key|anthropic_api_key)\s*[:=]\s*["']?([^\s"';,#]+)["']?"#
    )

    // Step 1: label detector for non-code files.
    // Matches label keywords anywhere in a line, inside compound names (DB_PASSWORD, clientSecret),
    // markdown bold (**Password:**), JSON quotes ("password":), or followed by separator (`:`, `=`,
    // prose `is`/`was`, or whitespace).
    private static let labelCorePattern =
        #"(?:[A-Za-z0-9_]*?(?:password|passphrase|passcode|passwd|passwort|contraseña|contrasena|mot de passe|client[ _-]?secret|api[ _-]?(?:key|token)|access[ _-]?token|auth[ _-]?token|secret[ _-]?key)[A-Za-z0-9_]*|(?<![A-Za-z0-9])(?:[A-Za-z0-9]+_)*(?:secret|token|pin|pwd|pw|pass|cvv|cvc)(?:_[A-Za-z0-9]+)*(?![A-Za-z0-9]))"#

    // Labeled pair with explicit separator (`:` or `=`) anywhere on a line.
    // Handles markdown bold (`**Password:**`), compound names (`DB_PASSWORD=`), JSON quotes (`"password":`),
    // and short qualifiers (`password for NAS:`).
    private static let separatedLabelRegex = try! NSRegularExpression(
        pattern: #"(?i)([*_"']?"# + labelCorePattern + #"[*_"]?(?:[ \t]+(?!-[ \t])[A-Za-z0-9_-]+){0,2}\)?(?:\s*(?:[:=]|→|->)\s*|[ \t]+[-–—][ \t]+)[*_"']*)([^\r\n]+)"#
    )

    // Prose connector form: "The wifi password is VALUE" / "admin passcode is 84920173"
    private static let proseLabelRegex = try! NSRegularExpression(
        pattern: #"(?i)\b("# + labelCorePattern + #")\s+(?:is|was)\s+([^\s,;]+)"#
    )

    // No-colon space form: "Password VALUE" (capitalized or standalone label followed by value-shaped token).
    private static let bareLabelRegex = try! NSRegularExpression(
        pattern: #"(?im)^[ \t]*(?:[-*][ \t]+)?(?:"# + labelCorePattern + #")[ \t]+([^\s:|]+)[ \t]*$"#
    )

    // Label alone on a line (value appears on the next non-empty line).
    private static let standaloneLabelLineRegex = try! NSRegularExpression(
        pattern: #"(?i)^[ \t]*(?:[-*][ \t]+)?(?:\*\*)?(?:[A-Za-z]+[ \t]+)?("# + labelCorePattern + #")(?:\*\*)?[ \t]*:?[ \t]*$"#
    )

    // Markdown table row: | Label | VALUE |
    private static let tableRowRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*\|([^|]+)\|([^|]+)\|"#
    )

    private static let csvSecretHeaders: Set<String> = [
        "password", "passwd", "pass", "pwd", "pw", "cvv", "pin", "passcode", "passphrase", "secret", "token", "api_key", "apikey", "client_secret"
    ]

    private static let placeholderTokens: Set<String> = [
        "password", "your_password", "your-password", "yourpassword", "changeme",
        "change_me", "change-me", "example", "placeholder", "none", "null", "nil",
        "true", "false", "redacted", "hidden", "todo", "tbd", "secret", "token",
        "your_api_key", "your-api-key", "your_token", "your-token", "xxx", "xxxx",
        "empty", "unset", "required", "optional", "field", "value", "enter"
    ]

    private static let proseStopWords: Set<String> = [
        "the", "a", "an", "and", "or", "is", "are", "was", "were", "be", "been",
        "to", "of", "in", "on", "for", "with", "at", "by", "from", "see", "wiki",
        "required", "optional", "field", "must", "should", "can", "will", "not",
        "this", "that", "here", "there", "please", "enter", "list", "santa", "policy",
        "link", "expires", "stored", "safely", "team", "notes", "internal", "reset",
        "rotate", "every", "quarter", "your", "our", "my", "check", "ask", "admin",
        "characters", "character", "minimum", "maximum", "least", "more", "length", "wrong", "incorrect",
        "set", "saved", "expired", "needed", "missing", "invalid", "same", "safe", "weak",
        "strong", "too", "case", "sensitive", "changed", "updated", "only", "used", "protected", "yes", "no",
        "it", "what", "when", "how", "if", "changes", "manager", "never", "always", "also", "now", "n/a"
    ]

    /// Words after a password label that show the line is about passwords and does not hold one.
    private static let topicRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:password|passcode|pin|secret|token|pass)s?[ \t]+(?:reset|policy|policies|manager|rules?|requirements?|strength|length|hint|field|santa|sauce|garden|expiry|expires|changed|updated)\b"#
    )

    /// Dates, times, percentages and measurements are never treated as a password.
    private static let plainValueRegex = try! NSRegularExpression(
        pattern: #"^(?:\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[-/. ](?:\d{1,2}|[A-Za-z]{3,9})[-/. ]\d{2,4}|\d{1,2}:\d{2}(?:[-–]\d{1,2}:\d{2})?|\d+(?:\.\d+)?%?)$"#
    )

    private static let devicePinRegex = try! NSRegularExpression(
        pattern: #"(?i)\b((?:home|my|wifi|bank|account|mobile|garage|voicemail|atm|card|debit|credit|phone|sim|door|gate|alarm|upi|lock|locker|safe|device|login|tablet|ipad|iphone|laptop)[ \t]+(?:pin|passcode|code)(?:[ \t]+(?:is|was)|[ \t]*[:=-])?[ \t]+)(\d{3,12})\b"#
    )

    private static let wordPhraseRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:seed|recovery|mnemonic|backup|secret)[ \t]+(?:phrase|words)\b[ \t]*[:=-]?[ \t]*(?:\r?\n[ \t]*)*((?:(?:\d{1,2}[.)][ \t]*)?[a-z]{3,8}[ \t\r\n,]+){11,23}(?:\d{1,2}[.)][ \t]*)?[a-z]{3,8})\b"#
    )

    private static let recoveryHeaderRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:recovery|backup|two[- ]?factor|2fa)\s+codes?\b|\bemergency\s+kit\b"#
    )

    private static let recoveryCodeLineRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:[-*\d.)]+[ \t]+)?([A-Za-z0-9]{4,8}(?:[- ][A-Za-z0-9]{4,8}){1,3}|[A-Za-z0-9]{10,24})[ \t]*$"#
    )

    // Detects ordinary word+year+word strings like "Meeting2026notes" that are NOT recovery codes.
    private static let wordYearWordRegex = try! NSRegularExpression(
        pattern: #"^[A-Za-z]{3,}(?:19|20)\d{2}[A-Za-z]{2,}$"#
    )

    /// Redacts secret values from `text`, preserving surrounding words and every line break.
    public static func redact(text: String, fileExtension: String = "") -> Result {
        guard !text.isEmpty else { return Result(text: text, foundSecret: false, classification: .ordinary) }
        var current = text
        var foundSecret = false
        var sawUncertain = false

        // 1. Private key blocks (all file types).
        let pkRange = NSRange(current.startIndex..<current.endIndex, in: current)
        if privateKeyBlockRegex.firstMatch(in: current, range: pkRange) != nil {
            foundSecret = true
            let mutable = NSMutableString(string: current)
            for m in privateKeyBlockRegex.matches(in: current, range: pkRange).reversed() {
                let block = mutable.substring(with: m.range)
                let newlineCount = block.filter { $0 == "\n" }.count
                let replacement = newlineCount > 0 ? mask + String(repeating: "\n", count: newlineCount) : mask
                mutable.replaceCharacters(in: m.range, with: replacement)
            }
            current = mutable as String
        }

        // 2. Well-known API/service key & token formats (all file types).
        for regex in wellKnownKeyRegexes {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            if regex.firstMatch(in: current, range: range) != nil {
                foundSecret = true
                current = regex.stringByReplacingMatches(in: current, range: range, withTemplate: mask)
            }
        }

        // 2b. URL credentials scheme://user:PASSWORD@host (all file types including code).
        do {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            let matches = urlCredentialRegex.matches(in: current, range: range)
            if !matches.isEmpty {
                let mutable = NSMutableString(string: current)
                for m in matches.reversed() where m.numberOfRanges >= 3 {
                    let passRange = m.range(at: 2)
                    let val = mutable.substring(with: passRange)
                    if val != mask && !isPlaceholderOrTemplate(val) {
                        foundSecret = true
                        mutable.replaceCharacters(in: passRange, with: mask)
                    }
                }
                current = mutable as String
            }
        }

        // 2c. Explicit cloud/AI secret assignments (all file types including code).
        do {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            let matches = codeSecretAssignRegex.matches(in: current, range: range)
            if !matches.isEmpty {
                let mutable = NSMutableString(string: current)
                for m in matches.reversed() where m.numberOfRanges >= 3 {
                    let valRange = m.range(at: 2)
                    let val = mutable.substring(with: valRange)
                    if val != mask && classifyValue(val, label: "aws_secret_access_key") == .secret {
                        foundSecret = true
                        mutable.replaceCharacters(in: valRange, with: mask)
                    }
                }
                current = mutable as String
            }
        }

        let lowerExt = fileExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if codeExtensions.contains(lowerExt) {
            return Result(text: current, foundSecret: foundSecret, classification: foundSecret ? .secret : .ordinary)
        }

        for (regex, group) in [(devicePinRegex, 2), (wordPhraseRegex, 1)] {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            let mutable = NSMutableString(string: current)
            for m in regex.matches(in: current, range: range).reversed() {
                let old = mutable.substring(with: m.range(at: group))
                // "Write down your recovery phrase and keep it safe" is advice, not a phrase.
                if group == 1, old.lowercased().split(whereSeparator: { !$0.isLetter }).contains(where: { proseStopWords.contains(String($0)) }) { continue }
                foundSecret = true
                mutable.replaceCharacters(in: m.range(at: group), with: mask + String(repeating: "\n", count: old.filter { $0.isNewline }.count))
            }
            current = mutable as String
        }

        // 3. Process line-by-line for non-code files (CSV columns, markdown tables, labels, next-line values, recovery lists).
        var lines = current.components(separatedBy: "\n")

        // 3a. Tables: a password column in a CSV/TSV file, or in a Markdown table.
        var headerCols: Set<Int> = []
        var tableDelimiter: Character = ","
        if lines.count >= 2 {
            let header = lines[0]
            tableDelimiter = [",", ";", "\t"].max { a, b in
                header.filter { $0 == a }.count < header.filter { $0 == b }.count
            } ?? ","
            if header.contains(tableDelimiter), ["csv", "tsv"].contains(lowerExt) || !header.contains(":") {
                headerCols = secretColumns(in: header, delimiter: tableDelimiter)
            }
        }
        if !headerCols.isEmpty {
            for i in 1..<lines.count {
                maskColumns(headerCols, in: &lines[i], delimiter: tableDelimiter, found: &foundSecret, uncertain: &sawUncertain)
            }
        }
        var markdownCols: Set<Int> = []
        for i in 0..<lines.count {
            guard lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") else { markdownCols = []; continue }
            let isRule = lines[i].allSatisfy { "|-: \t\r".contains($0) }
            if isRule { continue }
            if i + 1 < lines.count, lines[i + 1].contains("-"), lines[i + 1].allSatisfy({ "|-: \t\r".contains($0) }) {
                markdownCols = secretColumns(in: lines[i], delimiter: "|")
            } else if !markdownCols.isEmpty {
                maskColumns(markdownCols, in: &lines[i], delimiter: "|", found: &foundSecret, uncertain: &sawUncertain)
            }
        }

        // 3b. Line & multi-line scans.
        var waitingForNextLineLabel: String?
        var inRecoveryList = false
        var blankRun = 0

        for i in 0..<lines.count {
            var line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Handle value on line immediately after a standalone label ("Password\nVALUE").
            if let pendingLabel = waitingForNextLineLabel {
                if !trimmed.isEmpty {
                    waitingForNextLineLabel = nil
                    let cls = classifyValue(trimmed, label: pendingLabel)
                    if cls == .secret {
                        foundSecret = true
                        if let r = line.range(of: trimmed) {
                            line.replaceSubrange(r, with: mask)
                        }
                        lines[i] = line
                        continue
                    } else if cls == .uncertain {
                        sawUncertain = true
                    }
                }
            }

            // Recovery / backup code header & list.
            let nsLine = line as NSString
            let lineRange = NSRange(location: 0, length: nsLine.length)
            if recoveryHeaderRegex.firstMatch(in: line, range: lineRange) != nil {
                inRecoveryList = true
                blankRun = 0
                continue
            }
            if inRecoveryList {
                if trimmed.isEmpty {
                    blankRun += 1
                    if blankRun >= 2 { inRecoveryList = false }
                    continue
                }
                blankRun = 0
                if let match = recoveryCodeLineRegex.firstMatch(in: line, range: lineRange), match.numberOfRanges >= 2 {
                    let codeRange = match.range(at: 1)
                    let token = nsLine.substring(with: codeRange)
                    let tokenNS = token as NSString
                    let looksLikeWordYear = wordYearWordRegex.firstMatch(in: token, range: NSRange(location: 0, length: tokenNS.length)) != nil
                    if !looksLikeWordYear && token.contains(where: \.isNumber) && token != mask {
                        foundSecret = true
                        let m = NSMutableString(string: line)
                        m.replaceCharacters(in: codeRange, with: mask)
                        lines[i] = m as String
                        continue
                    }
                } else if trimmed.split(whereSeparator: \.isWhitespace).count >= 4 {
                    inRecoveryList = false
                }
            }

            // Markdown table row: | Password | VALUE |
            if let tm = tableRowRegex.firstMatch(in: line, range: lineRange), tm.numberOfRanges >= 3 {
                let col1 = nsLine.substring(with: tm.range(at: 1)).trimmingCharacters(in: .whitespaces).lowercased()
                let col2Range = tm.range(at: 2)
                let col2Raw = nsLine.substring(with: col2Range)
                let col2 = col2Raw.trimmingCharacters(in: .whitespaces)
                if labelLooksSecret(col1) && !col2.isEmpty && !col2.allSatisfy({ $0 == "-" || $0 == ":" }) {
                    let cls = classifyValue(col2, label: col1)
                    if cls == .secret {
                        foundSecret = true
                        if let r = col2Raw.range(of: col2) {
                            var replaced = col2Raw
                            replaced.replaceSubrange(r, with: mask)
                            let m = NSMutableString(string: line)
                            m.replaceCharacters(in: col2Range, with: replaced)
                            lines[i] = m as String
                        }
                        continue
                    } else if cls == .uncertain {
                        sawUncertain = true
                    }
                }
            }

            // Standalone label line ("Password" or "Master Password" followed by value on next line).
            if let sm = standaloneLabelLineRegex.firstMatch(in: line, range: lineRange), sm.numberOfRanges >= 2 {
                waitingForNextLineLabel = nsLine.substring(with: sm.range(at: 1)).lowercased()
                continue
            }

            // "Password policy: ...", "Password reset: ..." and "Secret Santa: ..." talk about a topic.
            if topicRegex.firstMatch(in: line, range: lineRange) != nil {
                if line.lowercased().contains("token=") || line.lowercased().contains("key=") { sawUncertain = true }
                continue
            }

            // Separated label pairs anywhere on line (handles multiple pairs like "Username: bob  Password: VALUE",
            // JSON `"password": "VALUE"`, YAML `db_password: VALUE`, env `DB_PASSWORD=VALUE`, markdown `**Password:** VALUE`).
            let sepMatches = separatedLabelRegex.matches(in: line, range: lineRange)
            if !sepMatches.isEmpty {
                let mutable = NSMutableString(string: line)
                for m in sepMatches.reversed() where m.numberOfRanges >= 3 {
                    let prefix = mutable.substring(with: m.range(at: 1))
                    let restRange = m.range(at: 2)
                    let rest = mutable.substring(with: restRange)
                    let lowerLabel = extractLabelKeyword(from: prefix)
                    guard !lowerLabel.isEmpty else { continue }
                    // Avoid false positives on generic English words after "pin" when it's a postal code.
                    let candidate = extractCandidateValue(from: rest, isQuotedStart: prefix.hasSuffix("\"") || prefix.hasSuffix("'"))
                    guard let (candRangeInRest, candVal) = candidate else { continue }
                    let cls = classifyValue(candVal, label: lowerLabel, context: line)
                    if cls == .secret {
                        foundSecret = true
                        let absRange = NSRange(location: restRange.location + candRangeInRest.location, length: candRangeInRest.length)
                        mutable.replaceCharacters(in: absRange, with: mask)
                    } else if cls == .uncertain {
                        sawUncertain = true
                    }
                }
                lines[i] = mutable as String
                continue
            }

            // Prose connector: "The wifi password is VALUE"
            let proseMatches = proseLabelRegex.matches(in: line, range: lineRange)
            if !proseMatches.isEmpty {
                let mutable = NSMutableString(string: line)
                for m in proseMatches.reversed() where m.numberOfRanges >= 3 {
                    let label = extractLabelKeyword(from: mutable.substring(with: m.range(at: 1)))
                    let valRange = m.range(at: 2)
                    let val = mutable.substring(with: valRange)
                    let cls = classifyValue(val, label: label, context: line)
                    if cls == .secret {
                        foundSecret = true
                        mutable.replaceCharacters(in: valRange, with: mask)
                    } else if cls == .uncertain {
                        sawUncertain = true
                    }
                }
                lines[i] = mutable as String
                continue
            }

            // Bare label + value without colon: "Password VALUE"
            if let bm = bareLabelRegex.firstMatch(in: line, range: lineRange), bm.numberOfRanges >= 2 {
                let valRange = bm.range(at: 1)
                let val = nsLine.substring(with: valRange)
                let label = extractLabelKeyword(from: String(nsLine.substring(to: valRange.location)))
                // Without a separator a plain word proves nothing ("Password required", "Pin board").
                let cls = val.allSatisfy(\.isLetter) ? .ordinary : classifyValue(val, label: label, context: line)
                if cls == .secret {
                    foundSecret = true
                    let m = NSMutableString(string: line)
                    m.replaceCharacters(in: valRange, with: mask)
                    lines[i] = m as String
                } else if cls == .uncertain {
                    sawUncertain = true
                }
            }
        }

        current = lines.joined(separator: "\n")
        let finalClass: Classification = foundSecret ? .secret : (sawUncertain ? .uncertain : .ordinary)
        return Result(text: current, foundSecret: foundSecret, classification: finalClass)
    }

    // MARK: - Helpers

    private static func labelLooksSecret(_ lower: String) -> Bool {
        let keywords = ["password", "passphrase", "passcode", "passwd", "secret", "api key", "apikey", "api_key", "api token", "access token", "auth token", "client secret", "token"]
        return keywords.contains { lower.contains($0) }
    }

    private static func extractLabelKeyword(from prefix: String) -> String {
        let lower = prefix.lowercased()
        for kw in ["passphrase", "passcode", "passwd", "password", "client_secret", "client-secret", "clientsecret", "client secret", "api_key", "api-key", "apikey", "api key", "access_token", "access-token", "access token", "auth_token", "auth-token", "auth token", "secret key", "secret_key", "passwort", "contraseña", "contrasena", "mot de passe", "secret", "token", "cvv", "cvc", "pwd", "pin", "pass", "pw"] {
            if lower.contains(kw) { return kw }
        }
        return ""
    }

    /// Extracts the value range inside `rest`, respecting JSON quotes/braces/commas and stopping
    /// cleanly before a trailing second key-value pair on the same line.
    private static func extractCandidateValue(from rest: String, isQuotedStart: Bool) -> (NSRange, String)? {
        let ns = rest as NSString
        guard ns.length > 0 else { return nil }

        // If the label prefix ended with a quote (e.g. `"password": "`), take up to the closing quote.
        if isQuotedStart {
            if let endQuote = rest.firstIndex(where: { $0 == "\"" || $0 == "'" }) {
                let val = String(rest[..<endQuote])
                let len = (val as NSString).length
                return len > 0 ? (NSRange(location: 0, length: len), val) : nil
            }
        }

        // "VALUE, user: bob" and "VALUE;user=bob": the first token is the value.
        if let first = rest.split(whereSeparator: \.isWhitespace).first, rest.hasPrefix(first),
           let cut = first.firstIndex(where: { $0 == ";" }) ?? (first.hasSuffix(",") ? first.index(before: first.endIndex) : nil),
           cut > first.startIndex, !rest.hasPrefix("\""), !rest.hasPrefix("'") {
            let val = String(first[..<cut])
            return (NSRange(location: 0, length: (val as NSString).length), val)
        }

        // Stop before another key-value pair separated by 2+ spaces, or trailing comment/JSON close.
        var trimmed = rest
        if let doubleSpace = trimmed.range(of: "  ") {
            trimmed = String(trimmed[..<doubleSpace.lowerBound])
        }
        // Trim trailing whitespace and JSON delimiters.
        while let last = trimmed.last, last == " " || last == "\t" || last == "\r" || last == "," || last == "}" || last == "]" || last == ";" {
            trimmed.removeLast()
        }
        // Unwrap matching quotes if present.
        var leadingOffset = 0
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2)
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'") && trimmed.count >= 2) {
            leadingOffset = 1
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        let len = (trimmed as NSString).length
        guard len > 0 else { return nil }
        return (NSRange(location: leadingOffset, length: len), trimmed)
    }

    private static func isPlaceholderOrTemplate(_ value: String) -> Bool {
        let lower = value.lowercased().trimmingCharacters(in: .whitespaces)
        if placeholderTokens.contains(lower) { return true }
        if value.hasPrefix("<") && value.hasSuffix(">") { return true }
        if value.hasPrefix("${") || value.hasPrefix("$") || value.hasPrefix("{{") { return true }
        if value.allSatisfy({ $0 == "*" || $0 == "•" || $0 == "." || $0 == "x" || $0 == "X" }) { return true }
        if value.contains("(") && value.hasSuffix(")") { return true }
        if value.hasPrefix("env.") || value.hasPrefix("process.env") || value.hasPrefix("os.getenv") { return true }
        return false
    }

    /// Step 2: Value shape classifier.
    /// Returns `.secret` when clearly a credential, `.ordinary` when plainly prose/postal/placeholder,
    /// and `.uncertain` when a label exists but the value is ambiguous.
    private static func classifyValue(_ raw: String, label: String, context: String = "") -> Classification {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != mask else { return .ordinary }
        if isPlaceholderOrTemplate(trimmed) { return .ordinary }
        let bare = trimmed.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if placeholderTokens.contains(bare) || proseStopWords.contains(bare) { return .ordinary }
        let lowerValue = trimmed.lowercased()
        if lowerValue.hasPrefix("http://") || lowerValue.hasPrefix("https://") {
            return lowerValue.contains("token=") || lowerValue.contains("key=") ? .uncertain : .ordinary
        }
        let isAllDigits = trimmed.allSatisfy(\.isNumber)
        if !isAllDigits, plainValueRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) != nil {
            return .ordinary
        }
        if label == "cvv" || label == "cvc" {
            return isAllDigits && (3...4).contains(trimmed.count) ? .secret : .ordinary
        }
        // Short everyday words ("pass", "token") need a value that clearly looks made up.
        if ["pass", "pw", "pwd", "token"].contains(label) {
            let mixed = trimmed.contains(where: \.isLetter) && trimmed.contains(where: \.isNumber)
            if !trimmed.contains(where: \.isWhitespace) && mixed && trimmed.count >= 8 { return .secret }
            return label.hasPrefix("pw") ? .uncertain : .ordinary
        }

        // Postal/PIN codes: Indian 6-digit postal PINs (e.g. `560001`, `400 001`) are ordinary,
        // unless qualified as a device/door/home/card PIN.
        if label == "pin" {
            let digitsOnly = trimmed.filter { !$0.isWhitespace && $0 != "-" }
            if digitsOnly.count == 6 && digitsOnly.allSatisfy(\.isNumber) {
                // A postal code and a six-digit PIN look the same. Never blank it out on a guess.
                let postalLike = digitsOnly.hasSuffix("001") || digitsOnly.hasSuffix("000") || digitsOnly.hasSuffix("002") || digitsOnly.hasSuffix("003")
                return postalLike || looksLikeAddress(context) ? .ordinary : .uncertain
            }
            if digitsOnly.count == 4 && digitsOnly.allSatisfy(\.isNumber) {
                return .secret
            }
            return .ordinary
        }

        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)

        // Multi-word values: distinguish passphrases from ordinary English sentences/labels.
        if words.count >= 2 {
            let lowerWords = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
            let stopWordCount = lowerWords.filter { proseStopWords.contains($0) }.count

            // Clearly ordinary phrases like "Required field", "see the wiki", "Santa list".
            if stopWordCount * 2 >= words.count { return .ordinary }
            // 4+ plain alphabetic words => Diceware passphrase.
            if words.count >= 4 && words.count <= 12 && stopWordCount == 0
                && words.allSatisfy({ w in w.count >= 3 && w.count <= 12 && w.allSatisfy(\.isLetter) }) {
                return .secret
            }
            // Anything else after a password label may hold one. Keep the words, hide the file.
            return .uncertain
        }

        // Single-token value.
        guard trimmed.count >= 4 else { return .ordinary }
        let hasUpper = trimmed.contains { $0.isUppercase }
        let hasLower = trimmed.contains { $0.isLowercase }
        let hasDigit = trimmed.contains { $0.isNumber }
        let hasSymbol = trimmed.contains { !$0.isLetter && !$0.isNumber }

        let classCount = (hasUpper ? 1 : 0) + (hasLower ? 1 : 0) + (hasDigit ? 1 : 0) + (hasSymbol ? 1 : 0)
        // High-confidence secret shapes:
        // - 2+ character classes and length >= 6 (mixed letters/digits/symbols)
        if classCount >= 2 && trimmed.count >= 6 { return .secret }
        // - All-digit passcode of 6+ digits (when label is not "pin", which was handled above)
        if hasDigit && !hasUpper && !hasLower && !hasSymbol && trimmed.count >= 6 { return .secret }
        // - Long single lowercase/alpha token (>= 14 chars, e.g., token/key)
        if trimmed.count >= 14 { return .secret }
        // - A plain word ("sunshine") can be a real password: keep the text, hide the file.
        return .uncertain
    }

    private static func looksLikeAddress(_ line: String) -> Bool {
        let lower = line.lowercased()
        if ["pin code", "pincode", "postal", "address"].contains(where: lower.contains) { return true }
        let words = Set(lower.split { !$0.isLetter }.map(String.init))
        let places: Set<String> = ["road", "rd", "street", "st", "nagar", "lane", "layout", "sector", "phase", "floor", "flat", "apartment", "district", "state", "city", "india", "colony", "marg", "bengaluru", "bangalore", "mumbai", "delhi", "pune", "chennai", "hyderabad", "kolkata", "ahmedabad"]
        return !words.isDisjoint(with: places)
    }

    /// Splits one table row, keeping delimiters inside double quotes.
    private static func cells(of line: String, delimiter: Character) -> [String] {
        var result = [""]
        var quoted = false
        for ch in line {
            if ch == "\"" && delimiter != "|" { quoted.toggle() }
            if ch == delimiter && !quoted { result.append("") } else { result[result.count - 1].append(ch) }
        }
        return result
    }

    private static func secretColumns(in header: String, delimiter: Character) -> Set<Int> {
        var found: Set<Int> = []
        for (i, cell) in cells(of: header, delimiter: delimiter).enumerated() {
            let name = cell.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'*_"))).lowercased()
            if csvSecretHeaders.contains(name) || (labelLooksSecret(name) && !name.contains("secretary")) { found.insert(i) }
        }
        return found
    }

    private static func maskColumns(_ columns: Set<Int>, in line: inout String, delimiter: Character, found: inout Bool, uncertain: inout Bool) {
        var row = cells(of: line, delimiter: delimiter)
        var changed = false
        for i in columns where i < row.count {
            let value = row[i].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            switch classifyValue(value, label: "password") {
            case .secret:
                if let r = row[i].range(of: value) { row[i].replaceSubrange(r, with: mask) }
                found = true
                changed = true
            case .uncertain: uncertain = true
            case .ordinary: break
            }
        }
        if changed { line = row.joined(separator: String(delimiter)) }
    }
}
