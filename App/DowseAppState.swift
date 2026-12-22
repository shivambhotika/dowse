import SwiftUI
import AppKit
import Engine
import AppUI
import DesignSystem

/// Shared app state: owns the engine objects and bridges them to the UI.
/// Everything runs locally on Apple Silicon: SQLite + FTS5 + sqlite-vec live in
/// Application Support, embeddings use Apple's NaturalLanguage framework,
/// answering/planning use Apple Foundation Models (macOS 26+) with grounded
/// local fallbacks, and NetworkGate enforces the persisted kill switch.
@MainActor
public final class DowseAppState: ObservableObject {
    @Published var query = ""
    @Published var selection = 0
    @Published var selectedFileID: String?
    @Published var userMovedSelection = false
    @Published var results: [FileSearchResult] = []
    @Published var hybridResults: [HybridSearch.Result] = []
    @Published var activeTokens: [FilterToken] = []
    @Published var statusText = "0 files · offline"
    @Published var indexingProgressText = "Idle"
    @Published var searchableCount = 0
    @Published var reclaimableText = ""
    @Published var toastMessage: String?

    // Preview / Ask / Do state
    @Published var showPreview = false
    @Published var answerCard: AnswerCard?
    @Published var openingRecents: [UnifiedSearch.Hit] = []
    @Published var askIsLoading = false
    @Published var askResponse: AskResponse?
    @Published var doPlan: ChorePlan?
    @Published var doPreview: ChorePreview?
    @Published var doError: String?
    @Published var doIsRunning = false
    @Published var lastBatchID: UUID?

    // Folders
    @Published var storedFolders: [StoredWatchedFolder] = []
    @Published var watchedFolders: [WatchedFolder] = []

    // Network
    @Published var networkEnabled = false {
        didSet {
            Task {
                await networkGate?.setNetworkAccessEnabled(networkEnabled)
            }
        }
    }
    @Published var networkLog: [NetworkEvent] = []

    public let database: BrainDatabase
    public let ledger: ActionLedger
    public let bookmarkStore: FolderBookmarkStore
    public let storageMaintenance: StorageMaintenance
    let searchEngine: SearchEngine
    let hybridSearch: HybridSearch
    let unifiedSearch: UnifiedSearch
    let askEngine: AskEngine
    let chorePlanner: any ChorePlanning
    let choreExecutor: ChoreExecutor
    let coordinator: IndexingCoordinator
    let embeddings: any EmbeddingProvider
    let inferenceRuntime: InferenceRuntime
    var networkGate: NetworkGate?

    public var askTierLabel: String {
        AppleFoundationModelsSupport.isAvailable
            ? "Apple Intelligence · On-Device"
            : "Local Cited Extraction · On-Device"
    }

