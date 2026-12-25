import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Engine
import AppUI
import DesignSystem

/// Suggested moves for new files. Home shows the first few and Downloads shows all of them.
/// Every move goes through the same preview and the same undoable ledger as the rest of the app.
@MainActor
final class TriageModel: ObservableObject {
    let state: DowseAppState
    @Published private(set) var suggestions: [ProactiveEngine.TriageSuggestion] = []
    @Published private(set) var suggestedRule: RuleSuggestion?
    @Published private(set) var skippedIDs: Set<String> = []
    @Published private(set) var isLoaded = false
    @Published private(set) var isMoving = false
    @Published var moveEditor: DoChoreEditor?
    @Published var message: String?
    @Published var error: String?

    init(state: DowseAppState) { self.state = state }

    static func folderName(_ item: ProactiveEngine.TriageSuggestion) -> String {
        let parts = (item.suggestedFolder as NSString).pathComponents.filter { $0 != "~" && $0 != "/" }
        return parts.suffix(2).joined(separator: ", ")
    }

    func load() {
        skippedIDs = ProactiveEngine.skippedTriageIDs(database: state.database)
        let db = state.database
        let excluded = skippedIDs
        Task.detached(priority: .utility) {
            let items = ProactiveEngine(database: db).inboxTriageSuggestions(limit: 99, excludingIDs: excluded)
            let engine = RuleSuggestionEngine(database: db)
            let rule = engine.suggest(from: engine.buildMoveRecords(sinceDays: 30),
                                      protectedFolders: SafetySettingsStore.protectedFolders(database: db))
            await MainActor.run {
                self.suggestions = items
                self.suggestedRule = rule
                self.isLoaded = true
            }
        }
    }

    func skip(_ item: ProactiveEngine.TriageSuggestion) {
        skippedIDs.insert(item.fileID)
        suggestions.removeAll { $0.fileID == item.fileID }
        saveSkipped()
    }

    func showSkipped() {
        skippedIDs.removeAll()
        saveSkipped()
        load()
    }

    private func saveSkipped() {
        ProactiveEngine.saveSkippedTriageIDs(skippedIDs, database: state.database)
        state.refreshInboxCount()
    }

    func dismissRule(_ rule: RuleSuggestion, forever: Bool) {
        RuleSuggestionEngine(database: state.database).dismiss(signature: rule.signature, reason: forever ? "dont_suggest" : "not_now")
        suggestedRule = nil
    }

    func reviewRule(_ rule: RuleSuggestion) {
        let folder = (rule.destinationFolder as NSString).lastPathComponent
        state.pendingRuleDraft = CompiledRule(
            id: UUID().uuidString,
            name: "Move \(rule.fileExtension.uppercased()) files → \(folder)",
            sourceFolderContains: rule.sourceFolder.map { ($0 as NSString).lastPathComponent },
            fileExtension: rule.fileExtension,
            nameOrTextContains: rule.sharedKeyword,
            docCategory: rule.docCategory,
            destinationPath: rule.destinationFolder
        )
        NotificationCenter.default.post(name: .dowseOpenRules, object: nil)
    }

    func prepareMove(for item: ProactiveEngine.TriageSuggestion) {
        error = nil
        moveEditor = DoChoreEditor(
            verb: "Move",
            destination: URL(fileURLWithPath: (item.suggestedFolder as NSString).expandingTildeInPath, isDirectory: true),
            rows: [.init(sourceURL: URL(fileURLWithPath: item.currentPath), included: true, proposedName: item.fileName)]
        )
    }

    func runMove() {
        guard let editor = moveEditor, let row = editor.includedRows.first, !isMoving else { return }
        let match = suggestions.first { $0.currentPath == row.sourceURL.path }
        isMoving = true
        Task {
            let folder = editor.destination.lastPathComponent
            let result = await state.run(editor, describedAs: "Move \(row.originalName) to \(folder)")
            isMoving = false
            switch result {
            case .success(let batchID):
                if let match {
                    SafetySettingsStore.recordSuggestedMoveBatch(
                        batchID: batchID,
                        items: [.init(fileID: match.fileID, destinationFolder: match.suggestedFolder)],
                        database: state.database
                    )
                }
                moveEditor = nil
                message = "Moved \(row.originalName) to \(folder). You can undo this in History."
                state.refreshInboxCount()
                load()
            case .failure(let failure):
                moveEditor?.recalculate()
                error = failure.localizedDescription
            }
        }
    }
}

