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
    /// Full search hits behind `results`: dates, snippets, categories and match reasons.
    @Published private(set) var hitsByID: [String: UnifiedSearch.Hit] = [:]
    /// Filenames one or two typos away, offered when a search finds nothing.
    @Published private(set) var closeSuggestions: [String] = []
    @Published var activeTokens: [FilterToken] = []
    @Published var statusText = "0 files · offline"
    private var pauseReason: String?
    @Published var indexingProgressText = "Idle"
    @Published var searchableCount = 0
    @Published var reclaimableText = ""
    @Published var toastMessage: String?

    // Preview / Ask / Do state
    @Published var showPreview = false
    @Published var answerCard: AnswerCard?
    @Published var openingRecents: [UnifiedSearch.Hit] = []
    /// The place in a file the preview shows when it isn't the selected row's own match:
    /// an answer card's source, or another match reached with the stepper.
    @Published var previewTarget: RetrievedChunk?
    @Published private(set) var previewMatches: [RetrievedChunk] = []
    @Published var askIsLoading = false
    @Published var askResponse: AskResponse?
    @Published var doEditor: DoChoreEditor?
    @Published var doSizeChangeBytes: Int64?
    /// Files a `>` chore will work on, taken from the last search.
    @Published private(set) var choreCandidates: [URL] = []
    static let choreFileLimit = 25
    @Published var doError: String?
    @Published var doIsRunning = false
    @Published var lastBatchID: UUID?

    /// Inbox suggestions waiting for a decision; drives the sidebar badge.
    @Published private(set) var inboxReviewCount = 0
    /// Number of items pinned on the cross-search File Shelf.
    @Published private(set) var shelfCount = 0
    /// Pre-filled rule draft handed from Inbox "Review Rule" to RulesView.
    @Published var pendingRuleDraft: CompiledRule?
    /// Dated fact preview requested from a reminder, an Inbox row, or a notification click.
    /// Owned by app state so it works on any tab and even when the main window was closed.
    @Published var previewedFact: DatedFact?

    /// Dates found in files, shared by Home, Coming Up and the sidebar.
    @Published private(set) var comingUp = DatedFactStore.GroupedFacts(overdue: [], next30Days: [], later: [])
    @Published private(set) var comingUpLoaded = false
    /// The date chosen on Home, so Coming Up opens on it.
    @Published var focusedFactID: String?
    /// Set by a page to send the main window somewhere else.
    @Published var requestedSection: SidebarItem?
    private var hasCheckedReclaimable = false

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
    let companionServer: CompanionServerController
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
            ? "Apple Intelligence"
            : "Quoted from your files"
    }

    public init(storageRoot: URL? = nil, throttleProbe: ThrottleProbe = .system()) throws {
        let folder: URL
        if let storageRoot {
            folder = storageRoot
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            folder = support.appendingPathComponent("Dowse", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let databasePath = folder.appendingPathComponent("dowse.sqlite").path
        // A test copy of the app gets a test phone server: another port, and nothing from the real folders.
        companionServer = storageRoot == nil ? CompanionServerController() : CompanionServerController(
            port: 18942,
            extraArguments: [
                "--support-dir", folder.path,
                "--inbox-dir", folder.appendingPathComponent("Inbox", isDirectory: true).path,
                "--db", databasePath
            ]
        )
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
            throttleProbe: throttleProbe,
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
                self.pauseReason = progress.pauseReason
                let nextPause = progress.pauseReason
                if self.pauseReason != nextPause {
                    self.pauseReason = nextPause
                }
                let nextText: String
                if let reason = progress.pauseReason {
                    nextText = "Paused: \(reason)"
                } else if progress.queued + progress.processing > 0 {
                    nextText = "Indexing \(progress.queued + progress.processing) remaining"
                } else {
                    nextText = "Up to date"
                }
                if self.indexingProgressText != nextText {
                    self.indexingProgressText = nextText
                }
                let isBusy = progress.queued + progress.processing > 0
                if isBusy || nextText == "Up to date" {
                    self.refreshStatus(throttled: isBusy)
                }
            }
        }

        coordinator.start()
        reloadFolders()
        refreshStatus()
        refreshInboxCount()
        refreshShelfCount()
        // Warm up word embeddings off the main thread so the first search feels instant.
        let warmDB = self.database
        Task.detached(priority: .utility) {
            _ = try? await AppleNaturalLanguageEmbeddingProvider().embed(texts: ["warmup"])
            _ = DatedFactStore(database: warmDB).refreshAll(batchSize: 100)
        }
        // Keep watched folders fresh on launch (skips unchanged & iCloud dataless files).
        let accessibleRoots = bookmarkStore.resolveWatchRoots().filter(\.isAccessible).map(\.root)
        if !accessibleRoots.isEmpty {
            scanRoots(accessibleRoots)
        }
        // Backfill structured document categories, OCR/PDF entities, added_at, and iCloud cache asynchronously under a lease.
        let indexer = self.unifiedSearch.entityIndexer
        let identity = FileIdentityStore(database: self.database)
        let privacyDB = self.database
        let owner = "dowse-app-\(ProcessInfo.processInfo.processIdentifier)"
        Task.detached(priority: .utility) {
            await indexer.runStartupBackfills(owner: owner)
            _ = await FilePrivacyStore(database: privacyDB).recheckExistingFilesAsync(owner: owner)
            while identity.backfillAddedAt(batchSize: 100) > 0 {
                await Task.yield()
            }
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

    private var lastStatusCountAt: Date = .distantPast
    private var statusRefreshInFlight = false

    public func refreshStatus(throttled: Bool = false) {
        if throttled && Date().timeIntervalSince(lastStatusCountAt) < 10 {
            return
        }
        guard !statusRefreshInFlight else { return }
        statusRefreshInFlight = true
        lastStatusCountAt = Date()
        let engine = self.searchEngine
        let currentPause = self.pauseReason
        Task.detached(priority: .utility) { [weak self] in
            let count = (try? engine.searchableFileCount()) ?? 0
            await MainActor.run {
                guard let self else { return }
                self.statusRefreshInFlight = false
                if count != self.searchableCount {
                    self.searchableCount = count
                    // Dates are read as each file is indexed, so nothing more to scan here.
                    self.refreshInboxCount()
                }
                let nextStatus = DesignSystem.countString(self.searchableCount, singular: "file") + (currentPause.map { " · indexing paused, \($0)" } ?? " · on this Mac only")
                if self.statusText != nextStatus {
                    self.statusText = nextStatus
                }
            }
        }
    }

    public func preWarmInference() {
        inferenceRuntime.preWarm()
    }

    public func recordInteraction(fileID: String, action: PersonalMemoryStore.Action) {
        guard !query.isEmpty else { return }
        unifiedSearch.memory.record(query: query, fileID: fileID, action: action)
    }

    /// Cached set of file IDs currently hidden from AI tools (loaded off the main thread).
    @Published public var hiddenFromAIIDs: Set<String> = []

    public func isHiddenFromAI(fileID: String) -> Bool {
        hiddenFromAIIDs.contains(fileID)
    }

    public func refreshHiddenFromAI(for fileIDs: [String]) {
        guard !fileIDs.isEmpty else { return }
        let db = self.database
        Task.detached(priority: .utility) { [weak self] in
            let store = FilePrivacyStore(database: db)
            var hidden = Set<String>()
            for id in fileIDs where store.isPrivateForAI(fileID: id) {
                hidden.insert(id)
            }
            await MainActor.run {
                guard let self else { return }
                var next = self.hiddenFromAIIDs
                for id in fileIDs {
                    if hidden.contains(id) {
                        next.insert(id)
                    } else {
                        next.remove(id)
                    }
                }
                if self.hiddenFromAIIDs != next {
                    self.hiddenFromAIIDs = next
                }
            }
        }
    }

    public func toggleHideFromAI(fileID: String) {
        let store = FilePrivacyStore(database: database)
        let hide = !store.isPrivateForAI(fileID: fileID)
        store.setUserOverride(fileID: fileID, isPrivate: hide)
        if hide {
            hiddenFromAIIDs.insert(fileID)
        } else {
            hiddenFromAIIDs.remove(fileID)
        }
        showToast(hide ? "Hidden from AI tools" : "Allowed for AI tools")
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
    private var matchesTask: Task<Void, Never>?
    private var recentsTask: Task<Void, Never>?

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
        previewTarget = nil
        previewMatches = []
        closeSuggestions = []
        clearChore()

        guard !query.isEmpty else {
            results = []
            hitsByID = [:]
            activeTokens = []
            answerCard = nil
            loadOpeningRecents()
            return
        }
        if query.hasPrefix("?") || query.hasPrefix(">") {
            if !results.isEmpty {
                choreCandidates = results.map { URL(fileURLWithPath: $0.path) }
            }
            results = []
            hitsByID = [:]
            activeTokens = []
            answerCard = nil
            return
        }

        let parsed = QueryFilterParser.parse(query)
        // Natural date queries ("what expires soon", "bills due this month") answer directly from Coming Up dates.
        let dateFacts = DatedFactStore(database: database).facts(forNaturalQuery: query)
        if !dateFacts.isEmpty {
            let mappedHits = dateFacts.map(UnifiedSearch.Hit.init(fact:))
            hitsByID = Dictionary(mappedHits.map { ($0.fileID, $0) }, uniquingKeysWith: { a, _ in a })
            results = mappedHits.map { hit in
                FileSearchResult(
                    id: hit.fileID,
                    fileName: hit.fileName,
                    path: hit.path,
                    fileExtension: hit.ext,
                    byteSize: hit.byteSize,
                    matchRanges: []
                )
            }
            activeTokens = []
            answerCard = nil
            closeSuggestions = []
            if let first = mappedHits.first {
                selectedFileID = first.fileID
                selection = 0
            }
            return
        }
        activeTokens = FilterToken.make(from: parsed, query: query)
        answerCard = nil

        choreCandidates = []
        hitsByID = [:]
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
                self.hitsByID = Dictionary(outcome.hits.map { ($0.fileID, $0) }, uniquingKeysWith: { first, _ in first })
                // Stable selection over the exact ordered list using shared helper.
                let resolved = CommandBarSelection.resolve(
                    orderedIDs: outcome.hits.map(\.fileID),
                    previousID: previousID,
                    userMovedSelection: self.userMovedSelection
                )
                self.selection = resolved.index
                self.selectedFileID = resolved.selectedID
                if outcome.hits.isEmpty {
                    let names = await unified.closeFileNames(to: parsed.freeText)
                    guard !Task.isCancelled, currentQuery == self.query else { return }
                    self.closeSuggestions = names
                    return
                }
                // Extract verified AnswerCard from full passages (never guesses).
                if !parsed.freeText.isEmpty,
                   let passages = try? await unified.passages(for: UnifiedSearch.explicitFilterQuery(parsed), limit: 4),
                   !Task.isCancelled, currentQuery == query {
                    let sensitive = Set(outcome.hits.filter {
                        AnswerCardExtractor.isSensitiveDocument(fileName: $0.fileName, path: $0.path, category: $0.category)
                    }.map(\.fileID))
                    self.answerCard = AnswerCardExtractor.extract(query: parsed.freeText, passages: passages, sensitiveFileIDs: sensitive)
                }
            }
        }
    }

    public func loadOpeningRecents() {
        let unified = unifiedSearch
        recentsTask?.cancel()
        recentsTask = Task {
            let all = (try? await unified.search(parsed: ParsedQuery(freeText: "", kindFilter: "all"), limit: 15).hits) ?? []
            guard !Task.isCancelled else { return }
            let safe = all.filter { !AnswerCardExtractor.isSensitiveDocument(fileName: $0.fileName, path: $0.path, category: $0.category) }
            self.openingRecents = Array(safe.prefix(5))
        }
    }

    /// Finds every match inside the previewed file so the preview can step through them.
    public func loadPreviewMatches(fileID: String?) {
        matchesTask?.cancel()
        previewMatches = []
        guard let fileID, !query.isEmpty, !query.hasPrefix("?"), !query.hasPrefix(">") else { return }
        let unified = unifiedSearch
        let currentQuery = query
        matchesTask = Task {
            let found = await unified.matches(in: fileID, for: currentQuery)
            guard !Task.isCancelled, currentQuery == self.query else { return }
            self.previewMatches = found
        }
    }

    public func refreshInboxCount() {
        let database = database
        Task.detached(priority: .utility) {
            let skipped = ProactiveEngine.skippedTriageIDs(database: database)
            let count = ProactiveEngine(database: database).inboxTriageSuggestions(limit: 99, excludingIDs: skipped).count
            await MainActor.run { self.inboxReviewCount = count }
        }
    }

    public func refreshComingUp() {
        let database = database
        Task.detached(priority: .utility) {
            let grouped = DatedFactStore(database: database).upcomingGrouped()
            await MainActor.run {
                self.comingUp = grouped
                self.comingUpLoaded = true
            }
        }
    }

    /// Everything with a date, soonest first.
    var upcomingFacts: [DatedFact] { comingUp.overdue + comingUp.next30Days + comingUp.later }

    /// Works out once per launch how much Clean Up could free, so Home can say so.
    public func checkReclaimableOnce() {
        guard !hasCheckedReclaimable, searchableCount > 0 else { return }
        hasCheckedReclaimable = true
        let database = database
        Task.detached(priority: .background) {
            guard let findings = try? CleanupAnalyzer(database: database).analyze().onDiskOnly() else { return }
            let bytes = CleanupGroup.safeBytes(in: findings)
            await MainActor.run { self.setReclaimable(bytes) }
        }
    }

    func setReclaimable(_ bytes: Int64) {
        reclaimableText = bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : ""
    }

    public func refreshShelfCount() {
        let count = FileShelfStore(database: database).count
        self.shelfCount = count
    }

    public func addToShelf(fileID: String) {
        FileShelfStore(database: database).add(fileID: fileID)
        refreshShelfCount()
        showToast("Added to shelf.")
    }

    public func protectFolder(forFilePath path: String) {
        let folder = (path as NSString).deletingLastPathComponent
        guard !folder.isEmpty else { return }
        var folders = SafetySettingsStore.protectedFolders(database: database)
        if !folders.contains(folder) {
            folders.append(folder)
            SafetySettingsStore.setProtectedFolders(folders, database: database)
        }
        refreshInboxCount()
        showToast("Protected \((folder as NSString).lastPathComponent).")
    }

    public func removeFilterToken(_ token: FilterToken) {
        query = QueryFilterParser.removing(filter: token.rawText, from: query)
        search()
    }

    public func removeAllFilters() {
        let parsed = QueryFilterParser.parse(query)
        query = parsed.freeText
        search()
    }

    public func openFactPreview(_ fact: DatedFact) {
        previewedFact = fact
    }

    public func runAsk() {
        let question = String(query.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        inferenceRuntime.touch()
        askIsLoading = true
        askResponse = nil
        let unified = unifiedSearch
        let engine = askEngine
        // Filters narrow retrieval; they aren't part of the question being answered.
        let wording = QueryFilterParser.parseExplicitFiltersOnly(question).freeText
        askTask?.cancel()
        askTask = Task {
            let response = try? await engine.ask(question: wording.isEmpty ? question : wording) { _ in
                (try? await unified.passages(for: question, limit: 8)) ?? []
            }
            guard !Task.isCancelled else { return }
            self.askResponse = response ?? AskResponse(outcome: .abstained(closestFiles: [], closestFileIDs: []))
            self.askIsLoading = false
        }
    }

    public func clearChore() {
        doEditor = nil
        doSizeChangeBytes = nil
        doError = nil
    }

    public func buildChorePreview() {
        let request = String(query.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        inferenceRuntime.touch()
        clearChore()

        guard !choreCandidates.isEmpty else {
            doError = "Search for the files first, then type > and what to do with them."
            return
        }
        let candidates = Array(choreCandidates.prefix(Self.choreFileLimit))
        let planner = chorePlanner
        choreTask?.cancel()
        choreTask = Task {
            do {
                let plan = try await planner.plan(request: request, candidateFiles: candidates)
                guard !Task.isCancelled else { return }
                guard let plan else {
                    self.doError = "Dowse doesn’t know how to do that yet."
                    return
                }
                try self.showChore(plan)
            } catch {
                guard !Task.isCancelled else { return }
                self.doError = "Couldn’t prepare a preview. \(error.localizedDescription)"
            }
        }
    }

    /// Dry-runs a plan and opens it for editing.
    func showChore(_ plan: ChorePlan) throws {
        let preview = try choreExecutor.preview(plan)
        doError = nil
        doSizeChangeBytes = preview.estimatedSizeChangeBytes
        doEditor = DoChoreEditor(plan: plan, preview: preview)
    }

    /// Runs an edited chore through the ledger, then updates the index entries of files that
    /// moved so search and Inbox don't keep pointing at the old place.
    func run(_ editor: DoChoreEditor, describedAs description: String) async -> Result<UUID, Error> {
        let executor = choreExecutor
        let coordinator = coordinator
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                let batchID = try executor.execute(editor, intentDescription: description)
                if editor.canEditNames {
                    for row in editor.includedRows { _ = try? coordinator.indexSingleFile(at: editor.targetURL(for: row)) }
                }
                return batchID
            }
        }.value
        if case .success(let batchID) = result { lastBatchID = batchID }
        refreshStatus()
        refreshInboxCount()
        return result
    }

    /// Runs exactly what the editor shows. Converting or merging can take a while, so the
    /// work happens off the main thread.
    public func executeCurrentChore() {
        guard let editor = doEditor, editor.canRun, !doIsRunning else { return }
        doIsRunning = true
        let undoLabel = editor.specificUndoLabel
        let startedQuery = query
        Task {
            let result = await run(editor, describedAs: editor.actionLabel)
            doIsRunning = false
            switch result {
            case .success:
                if query == startedQuery { clearChore() }
                choreCandidates = []
                showToast("Done. ⌘Z to \(undoLabel.prefix(1).lowercased() + undoLabel.dropFirst()).")
            case .failure(let error):
                if query == startedQuery { doEditor?.recalculate() }
                doError = error.localizedDescription
            }
        }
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
