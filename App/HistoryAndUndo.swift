import SwiftUI
import AppKit
import Engine
import AppUI
import DesignSystem

/// History content: recent batches with undo. The Undo sheet is the conflict-resolution
/// surface from DESIGN 6, driven by the engine's planUndo data.
struct HistoryView: View {
    let state: DowseAppState
    @State private var batches: [ActionLedger.BatchSummary] = []
    @State private var undoSheet: UndoSheetModel?
    @State private var showingAgents = false
    @State private var agentCalls: [MCPAuditEntry] = []

    struct UndoSheetModel: Identifiable {
        let id: String
        let batchName: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("History")
                        .font(DesignSystem.windowTitleFont)
                    Text("Everything Dowse changed, and how to reverse it.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("History type", selection: $showingAgents) {
                    Text("File Actions").tag(false)
                    Text("Agent Calls").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 230)
            }
            .padding(.horizontal, 20)
            .frame(height: 52)

            if showingAgents {
                if agentCalls.isEmpty {
                    ContentUnavailableView("No agent calls yet", systemImage: "terminal",
                                           description: Text("Local read-only calls will appear here."))
                } else {
                    List(agentCalls) { call in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(call.tool).font(.callout.weight(.semibold))
                                Text(call.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Date(timeIntervalSince1970: call.timestamp), format: .dateTime.month().day().hour().minute())
                                .font(DesignSystem.monoFont).foregroundStyle(.secondary)
                        }
                    }.listStyle(.inset)
                }
            } else if batches.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    ContentUnavailableView("No changes yet", systemImage: "clock.arrow.circlepath",
                                           description: Text("Moves, renames and Trash will be listed here, each with an undo."))
                    Spacer()
                }
                Spacer()
            } else {
                List {
                    ForEach(groupedBatches, id: \.title) { group in
                        Section(group.title) {
                            ForEach(group.batches, id: \.id) { batch in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(batch.intentDescription)
                                            .font(DesignSystem.bodyFont)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text("\(DesignSystem.countString(batch.entryCount, singular: "file")) · \(Self.timeFormatter.string(from: Date(timeIntervalSince1970: batch.createdAt)))")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if batch.isReverted {
                                        Text("Undone")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.tertiary)
                                    } else {
                                        Button("Undo…") {
                                            undoSheet = UndoSheetModel(id: batch.id, batchName: batch.intentDescription)
                                        }
                                        .accessibilityLabel(Text("Undo \(batch.intentDescription)"))
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .background(DesignSystem.canvas)
        .onAppear {
            batches = (try? state.ledger.recentBatches()) ?? []
        }
        .task(id: showingAgents) {
            guard showingAgents else { return }
            while !Task.isCancelled {
                agentCalls = MCPAuditLog.recent(database: state.database)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .sheet(item: $undoSheet) { model in
            UndoSheetContainer(state: state, batchID: model.id, batchName: batchName(for: model)) {
                undoSheet = nil
                batches = (try? state.ledger.recentBatches()) ?? []
            }
        }
    }

    private func batchName(for model: UndoSheetModel) -> String {
        model.batchName
    }

    private var groupedBatches: [(title: String, batches: [ActionLedger.BatchSummary])] {
        let cal = Calendar.current
        let now = Date()
        var buckets: [(key: Date, title: String, batches: [ActionLedger.BatchSummary])] = []
        for batch in batches {
            let date = Date(timeIntervalSince1970: batch.createdAt)
            let dayStart = cal.startOfDay(for: date)
            let title: String
            if cal.isDate(date, inSameDayAs: now) {
                title = "Today"
            } else if let yesterday = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: yesterday) {
                title = "Yesterday"
            } else {
                title = Self.dayHeaderFormatter.string(from: date)
            }
            if let idx = buckets.firstIndex(where: { $0.key == dayStart }) {
                buckets[idx].batches.append(batch)
            } else {
                buckets.append((key: dayStart, title: title, batches: [batch]))
            }
        }
        return buckets
            .sorted { $0.key > $1.key }
            .map { (title: $0.title, batches: $0.batches) }
    }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static let dayHeaderFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}

/// Loads planUndo for a batch and renders the sheet; conflicts get per-row choices.
struct UndoSheetContainer: View {
    let state: DowseAppState
    let batchID: String
    let batchName: String
    let onDismiss: () -> Void

    @State private var rows: [UndoRow] = []
    @State private var choices: [String: ConflictChoice] = [:]
    @State private var errorText: String?

    var body: some View {
        Group {
            if let errorText {
                VStack(spacing: 12) {
                    Text(errorText)
                        .foregroundStyle(.secondary)
                    Button("Close", action: onDismiss)
                }
                .frame(width: 560, height: 160)
            } else {
                UndoSheetView(
                    batchName: batchName,
                    summaryLine: summaryLine,
                    rows: rows,
                    choices: $choices,
                    onCancel: onDismiss,
                    onUndo: performUndo
                )
            }
        }
        .onAppear(perform: loadPlan)
    }

    private var summaryLine: String {
        let ready = rows.filter { $0.status == .ready }.count
        let conflicts = rows.count - ready
        let readyText = "\(DesignSystem.countString(ready, singular: "file")) ready to undo."
        return conflicts == 0 ? readyText : "\(readyText) Review \(DesignSystem.countString(conflicts, singular: "other file")) below."
    }

    private func loadPlan() {
        guard let uuid = UUID(uuidString: batchID) else {
            errorText = "This batch can't be undone."
            return
        }
        do {
            let plan = try state.ledger.planUndo(batchID: uuid)
            rows = plan.entries.map { entry in
                UndoRow(
                    id: entry.entryID,
                    fileName: (entry.sourcePath as NSString).lastPathComponent,
                    summary: entry.sourcePath,
                    status: status(for: entry.status),
                    wasCreated: entry.operationType == "create"
                )
            }
        } catch {
            errorText = "This batch can't be undone."
        }
    }

    private func status(for analysis: UndoEntryStatus) -> UndoRowStatus {
        switch analysis {
        case .ready:
            return .ready
        case .conflict(.nameTaken):
            return .nameTaken
        case .conflict(.editedSince):
            return .editedSince
        case .unavailable(let reason):
            return .unavailable(reason: reason)
        }
    }

    private func performUndo() {
        guard let uuid = UUID(uuidString: batchID) else {
            return
        }
        var resolutions: [String: UndoConflictResolution] = [:]
        for (entryID, choice) in choices {
            switch choice {
            case .keepBoth: resolutions[entryID] = .keepBoth
            case .replace, .restoreSnapshot, .trashEditedCopy: resolutions[entryID] = .replace
            case .leaveIt: resolutions[entryID] = .leaveIt
            case .moveBackKeepEdits: resolutions[entryID] = .keepEdits
            }
        }
        do {
            let report = try state.ledger.undo(batchID: uuid, resolutions: resolutions)
            if report.undone > 0 {
                SafetySettingsStore.handleUndoneBatch(batchID: uuid, database: state.database)
                state.refreshInboxCount()
            }
            if report.failed > 0 {
                errorText = "Restored \(report.undone). \(report.failed) couldn't be restored. You can retry from History."
                return
            }
            state.showToast("Undid \(DesignSystem.countString(report.undone, singular: "file")).")
            onDismiss()
        } catch {
            errorText = "Undo couldn’t finish. \(error.localizedDescription)"
        }
    }
}

/// First-run presentation: 5 real steps, resumable across quits, recorded in the settings table.
struct FirstRunContainer: View {
    @ObservedObject var state: DowseAppState
    let onFinish: () -> Void
    var onCancel: (() -> Void)? = nil

    @State private var step = 1
    @AppStorage("dowse.firstRunStep") private var savedStep = 1
    @State private var folders: [FirstRunFolder] = [
        FirstRunFolder(name: "Downloads", path: "~/Downloads", fileCountText: "Not checked yet", estimateText: ""),
        FirstRunFolder(name: "Desktop", path: "~/Desktop", fileCountText: "Not checked yet", estimateText: ""),
        FirstRunFolder(name: "Documents", path: "~/Documents", fileCountText: "Not checked yet", estimateText: "")
    ]
    @State private var semantic = AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable
    @State private var hotkeyConflict: String?
    @State private var shortcutConfirmed = false
    @State private var isCheckingAccess = false
    @State private var tryQuery = ""
    @State private var tryResults: [String] = []
    @State private var exampleQueries: [String] = []
    @State private var setupError: String?
    @AppStorage("dowse.hotkey") private var shortcut = "optionSpace"

    var body: some View {
        FirstRunView(
            step: $step,
            folders: $folders,
            semanticSearchEnabled: $semantic,
            hotkeyDisplay: shortcut == "optionSpace" ? "⌥Space" : "⌃⌥Space",
            hotkeyConflict: hotkeyConflict,
            shortcutConfirmed: shortcutConfirmed,
            isCheckingAccess: isCheckingAccess,
            indexingProgressText: state.indexingProgressText,
            tryQuery: $tryQuery,
            tryResults: tryResults,
            exampleQueries: exampleQueries,
            onAddFolder: pickFolder,
            onCheckAccess: { checkAllFolders() },
            onOpenSystemSettings: { _ in
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            },
            onRetryFolder: checkSingleFolder,
            onSkipFolder: { folder in
                if let idx = folders.firstIndex(where: { $0.id == folder.id }) {
                    folders[idx].accessStatus = .skipped
                    folders[idx].isIncluded = false
                    folders[idx].fileCountText = "Skipped"
                    persistOnboarding()
                }
            },
            onUndoSkipFolder: { folder in
                if let idx = folders.firstIndex(where: { $0.id == folder.id }) {
                    folders[idx].isIncluded = true
                    folders[idx].accessStatus = .checking
                    folders[idx].fileCountText = "Checking…"
                    persistOnboarding()
                    checkSingleFolder(folders[idx])
                }
            },
            onChangeHotkey: {
                let alternative = shortcut == "optionSpace" ? "controlOptionSpace" : "optionSpace"
                shortcutConfirmed = false
                guard AppServices.registerShortcut(alternative) else {
                    hotkeyConflict = "That shortcut is in use. Dowse kept your current shortcut."
                    return
                }
                shortcut = alternative
                hotkeyConflict = nil
            },
            onConfirmShortcut: {},
            onRunTrySearch: runTrySearch,
            onFinish: finish,
            onCancel: onCancel.map { cancelAction in
                {
                    AppServices.isTestingShortcut = false
                    cancelAction()
                }
            },
            phoneStepContent: AnyView(
                PhonePairingView(controller: state.companionServer, compactForOnboarding: true, onDone: { step = 5 })
            ),
            askRuntime: state.askTierLabel,
            semanticAvailable: AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable,
            setupError: setupError
        )
        .onAppear {
            if onCancel != nil && !state.storedFolders.isEmpty {
                // Run Setup Again starts with currently watched folders, not the 3 defaults.
                folders = state.storedFolders.map { stored in
                    let display = (stored.path as NSString).abbreviatingWithTildeInPath
                    return FirstRunFolder(
                        name: (stored.path as NSString).lastPathComponent,
                        path: display,
                        fileCountText: "Not checked yet",
                        estimateText: "",
                        isIncluded: true
                    )
                }
                step = 1
            } else if let saved = OnboardingStateStore.loadFolders(database: state.database) {
                folders = saved.map { snap in
                    FirstRunFolder(
                        name: snap.name,
                        path: snap.path,
                        fileCountText: snap.isSkipped ? "Skipped" : "Not checked yet",
                        estimateText: "",
                        isIncluded: snap.isIncluded,
                        accessStatus: snap.isSkipped ? .skipped : .pending
                    )
                }
                let dbStep = (try? state.database.setting(forKey: OnboardingStateStore.stepKey)).flatMap(Int.init)
                step = max(1, min(5, dbStep ?? savedStep))
            } else {
                let dbStep = (try? state.database.setting(forKey: OnboardingStateStore.stepKey)).flatMap(Int.init)
                step = max(1, min(5, dbStep ?? savedStep))
            }
            AppServices.isTestingShortcut = (step == 3)
            loadExampleQueries()
            if [2, 3, 4, 5].contains(step) {
                // Re-check access on reopen at steps 2–5; only start indexing at step 5 after the check finishes.
                checkAllFolders(startIndexingAfter: step == 5 && onCancel == nil)
            }
        }
        .onDisappear {
            AppServices.isTestingShortcut = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .dowseShortcutTested)) { _ in
            if step == 3 && hotkeyConflict == nil {
                shortcutConfirmed = true
            }
        }
        .onChange(of: state.searchableCount) { _, _ in
            if step == 5 {
                loadExampleQueries()
            }
        }
        .onChange(of: folders) { _, _ in
            if onCancel == nil {
                persistOnboarding()
            }
        }
        .onChange(of: step) { _, newValue in
            savedStep = newValue
            AppServices.isTestingShortcut = (newValue == 3)
            if onCancel == nil {
                persistOnboarding()
            }
            if newValue == 3 {
                shortcutConfirmed = false
                checkShortcut()
            }
            if newValue == 5 {
                if onCancel == nil {
                    checkAllFolders(startIndexingAfter: true)
                }
                loadExampleQueries()
            }
        }
    }

    private func persistOnboarding() {
        let snaps = folders.map {
            OnboardingFolderSnapshot(
                name: $0.name,
                path: $0.path,
                isIncluded: $0.isIncluded,
                isSkipped: $0.accessStatus == .skipped
            )
        }
        OnboardingStateStore.save(step: step, folders: snaps, database: state.database)
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = (url.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath
            if let index = folders.firstIndex(where: { $0.path == path }) {
                folders[index].isIncluded = true
                folders[index].accessStatus = .pending
            } else {
                folders.append(FirstRunFolder(name: url.lastPathComponent, path: path, fileCountText: "Added", estimateText: ""))
            }
        }
        if onCancel == nil { persistOnboarding() }
    }

    private func checkAllFolders(startIndexingAfter: Bool = false, finishAfter: Bool = false) {
        isCheckingAccess = true
        for idx in folders.indices where folders[idx].isIncluded && folders[idx].accessStatus != .skipped {
            folders[idx].accessStatus = .checking
            folders[idx].fileCountText = "Checking…"
        }
        let snapshot: [(id: UUID, path: String)] = folders
            .filter { $0.isIncluded && $0.accessStatus != .skipped }
            .map { ($0.id, $0.path) }
        Task.detached(priority: .userInitiated) {
            var results: [(UUID, FirstRunFolder.AccessStatus, String)] = []
            for item in snapshot {
                let outcome = Self.probeFolderAccess(tildePath: item.path)
                results.append((item.id, outcome.status, outcome.label))
            }
            await MainActor.run {
                for (id, status, label) in results {
                    if let idx = self.folders.firstIndex(where: { $0.id == id }) {
                        self.folders[idx].accessStatus = status
                        self.folders[idx].fileCountText = label
                    }
                }
                self.isCheckingAccess = false
                if startIndexingAfter {
                    self.startSelectedFolderIndexing()
                }
                if finishAfter {
                    self.commitFinish()
                }
            }
        }
    }

    private func checkSingleFolder(_ folder: FirstRunFolder) {
        if let idx = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[idx].accessStatus = .checking
            folders[idx].fileCountText = "Checking…"
        }
        let path = folder.path
        let id = folder.id
        Task.detached(priority: .userInitiated) {
            let outcome = Self.probeFolderAccess(tildePath: path)
            await MainActor.run {
                if let idx = self.folders.firstIndex(where: { $0.id == id }) {
                    self.folders[idx].accessStatus = outcome.status
                    self.folders[idx].fileCountText = outcome.label
                }
            }
        }
    }

    nonisolated static func probeFolderAccess(tildePath: String) -> (status: FirstRunFolder.AccessStatus, label: String) {
        let expanded = (tildePath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded, isDirectory: true)
        do {
            let contents = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            let count = contents.count
            return (.accessible(fileCount: count), DesignSystem.countString(count, singular: "item"))
        } catch {
            return (.denied, "No access")
        }
    }

    private func startSelectedFolderIndexing() {
        for folder in folders where folder.isIncluded {
            if case .accessible = folder.accessStatus {
                let path = (folder.path as NSString).expandingTildeInPath
                _ = try? state.bookmarkStore.addFolder(url: URL(fileURLWithPath: path, isDirectory: true))
            }
        }
        state.reloadFolders()
        state.rescanAllWatchedFolders()
    }

    private func loadExampleQueries() {
        let db = state.database
        Task.detached(priority: .utility) {
            let names: [String] = (try? await db.queue.read { d in
                try String.fetchAll(d, sql: "SELECT file_name FROM files WHERE is_deleted = 0 ORDER BY modified_at DESC LIMIT 8")
            }) ?? []
            var picks: [String] = []
            for name in names {
                if let kw = RuleSuggestionEngine.meaningfulKeyword(from: name), !picks.contains(kw) {
                    picks.append(kw)
                }
                if picks.count >= 3 { break }
            }
            await MainActor.run { self.exampleQueries = picks }
        }
    }

    private func runTrySearch() {
        let q = tryQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            tryResults = []
            return
        }
        let unified = state.unifiedSearch
        Task {
            let outcome = try? await unified.search(query: q, limit: 8)
            tryResults = outcome?.hits.map(\.fileName) ?? []
        }
    }

    private func checkShortcut() {
        guard let manager = AppServices.hotkeyManager else { return }
        if manager.registeredHotkey == nil, !AppServices.registerShortcut(shortcut) {
            let alternative = shortcut == "optionSpace" ? "controlOptionSpace" : "optionSpace"
            if AppServices.registerShortcut(alternative) {
                shortcut = alternative
                hotkeyConflict = "Dowse selected an available alternate shortcut."
            } else {
                hotkeyConflict = "Both shortcuts are in use. You can still open Dowse from the menu bar."
            }
        }
    }

    private func finish() {
        let needsCheck = folders.contains { $0.isIncluded && ($0.accessStatus == .pending || $0.accessStatus == .checking) }
        if isCheckingAccess || needsCheck {
            checkAllFolders(startIndexingAfter: false, finishAfter: true)
            return
        }
        commitFinish()
    }

    private func commitFinish() {
        let ticked = folders.filter { $0.isIncluded && $0.accessStatus != .skipped }
        let accessible = ticked.filter {
            if case .accessible = $0.accessStatus { return true }
            return false
        }
        if !ticked.isEmpty && accessible.isEmpty {
            setupError = "None of the selected folders could be opened. Grant access in System Settings or choose another folder."
            return
        }
        do {
            AppServices.isTestingShortcut = false
            setupError = nil
            // Keep EVERY ticked, non-skipped folder — even if blocked, unplugged, or unchecked.
            var tickedPaths = Set<String>()
            for folder in ticked {
                let path = URL(fileURLWithPath: (folder.path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL.path
                tickedPaths.insert(path)
                if case .accessible = folder.accessStatus {
                    _ = try state.bookmarkStore.addFolder(url: URL(fileURLWithPath: path, isDirectory: true))
                }
            }
            // Stop watching a stored folder ONLY if the user explicitly unticked or skipped it.
            for stored in state.storedFolders {
                let p = URL(fileURLWithPath: stored.path, isDirectory: true).standardizedFileURL.path
                if !tickedPaths.contains(p) {
                    try? state.bookmarkStore.removeFolder(id: stored.id)
                }
            }
            try state.database.setSetting(semantic ? "1" : "0", forKey: "semanticSearchEnabled")
            try state.database.setSetting("1", forKey: "hasCompletedFirstRun")
            OnboardingStateStore.clear(database: state.database)
            state.reloadFolders()
            state.rescanAllWatchedFolders()
            onFinish()
        } catch {
            setupError = "Setup couldn’t be saved. \(error.localizedDescription)"
        }
    }
}
