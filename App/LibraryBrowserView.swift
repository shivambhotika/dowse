import SwiftUI
import AppKit
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers
import Engine
import AppUI
import DesignSystem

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

    private func viewModeButton(_ mode: ViewMode, icon: String, name: String) -> some View {
        let active = viewMode == mode
        return Button { viewMode = mode } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 20)
                .foregroundStyle(active ? DesignSystem.accentText : .secondary)
                .background(active ? DesignSystem.ore.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(active ? .isSelected : [])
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
                        .font(DesignSystem.pageTitleFont)
                        .accessibilityAddTraits(.isHeader)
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
                        Button {
                            state.toggleHideFromAI(fileID: sel.id)
                        } label: {
                            if state.isHiddenFromAI(fileID: sel.id) {
                                Label("Hide from AI Tools", systemImage: "checkmark")
                            } else {
                                Text("Hide from AI Tools")
                            }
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
                // A system segmented control always uses the Mac's own accent colour, often blue.
                HStack(spacing: 2) {
                    viewModeButton(.grid, icon: "square.grid.2x2", name: "Grid")
                    viewModeButton(.list, icon: "list.bullet", name: "List")
                }
                .padding(2)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
            // Fades at the edge, so a small window shows there is more to scroll to.
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                }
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

            // The preview stays narrow so the files keep at least two columns.
            ListAndDetail(share: 0.36, limits: 260...420, list: {
                Group {
                    if items.isEmpty {
                        emptyState
                    } else if viewMode == .grid {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 146, maximum: 220), spacing: 12)], spacing: 12) {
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
                                            Button {
                                                state.toggleHideFromAI(fileID: item.id)
                                            } label: {
                                                if state.isHiddenFromAI(fileID: item.id) {
                                                    Label("Hide from AI Tools", systemImage: "checkmark")
                                                } else {
                                                    Text("Hide from AI Tools")
                                                }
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
                                HStack(spacing: 10) {
                                    FileThumbnail(path: item.path, fileName: item.fileName, size: 30, isOffloaded: item.isICloudOffloaded || !item.isAvailable)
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
                                        Button {
                                            state.toggleHideFromAI(fileID: item.id)
                                        } label: {
                                            if state.isHiddenFromAI(fileID: item.id) {
                                                Label("Hide from AI Tools", systemImage: "checkmark")
                                            } else {
                                                Text("Hide from AI Tools")
                                            }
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
                            .scrollContentBackground(.hidden)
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
            }, detail: selectedItem.map { selected in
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
            })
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
        .onChange(of: items.map(\.id), initial: true) { _, ids in state.refreshHiddenFromAI(for: ids) }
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
                                try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND +is_deleted = 0 LIMIT 1", arguments: [path])
                            }) {
                                state.addToShelf(fileID: fid)
                            } else if state.indexSingleFile(url: url),
                                      let newID = try? state.database.queue.read({ db in
                                          try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND +is_deleted = 0 LIMIT 1", arguments: [path])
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
                            try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND +is_deleted = 0 LIMIT 1", arguments: [path])
                        }
                        if let fid = foundID {
                            state.addToShelf(fileID: fid)
                            shelfItems = FileShelfStore(database: state.database).resolvedItems()
                        } else if state.indexSingleFile(url: url),
                                  let newID = try? state.database.queue.read({ db in
                                      try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND +is_deleted = 0 LIMIT 1", arguments: [path])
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
        let chunks = ((try? state.database.queue.read { db in
            try String.fetchAll(db, sql: "SELECT text_content FROM chunks WHERE file_id = ? ORDER BY chunk_index", arguments: [file.id])
        }) ?? []).map(ImageDetails.readable).filter { !$0.isEmpty }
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
                    // Drawn over a clear shape: a wide picture must not make its card wider.
                    // Documents start at the top; a centred crop shows blank paper.
                    Color.clear
                        .frame(height: 108)
                        .overlay(alignment: .top) { Image(nsImage: thumbnail).resizable().scaledToFill() }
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
            thumbnail = await FileThumbnailLoader.image(for: item.path)
        }
    }
}

