import Foundation
import GRDB

/// Cleanup findings computed from real index data (SPEC Milestone 3): exact duplicates
/// by hash, installers whose app is already in /Applications, screenshots older than
/// 90 days. Read-only analysis — execution goes through ActionLedger like everything
/// else, and trashed screenshots keep their text searchable because chunks survive
/// until the file row is removed, which only happens on a confirmed missing scan.
public struct CleanupAnalyzer: Sendable {
    public struct DuplicateGroup: Sendable, Equatable, Identifiable {
        public var id: String { sha256 }
        public var sha256: String
        public var files: [CleanupFile]
        /// One copy is kept; the rest are reclaimable.
        public var reclaimableBytes: Int64

        public init(sha256: String, files: [CleanupFile], reclaimableBytes: Int64) {
            self.sha256 = sha256
            self.files = files
            self.reclaimableBytes = reclaimableBytes
        }

        /// Returns the kept file for this group given an optional user override path.
        public func keeper(overridePath: String?) -> CleanupFile? {
            if let overridePath, let match = files.first(where: { $0.path == overridePath }) {
                return match
            }
            return files.first
        }

        /// Short, truthful reason why a copy is kept by default or by user choice.
        public func keeperReason(overridePath: String?) -> String {
            guard let chosen = keeper(overridePath: overridePath) else { return "Keep this copy" }
            if overridePath == chosen.path && chosen.path != files.first?.path {
                return "Selected by you"
            }
            let other = files.first(where: { $0.path != chosen.path })
            guard let other else { return "Keep this copy" }
            if chosen.path.count < other.path.count {
                return "Shorter path"
            }
            if chosen.modifiedAt < other.modifiedAt {
                return "Older copy"
            }
            return "First matching copy"
        }

        /// Returns every non-kept copy eligible for Trash.
        public func removableFiles(overridePath: String?) -> [CleanupFile] {
            let kept = keeper(overridePath: overridePath)?.path
            return files.filter { $0.path != kept }
        }
    }

    public struct CleanupFile: Sendable, Equatable, Identifiable {
        public var id: String
        public var path: String
        public var fileName: String
        public var byteSize: Int64
        public var modifiedAt: TimeInterval
        public var createdAt: TimeInterval
        public var addedAt: TimeInterval?
        public var sourceURL: String?
        public var category: String?

        /// Uses macOS date added when available, falling back to creation time.
        public var effectiveAddedAt: TimeInterval { addedAt ?? createdAt }

        public init(
            id: String,
            path: String,
            fileName: String,
            byteSize: Int64,
            modifiedAt: TimeInterval,
            createdAt: TimeInterval = 0,
            addedAt: TimeInterval? = nil,
            sourceURL: String? = nil,
            category: String? = nil
        ) {
            self.id = id
            self.path = path
            self.fileName = fileName
            self.byteSize = byteSize
            self.modifiedAt = modifiedAt
            self.createdAt = createdAt
            self.addedAt = addedAt
            self.sourceURL = sourceURL
            self.category = category
        }
    }

    public struct NearDuplicatePair: Sendable, Equatable, Identifiable {
        public var id: String { "\(first.id)-\(second.id)" }
        public var first: CleanupFile
        public var second: CleanupFile
        public var similarity: Double
    }

    public struct Findings: Sendable, Equatable {
        public var duplicateGroups: [DuplicateGroup]
        public var redundantInstallers: [CleanupFile]
        public var oldScreenshots: [CleanupFile]
        /// Near-duplicate suggestions based on token Jaccard similarity. Always suggestions only.
        public var nearDuplicates: [NearDuplicatePair]

        public init(
            duplicateGroups: [DuplicateGroup],
            redundantInstallers: [CleanupFile],
            oldScreenshots: [CleanupFile],
            nearDuplicates: [NearDuplicatePair] = []
        ) {
            self.duplicateGroups = duplicateGroups
            self.redundantInstallers = redundantInstallers
            self.oldScreenshots = oldScreenshots
            self.nearDuplicates = nearDuplicates
        }

