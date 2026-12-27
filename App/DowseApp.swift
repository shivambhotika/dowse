import SwiftUI
import AppKit
import UserNotifications
import Engine
import AppUI
import DesignSystem

extension Notification.Name {
    static let dowseOpenFirstRun = Notification.Name("dowse.openFirstRun")
    static let dowseOpenRules = Notification.Name("dowse.openRules")
    static let dowseShortcutTested = Notification.Name("dowse.shortcutTested")
}

/// Holds the eagerly created app state. Created in the App struct's init, which runs
/// before any scene body or the application delegate, so no view ever renders without it.
@MainActor
enum AppServices {
    static var state: DowseAppState?
    static var startupError: String?
    static var hotkeyManager: HotkeyManager?
    static var isTestingShortcut = false
    /// Captured from the main window's SwiftUI environment so a notification click can
    /// reopen a closed window even on a cold launch.
    static var openMainWindow: (() -> Void)?

    @discardableResult
    static func registerShortcut(_ preset: String) -> Bool {
        let shortcut: HotkeyManager.Hotkey = preset == "controlOptionSpace" ? .controlOptionSpace : .optionSpace
        guard hotkeyManager?.register(shortcut) == .registered else { return false }
        UserDefaults.standard.set(preset, forKey: "dowse.hotkey")
        return true
    }
    #if DEBUG
    static var fixtureConfiguration: FixtureCapture.Configuration?
    #endif
}

@main
struct DowseApp: App {
    @NSApplicationDelegateAdaptor(DowseAppDelegate.self) private var delegate

