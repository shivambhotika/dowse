import Foundation
import GRDB

/// A dynamic, auto-updating collection inspired by mymind's Smart Spaces.
/// Zero manual filing: every space compiles down to fast predicates over indexed files.
public struct SmartSpace: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    public var colorName: String
    public var extensions: [String]
    public var keywords: [String]
    public var maxAgeDays: Int?
    public var isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        icon: String = "folder",
        colorName: String = "blue",
        extensions: [String] = [],
        keywords: [String] = [],
        maxAgeDays: Int? = nil,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorName = colorName
        self.extensions = extensions
        self.keywords = keywords
        self.maxAgeDays = maxAgeDays
        self.isBuiltIn = isBuiltIn
    }

    /// Document categories shown in **Important papers** and `/api/essentials`.
    public static let essentialCategories: [String] = ["id_proof", "credentials", "bank_doc", "travel"]

    /// File IDs matching `essentialCategories` in `file_entities`, so `Important papers`
    /// uses the exact same source of truth as `/api/essentials`.
    public static func importantPaperFileIDs(database: BrainDatabase) -> [String] {
        (try? database.queue.read { db in
            let placeholders = essentialCategories.map { _ in "?" }.joined(separator: ",")
            return try String.fetchAll(db, sql: """
                SELECT DISTINCT f.id
                FROM files f
                JOIN file_entities d ON d.file_id = f.id AND d.entity_type = 'doc_type'
                WHERE f.is_deleted = 0 AND d.category IN (\(placeholders))
                ORDER BY f.modified_at DESC
                """, arguments: StatementArguments(essentialCategories))
        }) ?? []
    }

    public var isPrivate: Bool { id == "on-the-go" }

    public func matches(fileName: String, ext: String, previewText: String?, modifiedAt: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        if let maxAgeDays {
            let cutoff = now - Double(maxAgeDays) * 86_400
            if modifiedAt < cutoff { return false }
        }
        let lowerExt = ext.lowercased()
        if !extensions.isEmpty && !extensions.contains(lowerExt) {
            return false
        }
        if !keywords.isEmpty {
            let haystack = (fileName + " " + (previewText ?? "")).lowercased()
            if !keywords.contains(where: { haystack.contains($0.lowercased()) }) {
                return false
            }
        }
        return true
    }

    public static let builtIns: [SmartSpace] = [
        SmartSpace(
            id: "all",
            name: "Everything",
            icon: "square.grid.2x2",
            colorName: "gray",
            isBuiltIn: true
        ),
        SmartSpace(
            id: "on-the-go",
            name: "Important papers",
            icon: "shield",
            colorName: "blue",
            keywords: ["1password", "emergency", "passport", "visa", "ticket", "boarding", "invoice", "receipt", "contract", "lease", "tax", "aadhaar", "pan", "bank", "insurance", "warranty", "medical"],
            isBuiltIn: true
        ),
        SmartSpace(
            id: "receipts",
            name: "Receipts",
            icon: "receipt",
            colorName: "orange",
            keywords: ["receipt", "invoice", "bill", "gst", "payment", "order", "total"],
            isBuiltIn: true
        ),
        SmartSpace(
            id: "screenshots",
            name: "Screenshots",
            icon: "camera.viewfinder",
            colorName: "purple",
            extensions: ["png", "jpg", "jpeg", "heic"],
            keywords: ["screenshot", "screen shot", "cleanshot"],
            isBuiltIn: true
        ),
        SmartSpace(
            id: "pdfs",
            name: "PDFs",
            icon: "doc.richtext",
            colorName: "red",
            extensions: ["pdf"],
            isBuiltIn: true
        ),
        SmartSpace(
            id: "recent-7d",
            name: "Last 7 days",
            icon: "clock",
            colorName: "green",
            maxAgeDays: 7,
            isBuiltIn: true
        ),
        SmartSpace(
            id: "code-specs",
            name: "Code",
            icon: "chevron.left.forwardslash.chevron.right",
            colorName: "gray",
            extensions: ["swift", "py", "ts", "tsx", "js", "rs", "go", "kt", "sql", "md", "json", "yaml", "yml", "toml"],
            isBuiltIn: true
        )
    ]
}

public enum SmartSpaceStore {
    private static let key = "customSmartSpacesJSON"

    public static func all(database: BrainDatabase) -> [SmartSpace] {
        SmartSpace.builtIns + custom(database: database)
    }

    public static func custom(database: BrainDatabase) -> [SmartSpace] {
        guard let json = try? database.setting(forKey: key),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([SmartSpace].self, from: data) else {
            return []
        }
        return decoded
    }

    public static func add(database: BrainDatabase, space: SmartSpace) {
        var list = custom(database: database)
        list.append(space)
        save(database: database, list: list)
    }

    public static func remove(database: BrainDatabase, id: String) {
        let updated = custom(database: database).filter { $0.id != id }
        save(database: database, list: updated)
    }

    private static func save(database: BrainDatabase, list: [SmartSpace]) {
        if let data = try? JSONEncoder().encode(list),
           let json = String(data: data, encoding: .utf8) {
            try? database.setSetting(json, forKey: key)
        }
    }
}
