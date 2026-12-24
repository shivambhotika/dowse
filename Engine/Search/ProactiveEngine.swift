import Foundation
import GRDB

/// Proactive second-brain intelligence powered by `file_entities` and Apple Vision feature prints:
/// 1. `VisualDuplicateFinder`: clusters near-duplicate screenshots/photos/receipts (`distance < 12.0`).
/// 2. `InboxTriageAdvisor`: proposes 1-click undoable folder moves for unfiled Downloads.
/// 3. `DocumentRadar`: surfaces essential/time-sensitive docs (IDs, tax returns, contracts, travel).
public struct ProactiveEngine: Sendable {
    public struct TriageSuggestion: Sendable, Identifiable, Equatable {
        public var id: String { fileID }
        public let fileID: String
        public let fileName: String
        public let currentPath: String
        public let category: String
        public let suggestedFolder: String
        public let reason: String
    }

    public struct RadarItem: Sendable, Identifiable, Equatable {
        public var id: String { fileID }
        public let fileID: String
        public let fileName: String
        public let path: String
        public let category: String
        public let printedDate: String?
        public let isICloudOffloaded: Bool
    }

    public struct VisualDuplicateCluster: Sendable, Identifiable, Equatable {
        public var id: String { primaryPath }
        public let primaryPath: String
        public let duplicatePaths: [String]
        public let minDistance: Float
    }

    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    private static let skippedKey = "skippedTriageIDsJSON"

    /// Suggestions the person chose to skip, remembered between launches.
    public static func skippedTriageIDs(database: BrainDatabase) -> Set<String> {
        guard let json = try? database.setting(forKey: skippedKey),
              let ids = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else { return [] }
        return Set(ids)
    }

    public static func saveSkippedTriageIDs(_ ids: Set<String>, database: BrainDatabase) {
        guard let data = try? JSONEncoder().encode(ids.sorted()) else { return }
        try? database.setSetting(String(decoding: data, as: UTF8.self), forKey: skippedKey)
    }