    init() {
        #if DEBUG
        if let configuration = FixtureCapture.configuration(from: CommandLine.arguments) {
            AppServices.fixtureConfiguration = configuration
            let fixtureRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("dowse-fixture-state-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
            AppServices.state = try? DowseAppState(storageRoot: fixtureRoot, throttleProbe: FixtureCapture.steadyPower)
            try? AppServices.state?.database.setSetting("1", forKey: "hasCompletedFirstRun")
            return
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--storage-root"),
           idx + 1 < CommandLine.arguments.count {
            let rootURL = URL(fileURLWithPath: CommandLine.arguments[idx + 1], isDirectory: true)
            try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            AppServices.state = try? DowseAppState(storageRoot: rootURL)
            return
        }
        #endif
        do {
            AppServices.state = try DowseAppState()
        } catch {
            AppServices.startupError = error.localizedDescription
        }
    }

    var body: some Scene {
        WindowGroup("Dowse", id: "main") {
            if let state = AppServices.state {
                DowseMainWindow(state: state)
            } else if let errorMessage = AppServices.startupError {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Dowse couldn't open your data")
                        .font(.title2.weight(.semibold))
                    Text(errorMessage)
                        .font(.body)
                        .foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Quit Dowse") { NSApp.terminate(nil) }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(24)
                .frame(width: 440)
            } else {
                ProgressView()
            }
        }
        .windowResizability(.contentMinSize)

        Settings {
            if let state = AppServices.state {
                DowseSettingsView(state: state) { hotkey in
                    guard let manager = AppServices.hotkeyManager else { return .conflict }
                    return manager.register(hotkey)
                }
            }
        }
        .commands {
            if let updateURL = DowseUpdateConfig.downloadURL() {
                CommandGroup(after: .appInfo) {
                    Button("Check for Updates…") {
                        NSWorkspace.shared.open(updateURL)
                    }
                }
            }
            CommandGroup(replacing: .help) {
                Button("Run Setup Again") {
                    guard let state = AppServices.state else { return }
                    try? state.database.setSetting("1", forKey: "firstRunStep")
                    UserDefaults.standard.set(1, forKey: "dowse.firstRunStep")
                    NotificationCenter.default.post(name: .dowseOpenFirstRun, object: nil)
                }
                Button("Copy Diagnostics") {
                    guard let state = AppServices.state else { return }
                    let report = """
                    Dowse Diagnostics
                    macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
                    Indexed files: \(state.searchableCount)
                    Watched folders: \(state.storedFolders.count)
                    Protected folders: \(SafetySettingsStore.protectedFolders(database: state.database).count)
                    Suggestion wait days: \(SafetySettingsStore.cooldownDays(database: state.database))
                    """
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    state.showToast("Copied diagnostics.")
                }
            }
        }
    }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static func byteString(_ bytes: Int64) -> String {
        if bytes <= 0 {
            return "—"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

@MainActor
final class DowseAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    var state: DowseAppState? {
        AppServices.state
    }
    private var statusItem: NSStatusItem?
    private let commandBarController = CommandBarController()
    private var commandBarHost: CommandBarHost?
    private var notificationObserver: NSObjectProtocol?
    private var datesObserver: NSObjectProtocol?
    private var previewObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let configuration = AppServices.fixtureConfiguration, let state {
            NSApp.activate(ignoringOtherApps: true)
            Task {
                await FixtureCapture.run(configuration: configuration, state: state)
            }
            return
        }
        #endif

        UNUserNotificationCenter.current().delegate = self
        notificationObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("dowse.syncNotifications"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.syncNotifications() }
        }
        // App-level: date rescans update reminders even when Inbox isn't the active tab
        // or the main window is closed.
        datesObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("dowse.datesUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.syncNotifications() }
        }
        // App-level: a preview request works on any tab and reopens a closed window.
        previewObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("dowse.openFactPreview"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let fact = note.object as? DatedFact else { return }
            Task { @MainActor in
                self?.showMainWindow()
                AppServices.state?.openFactPreview(fact)
            }
        }
        setupMenuBarItem()
        registerDefaultHotkey()
        syncNotifications()
        state?.companionServer.startIfKeptOn()
    }

    func syncNotifications() {
        guard let state else { return }
        let enabled = UserDefaults.standard.bool(forKey: "dowse.notificationsEnabled")
        let showNames = UserDefaults.standard.bool(forKey: "dowse.notificationsShowNames")
        _ = DatedFactNotificationScheduler(store: DatedFactStore(database: state.database), database: state.database)
            .sync(enabled: enabled, showDocumentNames: showNames, sender: MacNotificationSender())
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let identifier = response.notification.request.identifier
        let fileID = (info["fileID"] as? String) ?? ""
        let path = (info["path"] as? String) ?? ""
        let rawPage = (info["pageNumber"] as? Int) ?? 0
        let pageNumber: Int? = rawPage > 0 ? rawPage : nil
        let sentence = (info["sentence"] as? String) ?? ""
        let kindRaw = (info["kind"] as? String) ?? DatedFact.Kind.expires.rawValue
        let isoDate = (info["isoDate"] as? String) ?? ""
        Task { @MainActor in
            if let db = AppServices.state?.database {
                DatedFactNotificationScheduler(store: DatedFactStore(database: db), database: db)
                    .markSent(identifier: identifier)
            }
            self.showMainWindow()
            if !fileID.isEmpty, !path.isEmpty {
                let fact = DatedFact(
                    id: identifier,
                    fileID: fileID,
                    fileName: (path as NSString).lastPathComponent,
                    path: path,
                    kind: DatedFact.Kind(rawValue: kindRaw) ?? .expires,
                    isoDate: isoDate,
                    pageNumber: pageNumber,
                    sentence: sentence,
                    fileMtime: 0
                )
                AppServices.state?.openFactPreview(fact)
            }
        }
        // Acknowledge immediately; window opening and marking sent happen on the main actor.
        completionHandler()
    }

    /// Shows local reminders while Dowse is the front app too (banner + sound).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    @MainActor
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let open = AppServices.openMainWindow {
            open()
        }
        if let window = NSApp.windows.first(where: { $0.canBecomeKey && !($0 is NSPanel) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        // Fallback if SwiftUI hasn't captured openWindow yet (cold launch):
        // create a fresh standard window after the current run-loop turn.
        DispatchQueue.main.async {
            if let window = NSApp.windows.first(where: { $0.canBecomeKey && !($0 is NSPanel) }) {
                window.makeKeyAndOrderFront(nil)
            } else {
                NSApp.sendAction(#selector(NSApplication.newWindowForTab(_:)), to: nil, from: nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    /// Menu bar glyph: the gold line and dot, 18 pt template image.
    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(named: "MenuBarGlyph") ?? NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Dowse")
            image?.isTemplate = true
            button.image = image
            button.action = #selector(toggleCommandBar)
            button.target = self
        }
        statusItem = item
    }

    private func registerDefaultHotkey() {
        let manager = HotkeyManager { [weak self] in
            Task { @MainActor in
                if AppServices.isTestingShortcut {
                    NotificationCenter.default.post(name: .dowseShortcutTested, object: nil)
                    return
                }
                self?.toggleCommandBar()
            }
        }
        AppServices.hotkeyManager = manager
        let preset = UserDefaults.standard.string(forKey: "dowse.hotkey") ?? "optionSpace"
        if !AppServices.registerShortcut(preset) {
            AppServices.registerShortcut(preset == "optionSpace" ? "controlOptionSpace" : "optionSpace")
        }
    }

    @objc func toggleCommandBar() {
        guard let state else {
            return
        }
        state.preWarmInference()
        if state.query.isEmpty { state.loadOpeningRecents() }
        if commandBarHost == nil {
            commandBarHost = CommandBarHost(state: state)
        }
        commandBarController.toggle { [weak self] in
            guard let host = self?.commandBarHost else {
                return AnyView(EmptyView())
            }
            return AnyView(CommandBarContainerView(host: host, onDismiss: { [weak self] in
                self?.commandBarController.dismiss()
            }, onResize: { [weak self] wide in
                self?.commandBarController.resize(wide: wide)
            }))
        }
    }
}

/// Holds command-bar interaction state across panel presentations.
@MainActor
final class CommandBarHost: ObservableObject {
    let state: DowseAppState

    init(state: DowseAppState) {
        self.state = state
    }

    var mode: CommandBarMode {
        if state.query.hasPrefix("?") {
            return .ask
        }
        if state.query.hasPrefix(">") {
            return .do
        }
        return .search
    }
}

/// Full live container bridging hybrid search, split preview, `?` Ask, `>` Do,
/// and ⌘Z undo into the Command Bar.
struct CommandBarContainerView: View {
    let host: CommandBarHost
    @ObservedObject private var state: DowseAppState
    let onDismiss: () -> Void
    let onResize: (Bool) -> Void
    @State private var showingActions = false
    @State private var pendingTrash: URL?
    @State private var citation: AskResponse.Source?
    @State private var undo: HistoryView.UndoSheetModel?
    @State private var actionError: String?
    @State private var selectedSource = 0
    @State private var focusRequest = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(host: CommandBarHost, onDismiss: @escaping () -> Void = {}, onResize: @escaping (Bool) -> Void = { _ in }) {
        self.host = host
        _state = ObservedObject(wrappedValue: host.state)
        self.onDismiss = onDismiss
        self.onResize = onResize
    }

    /// The rows on screen, in order. Selection, arrow keys, ⌘1–9 and actions all index into
    /// this, including the recent files shown before anything is typed.
    private var hits: [UnifiedSearch.Hit] {
        if state.query.isEmpty { return state.openingRecents }
        return state.results.map { result in
            // Filename hits appear first; the full hit replaces them a moment later.
            state.hitsByID[result.id] ?? UnifiedSearch.Hit(
                fileID: result.id, chunkID: result.id, fileName: result.fileName, path: result.path,
                ext: result.fileExtension ?? "", byteSize: result.byteSize, modifiedAt: 0, snippet: "",
                pageNumber: nil, lineStart: nil, mediaTimestampMs: nil, matchKind: "name", score: 0,
                isICloudOffloaded: false, category: "other", matchedConcepts: [], matchRanges: result.matchRanges
            )
        }
    }

    private var selectedHit: UnifiedSearch.Hit? {
        let hits = hits
        return hits.indices.contains(state.selection) ? hits[state.selection] : hits.first
    }

    private func select(_ index: Int) {
        let hits = hits
        guard hits.indices.contains(index) else { return }
        state.selection = index
        state.selectedFileID = hits[index].fileID
        state.userMovedSelection = true
        state.previewTarget = nil
    }

    // MARK: - Preview

    /// What the preview pane shows: an explicit target if there is one, else the selected row.
    private var previewed: RetrievedChunk? {
        if let target = state.previewTarget { return target }
        return selectedHit.map { hit in
            RetrievedChunk(
                chunkID: hit.chunkID, fileID: hit.fileID, fileName: hit.fileName, path: hit.path, text: hit.snippet,
                pageNumber: hit.pageNumber, mediaTimestampMs: hit.mediaTimestampMs, lineStart: hit.lineStart
            )
        }
    }

    private func matchPosition(of shown: RetrievedChunk) -> (index: Int, count: Int)? {
        let matches = state.previewMatches
        guard matches.first?.fileID == shown.fileID else { return nil }
        let index = matches.firstIndex { $0.chunkID == shown.chunkID }
            ?? matches.firstIndex { $0.pageNumber != nil && $0.pageNumber == shown.pageNumber }
        return (index ?? 0, matches.count)
    }

    private func stepMatch(_ offset: Int, from shown: RetrievedChunk) {
        guard let position = matchPosition(of: shown) else { return }
        let next = position.index + offset
        guard state.previewMatches.indices.contains(next) else { return }
        state.previewTarget = state.previewMatches[next]
    }

    @ViewBuilder private var searchPreview: some View {
        if let shown = previewed {
            SplitPreviewView(
                path: shown.path,
                fileName: shown.fileName,
                snippet: shown.text.isEmpty ? nil : shown.text,
                pageNumber: shown.pageNumber,
                lineStart: shown.lineStart,
                mediaTimestampMs: shown.mediaTimestampMs,
                onOpen: { NSWorkspace.shared.open(URL(fileURLWithPath: shown.path)) },
                onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: shown.path)]) },
                matchPosition: matchPosition(of: shown),
                onStepMatch: { stepMatch($0, from: shown) }
            )
        }
    }

    // MARK: - Modes

    private func submit() {
        switch host.mode {
        case .search:
            openSelection()
        case .ask:
            // Return asks; once answered, Return again shows the source.
            if case .answered(let answer) = state.askResponse?.outcome, answer.sources.indices.contains(selectedSource) {
                citation = answer.sources[selectedSource]
            } else {
                state.runAsk()
            }
        case .do:
            if state.doEditor != nil { state.executeCurrentChore() } else { state.buildChorePreview() }
        }
    }

    /// Starts typing in Ask with a file already chosen.
    private func ask(about fileName: String, question: String = "") {
        state.query = "? \(QueryFilterParser.folderFilter(fileName)) \(question)"
        state.search()
        focusRequest += 1
    }

    private var modeContent: AnyView? {
        switch host.mode {
        case .search: return nil
        case .ask: return AnyView(askContent)
        case .do: return AnyView(doContent)
        }
    }

    private var askContent: some View {
        AskResultView(
            isLoading: state.askIsLoading,
            response: state.askResponse,
            tierLabel: state.askTierLabel,
            onOpenSource: { citation = $0 },
            onSearchFile: { fileName in
                state.query = fileName
                state.search()
            },
            onCopyWithSources: { answer in
                let body = answer.sentences.map { "\($0.text) " + $0.citations.map { "[\($0)]" }.joined() }.joined(separator: " ")
                let sources = answer.sources.map { "[\($0.index)] \($0.fileName)" + ($0.pageNumber.map { " (p. \($0))" } ?? "") }.joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(body)\n\nSources:\n\(sources)", forType: .string)
                state.showToast("Copied answer with sources")
            },
            onAskFollowUp: {
                state.query = "? "
                state.search()
                focusRequest += 1
            },
            onLimitToFile: { fileName in
                let question = QueryFilterParser.parseExplicitFiltersOnly(String(state.query.dropFirst())).freeText
                ask(about: fileName, question: question)
                state.runAsk()
            },
            searchedFileCount: state.searchableCount,
            toast: state.toastMessage,
            selectedSourceIndex: $selectedSource
        )
    }

    private var doContent: some View {
        VStack(spacing: 0) {
            DoEditorView(
                editor: $state.doEditor,
                candidates: state.choreCandidates,
                candidateLimit: DowseAppState.choreFileLimit,
                sizeChangeBytes: state.doSizeChangeBytes,
                errorMessage: state.doError,
                isRunning: state.doIsRunning,
                onChooseDestination: {
                    if let folder = FolderPicker.choose(startingAt: state.doEditor?.destination) {
                        state.doEditor?.updateDestination(folder)
                    }
                },
                onRun: { state.executeCurrentChore() },
                onCancel: { state.clearChore() }
            )
            if state.doEditor == nil {
                Divider().overlay(DesignSystem.hairline)
                HStack {
                    Text(state.toastMessage ?? "Nothing changes until you confirm")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if state.lastBatchID != nil {
                        Button(action: showUndo) {
                            HStack(spacing: 4) {
                                Text("Undo")
                                DesignSystem.Keycap("⌘Z")
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 40)
            }
        }
    }

    var body: some View {
        let hits = hits
        HStack(spacing: 0) {
            CommandBarView(
                query: Binding(
                    get: { state.query },
                    set: { newValue in
                        guard newValue != state.query else { return }
                        state.query = newValue
                        state.search()
                    }
                ),
                selection: Binding(get: { state.selection }, set: { select($0) }),
                mode: host.mode,
                tokens: state.activeTokens,
                groups: resultGroups(hits),
                statusText: state.shelfCount > 0 ? "\(state.statusText) · \(state.shelfCount) on shelf" : state.statusText,
                toast: state.toastMessage,
                onSubmit: submit,
                onReveal: revealSelection,
                onActions: { showingActions.toggle() },
                isEmbedded: true,
                onTogglePreview: { state.showPreview.toggle() },
                answerCard: state.answerCard,
                onCopyAnswerCard: { card in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(card.value, forType: .string)
                    state.showToast(card.isSensitive ? "Copied" : "Copied \(card.value)")
                },
                onShowAnswerSource: { card in
                    // Shows the card's own page, whether or not its file is in the list.
                    if let index = hits.firstIndex(where: { $0.fileID == card.fileID }) { select(index) }
                    state.previewTarget = RetrievedChunk(
                        chunkID: "\(card.fileID)#answer", fileID: card.fileID, fileName: card.fileName, path: card.path,
                        text: card.isSensitive ? "" : card.passage, pageNumber: card.pageNumber,
                        mediaTimestampMs: card.mediaTimestampMs, lineStart: card.lineStart
                    )
                    state.showPreview = true
                },
                onRemoveToken: { state.removeFilterToken($0) },
                onRemoveFilters: { state.removeAllFilters() },
                closeSuggestions: state.closeSuggestions,
                onSelectSuggestion: { name in
                    state.query = name
                    state.search()
                    focusRequest += 1
                },
                highlightTerms: UnifiedSearch.tokenize(QueryFilterParser.parse(state.query).freeText),
                modeContent: modeContent,
                focusRequest: focusRequest
            )
            if host.mode == .search, state.showPreview, previewed != nil {
                Divider().overlay(DesignSystem.hairline)
                searchPreview.frame(width: 339, height: 500)
            } else if host.mode == .ask, let source = citation {
                Divider().overlay(DesignSystem.hairline)
                SplitPreviewView(
                    path: source.path, fileName: source.fileName, snippet: source.passage,
                    pageNumber: source.pageNumber, lineStart: source.lineStart,
                    mediaTimestampMs: source.mediaTimestampMs,
                    onOpen: { NSWorkspace.shared.open(URL(fileURLWithPath: source.path)) },
                    onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source.path)]) }
                )
                .frame(width: 339, height: 500)
            }
        }
        .frame(height: 500)
        .background {
            if reduceTransparency { DesignSystem.panelSolid } else { Rectangle().fill(.regularMaterial) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DesignSystem.hairline))
        .onChange(of: wide, initial: true) { _, value in onResize(value) }
        .onChange(of: state.query) { _, _ in
            citation = nil
            selectedSource = 0
        }
        .onChange(of: state.showPreview && host.mode == .search ? previewed?.fileID : nil, initial: true) { _, fileID in
            state.loadPreviewMatches(fileID: fileID)
        }
        .onAppear { if state.query.isEmpty { state.loadOpeningRecents() } }
        .onExitCommand {
            if showingActions { showingActions = false }
            else if citation != nil { citation = nil }
            else if state.showPreview && host.mode == .search { state.showPreview = false }
            else if state.doEditor != nil { if !state.doIsRunning { state.clearChore() } }
            else { onDismiss() }
        }
        .background {
            Group {
                Button("Actions") { if host.mode == .search, selectedHit != nil { showingActions.toggle() } }
                    .keyboardShortcut("k", modifiers: .command)
                Button("Reveal") { revealSelection() }
                    .keyboardShortcut(.return, modifiers: .command)
                Button("Undo") { showUndo() }
                    .keyboardShortcut("z", modifiers: .command)
                Button("Copy path") { handleAction("copypath") }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Button("Move") { handleAction("move") }
                    .keyboardShortcut("m", modifiers: .command)
                Button("Trash") { handleAction("trash") }
                    .keyboardShortcut(.delete, modifiers: .command)
                ForEach(1...9, id: \.self) { num in
                    Button("Open \(num)") {
                        guard host.mode == .search, hits.indices.contains(num - 1) else { return }
                        select(num - 1)
                        openSelection()
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(num)")), modifiers: .command)
                }
            }.opacity(0).accessibilityHidden(true).frame(width: 0, height: 0)
        }
        .sheet(item: $undo) { model in
            UndoSheetContainer(state: state, batchID: model.id, batchName: model.batchName) {
                undo = nil
                state.search()
            }
        }
        .confirmationDialog("Move to Trash?", isPresented: Binding(
            get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }
        ), presenting: pendingTrash) { url in
            Button("Move to Trash", role: .destructive) {
                do {
                    state.lastBatchID = try state.ledger.executeTrash([TrashPlan(source: url)], intentDescription: "Trash \(url.lastPathComponent)")
                    state.showToast("Moved \(url.lastPathComponent) to Trash. ⌘Z to undo.")
                    state.search()
                } catch { actionError = error.localizedDescription }
            }
        } message: { url in
            Text("\((url.path as NSString).abbreviatingWithTildeInPath) → Trash. You can undo this in History.")
        }
        .alert("File action unavailable", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: { Text(actionError ?? "") }
        .onChange(of: selectedHit?.fileID, initial: true) { _, id in
            if let id { state.refreshHiddenFromAI(for: [id]) }
        }
        .popover(isPresented: $showingActions, arrowEdge: .bottom) {
            ActionPanelView(items: ActionPanelItem.standard(isHiddenFromAI: selectedHit.map { state.isHiddenFromAI(fileID: $0.fileID) } ?? false), filter: "") { item in
                showingActions = false
                handleAction(item.id)
            }
        }
        .onKeyPress(.rightArrow) {
            guard host.mode == .search, !hits.isEmpty, !state.showPreview, caretIsAtEnd else { return .ignored }
            state.showPreview = true
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard host.mode == .search, !hits.isEmpty else { return .ignored }
            select(min(hits.count - 1, state.selection + 1))
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard host.mode == .search, !hits.isEmpty else { return .ignored }
            select(max(0, state.selection - 1))
            return .handled
        }
    }

    /// → opens the preview only when it has no text left to move through.
    private var caretIsAtEnd: Bool {
        guard let editor = CommandBarPanel.fieldEditor else { return true }
        return editor.selectedRange() == NSRange(location: (editor.string as NSString).length, length: 0)
    }

    private var wide: Bool {
        (host.mode == .search && state.showPreview && previewed != nil)
            || (host.mode == .ask && citation != nil)
    }

    private func showUndo() {
        guard let summaries = try? state.ledger.recentBatches(),
              let batch = summaries.first(where: { !$0.isReverted }) else {
            state.showToast("Nothing to undo.")
            return
        }
        undo = HistoryView.UndoSheetModel(id: batch.id, batchName: batch.intentDescription)
    }

    private func resultGroups(_ hits: [UnifiedSearch.Hit]) -> [(label: String, rows: [CommandBarRow])] {
        guard let first = hits.first else { return [] }
        let isOpening = state.query.isEmpty
        let rows = hits.map { hit in
            let visual = FileKindVisuals.iconAndTint(for: hit.fileName)
            let place = FileKindVisuals.locationBadge(page: hit.pageNumber, lineStart: hit.lineStart, mediaTimestampMs: hit.mediaTimestampMs)
            let text = hit.snippet.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let snippet = text.isEmpty ? nil : [place, text].compactMap { $0 }.joined(separator: " · ")
            return CommandBarRow(
                id: hit.fileID,
                title: hit.fileName,
                snippet: isOpening ? nil : snippet,
                location: FriendlyLocation.format(path: hit.path, modifiedAt: hit.modifiedAt),
                kindIcon: visual.icon,
                kindTint: visual.tint,
                matchRanges: hit.matchRanges,
                fullPath: hit.path,
                reason: !isOpening && hit.matchRanges.isEmpty ? BestMatchReason.describe(hit: hit, query: freeText) : nil
            )
        }
        if isOpening { return [(label: "Recent", rows: rows)] }
        // Until the full hit arrives there is nothing true to say about why it matched.
        let reason = state.hitsByID[first.fileID].map { BestMatchReason.describe(hit: $0, query: freeText) }
        var groups = [(label: ["Best match", freeText.isEmpty ? nil : reason].compactMap { $0 }.joined(separator: " · "), rows: [rows[0]])]
        if rows.count > 1 { groups.append((label: "Files", rows: Array(rows.dropFirst()))) }
        return groups
    }

    private var freeText: String { QueryFilterParser.parse(state.query).freeText }

    private func handleAction(_ id: String) {
        guard host.mode == .search, let selected = selectedHit else { return }
        let url = URL(fileURLWithPath: selected.path)
        switch id {
        case "open": NSWorkspace.shared.open(url)
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting([url])
        case "quicklook": state.showPreview.toggle()
        case "copypath":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(selected.path, forType: .string)
            state.showToast("Copied path")
        case "hidefromai":
            state.toggleHideFromAI(fileID: selected.fileID)
        case "ask":
            ask(about: selected.fileName)
        case "shelf":
            state.addToShelf(fileID: selected.fileID)
        case "protect":
            state.protectFolder(forFilePath: selected.path)
        case "move":
            let protected = SafetySettingsStore.protectedFolders(database: state.database)
            if CleanupSafety.isProtected(path: selected.path, protectedFolders: protected) {
                let alert = NSAlert()
                alert.messageText = "Move protected file?"
                alert.informativeText = "\(selected.fileName) is inside a protected folder. Do you still want to move it?"
                alert.alertStyle = .warning
                alert.addButton(withTitle: "Move Anyway")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            guard let destination = FolderPicker.choose(startingAt: url.deletingLastPathComponent()) else { return }
            do {
                state.query = "> move \(selected.fileName)"
                state.search()
                try state.showChore(.move(files: [url], destination: destination))
            } catch { state.doError = error.localizedDescription }
        case "trash":
            pendingTrash = url
        default:
            break
        }
    }

    private func openSelection() {
        guard let selected = selectedHit else { return }
        state.recordInteraction(fileID: selected.fileID, action: .open)
        NSWorkspace.shared.open(URL(fileURLWithPath: selected.path))
    }

    private func revealSelection() {
        guard host.mode == .search, let selected = selectedHit else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: selected.path)])
    }
}

