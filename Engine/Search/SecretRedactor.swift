import Foundation

/// Removes secret values (private keys, well-known API/service tokens, labeled passwords,
/// and recovery code lists) from extracted text BEFORE chunking, search, dates, or embeddings.
/// Replaces only the value with `••••`, preserving surrounding labels and every newline.
/// Never logs or prints any matched secret value.
public enum SecretRedactor {
    public static let mask = "••••"
    public static let redactedAnswerMessage = "Dowse doesn't keep passwords. Open the file to see it."

    public struct Result: Equatable, Sendable {
        public let text: String
        public let foundSecret: Bool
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
        // AWS access key IDs
        #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,
        // GitHub tokens
        #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b"#,
        #"\bgithub_pat_[A-Za-z0-9_]{22,}\b"#,
        // Slack tokens
        #"\bxox[baprs]-[A-Za-z0-9-]{16,}\b"#,
        // Stripe live/test secret or restricted keys
        #"\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}\b"#,
        // OpenAI / Anthropic style secret keys
        #"\bsk-(?:proj-|ant-api\d+-)?[A-Za-z0-9_-]{20,}\b"#,
        // Google API keys
        #"\bAIza[0-9A-Za-z_-]{32,40}\b"#,
        // JWT tokens (3 dot-separated base64url segments starting with eyJ)
        #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
        // Bearer tokens (long credential value only)
        #"(?i)(?<=\bBearer\s)[A-Za-z0-9._~+/-]{20,}=*"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    // Labeled credential line (non-code files only).
    private static let labeledSecretRegex = try! NSRegularExpression(
        pattern: #"(?im)^([ \t]*(?:[A-Za-z0-9_-]+[ \t]+)?(?:password|passcode|passwd|secret|api[ _-]?key|access[ _-]?token|auth[ _-]?token|client[ _-]?secret|pin)[ \t]*[:=][ \t]*)([^\r\n]+)$"#
    )

    private static let placeholderTokens: Set<String> = [
        "password", "your_password", "your-password", "yourpassword", "changeme",
        "change_me", "change-me", "example", "placeholder", "none", "null", "nil",
        "true", "false", "redacted", "hidden", "todo", "tbd", "secret", "token",
        "your_api_key", "your-api-key", "your_token", "your-token", "xxx", "xxxx",
        "empty", "unset", "required", "optional"
    ]

