import Foundation

/// Deterministic safety verdicts, hard-link space checks, symlink-safe protected folders,
/// and new-file suggestion cooldowns for Cleanup, Inbox triage, and Rules.
public enum CleanupVerdict: String, Equatable, Sendable {
    case safeToRemove = "Safe to remove"
    case lookFirst = "Look first"
    case keep = "Keep"
}

public struct CleanupExplanation: Equatable, Sendable {
    public let verdict: CleanupVerdict
    public let reason: String
    public let sourceDomain: String?

    public init(verdict: CleanupVerdict, reason: String, sourceDomain: String? = nil) {
        self.verdict = verdict
        self.reason = reason
        self.sourceDomain = sourceDomain
    }
}

public enum CleanupSafety {
    private static let sensitiveTerms = [
        "passport", "aadhaar", "aadhar", "adhar", "license", "licence",
        "1password", "recovery", "password", "passkey", "emergency kit",
        "bank", "statement", "cheque", "gstr", "gst", "itr", "tax", "form16",
        "invoice", "receipt", "contract", "lease", "agreement", "visa"
    ]

    private static let sensitiveCategories: Set<String> = [
        "id_proof", "credentials", "bank_doc", "tax_return", "contract"
    ]

    /// Deterministic rule-based verdict (never AI). Sensitive personal documents (by name OR saved category)
    /// and the only copy of a personal file are NEVER marked `safeToRemove`.
    public static func explain(
        fileName: String,
        kind: String, // "duplicate", "installer", "screenshot", "near_duplicate"
        hasOtherExactCopy: Bool,
        isAppInstalled: Bool = false,
        sourceURL: String? = nil,
        isProtected: Bool = false,
        category: String? = nil
    ) -> CleanupExplanation {
        let domain = sourceURL.flatMap { URL(string: $0)?.host }
        if isProtected {
            return CleanupExplanation(verdict: .keep, reason: "Inside a protected folder.", sourceDomain: domain)
        }
        if let cat = category?.lowercased(), sensitiveCategories.contains(cat) {
            return CleanupExplanation(verdict: .keep, reason: "Looks like an important personal document.", sourceDomain: domain)
        }
        let lower = fileName.lowercased()
        if sensitiveTerms.contains(where: { lower.contains($0) }) {
            return CleanupExplanation(verdict: .keep, reason: "Looks like an important personal document.", sourceDomain: domain)
        }
        switch kind {
        case "installer":
            if isAppInstalled {
                let tail = domain.map { "You can download this installer again from \($0)." } ?? "This app is already installed in Applications."
                return CleanupExplanation(verdict: .safeToRemove, reason: tail, sourceDomain: domain)
            }
            return CleanupExplanation(verdict: .lookFirst, reason: "Check whether you still need this installer.", sourceDomain: domain)
        case "duplicate":
            if hasOtherExactCopy {
                return CleanupExplanation(verdict: .safeToRemove, reason: "Another identical copy will be kept.", sourceDomain: domain)
            }
            return CleanupExplanation(verdict: .keep, reason: "This is the only remaining copy.", sourceDomain: domain)
        case "screenshot":
            return CleanupExplanation(verdict: .lookFirst, reason: "Older screenshot. Check it before moving to Trash.", sourceDomain: domain)
        default:
            return CleanupExplanation(verdict: .lookFirst, reason: "Similar to another file, not identical.", sourceDomain: domain)
        }
    }

    /// Returns true if two paths point to the exact same underlying inode (hard link),
    /// meaning deleting one frees zero disk space until the other is also deleted.
    public static func areHardLinked(_ pathA: String, _ pathB: String) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: pathA),
              let b = try? FileManager.default.attributesOfItem(atPath: pathB),
              let devA = a[.systemNumber] as? NSNumber,
              let devB = b[.systemNumber] as? NSNumber,
              let inoA = a[.systemFileNumber] as? NSNumber,
              let inoB = b[.systemFileNumber] as? NSNumber else {
            return false
        }
        return devA == devB && inoA == inoB
    }

    /// Calculates real reclaimable bytes, excluding hard-linked copies that share storage.
    public static func reclaimableBytes(keptPath: String, candidatePaths: [(path: String, size: Int64)]) -> Int64 {
        var seenInodes = Set<String>()
        if let key = inodeKey(for: keptPath) { seenInodes.insert(key) }
        var total: Int64 = 0
        for item in candidatePaths {
            if let key = inodeKey(for: item.path) {
                if seenInodes.contains(key) { continue }
                seenInodes.insert(key)
            }
            total += max(0, item.size)
        }
        return total
    }

    private static func inodeKey(for path: String) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let dev = attrs[.systemNumber] as? NSNumber,
              let ino = attrs[.systemFileNumber] as? NSNumber else { return nil }
        return "\(dev.int64Value):\(ino.int64Value)"
    }

    /// Symlink-safe nested protected-folder check. `/Docs2/a.pdf` does NOT match `/Docs`.
    /// Resolves symlinks on the nearest existing ancestor so non-existent leaf files still match.
    public static func isProtected(path: String, protectedFolders: [String]) -> Bool {
        let resolvedTarget = resolvePath(path).pathComponents
        for folder in protectedFolders {
            let resolvedFolder = resolvePath(folder).pathComponents
            guard !resolvedFolder.isEmpty, resolvedTarget.count >= resolvedFolder.count else { continue }
            if Array(resolvedTarget.prefix(resolvedFolder.count)) == resolvedFolder {
                return true
            }
        }
        return false
    }

    private static func resolvePath(_ path: String) -> URL {
        let fm = FileManager.default
        var current = URL(fileURLWithPath: path).standardizedFileURL
        var tail: [String] = []
        while !fm.fileExists(atPath: current.path) && current.path != "/" {
            tail.insert(current.lastPathComponent, at: 0)
            current = current.deletingLastPathComponent()
        }
        var resolved = current.resolvingSymlinksInPath().standardizedFileURL
        for comp in tail {
            resolved.appendPathComponent(comp)
        }
        return resolved.standardizedFileURL
    }

    /// Returns true if a file is too new to receive automatic suggestions under `cooldownDays`.
    public static func isWithinCooldown(addedAt: TimeInterval, cooldownDays: Int, now: Date = Date()) -> Bool {
        guard cooldownDays > 0 else { return false }
        let cutoff = now.timeIntervalSince1970 - TimeInterval(cooldownDays) * 86_400
        return addedAt > cutoff
    }
}

