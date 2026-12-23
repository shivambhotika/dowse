import Foundation

/// What the person reviews and edits before a `>` chore runs. The editor, not the original
/// plan, is what `ChoreExecutor.execute(_:)` runs, so the screen and the result always agree.
/// Conflicts are rechecked on every edit.
public struct DoChoreEditor: Sendable, Equatable {
    /// Whether each file gets its own result, or all files become one new file.
    public enum Output: Sendable, Equatable {
        case perFile
        case single(name: String)
    }

    public struct Row: Sendable, Identifiable, Equatable {
        public var id: String { sourceURL.path }
        public let sourceURL: URL
        public var included: Bool
        public var proposedName: String
        public var warning: String?
        public var detail: String

        public init(sourceURL: URL, included: Bool, proposedName: String, warning: String? = nil, detail: String = "") {
            self.sourceURL = sourceURL
            self.included = included
            self.proposedName = proposedName
            self.warning = warning
            self.detail = detail
        }

        public var originalName: String { sourceURL.lastPathComponent }
    }

    public let verb: String
    public var destination: URL
    public var rows: [Row]
    public var output: Output
    public private(set) var warnings: [String] = []
    /// Notes from the planner that don't stop the chore, e.g. files that don't fit a pattern.
    public private(set) var notes: [String] = []
    let plan: ChorePlan?

    public init(verb: String, destination: URL, rows: [Row]) {
        self.verb = verb
        self.destination = destination
        self.rows = rows
        self.output = .perFile
        self.plan = nil
        recalculate()
    }

    public init(plan: ChorePlan, preview: ChorePreview) {
        self.plan = plan
        verb = plan.verb
        rows = preview.rows.map { row in
            Row(
                sourceURL: URL(fileURLWithPath: row.sourcePath),
                included: true,
                proposedName: (row.resultPath as NSString).lastPathComponent,
                detail: row.detail
            )
        }
        switch plan {
        case .zip(_, let file), .mergePDFs(_, let file):
            output = .single(name: file.lastPathComponent)
            destination = file.deletingLastPathComponent()
        case .move(_, let folder), .convertImages(_, _, let folder), .compressImages(_, _, let folder):
            output = .perFile
            destination = folder
        case .rename(let files, _):
            output = .perFile
            destination = files.first?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/")
            let skipped = files.count - rows.count
            if skipped > 0 {
                notes = [skipped == 1 ? "1 file doesn’t match and is left out" : "\(skipped) files don’t match and are left out"]
            }
        }
        recalculate()
    }

    // MARK: - What can be edited

    /// Renaming keeps every file in the folder it is already in.
    public var canEditDestination: Bool { !isRename }
    /// Converted and compressed copies keep names tied to their format.
    public var canEditNames: Bool { isRename || isMove }

    private var isRename: Bool { verb.lowercased() == "rename" }
    private var isMove: Bool { verb.lowercased() == "move" }

    public var includedRows: [Row] { rows.filter(\.included) }
    public var includedCount: Int { includedRows.count }
    public var canRun: Bool { includedCount > 0 && warnings.isEmpty }

    public var willCreateDestination: Bool {
        canEditDestination && !FileManager.default.fileExists(atPath: destination.path)
    }

    public func targetURL(for row: Row) -> URL {
        if case .single(let name) = output { return destination.appendingPathComponent(Self.clean(name)) }
        let folder = isRename ? row.sourceURL.deletingLastPathComponent() : destination
        return folder.appendingPathComponent(Self.clean(row.proposedName))
    }

    private var gerund: String {
        switch verb.lowercased() {
        case "rename": "renaming"
        case "move": "moving"
        case "zip": "zipping"
        case "merge pdfs": "merging"
        case "convert images": "converting"
        case "compress images": "compressing"
        default: verb.lowercased()
        }
    }

    private var countText: String { includedCount == 1 ? "1 file" : "\(includedCount) files" }

    public var specificUndoLabel: String { "Undo \(gerund) \(countText)" }

    /// The button says what will happen: "Move 3 files".
    public var actionLabel: String {
        switch verb.lowercased() {
        case "merge pdfs": "Merge \(countText)"
        case "convert images": "Convert \(countText)"
        case "compress images": "Compress \(countText)"
        default: "\(verb) \(countText)"
        }
    }

    // MARK: - Edits

    public mutating func toggleInclude(id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].included.toggle()
        recalculate()
    }

    public mutating func updateProposedName(id: String, newName: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].proposedName = newName
        recalculate()
    }

    public mutating func updateOutputName(_ name: String) {
        guard case .single = output else { return }
        output = .single(name: name)
        recalculate()
    }

    public mutating func updateDestination(_ newDestination: URL) {
        guard canEditDestination else { return }
        destination = newDestination
        recalculate()
    }

    public mutating func recalculate() {
        var problems: [String] = []
        for index in rows.indices { rows[index].warning = nil }

        if case .single(let name) = output {
            if let problem = Self.nameProblem(name) {
                problems.append(problem)
            } else if let file = rows.first.map(targetURL), FileManager.default.fileExists(atPath: file.path) {
                problems.append("“\(file.lastPathComponent)” already exists in \(destination.lastPathComponent)")
            }
            warnings = problems
            return
        }

        var targets: [String: Int] = [:]
        for row in rows where row.included {
            targets[targetURL(for: row).path.lowercased(), default: 0] += 1
        }
        for index in rows.indices where rows[index].included {
            let row = rows[index]
            let target = targetURL(for: row)
            if let problem = Self.nameProblem(row.proposedName) {
                rows[index].warning = problem
            } else if targets[target.path.lowercased(), default: 0] > 1 {
                rows[index].warning = "Same name as another file here"
            } else if target.path == row.sourceURL.path {
                rows[index].warning = isRename ? "Name is unchanged" : "Already in this folder"
            } else if FileManager.default.fileExists(atPath: target.path) {
                rows[index].warning = "A file with this name already exists there"
            }
            if let warning = rows[index].warning { problems.append("\(row.originalName): \(warning)") }
        }
        warnings = problems
    }

    private static func clean(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nameProblem(_ name: String) -> String? {
        let name = clean(name)
        if name.isEmpty { return "Name can’t be empty" }
        if name == "." || name == ".." || name.contains("/") || name.contains(":") { return "Name can’t contain / or :" }
        if name.utf8.count > 255 { return "Name is too long" }
        return nil
    }
}