        public var totalReclaimableBytes: Int64 {
            let dupBytes = duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes }
            let instBytes = redundantInstallers
                .filter { CleanupSafety.explain(fileName: $0.fileName, kind: "installer", hasOtherExactCopy: false, isAppInstalled: true, sourceURL: $0.sourceURL, category: $0.category).verdict != .keep }
                .reduce(0) { $0 + $1.byteSize }
            let shotBytes = oldScreenshots
                .filter { CleanupSafety.explain(fileName: $0.fileName, kind: "screenshot", hasOtherExactCopy: false, sourceURL: $0.sourceURL, category: $0.category).verdict != .keep }
                .reduce(0) { $0 + $1.byteSize }
            return dupBytes + instBytes + shotBytes
        }

        public var isEmpty: Bool {
            duplicateGroups.isEmpty && redundantInstallers.isEmpty && oldScreenshots.isEmpty && nearDuplicates.isEmpty
        }

        /// Leaves out files that are no longer there. The index hears about a moved or
        /// trashed file a moment later, and until then a group could offer the last copy.
        public func onDiskOnly(
            exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
        ) -> Findings {
            Findings(
                duplicateGroups: duplicateGroups.compactMap { group in
                    let files = group.files.filter { exists($0.path) }
                    guard files.count > 1 else { return nil }
                    if files.count == group.files.count { return group }
                    return DuplicateGroup(
                        sha256: group.sha256,
                        files: files,
                        reclaimableBytes: CleanupSafety.reclaimableBytes(
                            keptPath: files[0].path,
                            candidatePaths: files.dropFirst().map { ($0.path, $0.byteSize) }
                        )
                    )
                },
                redundantInstallers: redundantInstallers.filter { exists($0.path) },
                oldScreenshots: oldScreenshots.filter { exists($0.path) },
                nearDuplicates: nearDuplicates.filter { exists($0.first.path) && exists($0.second.path) }
            )
        }
    }

    private let database: BrainDatabase
    /// /Applications contents are environment, not index data — injected for tests.
    private let installedAppNames: @Sendable () -> Set<String>
    private let now: @Sendable () -> Date

    public init(
        database: BrainDatabase,
        installedAppNames: @escaping @Sendable () -> Set<String> = {
            (try? FileManager.default.contentsOfDirectory(atPath: "/Applications"))?
                .filter { $0.hasSuffix(".app") }
                .map { $0.dropLast(4).lowercased() }
                .reduce(into: Set<String>()) { $0.insert($1) } ?? []
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.database = database
        self.installedAppNames = installedAppNames
        self.now = now
    }

    public func analyze() throws -> Findings {
        let protectedFolders = SafetySettingsStore.protectedFolders(database: database)
        let cooldownDays = SafetySettingsStore.cooldownDays(database: database)
        return try analyze(protectedFolders: protectedFolders, cooldownDays: cooldownDays, now: now())
    }

    public func analyze(protectedFolders: [String], cooldownDays: Int, now currentNow: Date = Date()) throws -> Findings {
        let isExcluded: (CleanupFile) -> Bool = { file in
            if !protectedFolders.isEmpty && CleanupSafety.isProtected(path: file.path, protectedFolders: protectedFolders) {
                return true
            }
            if cooldownDays > 0 && file.effectiveAddedAt > 0 && CleanupSafety.isWithinCooldown(addedAt: file.effectiveAddedAt, cooldownDays: cooldownDays, now: currentNow) {
                return true
            }
            return false
        }

        let rawDuplicates = try duplicateGroups()
        let filteredDuplicates: [DuplicateGroup] = rawDuplicates.compactMap { group in
            let protectedCopies = group.files.filter { !protectedFolders.isEmpty && CleanupSafety.isProtected(path: $0.path, protectedFolders: protectedFolders) }
            let removable = group.files.filter { !isExcluded($0) }
            let nonKeepCandidates: ([CleanupFile]) -> [(path: String, size: Int64)] = { files in
                files.filter {
                    CleanupSafety.explain(fileName: $0.fileName, kind: "duplicate", hasOtherExactCopy: true, sourceURL: $0.sourceURL, category: $0.category).verdict != .keep
                }.map { ($0.path, $0.byteSize) }
            }
            // Keep at least one copy (prefer a protected copy if present, and never mark protected copies removable).
            if let protectedKeeper = protectedCopies.first {
                guard !removable.isEmpty else { return nil }
                let ordered = [protectedKeeper] + removable
                let reclaim = CleanupSafety.reclaimableBytes(keptPath: protectedKeeper.path, candidatePaths: nonKeepCandidates(removable))
                return DuplicateGroup(sha256: group.sha256, files: ordered, reclaimableBytes: reclaim)
            }
            guard removable.count > 1 else { return nil }
            let reclaim = CleanupSafety.reclaimableBytes(keptPath: removable[0].path, candidatePaths: nonKeepCandidates(Array(removable.dropFirst())))
            return DuplicateGroup(sha256: group.sha256, files: removable, reclaimableBytes: reclaim)
        }
        let exactIDs = Set(filteredDuplicates.flatMap { $0.files.map(\.id) })
        let installers = try redundantInstallers().filter { !isExcluded($0) }
        let screenshots = try oldScreenshots(now: currentNow).filter { !isExcluded($0) }
        let near = try nearDuplicatePairs(excludingIDs: exactIDs).filter { !isExcluded($0.first) && !isExcluded($0.second) }

        return Findings(
            duplicateGroups: filteredDuplicates,
            redundantInstallers: installers,
            oldScreenshots: screenshots,
            nearDuplicates: near
        )
    }

    /// Lightweight token-set Jaccard near-duplicate detector over indexed document chunks.
    /// Bounded to the 120 most recent text-bearing files so analysis stays fast.
    private func nearDuplicatePairs(excludingIDs: Set<String>, threshold: Double = 0.78) throws -> [NearDuplicatePair] {
        struct Candidate {
            var file: CleanupFile
            var tokens: Set<String>
        }
        let candidates: [Candidate] = try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT f.id, f.current_path, f.file_name, f.byte_size, f.modified_at,
                       (SELECT text_content FROM chunks c WHERE c.file_id = f.id LIMIT 1) AS sample
                FROM files f
                WHERE f.is_deleted = 0
                ORDER BY f.modified_at DESC
                LIMIT 120
                """)
            return rows.compactMap { row in
                let id: String = row["id"]
                guard !excludingIDs.contains(id), let sample: String = row["sample"] else { return nil }
                let words = Set(
                    sample.lowercased()
                        .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                        .map(String.init)
                        .filter { $0.count > 2 }
                )
                guard words.count >= 12 else { return nil }
                return Candidate(
                    file: CleanupFile(
                        id: id,
                        path: row["current_path"],
                        fileName: row["file_name"],
                        byteSize: row["byte_size"],
                        modifiedAt: row["modified_at"]
                    ),
                    tokens: words
                )
            }
        }
        var pairs: [NearDuplicatePair] = []
        guard candidates.count >= 2 else { return [] }
        for i in 0..<(candidates.count - 1) {
            for j in (i + 1)..<candidates.count {
                let a = candidates[i]
                let b = candidates[j]
                let unionCount = a.tokens.union(b.tokens).count
                guard unionCount > 0 else { continue }
                let interCount = a.tokens.intersection(b.tokens).count
                let score = Double(interCount) / Double(unionCount)
                if score >= threshold {
                    pairs.append(NearDuplicatePair(first: a.file, second: b.file, similarity: score))
                    if pairs.count >= 25 { return pairs }
                }
            }
        }
        return pairs.sorted { $0.similarity > $1.similarity }
    }

    /// Exact duplicates: same SHA-256, two or more live copies. The keeper heuristic is
    /// deterministic — shallowest path, then oldest modification — so results don't
    /// jitter between runs.
    private func duplicateGroups() throws -> [DuplicateGroup] {
        try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, current_path, file_name, byte_size, modified_at, created_at, added_at, source_url, sha256,
                       (SELECT category FROM file_entities fe WHERE fe.file_id = files.id AND fe.entity_type = 'doc_type' LIMIT 1) AS doc_cat
                FROM files
                WHERE is_deleted = 0 AND sha256 IS NOT NULL AND sha256 != ''
                AND sha256 IN (
                    SELECT sha256 FROM files
                    WHERE is_deleted = 0 AND sha256 IS NOT NULL AND sha256 != ''
                    GROUP BY sha256 HAVING COUNT(*) > 1
                )
                ORDER BY sha256, length(current_path), modified_at
                """)
            var groups: [String: [CleanupFile]] = [:]
            var order: [String] = []
            for row in rows {
                let file = CleanupFile(
                    id: row["id"],
                    path: row["current_path"],
                    fileName: row["file_name"],
                    byteSize: row["byte_size"],
                    modifiedAt: row["modified_at"],
                    createdAt: (row["created_at"] as Double?) ?? 0,
                    addedAt: row["added_at"],
                    sourceURL: row["source_url"],
                    category: row["doc_cat"]
                )
                let sha: String = row["sha256"]
                if groups[sha] == nil {
                    order.append(sha)
                }
                groups[sha, default: []].append(file)
            }
            return order.compactMap { sha in
                guard let files = groups[sha], files.count > 1 else {
                    return nil
                }
                let reclaim = CleanupSafety.reclaimableBytes(keptPath: files[0].path, candidatePaths: files.dropFirst().map { ($0.path, $0.byteSize) })
                return DuplicateGroup(
                    sha256: sha,
                    files: files,
                    reclaimableBytes: reclaim
                )
            }
        }
    }

    /// A .dmg/.pkg whose embedded app name already lives in /Applications. Name
    /// matching is conservative — the app name must be a clean prefix of the installer
    /// name — because a false positive means suggesting the user delete something useful.
    private func redundantInstallers() throws -> [CleanupFile] {
        let apps = installedAppNames()
        guard !apps.isEmpty else {
            return []
        }
        return try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, current_path, file_name, byte_size, modified_at, created_at, added_at, source_url,
                       (SELECT category FROM file_entities fe WHERE fe.file_id = files.id AND fe.entity_type = 'doc_type' LIMIT 1) AS doc_cat
                FROM files
                WHERE is_deleted = 0 AND file_extension IN ('dmg', 'pkg')
                """)
            return rows.compactMap { row in
                let fileName: String = row["file_name"]
                let stem = (fileName as NSString).deletingPathExtension.lowercased()
                let redundant = apps.contains { appName in
                    stem.hasPrefix(appName) || appName.hasPrefix(stem)
                }
                guard redundant else {
                    return nil
                }
                return CleanupFile(
                    id: row["id"],
                    path: row["current_path"],
                    fileName: fileName,
                    byteSize: row["byte_size"],
                    modifiedAt: row["modified_at"],
                    createdAt: (row["created_at"] as Double?) ?? 0,
                    addedAt: row["added_at"],
                    sourceURL: row["source_url"],
                    category: row["doc_cat"]
                )
            }
        }
    }

    /// macOS screenshot naming is stable across a decade ("Screenshot 2024-…" /
    /// "Screen Shot 2019-…"), which makes this a safe pattern match rather than a guess.
    private func oldScreenshots(now currentNow: Date? = nil) throws -> [CleanupFile] {
        let cutoff = (currentNow ?? now()).timeIntervalSince1970 - 90 * 86_400
        return try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, current_path, file_name, byte_size, modified_at, created_at, added_at, source_url,
                       (SELECT category FROM file_entities fe WHERE fe.file_id = files.id AND fe.entity_type = 'doc_type' LIMIT 1) AS doc_cat
                FROM files
                WHERE is_deleted = 0
                AND file_extension IN ('png', 'jpg', 'jpeg')
                AND modified_at < ?
                AND (file_name LIKE 'Screenshot %' OR file_name LIKE 'Screen Shot %' OR file_name LIKE 'CleanShot %')
                """, arguments: [cutoff])
            return rows.map { row in
                CleanupFile(
                    id: row["id"],
                    path: row["current_path"],
                    fileName: row["file_name"],
                    byteSize: row["byte_size"],
                    modifiedAt: row["modified_at"],
                    createdAt: (row["created_at"] as Double?) ?? 0,
                    addedAt: row["added_at"],
                    sourceURL: row["source_url"],
                    category: row["doc_cat"]
                )
            }
        }
    }
}