/// Persists protected folders, suggestion cooldown, and undone suggested moves in `BrainDatabase.settings`.
public enum SafetySettingsStore {
    public static let protectedFoldersKey = "protectedFoldersJSON"
    public static let cooldownDaysKey = "suggestionCooldownDays"
    public static let undoneMovesKey = "undoneSuggestedMovesJSON"
    public static let suggestedBatchesKey = "suggestedMoveBatchesJSON"

    public struct SuggestedMoveRecord: Codable, Sendable {
        public let fileID: String
        public let destinationFolder: String
        public init(fileID: String, destinationFolder: String) {
            self.fileID = fileID
            self.destinationFolder = destinationFolder
        }
    }

    public static func recordSuggestedMoveBatch(batchID: UUID, items: [SuggestedMoveRecord], database: BrainDatabase) {
        guard !items.isEmpty else { return }
        var map = loadSuggestedMoveBatches(database: database)
        map[batchID.uuidString] = items
        if let data = try? JSONEncoder().encode(map) {
            try? database.setSetting(String(decoding: data, as: UTF8.self), forKey: suggestedBatchesKey)
        }
    }

    public static func handleUndoneBatch(batchID: UUID, database: BrainDatabase) {
        var map = loadSuggestedMoveBatches(database: database)
        guard let items = map.removeValue(forKey: batchID.uuidString) else { return }
        for item in items {
            recordUndoneSuggestedMove(fileID: item.fileID, destinationFolder: item.destinationFolder, database: database)
        }
        if let data = try? JSONEncoder().encode(map) {
            try? database.setSetting(String(decoding: data, as: UTF8.self), forKey: suggestedBatchesKey)
        }
    }

    private static func loadSuggestedMoveBatches(database: BrainDatabase) -> [String: [SuggestedMoveRecord]] {
        guard let raw = try? database.setting(forKey: suggestedBatchesKey),
              let data = raw.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: [SuggestedMoveRecord]].self, from: data) else { return [:] }
        return map
    }

    public static func protectedFolders(database: BrainDatabase) -> [String] {
        guard let raw = try? database.setting(forKey: protectedFoldersKey),
              let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    public static func setProtectedFolders(_ folders: [String], database: BrainDatabase) {
        if let data = try? JSONEncoder().encode(Array(Set(folders)).sorted()) {
            try? database.setSetting(String(decoding: data, as: UTF8.self), forKey: protectedFoldersKey)
        }
    }

    public static func cooldownDays(database: BrainDatabase) -> Int {
        guard let raw = try? database.setting(forKey: cooldownDaysKey), let v = Int(raw) else { return 3 }
        return [0, 1, 3, 7].contains(v) ? v : 3
    }

    public static func setCooldownDays(_ days: Int, database: BrainDatabase) {
        try? database.setSetting(String(days), forKey: cooldownDaysKey)
    }

    public static func recordUndoneSuggestedMove(fileID: String, destinationFolder: String, database: BrainDatabase) {
        var set = undoneSuggestedMoves(database: database)
        set.insert("\(fileID)|\(destinationFolder)")
        if let data = try? JSONEncoder().encode(Array(set).sorted()) {
            try? database.setSetting(String(decoding: data, as: UTF8.self), forKey: undoneMovesKey)
        }
    }

    public static func undoneSuggestedMoves(database: BrainDatabase) -> Set<String> {
        guard let raw = try? database.setting(forKey: undoneMovesKey),
              let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(list)
    }

    public static func resetSuggestions(database: BrainDatabase) {
        try? database.setSetting("[]", forKey: undoneMovesKey)
        try? database.setSetting("[]", forKey: "skippedTriageIDsJSON")
    }
}
