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
        let instBytes = findings.redundantInstallers.reduce(Int64(0)) { $0 + $1.byteSize }
        let shotBytes = findings.oldScreenshots.reduce(Int64(0)) { $0 + $1.byteSize }
        return [
            CleanupTile(id: "duplicates", title: "Duplicates", detail: "\(findings.duplicateGroups.count) · \(Self.formatBytes(dupBytes))"),
            CleanupTile(id: "near", title: "Near-duplicates", detail: "\(findings.nearDuplicates.count) suggestions"),
            CleanupTile(id: "installers", title: "Old installers", detail: "\(findings.redundantInstallers.count) · \(Self.formatBytes(instBytes))"),
            CleanupTile(id: "screenshots", title: "Old screenshots", detail: "\(findings.oldScreenshots.count) · \(Self.formatBytes(shotBytes))")
        ]
    }

    private var currentFiles: [(file: CleanupAnalyzer.CleanupFile, detail: String)] {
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
        let lookup = Dictionary(uniqueKeysWithValues: currentFiles.map { ($0.file.path, $0.file.byteSize) })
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
                    let subLabel = parts.count >= 2 ? parts[0] : (tile.id == "near" ? "suggestions" : "")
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
                    Image(systemName: "sparkles")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text(findings == nil ? "Press Rescan to inspect indexed files." : "All clear in this category.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selectedTileID == "duplicates", let findings {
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
                                .foregroundStyle(DesignSystem.accentText)
                        }
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(group.files) { file in
                                let isKept = file.path == kept?.path
                                let isSelected = selectedPaths.contains(file.path)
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
                                                    if checked { selectedPaths.insert(file.path) }
                                                    else { selectedPaths.remove(file.path) }
                                                }
                                            ))
                                            .toggleStyle(.checkbox)
                                            .labelsHidden()
                                            .accessibilityLabel("Select \(file.fileName) for Trash")
                                            Button("Keep this") {
                                                let prevKept = kept?.path
                                                keeperOverrides[group.sha256] = file.path
                                                selectedPaths.remove(file.path)
                                                if let prevKept, prevKept != file.path {
                                                    selectedPaths.insert(prevKept)
                                                }
                                            }
                                            .controlSize(.mini)
                                        }
                                        Spacer()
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
                                    Text(Date(timeIntervalSince1970: file.modifiedAt), format: .dateTime.year().month().day())
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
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
                List(currentFiles, id: \.file.id) { item in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { selectedPaths.contains(item.file.path) },
                            set: { checked in
                                if checked { selectedPaths.insert(item.file.path) }
                                else { selectedPaths.remove(item.file.path) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .accessibilityLabel("Select \(item.file.fileName)")

                        let visual = FileKindVisuals.iconAndTint(for: item.file.fileName)
                        Image(systemName: visual.icon)
                            .foregroundStyle(visual.tint)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.file.fileName)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                            Text("\(item.detail) · \((item.file.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                                .font(DesignSystem.monoFont)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer()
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
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }

            Divider().overlay(DesignSystem.hairline)

            // Footer
            HStack {
                Text("\(DesignSystem.countString(selectedPaths.count, singular: "file")) selected · \(Self.formatBytes(selectedBytes)) · Trash only, undoable")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                if !currentFiles.isEmpty && selectedTileID != "near" {
                    Button(selectedPaths.count == currentFiles.count ? "Deselect All" : "Select All") {
                        if selectedPaths.count == currentFiles.count {
                            selectedPaths.removeAll()
                        } else {
                            selectedPaths = Set(currentFiles.map(\.file.path))
                        }
                    }
                }
                Button("Move \(Self.formatBytes(selectedBytes)) to Trash") {
                    trashReview = selectedPaths.sorted()
                    reviewingTrash = true
                }
                .buttonStyle(DesignSystem.OreButtonStyle())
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
            let result = try? CleanupAnalyzer(database: db).analyze()
            await MainActor.run {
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
        let plans = selection.map { TrashPlan(source: URL(fileURLWithPath: $0)) }
        guard !plans.isEmpty else { return }
        do {
            let batchID = try state.ledger.executeTrash(plans, intentDescription: "Cleanup: Move \(DesignSystem.countString(plans.count, singular: "file")) to Trash")
            undoBatchID = batchID
            undoStripText = "Moved \(DesignSystem.countString(plans.count, singular: "file")) to Trash."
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
    @State private var viewMode: ViewMode = .grid
    @State private var items: [LibraryItem] = []
    @State private var selectedItem: LibraryItem?
    @State private var copiedToast = false
    @State private var pageSize = 120
    @State private var hasMorePages = false
    @State private var isLoading = false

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
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library")
                        .font(DesignSystem.windowTitleFont)
                    Text("\(DesignSystem.countString(items.count, singular: "file")) in \(spaces.first(where: { $0.id == selectedSpaceID })?.name ?? "Library")")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Search text, filename…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                Picker("View", selection: $viewMode) {
                    Image(systemName: "square.grid.2x2").tag(ViewMode.grid)
                    Image(systemName: "list.bullet").tag(ViewMode.list)
                }
                .pickerStyle(.segmented)
                .frame(width: 76)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Smart Spaces strip (mymind-inspired dynamic collections)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(spaces) { space in
                        let active = selectedSpaceID == space.id
                        Button {
                            selectedSpaceID = space.id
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
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }

            Divider().overlay(DesignSystem.hairline)

            HSplitView {
                Group {
                    if viewMode == .grid {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 12)], spacing: 12) {
                                ForEach(items) { item in
                                    LibraryCardView(item: item, isSelected: selectedItem?.id == item.id)
                                        .onTapGesture { selectedItem = item }
                                        .onTapGesture(count: 2) { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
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
                            List(items, selection: Binding(
                                get: { selectedItem?.id },
                                set: { id in selectedItem = items.first { $0.id == id } }
                            )) { item in
                                let visual = FileKindVisuals.iconAndTint(for: item.fileName)
                                HStack(spacing: 10) {
                                    Image(systemName: visual.icon)
                                        .foregroundStyle(visual.tint)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.fileName)
                                            .font(.system(size: 13, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(item.previewText ?? (item.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if item.isICloudOffloaded {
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
                .frame(minWidth: 360)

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
                    .frame(minWidth: 280)
                } else {
                    Text("Select a file to preview")
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(DesignSystem.canvas)
        .onAppear {
            spaces = SmartSpaceStore.all(database: state.database)
            reload()
        }
        .onChange(of: selectedSpaceID) { _, _ in reload() }
        .onChange(of: searchText) { _, _ in reload() }
        .onChange(of: state.searchableCount) { _, _ in reload() }
        .onChange(of: selectedItem?.id) { _, _ in copiedToast = false }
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

    private func reload() {
        let activeSpace = spaces.first(where: { $0.id == selectedSpaceID }) ?? SmartSpace.builtIns[0]
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let unified = state.unifiedSearch
        let limit = pageSize
        let space = activeSpace
        isLoading = true
        Task {
            let page = (try? await unified.browseLibrary(space: space, query: query, offset: 0, limit: limit)) ?? (hits: [], hasMore: false)
            let mapped = page.hits.map { hit in
                LibraryItem(
                    id: hit.fileID,
                    fileName: hit.fileName,
                    path: hit.path,
                    ext: hit.ext,
                    byteSize: hit.byteSize,
                    modifiedAt: hit.modifiedAt,
                    previewText: hit.snippet.isEmpty ? nil : hit.snippet,
                    isICloudOffloaded: UnifiedSearch.isICloudOffloaded(path: hit.path)
                )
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
                        .frame(height: 108)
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
    @State private var pendingMove: PendingMove?

    private struct PendingMove: Identifiable {
        let id = UUID()
        let suggestion: ProactiveEngine.TriageSuggestion
        let destinationFolder: URL
        let willCreateFolder: Bool
        let hasNameConflict: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
                    .buttonStyle(.borderedProminent)
            }

            HStack(spacing: 12) {
                Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                    .font(.system(size: 20))
                    .foregroundStyle(isDropTargeted ? AnyShapeStyle(DesignSystem.ore) : AnyShapeStyle(.tertiary))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Drop files or folders here to add to Dowse")
                        .font(.system(size: 13, weight: .medium))
                    Text("Files stay in place. Single files are indexed without watching their folder.")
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

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("To review")
                        .font(DesignSystem.sectionLabelFont)
                        .foregroundStyle(.tertiary)
                    if !suggestions.isEmpty {
                        Text("\(suggestions.count)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DesignSystem.accentText)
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
                    ScrollView {
                        VStack(spacing: 6) {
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
                                        Text("\(item.reason) · → \(item.suggestedFolder)")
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
                                    Button("Edit…") {
                                        editDestination(for: item)
                                    }
                                    .controlSize(.small)
                                    Button("Accept") {
                                        prepareMove(for: item, destinationPath: (item.suggestedFolder as NSString).expandingTildeInPath)
                                    }
                                    .buttonStyle(DesignSystem.OreButtonStyle())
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
                    .frame(maxHeight: 240)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Watched folders")
                    .font(DesignSystem.sectionLabelFont)
                    .foregroundStyle(.tertiary)
                if state.watchedFolders.isEmpty {
                    Text("No folders added yet. Add Downloads, Desktop, or Documents to get started.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.watchedFolders) { folder in
                        HStack {
                            Image(systemName: folder.isUnplugged ? "externaldrive.badge.xmark" : "folder.fill")
                                .foregroundStyle(folder.isUnplugged ? .orange : DesignSystem.ore)
                            Text(folder.name)
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text(folder.isUnplugged ? "Unplugged" : "Watching")
                                .font(DesignSystem.monoFont)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.03))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear {
            loadSkipped()
            loadSuggestions()
        }
        .onChange(of: state.searchableCount) { _, _ in loadSuggestions() }
        .sheet(item: $pendingMove) { move in
            VStack(alignment: .leading, spacing: 14) {
                Text("Review move")
                    .font(.title3.weight(.semibold))
                VStack(alignment: .leading, spacing: 6) {
                    Text(move.suggestion.fileName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("From: \((move.suggestion.currentPath as NSString).abbreviatingWithTildeInPath)")
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text("To: \(move.destinationFolder.appendingPathComponent(move.suggestion.fileName).path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                if move.willCreateFolder {
                    Label("Destination folder does not exist yet and will be created.", systemImage: "folder.badge.plus")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                }
                if move.hasNameConflict {
                    Label("A file with this name already exists there. Move cancelled to avoid overwriting.", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { pendingMove = nil }.keyboardShortcut(.cancelAction)
                    Button("Move 1 file") {
                        executeMove(move)
                    }
                    .buttonStyle(DesignSystem.OreButtonStyle())
                    .disabled(move.hasNameConflict)
                }
            }
            .padding(20)
            .frame(width: 520)
        }
    }

    private func loadSkipped() {
        guard let json = try? state.database.setting(forKey: "skippedTriageIDsJSON"),
              let data = json.data(using: .utf8),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return }
        skippedIDs = Set(ids)
    }

    private func persistSkipped() {
        if let data = try? JSONEncoder().encode(Array(skippedIDs).sorted()) {
            try? state.database.setSetting(String(decoding: data, as: UTF8.self), forKey: "skippedTriageIDsJSON")
        }
    }

    private func loadSuggestions() {
        let db = state.database
        let excluded = skippedIDs
        Task.detached(priority: .utility) {
            let items = ProactiveEngine(database: db).inboxTriageSuggestions(limit: 20, excludingIDs: excluded)
            await MainActor.run {
                self.suggestions = items
            }
        }
    }

    private func skip(_ item: ProactiveEngine.TriageSuggestion) {
        skippedIDs.insert(item.fileID)
        persistSkipped()
        suggestions.removeAll { $0.fileID == item.fileID }
    }

    private func editDestination(for item: ProactiveEngine.TriageSuggestion) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        prepareMove(for: item, destinationPath: url.path)
    }

    private func prepareMove(for item: ProactiveEngine.TriageSuggestion, destinationPath: String) {
        errorBanner = nil
        let destURL = URL(fileURLWithPath: destinationPath, isDirectory: true).standardizedFileURL
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: destURL.path, isDirectory: &isDir)
        if exists && !isDir.boolValue {
            errorBanner = "Destination is a file, not a folder."
            return
        }
        let targetFile = destURL.appendingPathComponent(item.fileName)
        let conflict = FileManager.default.fileExists(atPath: targetFile.path)
        pendingMove = PendingMove(
            suggestion: item,
            destinationFolder: destURL,
            willCreateFolder: !exists,
            hasNameConflict: conflict
        )
    }

    private func executeMove(_ move: PendingMove) {
        pendingMove = nil
        errorBanner = nil
        do {
            if move.willCreateFolder {
                try FileManager.default.createDirectory(at: move.destinationFolder, withIntermediateDirectories: true)
            }
            let plan = ChorePlan.move(
                files: [URL(fileURLWithPath: move.suggestion.currentPath)],
                destination: move.destinationFolder
            )
            let batchID = try state.choreExecutor.execute(
                plan,
                intentDescription: "Moved \(move.suggestion.fileName) to \(move.destinationFolder.lastPathComponent)"
            )
            state.lastBatchID = batchID
            statusBanner = "Moved \(move.suggestion.fileName) to \(move.destinationFolder.lastPathComponent). Undo from History."
            suggestions.removeAll { $0.fileID == move.suggestion.fileID }
        } catch {
            errorBanner = "Couldn’t move \(move.suggestion.fileName): \(error.localizedDescription)"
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
        if addedFiles > 0 && addedFolders == 0 {
            statusBanner = "Added \(DesignSystem.countString(addedFiles, singular: "file")) only."
        } else {
            let total = addedFiles + addedFolders
            statusBanner = "Added \(DesignSystem.countString(total, singular: "item")) for local indexing."
        }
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
    @State private var statusText: String?
    @State private var isCompiling = false
    @State private var matchCounts: [String: Int] = [:]

    private struct RuleReview: Identifiable {
        let id = UUID()
        let ruleID: String
        let name: String
        let destination: URL
        let willCreateDestination: Bool
        let plan: ChorePlan
        let preview: ChorePreview
    }

    private enum RuleField: String, CaseIterable, Identifiable {
        case source = "Source", kind = "Kind", contains = "Contains", destination = "Destination"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Rules").font(DesignSystem.windowTitleFont)
                Text("Describe a file move. Review the rule, then dry run it against your index.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField("Move PDFs containing invoice from Downloads to Finance", text: $naturalInput)
                    .textFieldStyle(.roundedBorder).onSubmit(compileDraft)
                Button(isCompiling ? "Compiling…" : "Compile Rule", action: compileDraft)
                    .disabled(isCompiling || naturalInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if let draft = draftRule {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Move files", systemImage: "arrow.right").font(.callout.weight(.semibold))
                        Spacer()
                        Button("Clear") { draftRule = nil; naturalInput = "" }
                        Button("Save Rule") { saveDraft(draft) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!validDestination(draft))
                    }
                    HStack(spacing: 7) {
                        ForEach(RuleField.allCases) { field in
                            ruleChip(field, draft: draft)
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
                                       description: Text("Compile a file move to create one."))
            } else {
                List(rules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.name).font(.callout.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            let count = matchCounts[rule.id] ?? 0
                            let lastRun: String = {
                                guard let ts = rule.lastRunAt else { return "Never run" }
                                let when = Date(timeIntervalSince1970: ts).formatted(date: .abbreviated, time: .shortened)
                                let moved = rule.lastRunCount.map { DesignSystem.countString($0, singular: "file") } ?? "0 files"
                                return "Last run \(when) (\(moved))"
                            }()
                            Text("\(DesignSystem.countString(count, singular: "match")) · \(lastRun) · \((rule.destinationPath as NSString).abbreviatingWithTildeInPath)")
                                .font(DesignSystem.monoFont)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Dry Run") { runPreview(rule) }.buttonStyle(.bordered)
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
        .onAppear(perform: loadRules)
        .task(id: naturalInput) {
            guard !naturalInput.isEmpty else { return }
            let input = naturalInput
            do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
            if let result = RuleCompiler().compileDeterministically(input), !Task.isCancelled {
                draftRule = result
                statusText = nil
            }
        }
        .sheet(item: $preview) { review in
            VStack(alignment: .leading, spacing: 0) {
                if review.willCreateDestination {
                    Label("Will create folder: \((review.destination.path as NSString).abbreviatingWithTildeInPath)", systemImage: "folder.badge.plus")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }
                DoPreviewView(
                    preview: review.preview,
                    errorMessage: nil,
                    isRunning: false,
                    onRun: { executeRule(review) },
                    onCancel: { preview = nil },
                    runTitle: review.willCreateDestination ? "Create Folder & Move" : "Apply with Undo"
                )
            }
            .frame(width: 660)
        }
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

    private func matchingFiles(for rule: CompiledRule) throws -> [URL] {
        let destination = URL(fileURLWithPath: rule.destinationPath, isDirectory: true).standardizedFileURL
        return try state.database.queue.read { db in
            let term = rule.nameOrTextContains ?? ""
            let rows = try Row.fetchAll(db, sql: """
                SELECT current_path, file_extension FROM files f
                WHERE is_deleted = 0 AND (
                    ? = '' OR instr(lower(file_name), lower(?)) > 0 OR EXISTS (
                        SELECT 1 FROM chunks c WHERE c.file_id = f.id AND instr(lower(c.text_content), lower(?)) > 0
                    )
                ) ORDER BY current_path
                """, arguments: [term, term, term])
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
    }

    private func refreshMatchCounts() {
        var counts: [String: Int] = [:]
        for rule in rules {
            counts[rule.id] = (try? matchingFiles(for: rule).count) ?? 0
        }
        matchCounts = counts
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
            return true
        } catch {
            statusText = "Couldn’t save rules. \(error.localizedDescription)"
            return false
        }
    }

    private func runPreview(_ rule: CompiledRule) {
        let destination = URL(fileURLWithPath: rule.destinationPath, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory)
        if exists && !isDirectory.boolValue {
            statusText = "The destination path is a file, not a folder. Edit this rule to choose a folder."
            return
        }
        do {
            let matches = try matchingFiles(for: rule)
            guard !matches.isEmpty else {
                statusText = "No indexed files match this rule."
                return
            }
            let plan = ChorePlan.move(files: matches, destination: destination)
            preview = RuleReview(
                ruleID: rule.id,
                name: rule.name,
                destination: destination,
                willCreateDestination: !exists,
                plan: plan,
                preview: try state.choreExecutor.preview(plan)
            )
            statusText = nil
        } catch {
            statusText = "Couldn’t prepare the dry run. \(error.localizedDescription)"
        }
    }

    private func executeRule(_ review: RuleReview) {
        defer { preview = nil }
        do {
            if review.willCreateDestination {
                try FileManager.default.createDirectory(at: review.destination, withIntermediateDirectories: true)
            }
            state.lastBatchID = try state.choreExecutor.execute(review.plan, intentDescription: "Rule: \(review.name)")
            let nowTs = Date().timeIntervalSince1970
            let updated = rules.map { rule -> CompiledRule in
                guard rule.id == review.ruleID else { return rule }
                var copy = rule
                copy.lastRunAt = nowTs
                copy.lastRunCount = review.preview.rows.count
                return copy
            }
            persist(updated)
            refreshMatchCounts()
            statusText = "Moved \(DesignSystem.countString(review.preview.rows.count, singular: "file")). Undo from History."
        } catch {
            statusText = "\(error.localizedDescription) Check History for any completed changes."
        }
    }
}
