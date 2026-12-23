import SwiftUI
import AppKit
import PDFKit
import AVFoundation
import UniformTypeIdentifiers
import GRDB
import Engine
import AppUI
import DesignSystem

// MARK: - Live Cleanup View

struct LiveCleanupView: View {
    @ObservedObject var state: DowseAppState
    @State private var findings: CleanupAnalyzer.Findings?
    @State private var selectedTileID = "duplicates"
    @State private var selectedPaths = Set<String>()
    @State private var keeperOverrides: [String: String] = [:]
    @State private var undoBatchID: UUID?
    @State private var undoStripText: String?
    @State private var isScanning = false
    @State private var trashReview: [String] = []
    @State private var reviewingTrash = false
    @State private var showingUndo = false
    @State private var cleanupError: String?
    @State private var expandedWhyIDs = Set<String>()
    @State private var cachedProtectedFolders: [String] = []

    private func isKeepFile(_ file: CleanupAnalyzer.CleanupFile, kind: String, hasOtherExactCopy: Bool, isAppInstalled: Bool) -> Bool {
        let isProt = CleanupSafety.isProtected(path: file.path, protectedFolders: cachedProtectedFolders)
        return CleanupSafety.explain(
            fileName: file.fileName,
            kind: kind,
            hasOtherExactCopy: hasOtherExactCopy,
            isAppInstalled: isAppInstalled,
            sourceURL: file.sourceURL,
            isProtected: isProt,
            category: file.category
        ).verdict == .keep
    }

    private var tiles: [CleanupTile] {
        guard let findings else {
            return [
                CleanupTile(id: "duplicates", title: "Duplicates", detail: isScanning ? "Scanning…" : "—"),
                CleanupTile(id: "near", title: "Near-duplicates", detail: isScanning ? "Scanning…" : "—"),
                CleanupTile(id: "installers", title: "Old installers", detail: isScanning ? "Scanning…" : "—"),
                CleanupTile(id: "screenshots", title: "Old screenshots", detail: isScanning ? "Scanning…" : "—")
            ]
        }
        let dupBytes = findings.duplicateGroups.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
        let removableInstallers = findings.redundantInstallers.filter { !isKeepFile($0, kind: "installer", hasOtherExactCopy: false, isAppInstalled: true) }
        let removableScreenshots = findings.oldScreenshots.filter { !isKeepFile($0, kind: "screenshot", hasOtherExactCopy: false, isAppInstalled: false) }
        let instBytes = removableInstallers.reduce(Int64(0)) { $0 + $1.byteSize }
        let shotBytes = removableScreenshots.reduce(Int64(0)) { $0 + $1.byteSize }
        return [
            CleanupTile(id: "duplicates", title: "Duplicates", detail: "\(DesignSystem.countString(findings.duplicateGroups.count, singular: "group")) · \(Self.formatBytes(dupBytes))"),
            CleanupTile(id: "near", title: "Near-duplicates", detail: "to compare · \(findings.nearDuplicates.count)"),
            CleanupTile(id: "installers", title: "Old installers", detail: "\(DesignSystem.countString(removableInstallers.count, singular: "file")) · \(Self.formatBytes(instBytes))"),
            CleanupTile(id: "screenshots", title: "Old screenshots", detail: "\(DesignSystem.countString(removableScreenshots.count, singular: "file")) · \(Self.formatBytes(shotBytes))")
        ]
    }

    /// One row per file: a file similar to two others would otherwise be listed twice.
    private var currentFiles: [(file: CleanupAnalyzer.CleanupFile, detail: String)] {
        var seen = Set<String>()
        return candidateFiles.filter { seen.insert($0.file.path).inserted }
    }

    private var candidateFiles: [(file: CleanupAnalyzer.CleanupFile, detail: String)] {
        guard let findings else { return [] }
        switch selectedTileID {
        case "duplicates":
            return findings.duplicateGroups.flatMap { group in
                let override = keeperOverrides[group.sha256]
                let keeper = group.keeper(overridePath: override)?.fileName ?? ""
                return group.removableFiles(overridePath: override).map { file in
                    (file, "Keeps \(keeper)")
                }
            }
        case "near":
            return findings.nearDuplicates.map { pair in
                let pct = Int((pair.similarity * 100).rounded())
                return (pair.second, "Suggestion · \(pct)% similar to \(pair.first.fileName)")
            }
        case "installers":
            return findings.redundantInstallers.map { ($0, "Installed in /Applications") }
        case "screenshots":
            return findings.oldScreenshots.map { ($0, "Older than 90 days · text stays searchable") }
        default:
            return []
        }
    }

    private var selectedBytes: Int64 {
        currentFiles
            .filter { selectedPaths.contains($0.file.path) }
            .reduce(0) { $0 + $1.file.byteSize }
    }