    /// Suggests smart folder moves for recent unfiled files sitting in `~/Downloads/`.
    public func inboxTriageSuggestions(
        limit: Int = 20,
        excludingIDs: Set<String> = [],
        protectedFolders: [String]? = nil,
        cooldownDays: Int? = nil,
        undoneMoves: Set<String>? = nil,
        now: Date = Date()
    ) -> [TriageSuggestion] {
        struct RowData: Sendable {
            let id: String; let name: String; let path: String; let category: String; let createdAt: TimeInterval
        }
        let activeProtected = protectedFolders ?? SafetySettingsStore.protectedFolders(database: database)
        let activeCooldown = cooldownDays ?? SafetySettingsStore.cooldownDays(database: database)
        let activeUndone = undoneMoves ?? SafetySettingsStore.undoneSuggestedMoves(database: database)
        let cooldownCutoff: TimeInterval = activeCooldown > 0
            ? now.timeIntervalSince1970 - TimeInterval(activeCooldown) * 86_400
            : Date.distantFuture.timeIntervalSince1970
        // Skipped files and cooldown-ineligible files are excluded in SQL, before LIMIT: filtering
        // afterwards let a long skip list use up the whole page and hide newer suggestions. The list
        // goes in as one JSON argument, so its size isn't bounded by SQLite's variable limit.
        // Protected folders and undone (fileID, destinationFolder) pairs are filtered via symlink-safe
        // Swift checks before taking `limit`, so we fetch all qualifying candidates first.
        let excludedJSON = (try? JSONEncoder().encode(excludingIDs.sorted())).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        let rows: [RowData] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, e.category, COALESCE(f.added_at, f.created_at) AS effective_added_at
                FROM files f
                JOIN file_entities e ON e.file_id = f.id AND e.entity_type = 'doc_type'
                WHERE f.is_deleted = 0
                  AND lower(f.current_path) LIKE '%/downloads/%'
                  AND lower(f.current_path) NOT LIKE '%/.git/%'
                  AND lower(f.current_path) NOT LIKE '%/node_modules/%'
                  AND lower(f.current_path) NOT LIKE '%/third_party/%'
                  AND lower(f.current_path) NOT LIKE '%/vendor/%'
                  AND e.category IN ('tax_return', 'invoice_receipt', 'bank_doc', 'id_proof', 'resume', 'contract', 'travel', 'credentials')
                  AND COALESCE(f.added_at, f.created_at) <= ?
                  AND f.id NOT IN (SELECT value FROM json_each(?))
                GROUP BY f.id
                ORDER BY f.modified_at DESC
                """, arguments: [cooldownCutoff, excludedJSON]).map { row in
                RowData(
                    id: row["id"],
                    name: row["file_name"],
                    path: row["current_path"],
                    category: row["category"],
                    createdAt: row["effective_added_at"]
                )
            }
        }) ?? []

        var suggestions: [TriageSuggestion] = []
        suggestions.reserveCapacity(min(limit, rows.count))
        for r in rows {
            if !activeProtected.isEmpty && CleanupSafety.isProtected(path: r.path, protectedFolders: activeProtected) {
                continue
            }
            if activeCooldown > 0 && CleanupSafety.isWithinCooldown(addedAt: r.createdAt, cooldownDays: activeCooldown, now: now) {
                continue
            }
            let (folder, reason): (String, String) = {
                switch r.category {
                case "tax_return": return ("~/Documents/Finance/Tax", "Looks like a tax return")
                case "invoice_receipt": return ("~/Documents/Finance/Receipts", "Looks like a receipt or invoice")
                case "bank_doc": return ("~/Documents/Finance/Bank", "Looks like a bank document")
                case "id_proof": return ("~/Documents/Identity", "Looks like an ID document")
                case "credentials": return ("~/Documents/Recovery", "Looks like recovery codes or credentials")
                case "resume": return ("~/Documents/Career", "Looks like a resume")
                case "contract": return ("~/Documents/Legal/Contracts", "Looks like a contract")
                case "travel": return ("~/Documents/Travel", "Looks like a travel document")
                default: return ("~/Documents", "Looks like a document")
                }
            }()
            if activeUndone.contains("\(r.id)|\(folder)") {
                continue
            }
            suggestions.append(TriageSuggestion(
                fileID: r.id,
                fileName: r.name,
                currentPath: r.path,
                category: r.category,
                suggestedFolder: folder,
                reason: reason
            ))
            if suggestions.count >= limit { break }
        }
        return suggestions
    }

    /// Surfaces essential documents (IDs, tax returns, bank proofs, credentials, travel, contracts)
    /// along with any extracted printed month/year for quick renewal & audit checks.
    public func documentRadar(limit: Int = 30) -> [RadarItem] {
        struct RowData: Sendable {
            let id: String; let name: String; let path: String; let category: String; let month: String?; let offloaded: Int64
        }
        let rows: [RowData] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, d.category,
                       MAX(m.entity_value) AS printed_month, f.is_icloud_offloaded
                FROM files f
                JOIN file_entities d ON d.file_id = f.id AND d.entity_type = 'doc_type'
                LEFT JOIN file_entities m ON m.file_id = f.id AND m.entity_type = 'month'
                WHERE f.is_deleted = 0
                  AND d.category IN ('id_proof', 'credentials', 'bank_doc', 'tax_return', 'travel', 'contract')
                  AND lower(f.current_path) NOT LIKE '%/.git/%'
                  AND lower(f.current_path) NOT LIKE '%/node_modules/%'
                  AND lower(f.current_path) NOT LIKE '%/third_party/%'
                  AND lower(f.current_path) NOT LIKE '%/vendor/%'
                  AND lower(f.current_path) NOT LIKE '%/deriveddata/%'
                  AND lower(f.current_path) NOT LIKE '%/__pycache__/%'
                  AND lower(f.current_path) NOT LIKE '%/.venv/%'
                  AND lower(f.current_path) NOT LIKE '%/site-packages/%'
                  AND lower(f.current_path) NOT LIKE '%/build/%'
                  AND lower(f.current_path) NOT LIKE '%/dist/%'
                  AND NOT (lower(f.file_name) IN ('license', 'license.txt', 'license.md') OR lower(f.file_name) LIKE '%-license%')
                  AND lower(f.file_extension) NOT IN ('webp', 'svg', 'css', 'js', 'ts', 'py', 'swift', 'c', 'h')
                GROUP BY f.id
                ORDER BY f.modified_at DESC
                LIMIT ?
                """, arguments: [limit]).map { row in
                RowData(
                    id: row["id"],
                    name: row["file_name"],
                    path: row["current_path"],
                    category: row["category"],
                    month: row["printed_month"],
                    offloaded: (row["is_icloud_offloaded"] as Int64?) ?? 0
                )
            }
        }) ?? []

        return rows.map { r in
            RadarItem(
                fileID: r.id,
                fileName: r.name,
                path: r.path,
                category: r.category,
                printedDate: r.month,
                isICloudOffloaded: r.offloaded != 0
            )
        }
    }

    /// Clusters near-duplicate local images using Apple Silicon Vision feature prints.
    /// Bounded to `maxImages` so scans remain fast and low-RAM.
    public func findVisualDuplicates(imagePaths: [String], threshold: Float = 12.0, maxImages: Int = 40) -> [VisualDuplicateCluster] {
        let localPaths = imagePaths
            .prefix(maxImages)
            .filter { FileManager.default.fileExists(atPath: $0) && !UnifiedSearch.isICloudOffloaded(path: $0) }
        var prints: [(path: String, print: Any)] = []
        for path in localPaths {
            if let fp = VisualTagger.featurePrint(for: URL(fileURLWithPath: path)) {
                prints.append((path, fp))
            }
        }
        var consumed = Set<Int>()
        var clusters: [VisualDuplicateCluster] = []
        for i in 0..<prints.count where !consumed.contains(i) {
            var dupes: [String] = []
            var minDist: Float = .greatestFiniteMagnitude
            for j in (i + 1)..<prints.count where !consumed.contains(j) {
                if let dist = VisualTagger.visualDistance(
                    between: URL(fileURLWithPath: prints[i].path),
                    and: URL(fileURLWithPath: prints[j].path)
                ), dist <= threshold {
                    dupes.append(prints[j].path)
                    minDist = min(minDist, dist)
                    consumed.insert(j)
                }
            }
            if !dupes.isEmpty {
                consumed.insert(i)
                clusters.append(VisualDuplicateCluster(
                    primaryPath: prints[i].path,
                    duplicatePaths: dupes,
                    minDistance: minDist
                ))
            }
        }
        return clusters
    }
}
