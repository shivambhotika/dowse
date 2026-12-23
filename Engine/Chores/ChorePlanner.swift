import Foundation

/// Turns a `>` request into a typed ChorePlan. Two implementations exist by design:
/// the deterministic rule parser (always available, covers unambiguous phrasing) and
/// the model-backed parser (Tier 0/2, lands with the inference service). The eval
/// gate measures both against the same 30-request test set.
public protocol ChorePlanning: Sendable {
    /// Returns nil when the request can't be mapped to a known chore — the UI then
    /// says so plainly rather than guessing.
    func plan(request: String, candidateFiles: [URL]) async throws -> ChorePlan?
}

/// Deterministic parser for unambiguous requests. Deliberately conservative: anything
/// ambiguous returns nil instead of guessing, because a wrong file plan is far worse
/// than no plan. The model adapter handles the fuzzy long tail when it ships.
public struct RuleBasedChorePlanner: ChorePlanning {
    public init() {}

    public func plan(request: String, candidateFiles: [URL]) async throws -> ChorePlan? {
        let original = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = original.lowercased()
        guard !text.isEmpty, !candidateFiles.isEmpty else {
            return nil
        }

        if let plan = parseZip(original: original, lower: text, files: candidateFiles) {
            return plan
        }
        if let plan = parseMergePDFs(original: original, lower: text, files: candidateFiles) {
            return plan
        }
        if let plan = parseConvert(text, files: candidateFiles) {
            return plan
        }
        if let plan = parseCompress(text, files: candidateFiles) {
            return plan
        }
        if let plan = parseRename(original: original, lower: text, files: candidateFiles) {
            return plan
        }
        if let plan = parseMove(text, files: candidateFiles) {
            return plan
        }
        return nil
    }

    private func parseZip(original: String, lower text: String, files: [URL]) -> ChorePlan? {
        guard text.hasPrefix("zip") || text.contains("zip them") || text.contains("zip these") || text.contains("into a zip") || text.contains("archive") else {
            return nil
        }
        let output = siblingOutputURL(for: files, name: fileNameArgument(from: original) ?? "Archive", ext: "zip")
        return .zip(files: files, output: output)
    }

    private func parseMergePDFs(original: String, lower text: String, files: [URL]) -> ChorePlan? {
        guard text.contains("merge") || text.contains("combine") || text.contains("join") else {
            return nil
        }
        guard text.contains("pdf") else {
            return nil
        }
        let pdfs = files.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfs.isEmpty else {
            return nil
        }
        let output = siblingOutputURL(for: pdfs, name: fileNameArgument(from: original) ?? "Merged", ext: "pdf")
        return .mergePDFs(files: pdfs, output: output)
    }