/// The one move preview used by Home and Downloads. The name and the folder can both be changed in it.
struct TriageMoveSheet: ViewModifier {
    @ObservedObject var triage: TriageModel

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { triage.moveEditor != nil }, set: { if !$0 { triage.moveEditor = nil } })) {
            DoEditorView(
                editor: $triage.moveEditor,
                errorMessage: triage.error,
                isRunning: triage.isMoving,
                onChooseDestination: {
                    if let folder = FolderPicker.choose(startingAt: triage.moveEditor?.destination) {
                        triage.moveEditor?.updateDestination(folder)
                    }
                },
                onRun: triage.runMove,
                onCancel: { triage.moveEditor = nil }
            )
            .frame(width: 620, height: 260)
        }
    }
}

/// Downloads: every new file with a suggested place, plus adding files and folders by hand.
struct DownloadsView: View {
    @ObservedObject var state: DowseAppState
    @StateObject private var triage: TriageModel
    @State private var isDropTargeted = false
    @State private var addedMessage: String?
    @State private var addError: String?
    @State private var singleFileParent: URL?

    init(state: DowseAppState) {
        self.state = state
        _triage = StateObject(wrappedValue: TriageModel(state: state))
    }

    var body: some View {
        VStack(spacing: 0) {
            DesignSystem.PageHeader("Downloads", subtitle: subtitle) {
                Button("Add Files…", action: pickFiles).buttonStyle(DesignSystem.QuietButtonStyle())
                Button("Add Folder…") { state.promptAddWatchedFolder() }.buttonStyle(DesignSystem.QuietButtonStyle())
            }
            messages
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if triage.suggestions.isEmpty {
                        emptyState
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(triage.suggestions) { item in
                                row(item)
                                Divider().overlay(DesignSystem.hairline)
                            }
                        }
                    }
                    if let rule = triage.suggestedRule {
                        ruleSuggestion(rule).padding(.top, 16)
                    }
                    if !triage.skippedIDs.isEmpty {
                        Button("Show \(DesignSystem.countString(triage.skippedIDs.count, singular: "skipped file"))", action: triage.showSkipped)
                            .buttonStyle(.plain).font(DesignSystem.detailFont).foregroundStyle(.secondary).padding(.top, 14)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .background(DesignSystem.canvas)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(DesignSystem.canvas.opacity(0.92))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DesignSystem.ore, lineWidth: 2))
                    .overlay {
                        VStack(spacing: 6) {
                            Text("Drop to add to Dowse").font(.system(size: 18, weight: .semibold))
                            Text("Files stay where they are. Dowse only reads them.").foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
            return true
        }
        .onAppear { triage.load() }
        .onChange(of: triage.suggestions.map(\.fileID), initial: true) { _, ids in state.refreshHiddenFromAI(for: ids) }
        .onChange(of: state.searchableCount) { _, _ in triage.load() }
        .modifier(TriageMoveSheet(triage: triage))
    }

    private var subtitle: String {
        guard triage.isLoaded else { return "Looking at your new files…" }
        let count = triage.suggestions.count
        return count == 0 ? "New files with a better place to live show up here." : "\(DesignSystem.countString(count, singular: "file")) could move somewhere better. Nothing moves until you say so."
    }