    private static let recoveryHeaderRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:recovery|backup|two[- ]?factor|2fa)\s+codes?\b|\bemergency\s+kit\b"#
    )

    private static let recoveryCodeLineRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:[-*\d.)]+[ \t]+)?([A-Za-z0-9]{4,8}(?:[- ][A-Za-z0-9]{4,8}){1,3}|[A-Za-z0-9]{10,24})[ \t]*$"#
    )

    /// Redacts secret values from `text`, preserving surrounding words and every line break.
    public static func redact(text: String, fileExtension: String = "") -> Result {
        guard !text.isEmpty else { return Result(text: text, foundSecret: false) }
        var current = text
        var found = false

        // 1. Private key blocks (preserve header/footer newlines count? Replace body with mask).
        let pkRange = NSRange(current.startIndex..<current.endIndex, in: current)
        if privateKeyBlockRegex.firstMatch(in: current, range: pkRange) != nil {
            found = true
            let mutable = NSMutableString(string: current)
            let matches = privateKeyBlockRegex.matches(in: current, range: pkRange).reversed()
            for m in matches {
                let block = mutable.substring(with: m.range)
                let newlineCount = block.filter { $0 == "\n" }.count
                let replacement = newlineCount > 0
                    ? mask + String(repeating: "\n", count: newlineCount)
                    : mask
                mutable.replaceCharacters(in: m.range, with: replacement)
            }
            current = mutable as String
        }

        // 2. Well-known API/service key & token formats (all file types including code).
        for regex in wellKnownKeyRegexes {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            if regex.firstMatch(in: current, range: range) != nil {
                found = true
                current = regex.stringByReplacingMatches(in: current, range: range, withTemplate: mask)
            }
        }

        // Code files stop here: never match `password = getPassword()` or prose comments in code.
        let lowerExt = fileExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if codeExtensions.contains(lowerExt) {
            return Result(text: current, foundSecret: found)
        }

        // 3. Labeled values (non-code files only).
        let labelRange = NSRange(current.startIndex..<current.endIndex, in: current)
        let labelMatches = labeledSecretRegex.matches(in: current, range: labelRange)
        if !labelMatches.isEmpty {
            let mutable = NSMutableString(string: current)
            for m in labelMatches.reversed() {
                guard m.numberOfRanges >= 3 else { continue }
                let valRange = m.range(at: 2)
                let rawVal = mutable.substring(with: valRange).trimmingCharacters(in: .whitespaces)
                if shouldRedactLabeledValue(rawVal) {
                    found = true
                    mutable.replaceCharacters(in: valRange, with: mask)
                }
            }
            current = mutable as String
        }

        // 4. Recovery / backup code lists under a matching header line (non-code files only).
        let lines = current.components(separatedBy: "\n")
        var outLines: [String] = []
        outLines.reserveCapacity(lines.count)
        var inRecoveryList = false
        var blankRun = 0
        for line in lines {
            let ns = line as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            if recoveryHeaderRegex.firstMatch(in: line, range: fullRange) != nil {
                inRecoveryList = true
                blankRun = 0
                outLines.append(line)
                continue
            }
            if inRecoveryList {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    blankRun += 1
                    if blankRun >= 2 { inRecoveryList = false }
                    outLines.append(line)
                    continue
                }
                blankRun = 0
                if let match = recoveryCodeLineRegex.firstMatch(in: line, range: fullRange),
                   match.numberOfRanges >= 2 {
                    let codeRange = match.range(at: 1)
                    let token = ns.substring(with: codeRange)
                    // Require at least one digit so ordinary prose lines under a heading stay untouched.
                    if token.contains(where: \.isNumber) && token != mask {
                        found = true
                        let mutableLine = NSMutableString(string: line)
                        mutableLine.replaceCharacters(in: codeRange, with: mask)
                        outLines.append(mutableLine as String)
                        continue
                    }
                } else if trimmed.split(whereSeparator: \.isWhitespace).count >= 4 {
                    inRecoveryList = false
                }
            }
            outLines.append(line)
        }
        current = outLines.joined(separator: "\n")

        return Result(text: current, foundSecret: found)
    }

    private static func shouldRedactLabeledValue(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != mask else { return false }

        // Strip matching surrounding quotes for inspection.
        var unwrapped = trimmed
        if (unwrapped.hasPrefix("\"") && unwrapped.hasSuffix("\"") && unwrapped.count >= 2)
            || (unwrapped.hasPrefix("'") && unwrapped.hasSuffix("'") && unwrapped.count >= 2) {
            unwrapped = String(unwrapped.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !unwrapped.isEmpty, unwrapped != mask else { return false }

        let lower = unwrapped.lowercased()
        // Leave common placeholders, env vars, template tags, and masked strings alone.
        if placeholderTokens.contains(lower) { return false }
        if unwrapped.hasPrefix("<") && unwrapped.hasSuffix(">") { return false }
        if unwrapped.hasPrefix("${") || unwrapped.hasPrefix("$") || unwrapped.hasPrefix("{{") { return false }
        if unwrapped.allSatisfy({ $0 == "*" || $0 == "•" || $0 == "." || $0 == "x" || $0 == "X" }) { return false }
        // Leave function calls / obvious code expressions alone.
        if unwrapped.contains("(") && unwrapped.hasSuffix(")") { return false }
        if unwrapped.hasPrefix("env.") || unwrapped.hasPrefix("process.env") || unwrapped.hasPrefix("os.getenv") { return false }
        // Leave ordinary multi-word English sentences alone.
        let words = unwrapped.split(whereSeparator: \.isWhitespace)
        if words.count >= 4 { return false }
        // Single short word like "is" or "to" is prose, not a password.
        if unwrapped.count < 4 { return false }
        return true
    }
}