    private func parseConvert(_ text: String, files: [URL]) -> ChorePlan? {
        // "convert to png", "make them jpegs", "turn into heic"
        guard text.contains("convert") || text.contains("make") || text.contains("turn") else {
            return nil
        }
        var format: ImageConversionFormat?
        for candidate in ImageConversionFormat.allCases {
            if text.contains(candidate.rawValue) || (candidate == .jpeg && (text.contains("jpg") || text.contains("jpeg"))) {
                format = candidate
                break
            }
        }
        guard let format else {
            return nil
        }
        let images = files.filter { ["png", "jpg", "jpeg", "heic", "tiff", "bmp", "webp", "gif"].contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else {
            return nil
        }
        let outputDir = images[0].deletingLastPathComponent().appendingPathComponent("Converted", isDirectory: true)
        return .convertImages(files: images, format: format, outputDirectory: outputDir)
    }

    private func parseCompress(_ text: String, files: [URL]) -> ChorePlan? {
        guard text.contains("compress") || text.contains("shrink") || text.contains("reduce size") || text.contains("reduce the size") || text.contains("make smaller") else {
            return nil
        }
        let images = files.filter { ["png", "jpg", "jpeg", "heic"].contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else {
            return nil
        }
        // "compress to 50%" or default 60% — a visible size win without obvious artifacts.
        var quality = 60
        if let percentMatch = text.range(of: #"(\d{1,3})\s*%"#, options: .regularExpression) {
            let digits = text[percentMatch].dropLast().trimmingCharacters(in: .whitespaces)
            if let value = Int(digits), (10...95).contains(value) {
                quality = value
            }
        }
        let outputDir = images[0].deletingLastPathComponent().appendingPathComponent("Compressed", isDirectory: true)
        return .compressImages(files: images, qualityPercent: quality, outputDirectory: outputDir)
    }

    private func parseRename(original: String, lower text: String, files: [URL]) -> ChorePlan? {
        guard text.contains("rename") || text.contains("prefix") || text.contains("suffix") else {
            return nil
        }
        // "rename X to Y" pattern: preserve the user's capitalization from `original`.
        if let range = original.range(of: #"rename\s+(.+?)\s+to\s+(.+)$"#, options: [.regularExpression, .caseInsensitive]) {
            let matched = String(original[range])
            let parts = matched.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if let toIndex = parts.lastIndex(where: { $0.caseInsensitiveCompare("to") == .orderedSame }),
               toIndex > 1, toIndex < parts.count - 1 {
                let find = parts[1..<toIndex].joined(separator: " ")
                let replace = parts[(toIndex + 1)...].joined(separator: " ")
                if !find.isEmpty {
                    return .rename(files: files, pattern: RenamePattern(kind: .findReplace(find: find, replace: replace)))
                }
            }
        }
        // "prefix with X" / "add prefix X"
        if let range = original.range(of: #"prefix\s+(?:with\s+)?[\"']?([^\"']+?)[\"']?$"#, options: [.regularExpression, .caseInsensitive]) {
            let prefix = String(original[range])
                .replacingOccurrences(of: #"^prefix\s+(?:with\s+)?"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !prefix.isEmpty {
                return .rename(files: files, pattern: RenamePattern(kind: .addPrefix(prefix)))
            }
        }
        if let range = original.range(of: #"suffix\s+(?:with\s+)?[\"']?([^\"']+?)[\"']?$"#, options: [.regularExpression, .caseInsensitive]) {
            let suffix = String(original[range])
                .replacingOccurrences(of: #"^suffix\s+(?:with\s+)?"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !suffix.isEmpty {
                return .rename(files: files, pattern: RenamePattern(kind: .addSuffix(suffix)))
            }
        }
        return nil
    }

    private func parseMove(_ text: String, files: [URL]) -> ChorePlan? {
        guard text.contains("move") || text.contains("put") || text.contains("file away") else {
            return nil
        }
        // "move to <folder>": folder must be one of the well-known names for the
        // deterministic parser; arbitrary paths are the model parser's job.
        let knownFolders: [(name: String, path: String)] = [
            ("desktop", "Desktop"), ("documents", "Documents"), ("downloads", "Downloads"),
            ("pictures", "Pictures"), ("movies", "Movies"), ("music", "Music")
        ]
        for folder in knownFolders {
            if text.contains(folder.name) {
                let home = files[0].deletingLastPathComponent().path.hasPrefix("/Users/")
                    ? URL(fileURLWithPath: files[0].path.components(separatedBy: "/").prefix(3).joined(separator: "/"))
                    : URL(fileURLWithPath: NSHomeDirectory())
                let destination = home.appendingPathComponent(folder.path, isDirectory: true)
                return .move(files: files, destination: destination)
            }
        }
        return nil
    }

    /// "as Name" / "called Name" / "named Name": explicit output naming, kept as typed.
    /// Everything after the keyword is the name, so "as Tax papers" isn't cut to "Tax".
    private func fileNameArgument(from text: String) -> String? {
        let pattern = #"\b(?:as|called|named)\s+[\"'“]?([A-Za-z0-9 _-]+?)(?:\.(?:zip|pdf))?[\"'”]?\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let name = text[range].trimmingCharacters(in: .whitespaces)
        // "as one pdf" and "as a single file" describe the output rather than name it.
        let isDescription = name.range(of: #"^(?:a|an|one|single)\b.*\b(?:pdf|zip|file|archive)$|^(?:a|one|pdf|zip)$"#,
                                       options: [.regularExpression, .caseInsensitive]) != nil
        return name.isEmpty || isDescription ? nil : name
    }

    private func siblingOutputURL(for files: [URL], name: String, ext: String) -> URL {
        files[0].deletingLastPathComponent().appendingPathComponent("\(name).\(ext)")
    }
}