    @ViewBuilder private var messages: some View {
        if let problem = addError ?? (triage.moveEditor == nil ? triage.error : nil) {
            banner(problem, icon: "exclamationmark.triangle", tint: .red)
        }
        if let text = triage.message ?? addedMessage {
            HStack(spacing: 10) {
                Label(text, systemImage: "checkmark.circle").foregroundStyle(.primary)
                Spacer()
                if triage.message != nil {
                    Button("History") { state.requestedSection = .history }.buttonStyle(DesignSystem.QuietButtonStyle())
                } else if let parent = singleFileParent {
                    Button("Watch the whole folder") {
                        state.addWatchedFolder(url: parent)
                        singleFileParent = nil
                        addedMessage = "Watching \(parent.lastPathComponent)."
                    }.buttonStyle(DesignSystem.QuietButtonStyle())
                }
            }
            .font(DesignSystem.bodyFont).padding(.horizontal, 28).padding(.bottom, 10)
        }
    }

    private func banner(_ text: String, icon: String, tint: Color) -> some View {
        Label(text, systemImage: icon).font(DesignSystem.bodyFont).foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 28).padding(.bottom, 10)
    }

    private func row(_ item: ProactiveEngine.TriageSuggestion) -> some View {
        FileRow(path: item.currentPath, fileName: item.fileName, detail: "Goes in \(TriageModel.folderName(item)). \(item.reason)") {
            HStack(spacing: 8) {
                Button("Skip") { triage.skip(item) }
                    .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(.secondary).padding(.horizontal, 6)
                    .accessibilityLabel("Skip \(item.fileName)")
                Button("Move…") { triage.prepareMove(for: item) }.buttonStyle(DesignSystem.QuietButtonStyle())
                    .accessibilityLabel("Move \(item.fileName)")
            }
        }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: item.currentPath)) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.currentPath)]) }
            Button("Add to Shelf") { state.addToShelf(fileID: item.fileID) }
            Button {
                state.toggleHideFromAI(fileID: item.fileID)
            } label: {
                if state.isHiddenFromAI(fileID: item.fileID) {
                    Label("Hide from AI Tools", systemImage: "checkmark")
                } else {
                    Text("Hide from AI Tools")
                }
            }
            Divider()
            Button("Protect This Folder") { state.protectFolder(forFilePath: item.currentPath); triage.load() }
        }
    }

    private func ruleSuggestion(_ rule: RuleSuggestion) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Make this a rule?").font(DesignSystem.groupTitleFont)
                Text(rule.reason).font(DesignSystem.detailFont).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Menu {
                Button("Not Now") { triage.dismissRule(rule, forever: false) }
                Button("Don’t Suggest This Again") { triage.dismissRule(rule, forever: true) }
            } label: { Text("Not Now") }
                .menuStyle(.borderlessButton).fixedSize()
            Button("Review Rule") { triage.reviewRule(rule) }.buttonStyle(DesignSystem.PrimaryButtonStyle())
        }
        .padding(14)
        .background(DesignSystem.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DesignSystem.hairline))
        .padding(.bottom, 14)
    }

    @ViewBuilder private var emptyState: some View {
        if triage.isLoaded {
            VStack(spacing: 8) {
                if let art = NSImage(named: "ArtAllSorted") {
                    Image(nsImage: art).resizable().scaledToFit().frame(width: 200).accessibilityHidden(true)
                } else {
                    Image(systemName: "tray").font(.system(size: 26)).foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                Text("Nothing to sort").font(.system(size: 15, weight: .semibold))
                Text("You can also drop files or folders here to add them to Dowse. They stay where they are.")
                    .font(DesignSystem.bodyFont).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
            }
            .frame(maxWidth: .infinity).padding(.top, 90)
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.fileURL(from: provider) { urls.append(url) }
            }
            add(urls)
        }
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
            }
        }
    }

    private func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var files = 0, folders = 0
        singleFileParent = nil
        triage.message = nil
        for url in urls {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                state.addWatchedFolder(url: url)
                folders += 1
            } else if state.indexSingleFile(url: url) {
                files += 1
                singleFileParent = url.deletingLastPathComponent()
            }
        }
        let added = files + folders
        addedMessage = added > 0 ? "Added \(DesignSystem.countString(added, singular: folders == 0 ? "file" : "item"))." : nil
        let failed = urls.count - added
        addError = failed > 0 ? "Dowse couldn’t read \(DesignSystem.countString(failed, singular: "item")). Check that the file still exists and that you can open it." : nil
    }
}