    public init(storageRoot: URL? = nil) throws {
        let folder: URL
        if let storageRoot {
            folder = storageRoot
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            folder = support.appendingPathComponent("Dowse", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let databasePath = folder.appendingPathComponent("dowse.sqlite").path
        let snapshotsURL = folder.appendingPathComponent("snapshots", isDirectory: true)
        let thumbnailsURL = folder.appendingPathComponent("thumbnails", isDirectory: true)
        let modelsURL = folder.appendingPathComponent("Models", isDirectory: true)
        let database = try BrainDatabase(path: databasePath)
        self.database = database
        self.ledger = ActionLedger(database: database, snapshotRoot: snapshotsURL)
        self.bookmarkStore = FolderBookmarkStore(database: database)
        self.storageMaintenance = StorageMaintenance(
            database: database,
            databasePath: databasePath,
            snapshotRoot: snapshotsURL,
            thumbnailRoot: thumbnailsURL,
            modelRoot: modelsURL
        )
        self.searchEngine = SearchEngine(database: database)
        let embeddings = AppleNaturalLanguageEmbeddingProvider()
        self.embeddings = embeddings
        self.hybridSearch = HybridSearch(database: database, embeddings: embeddings)
        self.unifiedSearch = UnifiedSearch(database: database, embeddings: embeddings)
        self.askEngine = AskEngine(answerer: NativeAnswerGenerator())
        self.chorePlanner = NativeChorePlanner()
        self.choreExecutor = ChoreExecutor(ledger: ledger)
        self.inferenceRuntime = InferenceRuntime(idleTimeout: 120)

        let identityStore = FileIdentityStore(database: database)
        let coordinator = IndexingCoordinator(
            database: database,
            identityStore: identityStore,
            throttleProbe: .system(),
            exclusions: .defaults
        )
        coordinator.installExtractionPipeline()
        coordinator.installEmbeddingPipeline(embeddings: embeddings)
        self.coordinator = coordinator

        let persistedEnabled = (try? database.setting(forKey: "networkAccessEnabled")).flatMap { $0 == "1" } ?? false
        let gate = NetworkGate(
            networkAccessEnabled: persistedEnabled,
            eventSink: DatabaseNetworkEventSink(database: database),
            persistState: { enabled in
                try? database.setSetting(enabled ? "1" : "0", forKey: "networkAccessEnabled")
            }
        )
        self.networkGate = gate
        self.networkEnabled = persistedEnabled

        coordinator.onProgress { [weak self] progress in
            Task { @MainActor in
                guard let self else { return }
                if let reason = progress.pauseReason {
                    self.indexingProgressText = "Paused: \(reason)"
                } else if progress.queued + progress.processing > 0 {
                    self.indexingProgressText = "Indexing \(progress.queued + progress.processing) remaining"
                } else {
                    self.indexingProgressText = "Up to date"
                }
                self.refreshStatus()
            }
        }

        coordinator.start()
        reloadFolders()
        refreshStatus()
        // Keep watched folders fresh on launch (skips unchanged & iCloud dataless files).
        let accessibleRoots = bookmarkStore.resolveWatchRoots().filter(\.isAccessible).map(\.root)
        if !accessibleRoots.isEmpty {
            scanRoots(accessibleRoots)
        }
        // Backfill structured document categories, OCR/PDF entities, and iCloud cache asynchronously.
        let indexer = self.unifiedSearch.entityIndexer
        Task.detached(priority: .utility) {
            _ = indexer.backfillMissing(limit: 25_000)
            _ = indexer.backfillFromChunks(limit: 4_000)
            _ = indexer.refreshICloudCache(limit: 25_000)
        }
    }

    // MARK: - Folders

    public func reloadFolders() {
        let resolved = bookmarkStore.resolveWatchRoots()
        storedFolders = resolved.map(\.folder)
        watchedFolders = resolved.map { WatchedFolder(name: $0.folder.name, isUnplugged: !$0.isAccessible) }
    }

    public func promptAddWatchedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch Folder"
        if panel.runModal() == .OK, let url = panel.url {
            addWatchedFolder(url: url)
        }
    }

    public func addWatchedFolder(url: URL) {
        if let entry = try? bookmarkStore.addFolder(url: url) {
            reloadFolders()
            let root = FolderWatcher.WatchRoot(id: entry.id, path: entry.path)
            scanRoots([root])
            showToast("Watching \(entry.name)")
        }
    }

    /// Indexes a single file in place (and queues text extraction for that file only)
    /// without adding or scanning its parent directory.
    @discardableResult
    public func indexSingleFile(url: URL) -> Bool {
        guard let record = try? coordinator.indexSingleFile(at: url) else { return false }
        let ext = url.pathExtension.lowercased()
        let extracted = SemanticConcepts.extractEntities(
            fileName: url.lastPathComponent,
            path: url.path,
            ext: ext,
            modifiedAt: Date().timeIntervalSince1970
        )
        let now = Date().timeIntervalSince1970
        try? database.write { db in
            for entity in extracted.entities {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO file_entities (file_id, category, entity_type, entity_value, created_at)
                    VALUES (?, ?, ?, ?, ?)
                    """, arguments: [record.id, extracted.category.rawValue, entity.type, entity.value, now])
            }
        }
        refreshStatus()
        showToast("Added \(url.lastPathComponent)")
        return true
    }

    public func removeWatchedFolder(id: String) {
        try? bookmarkStore.removeFolder(id: id)
        reloadFolders()
    }

    public func rescanAllWatchedFolders() {
        let roots = bookmarkStore.resolveWatchRoots().filter(\.isAccessible).map(\.root)
        scanRoots(roots)
        showToast("Rescanning \(DesignSystem.countString(roots.count, singular: "folder"))…")
    }

    public func scanRoots(_ roots: [FolderWatcher.WatchRoot]) {
        guard !roots.isEmpty else { return }
        Task.detached(priority: .utility) { [coordinator] in
            _ = try? coordinator.scanRoots(roots)
        }
    }

    public func refreshStatus() {
        searchableCount = (try? searchEngine.searchableFileCount()) ?? 0
        statusText = "\(DesignSystem.countString(searchableCount, singular: "file")) · offline"
    }

    public func preWarmInference() {
        inferenceRuntime.preWarm()
    }

    public func recordInteraction(fileID: String, action: PersonalMemoryStore.Action) {
        unifiedSearch.memory.record(query: query, fileID: fileID, action: action)
    }

    public func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if toastMessage == message {
                toastMessage = nil
            }
        }
    }

    // MARK: - Search / Ask / Do

    private var searchTask: Task<Void, Never>?
    private var askTask: Task<Void, Never>?
    private var choreTask: Task<Void, Never>?
    private var choreCandidates: [URL] = []

    private var semanticEnabled: Bool {
        (try? database.setting(forKey: "semanticSearchEnabled")) != "0"
            && AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable
    }

    public func search() {
        searchTask?.cancel()
        askTask?.cancel()
        choreTask?.cancel()
        selection = 0
        selectedFileID = nil
        userMovedSelection = false
        askIsLoading = false
        askResponse = nil
        doPreview = nil
        doPlan = nil
        doError = nil

        guard !query.isEmpty else {
            results = []
            hybridResults = []
            activeTokens = []
            answerCard = nil
            loadOpeningRecents()
            return
        }
        if query.hasPrefix("?") || query.hasPrefix(">") {
            if !hybridResults.isEmpty || !results.isEmpty {
                var seen = Set<String>()
                let matched = hybridResults.map(\.path) + results.map(\.path)
                choreCandidates = matched.filter { seen.insert($0).inserted }.map { URL(fileURLWithPath: $0) }
            }
            results = []
            hybridResults = []
            activeTokens = []
            return
        }

        let parsed = QueryFilterParser.parse(query)
        var tokens: [FilterToken] = []
        if let kind = parsed.kindFilter {
            tokens.append(FilterToken(label: "Kind: \(kind.uppercased())", rawText: "kind:\(kind)"))
        }
        if let folder = parsed.folderFilter {
            tokens.append(FilterToken(label: "In: \(folder)", rawText: "in:\(folder)"))
        }
        if parsed.modifiedAfter != nil {
            let phrase = ["last week", "last month", "today", "yesterday"].first { query.lowercased().contains($0) } ?? "last week"
            tokens.append(FilterToken(label: "Recent", rawText: phrase))
        }
        activeTokens = tokens
        answerCard = nil

        choreCandidates = []
        hybridResults = []
        let queryTokens = UnifiedSearch.tokenize(parsed.freeText)
        let rawQueryLower = parsed.freeText.lowercased()
        let syncHits = (try? searchEngine.search(parsed: parsed, limit: 36)) ?? []
        results = syncHits.sorted { a, b in
            let extA = (a.fileName as NSString).pathExtension.lowercased()
            let extB = (b.fileName as NSString).pathExtension.lowercased()
            let sa = UnifiedSearch.score(fileName: a.fileName, path: a.path, ext: extA, matchKind: "name", queryTokens: queryTokens, rawQueryLower: rawQueryLower)
            let sb = UnifiedSearch.score(fileName: b.fileName, path: b.path, ext: extB, matchKind: "name", queryTokens: queryTokens, rawQueryLower: rawQueryLower)
            if sa != sb { return sa > sb }
            return a.fileName.count < b.fileName.count
        }
        if let first = results.first {
            selectedFileID = first.id
        }

        let currentQuery = query
        let unified = unifiedSearch
        searchTask = Task {
            if let outcome = try? await unified.search(parsed: parsed, limit: 24),
               !Task.isCancelled, currentQuery == query {
                let previousID = self.selectedFileID
                self.results = outcome.hits.map { hit in
                    FileSearchResult(
                        id: hit.fileID,
                        fileName: hit.fileName,
                        path: hit.path,
                        fileExtension: hit.ext.isEmpty ? nil : hit.ext,
                        byteSize: hit.byteSize,
                        matchRanges: hit.matchRanges
                    )
                }
                self.hybridResults = outcome.hits.compactMap { hit in
                    guard hit.matchKind == "content" || !hit.snippet.isEmpty else { return nil }
                    return HybridSearch.Result(
                        chunkID: hit.chunkID,
                        fileID: hit.fileID,
                        fileName: hit.fileName,
                        path: hit.path,
                        snippet: hit.snippet,
                        pageNumber: hit.pageNumber,
                        mediaTimestampMs: hit.mediaTimestampMs,
                        lineStart: hit.lineStart,
                        lineEnd: nil,
                        rrfScore: Double(hit.score)
                    )
                }
                // Stable selection over the exact ordered list using shared helper.
                let resolved = CommandBarSelection.resolve(
                    orderedIDs: outcome.hits.map(\.fileID),
                    previousID: previousID,
                    userMovedSelection: self.userMovedSelection
                )
                self.selection = resolved.index
                self.selectedFileID = resolved.selectedID
                // Extract verified AnswerCard from full passages (never guesses).
                if !parsed.freeText.isEmpty,
                   let passages = try? await unified.passages(for: parsed.freeText, limit: 4),
                   !Task.isCancelled, currentQuery == query {
                    self.answerCard = AnswerCardExtractor.extract(query: parsed.freeText, passages: passages)
                }
            }
        }
    }

    public func loadOpeningRecents() {
        let unified = unifiedSearch
        Task {
            let all = (try? await unified.search(parsed: ParsedQuery(freeText: "", kindFilter: "all"), limit: 15).hits) ?? []
            let safe = all.filter { !AnswerCardExtractor.isSensitiveDocument(fileName: $0.fileName, path: $0.path, category: $0.category) }
            self.openingRecents = Array(safe.prefix(3))
        }
    }

    public func removeFilterToken(_ token: FilterToken) {
        if !token.rawText.isEmpty {
            query = query
                .replacingOccurrences(of: token.rawText, with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "  ", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        search()
    }

    public func removeAllFilters() {
        let parsed = QueryFilterParser.parse(query)
        query = parsed.freeText
        search()
    }

    public func runAsk() {
        let question = String(query.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        inferenceRuntime.touch()
        askIsLoading = true
        askResponse = nil
        let unified = unifiedSearch
        let engine = askEngine
        askTask?.cancel()
        askTask = Task {
            let response = try? await engine.ask(question: question) { q in
                (try? await unified.passages(for: q, limit: 8)) ?? []
            }
            guard !Task.isCancelled else { return }
            self.askResponse = response ?? AskResponse(outcome: .abstained(closestFiles: []))
            self.askIsLoading = false
        }
    }

    public func buildChorePreview() {
        let request = String(query.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        inferenceRuntime.touch()
        doError = nil
        doPreview = nil
        doPlan = nil

        guard !choreCandidates.isEmpty else {
            doError = "Select files from Search first, then type > followed by your chore."
            return
        }
        let candidates = Array(choreCandidates.prefix(25))

        let planner = chorePlanner
        let executor = choreExecutor
        choreTask?.cancel()
        choreTask = Task {
            do {
                let plan = try await planner.plan(request: request, candidateFiles: candidates)
                guard !Task.isCancelled else { return }
                guard let plan else {
                    self.doError = "I couldn't map that request to a safe chore yet."
                    return
                }
                let preview = try executor.preview(plan)
                self.doPlan = plan
                self.doPreview = preview
            } catch {
                guard !Task.isCancelled else { return }
                self.doError = "Preview failed: \(error.localizedDescription)"
            }
        }
    }

    public func executeCurrentChore() {
        guard let plan = doPlan else { return }
        doIsRunning = true
        let editor = doPreview.map { DoChoreEditor(preview: $0) }
        let undoLabel = editor?.specificUndoLabel ?? "Undo \(plan.verb.lowercased())"
        let description = undoLabel.replacingOccurrences(of: "Undo ", with: "")
        do {
            let batchID = try choreExecutor.execute(plan, intentDescription: description)
            lastBatchID = batchID
            doPreview = nil
            doPlan = nil
            showToast("Done. ⌘Z: \(undoLabel).")
        } catch {
            doError = "Chore failed: \(error.localizedDescription)"
        }
        doIsRunning = false
    }

    public func loadNetworkLog() {
        let latest = (try? database.recentNetworkEvents(limit: 100)) ?? []
        if latest != networkLog { networkLog = latest }
    }
}

/// Writes NetworkGate audit events into the settings-table-backed network_events log,
/// which Settings → Network reads back.
public final class DatabaseNetworkEventSink: NetworkEventSink, @unchecked Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    public func record(_ event: NetworkEvent) {
        try? database.recordNetworkEvent(event)
    }
}