@MainActor
enum FolderPicker {
    static func choose(startingAt folder: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose Folder"
        panel.directoryURL = folder
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Main window: sidebar shell with all five live views.
struct DowseMainWindow: View {
    @ObservedObject var state: DowseAppState
    @State private var selection: SidebarItem?
    @State private var showingFirstRun = false
    @State private var isRerunningSetup = false

    private let searchPage: SearchPageView?

    /// `searchPage` lets the picture mode open Search with something already typed.
    init(state: DowseAppState, selection: SidebarItem = .home, searchPage: SearchPageView? = nil) {
        self.state = state
        self.searchPage = searchPage
        _selection = State(initialValue: selection)
    }

    var body: some View {
        MainWindowView(
            selection: $selection,
            inboxCount: state.inboxReviewCount,
            comingUpCount: state.comingUp.overdue.count + state.comingUp.next30Days.count,
            reclaimableText: state.reclaimableText,
            watchedFolders: state.watchedFolders,
            searchableCount: state.searchableCount,
            indexingStatus: state.indexingProgressText
        ) { item in
            switch item {
            case .home:
                AnyView(HomeView(state: state))
            case .search:
                AnyView(searchPage ?? SearchPageView(state: state))
            case .downloads:
                AnyView(DownloadsView(state: state))
            case .comingUp:
                AnyView(ComingUpView(state: state))
            case .library:
                AnyView(LibraryBrowserView(state: state))
            case .cleanup:
                AnyView(LiveCleanupView(state: state))
            case .rules:
                AnyView(RulesView(state: state))
            case .history:
                AnyView(HistoryView(state: state))
            }
        }
        .onAppear {
            state.refreshStatus()
            state.refreshComingUp()
            if (try? state.database.setting(forKey: "hasCompletedFirstRun")) != "1" {
                showingFirstRun = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dowseOpenFirstRun)) { _ in
            isRerunningSetup = (try? state.database.setting(forKey: "hasCompletedFirstRun")) == "1"
            showingFirstRun = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .dowseOpenRules)) { _ in
            selection = .rules
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("dowse.datesUpdated"))) { _ in
            state.refreshComingUp()
        }
        .onChange(of: state.searchableCount) { _, _ in
            state.refreshComingUp()
        }
        .onChange(of: state.requestedSection) { _, section in
            guard let section else { return }
            selection = section
            state.requestedSection = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("dowse.openFactPreview"))) { note in
            if let fact = note.object as? DatedFact {
                state.openFactPreview(fact)
            }
        }
        .background(WindowOpenBridge())
        .overlay(alignment: .bottom) {
            if let toast = state.toastMessage {
                Text(toast).font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 16).frame(height: 36)
                    .background(DesignSystem.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DesignSystem.hairline))
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    .padding(.bottom, 18)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.16), value: state.toastMessage)
        .sheet(item: $state.previewedFact) { fact in
            FactPreviewSheet(fact: fact) { state.previewedFact = nil }
        }
        .sheet(isPresented: $showingFirstRun) {
            FirstRunContainer(
                state: state,
                onFinish: {
                    showingFirstRun = false
                    isRerunningSetup = false
                },
                onCancel: isRerunningSetup ? {
                    showingFirstRun = false
                    isRerunningSetup = false
                } : nil
            )
        }
    }
}


/// Captures SwiftUI's openWindow action once the main window exists, so the app delegate
/// can reopen a closed window in response to a reminder click.
private struct WindowOpenBridge: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                AppServices.openMainWindow = {
                    openWindow(id: "main")
                }
            }
    }
}

struct FactPreviewSheet: View {
    let fact: DatedFact
    let onDone: () -> Void

    var body: some View {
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
                Button("Done", action: onDone).keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 580, height: 520)
    }
}