    private var reviewBytes: Int64 {
        let lookup = Dictionary(currentFiles.map { ($0.file.path, $0.file.byteSize) }, uniquingKeysWith: { first, _ in first })
        return trashReview.reduce(0) { $0 + (lookup[$1] ?? 0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header matching 03-main-window-cleanup.png (52 pt)
            HStack(spacing: 10) {
                Text("Cleanup")
                    .font(DesignSystem.windowTitleFont)
                Text("Nothing changes until you choose")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(isScanning ? "Scanning…" : "Scan again") {
                    refresh()
                }
                .disabled(isScanning)
            }
            .padding(.horizontal, 20)
            .frame(height: 52)

            // Summary tiles with 24 pt tabular figure + ore border on active tile
            HStack(spacing: 12) {
                ForEach(tiles) { tile in
                    let parts = tile.detail.components(separatedBy: " · ")
                    let primaryMetric = parts.count >= 2 ? parts[1] : tile.detail
                    let subLabel = parts.count >= 2 ? parts[0] : ""
                    Button {
                        selectedTileID = tile.id
                        selectedPaths.removeAll()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tile.title)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Text(primaryMetric)
                                .font(.system(size: 24, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                            if !subLabel.isEmpty {
                                Text(subLabel)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.primary.opacity(0.025))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(selectedTileID == tile.id ? DesignSystem.ore : DesignSystem.hairline, lineWidth: selectedTileID == tile.id ? 1.2 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            if let undoStripText {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(undoStripText)
                        .font(.system(size: 12))
                    Spacer()
                    if undoBatchID != nil {
                        Button("Undo") {
                            showingUndo = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.09))
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            Divider().overlay(DesignSystem.hairline)

            if currentFiles.isEmpty {
                VStack(spacing: 8) {
                    if isScanning && findings == nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: findings == nil ? "magnifyingglass" : "checkmark.circle")
                            .font(.system(size: 26))
                            .foregroundStyle(.tertiary)
                    }
                    Text(findings != nil ? "Nothing to clean up here." : isScanning ? "Checking your indexed files…" : "Press Scan again to check your files.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selectedTileID == "duplicates", let findings {
                let protectedFolders = cachedProtectedFolders
                List(findings.duplicateGroups) { group in
                    let override = keeperOverrides[group.sha256]
                    let kept = group.keeper(overridePath: override)
                    let reason = group.keeperReason(overridePath: override)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Exact duplicate · \(group.files.count) copies")
                                .font(DesignSystem.sectionLabelFont)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Keeping: \(reason)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                            ForEach(group.files) { file in
                                let isKept = file.path == kept?.path
                                let isProt = CleanupSafety.isProtected(path: file.path, protectedFolders: protectedFolders)
                                let exp = CleanupSafety.explain(
                                    fileName: file.fileName,
                                    kind: "duplicate",
                                    hasOtherExactCopy: !isKept,
                                    sourceURL: file.sourceURL,
                                    isProtected: isProt,
                                    category: file.category
                                )
                                let canSelect = !isKept && exp.verdict != .keep
                                let isSelected = selectedPaths.contains(file.path)
                                let isWhyExpanded = expandedWhyIDs.contains(file.id)
                                let verdictColor: Color = isKept ? .green : (exp.verdict == .safeToRemove ? .green : (exp.verdict == .lookFirst ? .orange : .secondary))
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        if isKept {
                                            Label("Keep", systemImage: "checkmark.circle.fill")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(.green)
                                        } else {
                                            Toggle("", isOn: Binding(
                                                get: { isSelected },
                                                set: { checked in
                                                    guard canSelect else { return }
                                                    if checked { selectedPaths.insert(file.path) }
                                                    else { selectedPaths.remove(file.path) }
                                                }
                                            ))
                                            .toggleStyle(.checkbox)
                                            .labelsHidden()
                                            .disabled(!canSelect)
                                            .accessibilityLabel("Select \(file.fileName) for Trash")
                                            if exp.verdict == .keep {
                                                Text("Keep")
                                                    .font(.system(size: 10.5, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                            }
                                            Button("Keep this") {
                                                keeperOverrides[group.sha256] = file.path
                                                selectedPaths.remove(file.path)
                                            }
                                            .controlSize(.mini)
                                        }
                                        Spacer()
                                        if !isKept && exp.verdict != .keep {
                                            Text(exp.verdict.rawValue)
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(verdictColor)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(verdictColor.opacity(0.12), in: Capsule())
                                        }
                                        Text(Self.formatBytes(file.byteSize))
                                            .font(DesignSystem.monoFont)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(file.fileName)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text((file.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                        .font(DesignSystem.monoFont)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    HStack {
                                        if file.effectiveAddedAt > 0 {
                                            Text("Added \(Date(timeIntervalSince1970: file.effectiveAddedAt), format: .dateTime.year().month().day())")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.tertiary)
                                        } else {
                                            Text(Date(timeIntervalSince1970: file.modifiedAt), format: .dateTime.year().month().day())
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.tertiary)
                                        }
                                        Spacer()
                                        Button(isWhyExpanded ? "Hide" : "Why?") {
                                            if isWhyExpanded { expandedWhyIDs.remove(file.id) }
                                            else { expandedWhyIDs.insert(file.id) }
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    }
                                    if isWhyExpanded {
                                        let whyText: String = {
                                            if isKept {
                                                let base = override == file.path ? "You chose to keep this copy." : "Kept automatically: \(reason)."
                                                return isProt ? "\(base) Inside a protected folder." : base
                                            }
                                            return exp.reason + " Moving to Trash can be undone in History."
                                        }()
                                        Text(whyText)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(isKept ? Color.green.opacity(0.06) : Color.primary.opacity(0.025))
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(isKept ? Color.green.opacity(0.45) : DesignSystem.hairline, lineWidth: 1)
                                )
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.inset)
            } else {
                let protectedFolders = cachedProtectedFolders
                List(currentFiles, id: \.file.id) { item in
                    let isProt = CleanupSafety.isProtected(path: item.file.path, protectedFolders: protectedFolders)
                    let kindKey: String = {
                        switch selectedTileID {
                        case "installers": return "installer"
                        case "screenshots": return "screenshot"
                        case "near": return "near_duplicate"
                        default: return "duplicate"
                        }
                    }()
                    let exp = CleanupSafety.explain(
                        fileName: item.file.fileName,
                        kind: kindKey,
                        hasOtherExactCopy: selectedTileID == "duplicates",
                        isAppInstalled: selectedTileID == "installers",
                        sourceURL: item.file.sourceURL,
                        isProtected: isProt,
                        category: item.file.category
                    )
                    let verdictColor: Color = exp.verdict == .safeToRemove ? .green : (exp.verdict == .lookFirst ? .orange : .secondary)
                    let isExpanded = expandedWhyIDs.contains(item.file.id)
                    let canSelect = exp.verdict != .keep
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { selectedPaths.contains(item.file.path) },
                                set: { checked in
                                    guard canSelect else { return }
                                    if checked { selectedPaths.insert(item.file.path) }
                                    else { selectedPaths.remove(item.file.path) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .disabled(!canSelect)
                            .accessibilityLabel("Select \(item.file.fileName)")

                            let visual = FileKindVisuals.iconAndTint(for: item.file.fileName)
                            Image(systemName: visual.icon)
                                .foregroundStyle(visual.tint)
                                .frame(width: 20)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.file.fileName)
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                    Text(exp.verdict.rawValue)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(verdictColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(verdictColor.opacity(0.12), in: Capsule())
                                }
                                Text("\(item.detail) · \((item.file.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                                    .font(DesignSystem.monoFont)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(isExpanded ? "Hide" : "Why?") {
                                if isExpanded { expandedWhyIDs.remove(item.file.id) }
                                else { expandedWhyIDs.insert(item.file.id) }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            Text(Self.formatBytes(item.file.byteSize))
                                .font(DesignSystem.monoFont)
                                .foregroundStyle(.secondary)
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.file.path)])
                            } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Reveal in Finder")
                            .accessibilityLabel("Reveal \(item.file.fileName) in Finder")
                        }
                        if isExpanded {
                            let added = item.file.effectiveAddedAt > 0
                                ? " Added \(Date(timeIntervalSince1970: item.file.effectiveAddedAt).formatted(date: .abbreviated, time: .omitted))."
                                : ""
                            Text("\(exp.reason)\(added) Moving to Trash can be undone in History.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 56)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }

            Divider().overlay(DesignSystem.hairline)

            // Footer
            HStack {
                Text("\(DesignSystem.countString(selectedPaths.count, singular: "file")) selected · \(Self.formatBytes(selectedBytes)) · Space is freed when you empty the Trash")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                if !currentFiles.isEmpty && selectedTileID != "near" {
                    let protectedFolders = cachedProtectedFolders
                    let selectable = currentFiles.filter { item in
                        let isProt = CleanupSafety.isProtected(path: item.file.path, protectedFolders: protectedFolders)
                        let exp = CleanupSafety.explain(
                            fileName: item.file.fileName,
                            kind: selectedTileID == "installers" ? "installer" : (selectedTileID == "screenshots" ? "screenshot" : "duplicate"),
                            hasOtherExactCopy: selectedTileID == "duplicates",
                            isAppInstalled: selectedTileID == "installers",
                            sourceURL: item.file.sourceURL,
                            isProtected: isProt,
                            category: item.file.category
                        )
                        return exp.verdict != .keep
                    }
                    Button(selectedPaths.count == selectable.count && !selectable.isEmpty ? "Deselect All" : "Select All") {
                        if selectedPaths.count == selectable.count && !selectable.isEmpty {
                            selectedPaths.removeAll()
                        } else {
                            selectedPaths = Set(selectable.map(\.file.path))
                        }
                    }
                }
                Button(selectedPaths.isEmpty ? "Move to Trash" : "Move \(Self.formatBytes(selectedBytes)) to Trash") {
                    trashReview = selectedPaths.sorted()
                    reviewingTrash = true
                }
                .buttonStyle(DesignSystem.OreButtonStyle())
                .opacity(selectedPaths.isEmpty || isScanning ? 0.45 : 1)
                .disabled(selectedPaths.isEmpty || isScanning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(DesignSystem.canvas)
        .sheet(isPresented: $reviewingTrash) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Move \(DesignSystem.countString(trashReview.count, singular: "file")) to Trash?", systemImage: "trash")
                        .font(.title2.weight(.semibold))
                    Text("Review the originals below. You can restore this batch from History.")
                        .foregroundStyle(.secondary)
                }.padding(18)
                Divider()
                List(trashReview, id: \.self) { path in
                    VStack(alignment: .leading, spacing: 3) {
                        Text((path as NSString).lastPathComponent).font(.callout.weight(.medium))
                        Text((path as NSString).abbreviatingWithTildeInPath).font(DesignSystem.monoFont).foregroundStyle(.secondary)
                    }.padding(.vertical, 3)
                }
                Divider()
                HStack {
                    Text("\(DesignSystem.countString(trashReview.count, singular: "file")) · \(Self.formatBytes(reviewBytes))")
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { reviewingTrash = false }.keyboardShortcut(.cancelAction)
                    Button("Move to Trash", role: .destructive) {
                        reviewingTrash = false
                        trashSelected(trashReview)
                    }.buttonStyle(.borderedProminent).tint(.red)
                }.padding(16)
            }.frame(width: 560, height: 390)
        }
        .sheet(isPresented: $showingUndo) {
            if let batchID = undoBatchID {
                UndoSheetContainer(state: state, batchID: batchID.uuidString, batchName: "Move to Trash") {
                    showingUndo = false
                    if (try? state.ledger.planUndo(batchID: batchID).entries.isEmpty) == true {
                        undoBatchID = nil
                        undoStripText = nil
                    }
                    refresh()
                }
            }
        }
        .alert("Cleanup couldn’t finish", isPresented: Binding(
            get: { cleanupError != nil }, set: { if !$0 { cleanupError = nil } }
        )) { Button("OK", role: .cancel) { cleanupError = nil } } message: { Text(cleanupError ?? "") }
        .onAppear {
            if findings == nil {
                refresh()
            }
        }
    }

    private func refresh() {
        isScanning = true
        let db = state.database
        Task.detached(priority: .userInitiated) {
            let prot = SafetySettingsStore.protectedFolders(database: db)
            let result = try? CleanupAnalyzer(database: db).analyze()
            await MainActor.run {
                self.cachedProtectedFolders = prot
                self.findings = result
                self.isScanning = false
                self.selectedPaths.formIntersection(self.currentFiles.map(\.file.path))
                if let result {
                    state.reclaimableText = result.totalReclaimableBytes > 0 ? Self.formatBytes(result.totalReclaimableBytes) : ""
                }
            }
        }
    }

    private func trashSelected(_ selection: [String]) {
        // Re-check protected folders right before trashing in case settings changed.
        let protected = SafetySettingsStore.protectedFolders(database: state.database)
        let allowed = selection.filter { protected.isEmpty || !CleanupSafety.isProtected(path: $0, protectedFolders: protected) }
        let skipped = selection.count - allowed.count
        let plans = allowed.map { TrashPlan(source: URL(fileURLWithPath: $0)) }
        guard !plans.isEmpty else {
            if skipped > 0 {
                cleanupError = "\(DesignSystem.countString(skipped, singular: "file")) skipped because \(skipped == 1 ? "it is" : "they are") in a protected folder."
            }
            return
        }
        do {
            let batchID = try state.ledger.executeTrash(plans, intentDescription: "Cleanup: Move \(DesignSystem.countString(plans.count, singular: "file")) to Trash")
            undoBatchID = batchID
            let suffix = skipped > 0 ? " (\(skipped) protected skipped)" : ""
            undoStripText = "Moved \(DesignSystem.countString(plans.count, singular: "file")) to Trash\(suffix)."
            selectedPaths.removeAll()
            refresh()
        } catch {
            cleanupError = "\(error.localizedDescription) Check History for any completed changes."
            refresh()
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

// MARK: - Library, Smart Spaces & Visual Masonry Grid

struct LibraryBrowserView: View {
    @ObservedObject var state: DowseAppState
    @State private var searchText = ""
    @State private var spaces: [SmartSpace] = SmartSpace.builtIns
    @State private var selectedSpaceID = "all"
    @AppStorage("dowse.libraryView") private var viewMode: ViewMode = .grid
    @State private var items: [LibraryItem] = []
    @State private var selectedItem: LibraryItem?
    @State private var copiedToast = false
    @State private var pageSize = 120
    @State private var hasMorePages = false
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var reloadTask: Task<Void, Never>?
    @State private var collections: [FileCollection] = []
    @State private var selectedCollectionID: String?
    @State private var showingNewCollection = false
    @State private var newCollectionName = ""
    @State private var shelfItems: [FileShelfStore.ResolvedShelfItem] = []
    @State private var showingShelf = false
    @State private var renamingCollection: FileCollection?
    @State private var renameCollectionText = ""
    @State private var deletingCollection: FileCollection?
    @State private var shelfEditor: DoChoreEditor?
    @State private var shelfEditorError: String?
    @State private var shelfEditorRunning = false
    @State private var shelfLastActionCleared: [String]? = nil
    @State private var selectedItemIDs = Set<String>()
    @State private var shelfDropTargeted = false

    enum ViewMode: String, CaseIterable {
        case grid = "Grid"
        case list = "List"
    }

    struct LibraryItem: Identifiable, Equatable {
        let id: String
        let fileName: String
        let path: String
        let ext: String
        let byteSize: Int64
        let modifiedAt: TimeInterval
        let previewText: String?
        let isICloudOffloaded: Bool
        var isAvailable: Bool = true
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    let subtitleName = selectedCollectionID.flatMap { id in collections.first(where: { $0.id == id })?.name }
                        ?? spaces.first(where: { $0.id == selectedSpaceID })?.name
                        ?? "Library"
                    Text("Library")
                        .font(DesignSystem.windowTitleFont)
                    Text("\(hasMorePages ? "First \(items.count) files" : DesignSystem.countString(items.count, singular: "file")) in \(subtitleName)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !shelfItems.isEmpty || shelfLastActionCleared != nil {
                    Button("\(shelfItems.count) on shelf") {
                        shelfItems = FileShelfStore(database: state.database).resolvedItems()
                        showingShelf = true
                    }
                    .controlSize(.small)
                    .padding(.horizontal, shelfDropTargeted ? 4 : 0)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(shelfDropTargeted ? DesignSystem.ore : .clear, lineWidth: 1.5)
                    )
                    .onDrop(of: [.fileURL], isTargeted: $shelfDropTargeted) { providers in
                        handleShelfDrop(providers: providers)
                        return true
                    }
                    .popover(isPresented: $showingShelf) {
                        shelfPopoverContent
                    }
                } else {
                    Button("Shelf") {
                        shelfItems = FileShelfStore(database: state.database).resolvedItems()
                        showingShelf = true
                    }
                    .controlSize(.small)
                    .opacity(shelfDropTargeted ? 1.0 : 0.7)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(shelfDropTargeted ? DesignSystem.ore : .clear, lineWidth: 1.5)
                    )
                    .onDrop(of: [.fileURL], isTargeted: $shelfDropTargeted) { providers in
                        handleShelfDrop(providers: providers)
                        return true
                    }
                    .popover(isPresented: $showingShelf) {
                        shelfPopoverContent
                    }
                }
                if let sel = selectedItem {
                    Menu {
                        Button("Add to Shelf") {
                            state.addToShelf(fileID: sel.id)
                            shelfItems = FileShelfStore(database: state.database).resolvedItems()
                        }
                        if !collections.isEmpty {
                            Divider()
                            ForEach(collections) { col in
                                Button("Add to “\(col.name)”") {
                                    CollectionStore(database: state.database).add(fileID: sel.id, to: col.id)
                                    collections = CollectionStore(database: state.database).list()
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Add selected file to Shelf or Collection")
                }
                TextField("Search text, filename…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 140, maxWidth: 240)
                Picker("View", selection: $viewMode) {
                    Image(systemName: "square.grid.2x2").tag(ViewMode.grid)
                    Image(systemName: "list.bullet").tag(ViewMode.list)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Smart Spaces strip (mymind-inspired dynamic collections)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(spaces) { space in
                        let active = selectedCollectionID == nil && selectedSpaceID == space.id
                        Button {
                            selectedCollectionID = nil
                            selectedSpaceID = space.id
                            pageSize = 120
                            reload()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: space.icon)
                                    .font(.system(size: 11))
                                Text(space.name)
                                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(active ? DesignSystem.ore.opacity(0.18) : Color.primary.opacity(0.04))
                            .foregroundStyle(active ? DesignSystem.accentText : .secondary)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().strokeBorder(active ? DesignSystem.ore.opacity(0.45) : DesignSystem.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    Divider().frame(height: 18)
                    ForEach(collections) { col in
                        let active = selectedCollectionID == col.id
                        Button {
                            selectedCollectionID = active ? nil : col.id
                            reload()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "tray.full").font(.system(size: 10.5))
                                Text("\(col.name) (\(col.fileCount))").font(.system(size: 12, weight: active ? .semibold : .medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(active ? DesignSystem.ore.opacity(0.18) : Color.primary.opacity(0.04))
                            .foregroundStyle(active ? DesignSystem.accentText : .secondary)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Rename…") {
                                renameCollectionText = col.name
                                renamingCollection = col
                            }
                            if let idx = collections.firstIndex(where: { $0.id == col.id }) {
                                if idx > 0 {
                                    Button("Move Left") {
                                        var ids = collections.map(\.id)
                                        ids.swapAt(idx, idx - 1)
                                        CollectionStore(database: state.database).reorder(orderedIDs: ids)
                                        collections = CollectionStore(database: state.database).list()
                                    }
                                }
                                if idx < collections.count - 1 {
                                    Button("Move Right") {
                                        var ids = collections.map(\.id)
                                        ids.swapAt(idx, idx + 1)
                                        CollectionStore(database: state.database).reorder(orderedIDs: ids)
                                        collections = CollectionStore(database: state.database).list()
                                    }
                                }
                            }
                            Divider()
                            Button("Delete Collection…", role: .destructive) {
                                deletingCollection = col
                            }
                        }
                    }
                    Button {
                        newCollectionName = ""
                        showingNewCollection = true
                    } label: {
                        Label("New Collection", systemImage: "plus")
                            .font(.system(size: 11.5))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }
            .alert("New Collection", isPresented: $showingNewCollection) {
                TextField("Collection name", text: $newCollectionName)
                Button("Create") {
                    CollectionStore(database: state.database).create(name: newCollectionName)
                    collections = CollectionStore(database: state.database).list()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Groups files without moving or copying them.")
            }
            .alert("Rename Collection", isPresented: Binding(get: { renamingCollection != nil }, set: { if !$0 { renamingCollection = nil } })) {
                TextField("Collection name", text: $renameCollectionText)
                Button("Rename") {
                    if let col = renamingCollection {
                        CollectionStore(database: state.database).rename(id: col.id, to: renameCollectionText)
                        collections = CollectionStore(database: state.database).list()
                    }
                    renamingCollection = nil
                }
                Button("Cancel", role: .cancel) { renamingCollection = nil }
            }
            .confirmationDialog(
                "Delete “\(deletingCollection?.name ?? "Collection")”?",
                isPresented: Binding(get: { deletingCollection != nil }, set: { if !$0 { deletingCollection = nil } }),
                presenting: deletingCollection
            ) { col in
                Button("Delete Collection", role: .destructive) {
                    CollectionStore(database: state.database).delete(id: col.id)
                    if selectedCollectionID == col.id { selectedCollectionID = nil }
                    collections = CollectionStore(database: state.database).list()
                    deletingCollection = nil
                    reload()
                }
                Button("Cancel", role: .cancel) { deletingCollection = nil }
            } message: { _ in
                Text("Your files stay where they are.")
            }

            Divider().overlay(DesignSystem.hairline)

            HSplitView {
                Group {
                    if items.isEmpty {
                        emptyState
                    } else if viewMode == .grid {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 12)], spacing: 12) {
                                ForEach(items) { item in
                                    VStack(spacing: 4) {
                                        LibraryCardView(item: item, isSelected: selectedItem?.id == item.id)
                                            .opacity(item.isAvailable ? 1.0 : 0.6)
                                            .onTapGesture(count: 2) {
                                                if item.isAvailable { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
                                            }
                                            .simultaneousGesture(TapGesture().onEnded { selectedItem = item })
                                            .help(item.isAvailable ? item.path : "Not available")
                                        if !item.isAvailable {
                                            HStack(spacing: 6) {
                                                Text("Not available")
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.orange)
                                                if let cid = selectedCollectionID {
                                                    Button("Remove") {
                                                        CollectionStore(database: state.database).remove(fileID: item.id, from: cid)
                                                        collections = CollectionStore(database: state.database).list()
                                                        reload()
                                                    }
                                                    .buttonStyle(.bordered)
                                                    .controlSize(.mini)
                                                }
                                            }
                                        }
                                    }
                                    .onDrag {
                                        guard item.isAvailable else { return NSItemProvider() }
                                        return NSItemProvider(object: URL(fileURLWithPath: item.path) as NSURL)
                                    }
                                    .contextMenu {
                                        if item.isAvailable {
                                            Button("Add to Shelf") {
                                                state.addToShelf(fileID: item.id)
                                                shelfItems = FileShelfStore(database: state.database).resolvedItems()
                                            }
                                        }
                                        if let cid = selectedCollectionID {
                                            Button("Remove from Collection", role: .destructive) {
                                                CollectionStore(database: state.database).remove(fileID: item.id, from: cid)
                                                collections = CollectionStore(database: state.database).list()
                                                reload()
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(14)
                            if hasMorePages {
                                Button("Load more files") {
                                    pageSize += 120
                                    reload()
                                }
                                .buttonStyle(.bordered)
                                .padding(.bottom, 16)
                            }
                        }
                    } else {
                        VStack(spacing: 0) {
                            List(items, selection: $selectedItemIDs) { item in
                                let visual = FileKindVisuals.iconAndTint(for: item.fileName)
                                HStack(spacing: 10) {
                                    Image(systemName: visual.icon)
                                        .foregroundStyle(visual.tint)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.fileName)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(item.isAvailable ? .primary : .secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(item.isAvailable
                                             ? (item.previewText ?? (item.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                             : "Not available")
                                            .font(.system(size: 11))
                                            .foregroundStyle(item.isAvailable ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.orange))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if !item.isAvailable, let cid = selectedCollectionID {
                                        Button("Remove") {
                                            CollectionStore(database: state.database).remove(fileID: item.id, from: cid)
                                            collections = CollectionStore(database: state.database).list()
                                            reload()
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    } else if item.isICloudOffloaded {
                                        Button {
                                            try? FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: item.path))
                                        } label: {
                                            Label(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file), systemImage: "icloud.and.arrow.down")
                                                .font(.system(size: 10.5))
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                        .help("Stored in iCloud. Click to download.")
                                    } else {
                                        Text(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
                                            .font(DesignSystem.monoFont)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .opacity(item.isAvailable ? 1.0 : 0.65)
                                .onDrag {
                                    guard item.isAvailable else { return NSItemProvider() }
                                    let chosenIDs = selectedItemIDs.contains(item.id) ? selectedItemIDs : [item.id]
                                    let urls = items.filter { chosenIDs.contains($0.id) && $0.isAvailable }.map(\.path)
                                    let provider = NSItemProvider()
                                    if let first = urls.first {
                                        provider.registerObject(URL(fileURLWithPath: first) as NSURL, visibility: .all)
                                    }
                                    if let data = try? JSONEncoder().encode(urls),
                                       let json = String(data: data, encoding: .utf8) {
                                        provider.registerObject(("dowse-paths:\(json)" as NSString), visibility: .ownProcess)
                                    }
                                    return provider
                                }
                                .contextMenu {
                                    let chosenIDs = selectedItemIDs.contains(item.id) ? selectedItemIDs : [item.id]
                                    let chosenAvailable = items.filter { chosenIDs.contains($0.id) && $0.isAvailable }
                                    if !chosenAvailable.isEmpty {
                                        Button(chosenAvailable.count > 1 ? "Add \(chosenAvailable.count) to Shelf" : "Add to Shelf") {
                                            for chosen in chosenAvailable {
                                                FileShelfStore(database: state.database).add(fileID: chosen.id)
                                            }
                                            state.refreshShelfCount()
                                            shelfItems = FileShelfStore(database: state.database).resolvedItems()
                                            state.showToast("Added \(DesignSystem.countString(chosenAvailable.count, singular: "file")) to shelf.")
                                        }
                                    }
                                    if let cid = selectedCollectionID {
                                        Button("Remove from Collection", role: .destructive) {
                                            for fid in chosenIDs {
                                                CollectionStore(database: state.database).remove(fileID: fid, from: cid)
                                            }
                                            collections = CollectionStore(database: state.database).list()
                                            reload()
                                        }
                                    }
                                }
                                .tag(item.id)
                            }
                            .listStyle(.inset)
                            if hasMorePages {
                                Button("Load more files") {
                                    pageSize += 120
                                    reload()
                                }
                                .buttonStyle(.bordered)
                                .padding(8)
                            }
                        }
                    }
                }
                .frame(minWidth: 340, maxWidth: .infinity)

                if let selected = selectedItem {
                    VStack(spacing: 0) {
                        SplitPreviewView(
                            path: selected.path,
                            fileName: selected.fileName,
                            snippet: selected.previewText,
                            onOpen: { NSWorkspace.shared.open(URL(fileURLWithPath: selected.path)) },
                            onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: selected.path)]) }
                        )
                        if let text = selected.previewText, !text.isEmpty {
                            HStack {
                                Button(copiedToast ? "Copied" : "Copy Extracted Text") {
                                    copyIndexedText(for: selected)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Spacer()
                            }
                            .padding(8)
                        }
                    }
                    .frame(minWidth: 280, maxWidth: .infinity)
                }
            }
            // Stops the split view's own minimum from pushing the header past the window edge.
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DesignSystem.canvas)
        .onAppear {
            spaces = SmartSpaceStore.all(database: state.database)
            collections = CollectionStore(database: state.database).list()
            shelfItems = FileShelfStore(database: state.database).resolvedItems()
            state.refreshShelfCount()
            reload()
        }
        .onChange(of: state.shelfCount) { _, _ in
            shelfItems = FileShelfStore(database: state.database).resolvedItems()
        }
        .onChange(of: selectedSpaceID) { _, _ in pageSize = 120; reload() }
        .onChange(of: selectedCollectionID) { _, _ in pageSize = 120; reload() }
        .onChange(of: searchText) { _, _ in pageSize = 120; reload(after: .milliseconds(180)) }
        .onChange(of: state.searchableCount) { _, _ in reload(after: .milliseconds(500)) }
        .onDisappear { reloadTask?.cancel() }
        .onChange(of: selectedItem?.id) { _, _ in copiedToast = false }
        .onChange(of: selectedItemIDs) { _, ids in
            if let firstID = ids.first {
                selectedItem = items.first { $0.id == firstID }
            }
        }
        .alert("Shelf action couldn’t finish", isPresented: Binding(
            get: { shelfEditor == nil && shelfEditorError != nil },
            set: { if !$0 { shelfEditorError = nil } }
        )) {
            Button("OK", role: .cancel) { shelfEditorError = nil }
        } message: {
            Text(shelfEditorError ?? "")
        }
        .sheet(isPresented: Binding(get: { shelfEditor != nil }, set: { if !$0 { shelfEditor = nil } })) {
            DoEditorView(
                editor: $shelfEditor,
                errorMessage: shelfEditorError,
                isRunning: shelfEditorRunning,
                onChooseDestination: {
                    if let folder = FolderPicker.choose(startingAt: shelfEditor?.destination) {
                        shelfEditor?.updateDestination(folder)
                    }
                },
                onRun: runShelfEditor,
                onCancel: { shelfEditor = nil; shelfEditorError = nil }
            )
            .frame(width: 680, height: 420)
        }
    }

    private var shelfPopoverContent: some View {
        let availableItems = shelfItems.filter { $0.isAvailable && $0.path != nil }
        let availableURLs = availableItems.compactMap { $0.path.map(URL.init(fileURLWithPath:)) }
        let pdfURLs = availableURLs.filter { $0.pathExtension.lowercased() == "pdf" }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("File Shelf").font(.headline)
                Spacer()
                if !shelfItems.isEmpty {
                    Button("Clear") {
                        FileShelfStore(database: state.database).clear()
                        shelfItems = []
                        shelfLastActionCleared = nil
                        state.refreshShelfCount()
                        showingShelf = false
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            if let restoredIDs = shelfLastActionCleared, shelfItems.isEmpty {
                HStack(spacing: 8) {
                    Text("Cleared after action.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Keep on Shelf") {
                        for id in restoredIDs { FileShelfStore(database: state.database).add(fileID: id) }
                        shelfItems = FileShelfStore(database: state.database).resolvedItems()
                        shelfLastActionCleared = nil
                        state.refreshShelfCount()
                    }
                    .controlSize(.small)
                }
            }
            if let err = shelfEditorError, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Divider()
            if shelfItems.isEmpty {
                Text("No files on shelf.").font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(shelfItems) { item in
                            let displayName = item.fileName ?? item.fileID
                            let visual = FileKindVisuals.iconAndTint(for: displayName)
                            HStack(spacing: 8) {
                                Image(systemName: item.isAvailable ? visual.icon : "exclamationmark.triangle")
                                    .foregroundStyle(item.isAvailable ? visual.tint : .orange)
                                    .frame(width: 16)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(displayName)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(item.isAvailable
                                         ? ((item.path ?? "") as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~")
                                         : "Not available")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(item.isAvailable ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button("Remove") {
                                    FileShelfStore(database: state.database).remove(fileID: item.fileID)
                                    shelfItems = FileShelfStore(database: state.database).resolvedItems()
                                    state.refreshShelfCount()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)
                Divider()
                HStack(spacing: 6) {
                    Button("Move") {
                        let protected = SafetySettingsStore.protectedFolders(database: state.database)
                        let hasProtected = availableURLs.contains { CleanupSafety.isProtected(path: $0.path, protectedFolders: protected) }
                        if hasProtected {
                            let alert = NSAlert()
                            alert.messageText = "Move protected file?"
                            alert.informativeText = "One or more files on the shelf are inside a protected folder. Do you still want to move them?"
                            alert.alertStyle = .warning
                            alert.addButton(withTitle: "Move Anyway")
                            alert.addButton(withTitle: "Cancel")
                            guard alert.runModal() == .alertFirstButtonReturn else { return }
                        }
                        guard let dest = FolderPicker.choose() else { return }
                        openShelfEditor(.move(files: availableURLs, destination: dest))
                    }.disabled(availableURLs.isEmpty)
                    Button("Rename") {
                        guard let first = availableURLs.first else { return }
                        shelfEditorError = nil
                        shelfEditor = DoChoreEditor(
                            verb: "Rename",
                            destination: first.deletingLastPathComponent(),
                            rows: availableURLs.map { .init(sourceURL: $0, included: true, proposedName: $0.lastPathComponent) }
                        )
                        showingShelf = false
                    }.disabled(availableURLs.isEmpty)
                    Button("Zip") {
                        guard let first = availableURLs.first else { return }
                        let out = first.deletingLastPathComponent().appendingPathComponent("Shelf Archive.zip")
                        openShelfEditor(.zip(files: availableURLs, output: out))
                    }.disabled(availableURLs.isEmpty)
                    Button("Merge PDFs") {
                        guard let first = pdfURLs.first else { return }
                        let out = first.deletingLastPathComponent().appendingPathComponent("Merged Shelf.pdf")
                        openShelfEditor(.mergePDFs(files: pdfURLs, output: out))
                    }.disabled(pdfURLs.count < 2)
                }
                .controlSize(.small)
                HStack(spacing: 6) {
                    if !collections.isEmpty {
                        Menu("Add to Collection") {
                            ForEach(collections) { col in
                                Button(col.name) {
                                    for item in availableItems {
                                        CollectionStore(database: state.database).add(fileID: item.fileID, to: col.id)
                                    }
                                    collections = CollectionStore(database: state.database).list()
                                    state.showToast("Added \(availableItems.count) to “\(col.name)”.")
                                }
                            }
                        }
                        .controlSize(.small)
                        .disabled(availableItems.isEmpty)
                    }
                    Button("Share") {
                        if let picker = NSSharingServicePicker(items: availableURLs) as NSSharingServicePicker?,
                           let win = NSApp.keyWindow, let view = win.contentView {
                            picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
                        }
                    }
                    .controlSize(.small)
                    .disabled(availableURLs.isEmpty)
                }
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func handleShelfDrop(providers: [NSItemProvider]) {
        for provider in providers {
            if provider.canLoadObject(ofClass: NSString.self) {
                _ = provider.loadObject(ofClass: NSString.self) { obj, _ in
                    guard let s = obj as? String else { return }
                    let paths = ShelfDropParser.parsePaths(fromString: s)
                    guard !paths.isEmpty else { return }
                    Task { @MainActor in
                        for path in paths {
                            let url = URL(fileURLWithPath: path)
                            if let fid = try? state.database.queue.read({ db in
                                try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND is_deleted = 0 LIMIT 1", arguments: [path])
                            }) {
                                state.addToShelf(fileID: fid)
                            } else if state.indexSingleFile(url: url),
                                      let newID = try? state.database.queue.read({ db in
                                          try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND is_deleted = 0 LIMIT 1", arguments: [path])
                                      }) {
                                state.addToShelf(fileID: newID)
                            }
                        }
                        shelfItems = FileShelfStore(database: state.database).resolvedItems()
                    }
                }
                continue
            }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    Task { @MainActor in
                        let path = url.standardizedFileURL.path
                        let foundID = try? state.database.queue.read { db in
                            try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND is_deleted = 0 LIMIT 1", arguments: [path])
                        }
                        if let fid = foundID {
                            state.addToShelf(fileID: fid)
                            shelfItems = FileShelfStore(database: state.database).resolvedItems()
                        } else if state.indexSingleFile(url: url),
                                  let newID = try? state.database.queue.read({ db in
                                      try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND is_deleted = 0 LIMIT 1", arguments: [path])
                                  }) {
                            state.addToShelf(fileID: newID)
                            shelfItems = FileShelfStore(database: state.database).resolvedItems()
                        }
                    }
                }
            }
        }
    }

    private func openShelfEditor(_ plan: ChorePlan) {
        shelfEditorError = nil
        do {
            shelfEditor = DoChoreEditor(plan: plan, preview: try state.choreExecutor.preview(plan))
            showingShelf = false
        } catch {
            shelfEditorError = error.localizedDescription
        }
    }

    private func runShelfEditor() {
        guard let editor = shelfEditor else { return }
        let previousIDs = shelfItems.map(\.fileID)
        shelfEditorRunning = true
        shelfEditorError = nil
        Task {
            let result = await state.run(editor, describedAs: "\(editor.verb) \(DesignSystem.countString(editor.includedCount, singular: "file")) from shelf")
            shelfEditorRunning = false
            switch result {
            case .success:
                shelfEditor = nil
                shelfLastActionCleared = previousIDs
                FileShelfStore(database: state.database).clear()
                shelfItems = []
                state.refreshShelfCount()
                state.showToast("Done. Keep on Shelf available in Library.")
                reload()
                // Hide the "0 on shelf" button automatically after Keep on Shelf expires.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(8))
                    if shelfLastActionCleared == previousIDs {
                        shelfLastActionCleared = nil
                    }
                }
            case .failure(let error):
                shelfEditorError = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        let spaceName = spaces.first(where: { $0.id == selectedSpaceID })?.name ?? "Library"
        if isLoading {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if loadFailed {
            ContentUnavailableView {
                Label("Couldn’t load your files", systemImage: "exclamationmark.triangle")
            } actions: { Button("Try Again") { reload() } }
        } else if !searchText.isEmpty {
            ContentUnavailableView {
                Label("No match for “\(searchText)”", systemImage: "magnifyingglass")
            } description: { Text("Nothing in \(spaceName) matches.") } actions: {
                Button("Clear Search") { searchText = "" }
            }
        } else if state.watchedFolders.isEmpty && state.searchableCount == 0 {
            ContentUnavailableView {
                Label("No files yet", systemImage: "folder")
            } description: { Text("Add a folder and Dowse will index it on this Mac.") } actions: {
                Button("Add Folder…") { state.promptAddWatchedFolder() }
            }
        } else {
            ContentUnavailableView("Nothing in \(spaceName)", systemImage: "folder",
                                   description: Text("Files that fit will appear here."))
        }
    }

    private func copyIndexedText(for file: LibraryItem) {
        let chunks = (try? state.database.queue.read { db in
            try String.fetchAll(db, sql: "SELECT text_content FROM chunks WHERE file_id = ? ORDER BY chunk_index", arguments: [file.id])
        }) ?? []
        guard !chunks.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(chunks.joined(separator: "\n\n"), forType: .string)
        copiedToast = true
        Task {
            try? await Task.sleep(for: .milliseconds(1500))
            if selectedItem?.id == file.id { copiedToast = false }
        }
    }

    private func reload(after delay: Duration = .zero) {
        let activeSpace = selectedCollectionID == nil
            ? (spaces.first(where: { $0.id == selectedSpaceID }) ?? SmartSpace.builtIns[0])
            : SmartSpace.builtIns[0]
        let collectionID = selectedCollectionID
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let unified = state.unifiedSearch
        let db = state.database
        let limit = pageSize
        let space = activeSpace
        // Only the newest request may update the list; an older, slower one is dropped.
        reloadTask?.cancel()
        isLoading = true
        reloadTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let members: [CollectionMember]? = collectionID.map { CollectionStore(database: db).members(of: $0, verifyOnDisk: true) }
            let allowedIDs: Set<String>? = members.map { Set($0.map(\.fileID)) }
            let loaded = try? await unified.browseLibrary(space: space, query: query, offset: 0, limit: limit, fileIDs: allowedIDs)
            guard !Task.isCancelled else { return }
            loadFailed = loaded == nil
            let page = loaded ?? (hits: [], hasMore: false)
            var mapped = page.hits.map { hit in
                LibraryItem(
                    id: hit.fileID,
                    fileName: hit.fileName,
                    path: hit.path,
                    ext: hit.ext,
                    byteSize: hit.byteSize,
                    modifiedAt: hit.modifiedAt,
                    previewText: hit.snippet.isEmpty ? nil : hit.snippet,
                    isICloudOffloaded: hit.isICloudOffloaded,
                    isAvailable: FileManager.default.fileExists(atPath: hit.path)
                )
            }
            if let members {
                let seen = Set(mapped.map(\.id))
                for m in members where !m.isAvailable && !seen.contains(m.fileID) {
                    let displayName = m.fileName ?? m.fileID
                    if !query.isEmpty && !displayName.localizedCaseInsensitiveContains(query) { continue }
                    mapped.append(LibraryItem(
                        id: m.fileID,
                        fileName: displayName,
                        path: m.path ?? "",
                        ext: m.ext ?? "",
                        byteSize: m.byteSize,
                        modifiedAt: m.modifiedAt,
                        previewText: nil,
                        isICloudOffloaded: m.isICloudOffloaded,
                        isAvailable: false
                    ))
                }
            }
            self.items = mapped
            self.hasMorePages = page.hasMore
            self.selectedItem = mapped.first(where: { $0.id == self.selectedItem?.id }) ?? mapped.first
            self.isLoading = false
        }
    }
}

/// Visual card for the Library masonry grid with lightweight on-demand thumbnailing.
private struct LibraryCardView: View {
    let item: LibraryBrowserView.LibraryItem
    let isSelected: Bool
    @State private var thumbnail: NSImage?

    var body: some View {
        let visual = FileKindVisuals.iconAndTint(for: item.fileName)
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .frame(height: 108)
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        // Documents start at the top; a centred crop shows blank paper.
                        .frame(height: 108, alignment: .top)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if let preview = item.previewText, !preview.isEmpty, ["md", "txt", "swift", "py", "json"].contains(item.ext) {
                    Text(preview)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: 108, alignment: .topLeading)
                        .clipped()
                } else {
                    Image(systemName: visual.icon)
                        .font(.system(size: 28))
                        .foregroundStyle(visual.tint.opacity(0.85))
                }
            }

            Text(item.fileName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            HStack {
                Text(FileKindVisuals.shortBadge(for: item.fileName) ?? item.ext.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(visual.tint)
                Spacer()
                if item.isICloudOffloaded {
                    Button {
                        try? FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: item.path))
                    } label: {
                        Label(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file), systemImage: "icloud.and.arrow.down")
                            .font(.system(size: 9.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Stored in iCloud. Click to download.")
                } else {
                    Text(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(8)
        .background(isSelected ? DesignSystem.rowSelected : Color.primary.opacity(0.025))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? DesignSystem.ore : DesignSystem.hairline, lineWidth: isSelected ? 1.5 : 1)
        )
        .task(id: item.path) {
            guard !item.isICloudOffloaded else { return }
            let path = item.path
            let ext = item.ext.lowercased()
            let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"]
            let videoExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv"]
            guard imageExts.contains(ext) || ext == "pdf" || videoExts.contains(ext) else { return }
            let img: NSImage? = await Task.detached(priority: .utility) {
                let url = URL(fileURLWithPath: path)
                if ext == "pdf" {
                    guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
                    return page.thumbnail(of: NSSize(width: 320, height: 220), for: .cropBox)
                }
                if videoExts.contains(ext) {
                    let asset = AVURLAsset(url: url)
                    let gen = AVAssetImageGenerator(asset: asset)
                    gen.appliesPreferredTrackTransform = true
                    gen.maximumSize = CGSize(width: 320, height: 220)
                    guard let cg = try? await gen.image(at: .zero).image else { return nil }
                    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 320,
                    kCGImageSourceCreateThumbnailWithTransform: true
                ]
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            self.thumbnail = img
        }
    }
}

// MARK: - Inbox View (Drag & Drop + Quick Index)

struct InboxView: View {
    @ObservedObject var state: DowseAppState
    @State private var isDropTargeted = false
    @State private var statusBanner: String?
    @State private var errorBanner: String?
    @State private var lastSingleFileParent: URL?
    @State private var suggestions: [ProactiveEngine.TriageSuggestion] = []
    @State private var skippedIDs: Set<String> = []
    @State private var moveEditor: DoChoreEditor?
    @State private var isMoving = false
    @State private var comingUp = DatedFactStore.GroupedFacts(overdue: [], next30Days: [], later: [])
    @State private var previewedFact: DatedFact?
    @State private var showingPhonePairing = false
    @State private var suggestedRule: RuleSuggestion?
    @AppStorage("dowse.dismissedPhoneBanner") private var dismissedPhoneBanner = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Inbox")
                        .font(DesignSystem.windowTitleFont)
                    Text("Drop files to index locally, or review suggested folder moves.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add Files…") { pickFiles() }
                Button("Add Folder…") { state.promptAddWatchedFolder() }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)

        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                    .font(.system(size: 20))
                    .foregroundStyle(isDropTargeted ? AnyShapeStyle(DesignSystem.ore) : AnyShapeStyle(.tertiary))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Drop files or folders here to add to Dowse")
                        .font(.system(size: 13, weight: .medium))
                    Text("Files stay where they are. Dowse only reads them.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 74)
            .background(isDropTargeted ? DesignSystem.ore.opacity(0.10) : Color.primary.opacity(0.025))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isDropTargeted ? DesignSystem.ore : DesignSystem.hairline, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
                return true
            }

            if let errorBanner {
                Label(errorBanner, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            if let statusBanner {
                HStack(spacing: 10) {
                    Label(statusBanner, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                    if let parent = lastSingleFileParent {
                        Button("Watch the whole folder") {
                            state.addWatchedFolder(url: parent)
                            lastSingleFileParent = nil
                            self.statusBanner = "Watching \(parent.lastPathComponent)."
                        }
                        .controlSize(.small)
                    }
                }
            }

            if !dismissedPhoneBanner && state.companionServer.devices.isEmpty {
                phoneBanner
            }

            if let rule = suggestedRule {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(DesignSystem.accentText)
                    Text(rule.reason)
                        .font(.system(size: 12.5))
                    Spacer()
                    Button("Review Rule") {
                        let folderName = (rule.destinationFolder as NSString).lastPathComponent
                        let sourceName = rule.sourceFolder.map { ($0 as NSString).lastPathComponent }
                        state.pendingRuleDraft = CompiledRule(
                            id: UUID().uuidString,
                            name: "Move \(rule.fileExtension.uppercased()) files → \(folderName)",
                            sourceFolderContains: sourceName,
                            fileExtension: rule.fileExtension,
                            nameOrTextContains: rule.sharedKeyword,
                            docCategory: rule.docCategory,
                            destinationPath: rule.destinationFolder
                        )
                        NotificationCenter.default.post(name: .dowseOpenRules, object: nil)
                    }
                    .buttonStyle(DesignSystem.PrimaryButtonStyle())
                    .controlSize(.small)
                    Button("Not Now") {
                        RuleSuggestionEngine(database: state.database).dismiss(signature: rule.signature, reason: "not_now")
                        suggestedRule = nil
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    Button("Don't Suggest Again") {
                        RuleSuggestionEngine(database: state.database).dismiss(signature: rule.signature, reason: "dont_suggest")
                        suggestedRule = nil
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(DesignSystem.ore.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DesignSystem.ore.opacity(0.3)))
            }

            if !comingUp.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Coming Up")
                        .font(DesignSystem.sectionLabelFont)
                        .foregroundStyle(.tertiary)
                    comingUpGroup("Overdue", items: comingUp.overdue, tint: .red)
                    comingUpGroup("Next 30 days", items: comingUp.next30Days, tint: DesignSystem.accentText)
                    comingUpGroup("Later", items: comingUp.later, tint: .secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("To review")
                        .font(DesignSystem.sectionLabelFont)
                        .foregroundStyle(.secondary)
                    if !suggestions.isEmpty {
                        Text("\(suggestions.count)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !skippedIDs.isEmpty {
                        Button("Show skipped (\(skippedIDs.count))") {
                            skippedIDs.removeAll()
                            persistSkipped()
                            loadSuggestions()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    }
                }
                if suggestions.isEmpty {
                    Text("Nothing waiting for review.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    LazyVStack(spacing: 6) {
                            ForEach(suggestions) { item in
                                HStack(spacing: 10) {
                                    let visual = FileKindVisuals.iconAndTint(for: item.fileName)
                                    Image(systemName: visual.icon)
                                        .foregroundStyle(visual.tint)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.fileName)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text("\(item.reason) · Move to \(item.suggestedFolder)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button("Skip") {
                                        skip(item)
                                    }
                                    .controlSize(.small)
                                    // Opens the preview, where the name and folder can change.
                                    Button("Review…") {
                                        prepareMove(for: item)
                                    }
                                    .controlSize(.small)
                                }
                                .padding(10)
                                .background(Color.primary.opacity(0.03))
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(DesignSystem.hairline, lineWidth: 1)
                                )
                            }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Watched folders")
                    .font(DesignSystem.sectionLabelFont)
                    .foregroundStyle(.secondary)
                if state.watchedFolders.isEmpty {
                    Text("No folders added yet. Add Downloads, Desktop, or Documents to get started.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.watchedFolders) { folder in
                        HStack {
                            Image(systemName: folder.isUnplugged ? "externaldrive.badge.xmark" : "folder.fill")
                                .foregroundStyle(folder.isUnplugged ? .orange : .secondary)
                            Text(folder.name)
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text(folder.isUnplugged ? "Unplugged" : "Watching")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.03))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        }
        .background(DesignSystem.canvas)
        .onAppear {
            skippedIDs = ProactiveEngine.skippedTriageIDs(database: state.database)
            loadSuggestions()
            loadComingUp()
        }
        .onChange(of: state.searchableCount) { _, _ in
            loadSuggestions()
            loadComingUp()
        }
        .sheet(isPresented: $showingPhonePairing, onDismiss: {
            if state.companionServer.isPairing {
                state.companionServer.cancelPairing()
            }
        }) {
            InboxPhonePairingSheet(controller: state.companionServer) {
                showingPhonePairing = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("dowse.datesUpdated"))) { _ in
            loadComingUp()
            NotificationCenter.default.post(name: Notification.Name("dowse.syncNotifications"), object: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("dowse.openFactPreview"))) { note in
            if let fact = note.object as? DatedFact {
                previewedFact = fact
            }
        }
        .sheet(item: $previewedFact) { fact in
            VStack(spacing: 0) {
                SplitPreviewView(
                    path: fact.path,
                    fileName: fact.fileName,
                    snippet: fact.sentence,
                    pageNumber: fact.pageNumber,
                    onOpen: { NSWorkspace.shared.open(URL(fileURLWithPath: fact.path)) },
                    onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: fact.path)]) }
                )
                Divider()
                HStack {
                    Text("\(fact.kind.label) · \(fact.displayDate)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { previewedFact = nil }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
            }
            .frame(width: 580, height: 520)
        }
        .sheet(isPresented: Binding(get: { moveEditor != nil }, set: { if !$0 { moveEditor = nil } })) {
            DoEditorView(
                editor: $moveEditor,
                errorMessage: errorBanner,
                isRunning: isMoving,
                onChooseDestination: {
                    if let folder = FolderPicker.choose(startingAt: moveEditor?.destination) { moveEditor?.updateDestination(folder) }
                },
                onRun: runMove,
                onCancel: { moveEditor = nil }
            )
            .frame(width: 620, height: 240)
        }
    }

    private func persistSkipped() {
        ProactiveEngine.saveSkippedTriageIDs(skippedIDs, database: state.database)
        state.refreshInboxCount()
    }

    @ViewBuilder
    private func comingUpGroup(_ title: String, items: [DatedFact], tint: Color) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                ForEach(items) { fact in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(fact.fileName)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            let pageText = fact.pageNumber.map { " · Page \($0)" } ?? ""
                            Text("\(fact.kind.label) \(fact.displayDate)\(pageText)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open") {
                            previewedFact = fact
                        }
                        .controlSize(.mini)
                        Menu {
                            Button("Remind tomorrow") {
                                let until = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                                DatedFactStore(database: state.database).snooze(fileID: fact.fileID, kind: fact.kind, isoDate: fact.isoDate, until: until)
                                loadComingUp()
                                syncNotificationsAfterChange()
                            }
                            Button("Remind next week") {
                                let until = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
                                DatedFactStore(database: state.database).snooze(fileID: fact.fileID, kind: fact.kind, isoDate: fact.isoDate, until: until)
                                loadComingUp()
                                syncNotificationsAfterChange()
                            }
                            if let target = fact.parsedDate,
                               let weekBefore = Calendar.current.date(byAdding: .day, value: -7, to: target),
                               weekBefore > Date() {
                                Button("Remind 1 week before") {
                                    DatedFactStore(database: state.database).snooze(fileID: fact.fileID, kind: fact.kind, isoDate: fact.isoDate, until: weekBefore)
                                    loadComingUp()
                                    syncNotificationsAfterChange()
                                }
                            }
                            Divider()
                            Button("Not a Real Date") {
                                DatedFactStore(database: state.database).dismiss(fileID: fact.fileID, kind: fact.kind, isoDate: fact.isoDate, reason: "not_real_date")
                                loadComingUp()
                                syncNotificationsAfterChange()
                            }
                            Button("Hide This Document") {
                                DatedFactStore(database: state.database).dismiss(fileID: fact.fileID, kind: fact.kind, isoDate: fact.isoDate, reason: "hide_document")
                                loadComingUp()
                                syncNotificationsAfterChange()
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { previewedFact = fact }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DesignSystem.hairline))
                }
            }
        }
    }

    private var phoneBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone")
                .font(.system(size: 16))
                .foregroundStyle(DesignSystem.accentText)
            VStack(alignment: .leading, spacing: 1) {
                Text("Use Dowse on your phone")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(state.companionServer.tailscaleIP.isEmpty
                     ? "Search your Mac from anywhere at home."
                     : "Search your Mac from anywhere.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Connect") {
                showingPhonePairing = true
                state.companionServer.startPairing()
            }
            .buttonStyle(DesignSystem.PrimaryButtonStyle())
            .controlSize(.small)
            Button("Not Now") { dismissedPhoneBanner = true }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DesignSystem.hairline))
    }

    private func loadComingUp() {
        let db = state.database
        Task.detached(priority: .utility) {
            let grouped = DatedFactStore(database: db).upcomingGrouped()
            await MainActor.run {
                self.comingUp = grouped
            }
        }
    }

    private func syncNotificationsAfterChange() {
        NotificationCenter.default.post(name: Notification.Name("dowse.syncNotifications"), object: nil)
    }

    private func loadSuggestions() {
        let db = state.database
        let excluded = skippedIDs
        Task.detached(priority: .utility) {
            let items = ProactiveEngine(database: db).inboxTriageSuggestions(limit: 20, excludingIDs: excluded)
            let ruleEngine = RuleSuggestionEngine(database: db)
            let moves = ruleEngine.buildMoveRecords(sinceDays: 30)
            let protected = SafetySettingsStore.protectedFolders(database: db)
            let rule = ruleEngine.suggest(from: moves, protectedFolders: protected)
            await MainActor.run {
                self.suggestions = items
                self.suggestedRule = rule
            }
        }
    }

    private func skip(_ item: ProactiveEngine.TriageSuggestion) {
        skippedIDs.insert(item.fileID)
        persistSkipped()
        suggestions.removeAll { $0.fileID == item.fileID }
    }

    private func prepareMove(for item: ProactiveEngine.TriageSuggestion) {
        errorBanner = nil
        moveEditor = DoChoreEditor(
            verb: "Move",
            destination: URL(fileURLWithPath: (item.suggestedFolder as NSString).expandingTildeInPath, isDirectory: true),
            rows: [.init(sourceURL: URL(fileURLWithPath: item.currentPath), included: true, proposedName: item.fileName)]
        )
    }

    private func runMove() {
        guard let editor = moveEditor, let row = editor.includedRows.first, !isMoving else { return }
        let matchedFileID = suggestions.first(where: { $0.currentPath == row.sourceURL.path })?.fileID
        let suggestedDest = suggestions.first(where: { $0.currentPath == row.sourceURL.path })?.suggestedFolder
        isMoving = true
        Task {
            let folder = editor.destination.lastPathComponent
            let result = await state.run(editor, describedAs: "Move \(row.originalName) to \(folder)")
            isMoving = false
            switch result {
            case .success(let batchID):
                if let fid = matchedFileID, let dest = suggestedDest {
                    SafetySettingsStore.recordSuggestedMoveBatch(
                        batchID: batchID,
                        items: [.init(fileID: fid, destinationFolder: dest)],
                        database: state.database
                    )
                }
                moveEditor = nil
                lastSingleFileParent = nil
                statusBanner = "Moved \(row.originalName) to \(folder). You can undo this in History."
                loadSuggestions()
            case .failure(let error):
                moveEditor?.recalculate()
                errorBanner = error.localizedDescription
            }
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            ingest(urls: panel.urls)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    Task { @MainActor in
                        ingest(urls: [url])
                    }
                }
            }
        }
    }

    private func ingest(urls: [URL]) {
        var addedFiles = 0
        var addedFolders = 0
        lastSingleFileParent = nil
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                state.addWatchedFolder(url: url)
                addedFolders += 1
            } else {
                if state.indexSingleFile(url: url) {
                    addedFiles += 1
                    lastSingleFileParent = url.deletingLastPathComponent()
                }
            }
        }
        let added = addedFiles + addedFolders
        let failed = urls.count - added
        statusBanner = added > 0 ? "Added \(DesignSystem.countString(added, singular: addedFolders == 0 ? "file" : "item"))." : nil
        errorBanner = failed > 0 ? "Couldn’t read \(DesignSystem.countString(failed, singular: "item"))." : nil
    }
}

// MARK: - Deterministic Rules View

struct RulesView: View {
    @ObservedObject var state: DowseAppState
    @State private var rules: [CompiledRule] = []
    @State private var naturalInput = ""
    @State private var draftRule: CompiledRule?
    @State private var editingField: RuleField?
    @State private var preview: RuleReview?
    @State private var editor: DoChoreEditor?
    @State private var runError: String?
    @State private var isRunning = false
    @State private var countTask: Task<Void, Never>?
    @State private var statusText: String?
    @State private var isCompiling = false
    @State private var matchCounts: [String: Int] = [:]
    @State private var draftMatches: [URL] = []
    @State private var draftSkippedProtected = 0
    @State private var previewSkippedMessage: String?

    private struct RuleReview: Identifiable {
        let id = UUID()
        let ruleID: String
        let name: String
    }

    private enum RuleField: String, CaseIterable, Identifiable {
        case source = "Source", kind = "Kind", contains = "Contains", destination = "Destination"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Rules").font(DesignSystem.windowTitleFont)
                Text("Describe a file move once, then run it whenever you like. You always see a preview first.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField("Move PDFs containing invoice from Downloads to Finance", text: $naturalInput)
                    .textFieldStyle(.roundedBorder).onSubmit(compileDraft)
                Button(isCompiling ? "Creating…" : "Create Rule", action: compileDraft)
                    .disabled(isCompiling || naturalInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if let draft = draftRule {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Move files", systemImage: "arrow.right").font(.callout.weight(.semibold))
                        Spacer()
                        Button("Clear") { draftRule = nil; naturalInput = "" }
                        Button("Save Rule") { saveDraft(draft) }
                            .buttonStyle(DesignSystem.PrimaryButtonStyle())
                            .disabled(!validDestination(draft))
                    }
                    HStack(spacing: 7) {
                        ForEach(RuleField.allCases) { field in
                            ruleChip(field, draft: draft)
                        }
                    }
                    if let cat = draft.docCategory, !cat.isEmpty {
                        Label("Document type: \(cat.replacingOccurrences(of: "_", with: " "))", systemImage: "tag")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignSystem.accentText)
                    }
                    if !draftMatches.isEmpty || draftSkippedProtected > 0 {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text("\(DesignSystem.countString(draftMatches.count, singular: "file")) match now")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                if draftSkippedProtected > 0 {
                                    Text("· \(DesignSystem.countString(draftSkippedProtected, singular: "file")) skipped because \(draftSkippedProtected == 1 ? "it is" : "they are") in a protected folder.")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            ForEach(draftMatches.prefix(5), id: \.path) { url in
                                Text(url.lastPathComponent)
                                    .font(DesignSystem.monoFont)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
                .padding(12)
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(DesignSystem.hairline))
            }

            if let statusText {
                Text(statusText)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Text("Saved rules").font(.callout.weight(.semibold))
            if rules.isEmpty {
                ContentUnavailableView("No saved rules", systemImage: "checklist",
                                       description: Text("Type a file move above to create one."))
            } else {
                List(rules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.name).font(.callout.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            let count = matchCounts[rule.id].map { DesignSystem.countString($0, singular: "file") + " match" + ($0 == 1 ? "es" : "") } ?? "Counting…"
                            let lastRun: String = {
                                guard let ts = rule.lastRunAt else { return "Never run" }
                                let when = Date(timeIntervalSince1970: ts).formatted(date: .abbreviated, time: .shortened)
                                let moved = rule.lastRunCount.map { DesignSystem.countString($0, singular: "file") } ?? "0 files"
                                return "Last run \(when) (\(moved))"
                            }()
                            Text("\(count) · \(lastRun)")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Preview…") { runPreview(rule) }.buttonStyle(.bordered)
                        Menu {
                            Button("Edit") { draftRule = rule; statusText = nil }
                            Button("Delete Rule", role: .destructive) { persist(rules.filter { $0.id != rule.id }) }
                        } label: {
                            Label("Rule actions", systemImage: "ellipsis.circle")
                        }.menuStyle(.borderlessButton).labelStyle(.iconOnly)
                    }
                    .padding(.vertical, 4)
                }.listStyle(.inset)
            }
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear {
            loadRules()
            if let pending = state.pendingRuleDraft {
                draftRule = pending
                state.pendingRuleDraft = nil
                statusText = "Review this suggested rule, then press Save Rule."
            }
        }
        .onChange(of: state.pendingRuleDraft) { _, pending in
            if let pending {
                draftRule = pending
                state.pendingRuleDraft = nil
                statusText = "Review this suggested rule, then press Save Rule."
            }
        }
        .task(id: naturalInput) {
            guard !naturalInput.isEmpty else { return }
            let input = naturalInput
            do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
            if let result = RuleCompiler().compileDeterministically(input), !Task.isCancelled {
                draftRule = result
                statusText = nil
            }
        }
        .onChange(of: draftRule) { _, draft in
            guard let draft else {
                draftMatches = []
                draftSkippedProtected = 0
                return
            }
            let db = state.database
            Task.detached(priority: .utility) {
                let res = (try? Self.matchingFiles(for: draft, database: db)) ?? (allowed: [], skippedProtectedCount: 0)
                await MainActor.run {
                    if self.draftRule?.id == draft.id {
                        self.draftMatches = res.allowed
                        self.draftSkippedProtected = res.skippedProtectedCount
                    }
                }
            }
        }
        .sheet(item: $preview) { review in
            VStack(alignment: .leading, spacing: 0) {
                if let msg = previewSkippedMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield")
                            .foregroundStyle(.orange)
                        Text(msg)
                            .font(.callout)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.10))
                    Divider()
                }
                DoEditorView(
                    editor: $editor,
                    errorMessage: runError,
                    isRunning: isRunning,
                    onChooseDestination: {
                        if let folder = FolderPicker.choose(startingAt: editor?.destination) { editor?.updateDestination(folder) }
                    },
                    onRun: { executeRule(review) },
                    onCancel: { preview = nil; previewSkippedMessage = nil }
                )
            }
            .frame(width: 680, height: previewSkippedMessage == nil ? 420 : 460)
        }
        .onDisappear { countTask?.cancel() }
    }

    private func ruleChip(_ field: RuleField, draft: CompiledRule) -> some View {
        Button {
            editingField = field
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(field.rawValue).font(.caption).foregroundStyle(.secondary)
                Text(value(field, in: draft)).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help("Edit \(field.rawValue.lowercased())")
        .popover(isPresented: Binding(get: { editingField == field }, set: { if !$0 { editingField = nil } })) {
            VStack(alignment: .leading, spacing: 10) {
                Text(field.rawValue).font(.headline)
                TextField(field.rawValue, text: Binding(
                    get: { value(field, in: draftRule ?? draft, usePlaceholder: false) },
                    set: { setValue($0, for: field) }
                )).textFieldStyle(.roundedBorder)
                  .onSubmit { editingField = nil }
                if field == .destination {
                    Button("Choose Folder…", action: chooseDestination)
                }
                Button("Done") { editingField = nil }.keyboardShortcut(.defaultAction)
            }.padding(16).frame(width: 280)
        }
    }

    private func value(_ field: RuleField, in draft: CompiledRule, usePlaceholder: Bool = true) -> String {
        switch field {
        case .source: draft.sourceFolderContains ?? (usePlaceholder ? "Any folder" : "")
        case .kind: draft.fileExtension ?? (usePlaceholder ? "Any type" : "")
        case .contains: draft.nameOrTextContains ?? (usePlaceholder ? "Any text" : "")
        case .destination: (draft.destinationPath as NSString).abbreviatingWithTildeInPath
        }
    }

    private func setValue(_ value: String, for field: RuleField) {
        let match = value.isEmpty ? nil : value
        switch field {
        case .source: draftRule?.sourceFolderContains = match
        case .kind: draftRule?.fileExtension = match
        case .contains: draftRule?.nameOrTextContains = match
        case .destination: draftRule?.destinationPath = (value as NSString).expandingTildeInPath
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Choose Folder"
        if panel.runModal() == .OK, let url = panel.url {
            draftRule?.destinationPath = url.path
            editingField = nil
        }
    }

    private func compileDraft() {
        let input = naturalInput
        guard !isCompiling, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isCompiling = true
        Task {
            let result = await RuleCompiler().compile(input)
            isCompiling = false
            guard input == naturalInput else { return }
            if let result {
                draftRule = result
                statusText = nil
            } else {
                statusText = "Try describing a file type, source folder, and destination."
            }
        }
    }

    private func loadRules() {
        guard let json = try? state.database.setting(forKey: "savedRulesJSON"),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([CompiledRule].self, from: data) else { return }
        rules = decoded
        refreshMatchCounts()
    }

    private nonisolated static func matchingFiles(for rule: CompiledRule, database: BrainDatabase) throws -> (allowed: [URL], skippedProtectedCount: Int) {
        let destination = URL(fileURLWithPath: rule.destinationPath, isDirectory: true).standardizedFileURL
        let protectedFolders = SafetySettingsStore.protectedFolders(database: database)
        let candidates: [URL] = try database.queue.read { db in
            let term = rule.nameOrTextContains ?? ""
            let cat = rule.docCategory ?? ""
            let rows = try Row.fetchAll(db, sql: """
                SELECT current_path, file_extension FROM files f
                WHERE is_deleted = 0
                  AND (
                      ? = '' OR instr(lower(file_name), lower(?)) > 0 OR EXISTS (
                          SELECT 1 FROM chunks c WHERE c.file_id = f.id AND instr(lower(c.text_content), lower(?)) > 0
                      )
                  )
                  AND (
                      ? = '' OR EXISTS (
                          SELECT 1 FROM file_entities fe WHERE fe.file_id = f.id AND fe.entity_type = 'doc_type' AND fe.category = ?
                      )
                  )
                ORDER BY current_path
                """, arguments: [term, term, term, cat, cat])
            return rows.compactMap { row in
                let ext: String? = row["file_extension"]
                let path: String = row["current_path"]
                let url = URL(fileURLWithPath: path).standardizedFileURL
                if let expected = rule.fileExtension, ext?.caseInsensitiveCompare(expected) != .orderedSame { return nil }
                if let source = rule.sourceFolderContains,
                   !url.deletingLastPathComponent().pathComponents.contains(where: { $0.caseInsensitiveCompare(source) == .orderedSame }) { return nil }
                if url.deletingLastPathComponent().path == destination.path { return nil }
                return url
            }
        }
        var allowed: [URL] = []
        var skipped = 0
        for url in candidates {
            if !protectedFolders.isEmpty && CleanupSafety.isProtected(path: url.path, protectedFolders: protectedFolders) {
                skipped += 1
            } else {
                allowed.append(url)
            }
        }
        return (allowed, skipped)
    }

    /// Searching file text for each rule can take a moment on a large library, so it never
    /// runs on the main thread.
    private func refreshMatchCounts() {
        countTask?.cancel()
        let rules = rules
        let database = state.database
        countTask = Task {
            for rule in rules {
                let count = await Task.detached(priority: .utility) {
                    (try? Self.matchingFiles(for: rule, database: database).allowed.count) ?? 0
                }.value
                guard !Task.isCancelled else { return }
                matchCounts[rule.id] = count
            }
        }
    }

    private func validDestination(_ rule: CompiledRule) -> Bool {
        rule.destinationPath.trimmingCharacters(in: .whitespaces).hasPrefix("/")
    }

    private func saveDraft(_ draft: CompiledRule) {
        var record = draft
        record.fileExtension = normalized(record.fileExtension)?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        if record.fileExtension == "" { record.fileExtension = nil }
        record.sourceFolderContains = normalized(record.sourceFolderContains)
        record.nameOrTextContains = normalized(record.nameOrTextContains)
        let destination = URL(fileURLWithPath: record.destinationPath, isDirectory: true).standardizedFileURL
        record.destinationPath = destination.path
        let target = destination.lastPathComponent.isEmpty ? destination.path : destination.lastPathComponent
        let kind = record.fileExtension.map { $0.uppercased() + " files" } ?? "files"
        let scope = record.sourceFolderContains.map { " from \($0)" } ?? ""
        let filter = record.nameOrTextContains.map { " containing “\($0)”" } ?? ""
        record.name = "Move \(kind)\(filter)\(scope) → \(target)"
        guard record.fileExtension != nil || record.sourceFolderContains != nil || record.nameOrTextContains != nil else {
            statusText = "Give the rule a file type, source, or text match."
            return
        }
        let updated = rules.contains { $0.id == record.id }
            ? rules.map { $0.id == record.id ? record : $0 }
            : rules + [record]
        if persist(updated) {
            draftRule = nil
            naturalInput = ""
            statusText = "Saved rule."
        }
    }

    private func normalized(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    @discardableResult
    private func persist(_ updated: [CompiledRule]) -> Bool {
        do {
            let data = try JSONEncoder().encode(updated)
            try state.database.setSetting(String(decoding: data, as: UTF8.self), forKey: "savedRulesJSON")
            rules = updated
            refreshMatchCounts()
            return true
        } catch {
            statusText = "Couldn’t save rules. \(error.localizedDescription)"
            return false
        }
    }

    private func runPreview(_ rule: CompiledRule) {
        let destination = URL(fileURLWithPath: rule.destinationPath, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            statusText = "The destination is a file, not a folder. Edit this rule to choose a folder."
            return
        }
        let database = state.database
        statusText = "Finding matching files…"
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try Self.matchingFiles(for: rule, database: database)
                }.value
                if result.allowed.isEmpty {
                    if result.skippedProtectedCount > 0 {
                        statusText = "\(DesignSystem.countString(result.skippedProtectedCount, singular: "file")) skipped because \(result.skippedProtectedCount == 1 ? "it is" : "they are") in a protected folder."
                    } else {
                        statusText = "No indexed files match this rule."
                    }
                    return
                }
                let plan = ChorePlan.move(files: result.allowed, destination: destination)
                editor = DoChoreEditor(plan: plan, preview: try state.choreExecutor.preview(plan))
                runError = nil
                if result.skippedProtectedCount > 0 {
                    let msg = "\(DesignSystem.countString(result.skippedProtectedCount, singular: "file")) skipped because \(result.skippedProtectedCount == 1 ? "it is" : "they are") in a protected folder."
                    previewSkippedMessage = msg
                    statusText = msg
                } else {
                    previewSkippedMessage = nil
                    statusText = nil
                }
                preview = RuleReview(ruleID: rule.id, name: rule.name)
            } catch {
                statusText = "Couldn’t prepare the preview. \(error.localizedDescription)"
            }
        }
    }

    private func executeRule(_ review: RuleReview) {
        guard let current = editor, !isRunning else { return }
        // Re-check protected folders right before the action runs in case settings changed.
        let protected = SafetySettingsStore.protectedFolders(database: state.database)
        var checkedEditor = current
        var skippedNow = 0
        for idx in checkedEditor.rows.indices where checkedEditor.rows[idx].included {
            if !protected.isEmpty && CleanupSafety.isProtected(path: checkedEditor.rows[idx].sourceURL.path, protectedFolders: protected) {
                checkedEditor.rows[idx].included = false
                skippedNow += 1
            }
        }
        if skippedNow > 0 {
            checkedEditor.recalculate()
            editor = checkedEditor
            statusText = "\(DesignSystem.countString(skippedNow, singular: "file")) skipped because \(skippedNow == 1 ? "it is" : "they are") in a protected folder."
            if checkedEditor.includedRows.isEmpty {
                preview = nil
                return
            }
        }
        isRunning = true
        Task {
            let result = await state.run(checkedEditor, describedAs: "Rule: \(review.name)")
            isRunning = false
            switch result {
            case .success:
                preview = nil
                persist(rules.map { rule in
                    guard rule.id == review.ruleID else { return rule }
                    var copy = rule
                    copy.lastRunAt = Date().timeIntervalSince1970
                    copy.lastRunCount = checkedEditor.includedCount
                    return copy
                })
                let suffix = skippedNow > 0 ? " (\(skippedNow) protected skipped)" : ""
                statusText = "Moved \(DesignSystem.countString(checkedEditor.includedCount, singular: "file"))\(suffix). You can undo this in History."
            case .failure(let error):
                editor?.recalculate()
                runError = error.localizedDescription
            }
        }
    }
}

/// Observes `CompanionServerController` directly so pairing state updates reliably.
/// Shows "Connected" for ~2 seconds after pairing succeeds, then closes automatically.
private struct InboxPhonePairingSheet: View {
    @ObservedObject var controller: CompanionServerController
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let name = controller.justConnectedDeviceName {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.green)
                    Text("Connected to \(name)")
                        .font(.headline)
                    Text("Closing automatically…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PhonePairingView(
                    controller: controller,
                    compactForOnboarding: true,
                    onDone: onClose
                )
            }
        }
        .padding(16)
        .frame(width: 440, height: 480)
        .background(DesignSystem.canvas)
        .task(id: controller.justConnectedDeviceName) {
            guard controller.justConnectedDeviceName != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled {
                onClose()
            }
        }
    }
}
