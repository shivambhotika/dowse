import SwiftUI
import AppKit
import UserNotifications
import CoreImage.CIFilterBuiltins
import Engine
import AppUI
import DesignSystem

/// Full native tabbed macOS Settings window covering Folders, AI & Models,
/// Shortcuts, and Network (kill switch + live audit log).
struct DowseSettingsView: View {
    @ObservedObject var state: DowseAppState
    let onSelectHotkey: (HotkeyManager.Hotkey) -> HotkeyManager.RegistrationResult

    var body: some View {
        TabView {
            FoldersSettingsTab(state: state)
                .tabItem { Label("Folders", systemImage: "folder") }

            ModelsSettingsTab(state: state)
                .tabItem { Label("AI & Models", systemImage: "cpu") }

            ShortcutsSettingsTab(onSelectHotkey: onSelectHotkey)
                .tabItem { Label("Shortcuts", systemImage: "command") }

            MCPSettingsTab(state: state)
                .tabItem { Label("Agents", systemImage: "terminal") }

            PhoneTailscaleSettingsTab(state: state)
                .tabItem { Label("Phone", systemImage: "iphone") }

            StorageSettingsTab(state: state)
                .tabItem { Label("Storage", systemImage: "internaldrive") }

            SettingsNetworkView(
                networkEnabled: Binding(
                    get: { state.networkEnabled },
                    set: { state.networkEnabled = $0 }
                ),
                entries: state.networkLog.map { event in
                    NetworkLogEntry(
                        timeText: DowseApp.timeFormatter.string(from: Date(timeIntervalSince1970: event.occurredAt)),
                        purpose: event.purpose.rawValue,
                        host: event.host,
                        outcome: event.outcome.rawValue,
                        bytesText: DowseApp.byteString(event.byteCount)
                    )
                }
            )
            .task {
                while !Task.isCancelled {
                    state.loadNetworkLog()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            .tabItem { Label("Network", systemImage: "network") }
        }
        .frame(minWidth: 720, minHeight: 460)
    }
}

private struct FoldersSettingsTab: View {
    @ObservedObject var state: DowseAppState
    @State private var protectedFolders: [String] = []
    @State private var cooldownDays: Int = 3
    @State private var diagnosticsCopied = false
    @State private var confirmResetSuggestions = false
    @AppStorage("dowse.notificationsEnabled") private var notificationsEnabled = false
    @AppStorage("dowse.notificationsShowNames") private var notificationsShowNames = false
    @State private var notificationStatus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Watched Folders")
                        .font(DesignSystem.windowTitleFont)
                    Text("Dowse only reads folders you explicitly add. Access persists via security-scoped bookmarks.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Rescan All") { state.rescanAllWatchedFolders() }
                Button("Add Folder…") { state.promptAddWatchedFolder() }
                    .buttonStyle(DesignSystem.PrimaryButtonStyle())
            }

            if state.storedFolders.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("No folders selected yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(state.storedFolders) { folder in
                        HStack {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(DesignSystem.ore)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                    .font(.system(size: 13, weight: .medium))
                                Text(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .font(DesignSystem.monoFont)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button("Remove") {
                                state.removeWatchedFolder(id: folder.id)
                            }
                            .foregroundStyle(.red)
                        }
                    }
                }
                .listStyle(.inset)
            }

            HStack {
                Text("Default exclusions: .git, node_modules, DerivedData, .build, target, Library, caches")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(state.indexingProgressText)
                    .font(DesignSystem.monoFont)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Text("Protected Folders")
                    .font(DesignSystem.sectionLabelFont)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Wait before suggesting new files", selection: $cooldownDays) {
                    Text("Off").tag(0)
                    Text("1 day").tag(1)
                    Text("3 days").tag(3)
                    Text("7 days").tag(7)
                }
                .frame(width: 240)
                .onChange(of: cooldownDays) { _, days in
                    SafetySettingsStore.setCooldownDays(days, database: state.database)
                }
                Button("Add Protected Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.prompt = "Protect"
                    if panel.runModal() == .OK, let url = panel.url {
                        protectedFolders = Array(Set(protectedFolders + [url.path])).sorted()
                        SafetySettingsStore.setProtectedFolders(protectedFolders, database: state.database)
                    }
                }
            }
            if !protectedFolders.isEmpty {
                ForEach(protectedFolders, id: \.self) { path in
                    HStack {
                        Image(systemName: "lock.shield")
                            .foregroundStyle(.secondary)
                        Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(DesignSystem.monoFont)
                            .lineLimit(1)
                        Spacer()
                        Button("Remove") {
                            protectedFolders.removeAll { $0 == path }
                            SafetySettingsStore.setProtectedFolders(protectedFolders, database: state.database)
                        }
                        .foregroundStyle(.red)
                    }
                }
            }

            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Notifications")
                    .font(.system(size: 12, weight: .semibold))
                Toggle("Notify about upcoming dates", isOn: $notificationsEnabled)
                    .font(.system(size: 12))
                    .onChange(of: notificationsEnabled) { _, on in
                        if on {
                            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                                Task { @MainActor in
                                    if granted {
                                        notificationStatus = nil
                                        _ = DatedFactNotificationScheduler(store: DatedFactStore(database: state.database), database: state.database)
                                            .sync(enabled: true, showDocumentNames: notificationsShowNames, sender: MacNotificationSender())
                                    } else {
                                        notificationsEnabled = false
                                        notificationStatus = "Notifications are blocked in System Settings. Turn them on for Dowse to receive date reminders."
                                    }
                                }
                            }
                        } else {
                            notificationStatus = nil
                            _ = DatedFactNotificationScheduler(store: DatedFactStore(database: state.database), database: state.database)
                                .sync(enabled: false, showDocumentNames: false, sender: MacNotificationSender())
                        }
                    }
                Toggle("Show document names in notifications", isOn: $notificationsShowNames)
                    .font(.system(size: 12))
                    .disabled(!notificationsEnabled)
                    .padding(.leading, 18)
                    .onChange(of: notificationsShowNames) { _, show in
                        if notificationsEnabled {
                            _ = DatedFactNotificationScheduler(store: DatedFactStore(database: state.database), database: state.database)
                                .sync(enabled: true, showDocumentNames: show, sender: MacNotificationSender())
                        }
                    }
                if let notificationStatus {
                    Text(notificationStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                Text("Off by default. Document names stay hidden unless you turn this on.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Divider()

            HStack(spacing: 10) {
                Button("Reset Suggestions") {
                    confirmResetSuggestions = true
                }
                Button("Run Setup Again") {
                    try? state.database.setSetting("1", forKey: "firstRunStep")
                    UserDefaults.standard.set(1, forKey: "dowse.firstRunStep")
                    NotificationCenter.default.post(name: .dowseOpenFirstRun, object: nil)
                }
                Button(diagnosticsCopied ? "Copied Diagnostics" : "Copy Diagnostics") {
                    let report = """
                    Dowse Diagnostics
                    macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
                    Indexed files: \(state.searchableCount)
                    Watched folders: \(state.storedFolders.count)
                    Protected folders: \(protectedFolders.count)
                    Suggestion wait days: \(cooldownDays)
                    """
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    diagnosticsCopied = true
                }
                Spacer()
            }
            .controlSize(.small)
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear {
            protectedFolders = SafetySettingsStore.protectedFolders(database: state.database)
            cooldownDays = SafetySettingsStore.cooldownDays(database: state.database)
        }
        .confirmationDialog("Reset all suggestions?", isPresented: $confirmResetSuggestions, titleVisibility: .visible) {
            Button("Reset Suggestions", role: .destructive) {
                SafetySettingsStore.resetSuggestions(database: state.database)
                RuleSuggestionEngine(database: state.database).clearDismissals()
                state.showToast("Suggestions reset.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears skipped files, undone move preferences, and dismissed rule suggestions.")
        }
    }
}

struct MacNotificationSender: NotificationDelivering {
    func cancelAll() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    func schedule(_ notifications: [PlannedNotification]) {
        let center = UNUserNotificationCenter.current()
        for item in notifications {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.userInfo = [
                "fileID": item.fileID,
                "path": item.path,
                "pageNumber": item.pageNumber ?? 0,
                "sentence": item.sentence,
                "kind": item.kind.rawValue,
                "isoDate": item.isoDate
            ]
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: item.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let req = UNNotificationRequest(identifier: item.identifier, content: content, trigger: trigger)
            center.add(req)
        }
    }
}

private struct MCPSettingsTab: View {
    @ObservedObject var state: DowseAppState
    @State private var statusText: String?
    @State private var isErrorStatus = false
    @State private var approvingID: String?
    @State private var auditEntries: [MCPAuditEntry] = []
    @State private var proposals: [MCPProposal] = []
    @State private var allowPrivateForAI = false
    @State private var showAllowPrivateConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI Agents (Local MCP)")
                    .font(DesignSystem.windowTitleFont)
                Text("Read-only by default. Write tools only propose actions for you to approve here via Action Ledger.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Let AI tools read private files", isOn: Binding(
                    get: { allowPrivateForAI },
                    set: { wantOn in
                        if wantOn {
                            showAllowPrivateConfirm = true
                        } else {
                            allowPrivateForAI = false
                            FilePrivacyStore(database: state.database).setAllowsAIReadPrivateFiles(false)
                        }
                    }
                ))
                .font(.system(size: 13, weight: .medium))
                Text("Private files are IDs, bank and tax papers, travel papers, and files with passwords or keys. This covers what Dowse shares. An AI tool that can open files on this Mac by itself may still open them.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(DesignSystem.raised)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .confirmationDialog(
                "Let AI tools read private files?",
                isPresented: $showAllowPrivateConfirm,
                titleVisibility: .visible
            ) {
                Button("Allow") {
                    allowPrivateForAI = true
                    FilePrivacyStore(database: state.database).setAllowsAIReadPrivateFiles(true)
                }
                Button("Cancel", role: .cancel) {
                    allowPrivateForAI = false
                }
                .keyboardShortcut(.defaultAction)
            } message: {
                Text("Connected AI tools can read your IDs, bank papers and other private files through Dowse. Passwords and keys that Dowse found stay hidden.")
            }

            HStack(spacing: 10) {
                ForEach(MCPInstaller.Client.allCases) { client in
                    Button("Install in \(client.rawValue)") {
                        do {
                            let url = try MCPInstaller.install(for: client)
                            statusText = "Installed into \(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))"
                        } catch {
                            statusText = "Failed: \(error.localizedDescription)"
                        }
                    }
                    .buttonStyle(DesignSystem.PrimaryButtonStyle())
                }
                Button("Copy JSON") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MCPInstaller.configSnippetJSON(), forType: .string)
                    statusText = "Copied MCP JSON config."
                }
                Spacer()
                Button("Refresh") { reload() }
            }

            if let statusText {
                Label(statusText, systemImage: isErrorStatus ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(isErrorStatus ? .red : .green)
            }

            if !proposals.isEmpty {
                Text("Pending agent proposals (\(proposals.count))")
                    .font(DesignSystem.sectionLabelFont)
                    .foregroundStyle(DesignSystem.accentText)
                ForEach(proposals) { proposal in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(proposal.action.rawValue.uppercased()): \((proposal.sourcePath as NSString).lastPathComponent)")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(proposal.reason)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Dismiss") {
                            MCPProposalStore.remove(database: state.database, id: proposal.id)
                            reload()
                        }
                        Button(approvingID == proposal.id ? "Working…" : "Approve") {
                            approve(proposal)
                        }
                        .buttonStyle(DesignSystem.OreButtonStyle())
                        .disabled(approvingID != nil)
                    }
                    .padding(8)
                    .background(DesignSystem.ore.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            Text("Recent agent calls")
                .font(DesignSystem.sectionLabelFont)
                .foregroundStyle(.tertiary)

            if auditEntries.isEmpty {
                Text("No MCP tool calls logged yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                List(auditEntries) { entry in
                    HStack(spacing: 10) {
                        Text(entry.tool)
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(DesignSystem.accentText)
                            .frame(width: 104, alignment: .leading)
                        Text(entry.summary)
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Spacer()
                        Text(DowseApp.timeFormatter.string(from: Date(timeIntervalSince1970: entry.timestamp)))
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(.tertiary)
                    }
                }
                .listStyle(.inset)
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear(perform: reload)
    }

    private func reload() {
        allowPrivateForAI = FilePrivacyStore(database: state.database).allowsAIReadPrivateFiles()
        auditEntries = MCPAuditLog.recent(database: state.database)
        proposals = MCPProposalStore.all(database: state.database)
    }

    private func approve(_ proposal: MCPProposal) {
        guard approvingID == nil else { return }
        approvingID = proposal.id
        defer { approvingID = nil }
        let src = URL(fileURLWithPath: proposal.sourcePath)
        guard FileManager.default.fileExists(atPath: src.path) else {
            isErrorStatus = true
            statusText = "Couldn't approve: That file has moved or is missing."
            return
        }
        do {
            switch proposal.action {
            case .trash:
                _ = try state.ledger.executeTrash(
                    [TrashPlan(source: src)],
                    intentDescription: "Agent: Trash \(src.lastPathComponent)"
                )
            case .move:
                guard let destPath = proposal.destinationPath, !destPath.isEmpty else {
                    isErrorStatus = true
                    statusText = "Couldn't approve: Missing destination path."
                    return
                }
                let dest = URL(fileURLWithPath: destPath)
                if FileManager.default.fileExists(atPath: dest.path) {
                    isErrorStatus = true
                    statusText = "Couldn't approve: A file with this name already exists."
                    return
                }
                _ = try state.ledger.executeMoves(
                    [MovePlan(source: src, destination: dest)],
                    intentDescription: "Agent: Move \(src.lastPathComponent)"
                )
            }
            MCPProposalStore.remove(database: state.database, id: proposal.id)
            isErrorStatus = false
            statusText = "Approved \(proposal.action.rawValue) for \(src.lastPathComponent). Undo anytime in History."
            reload()
        } catch {
            isErrorStatus = true
            statusText = "Couldn't approve \(src.lastPathComponent): \(error.localizedDescription)"
        }
    }
}

/// Manages the companion `dowse-server` process for iOS, Android, and Phone Web App
/// access over home Wi-Fi or Tailscale (off by default).
@MainActor
private struct PhoneTailscaleSettingsTab: View {
    @ObservedObject var state: DowseAppState

    var body: some View {
        PhonePairingView(controller: state.companionServer)
    }
}

private struct StorageSettingsTab: View {
    @ObservedObject var state: DowseAppState
    @State private var report: StorageUsageReport?
    @State private var lastResult: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Storage & Maintenance")
                        .font(DesignSystem.windowTitleFont)
                    Text("Removes undo copies older than 14 days, trims thumbnails over 500 MB, and compacts the index.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Free Up Space") {
                    let result = state.storageMaintenance.runMaintenance()
                    let freed = ByteCountFormatter.string(fromByteCount: result.bytesReclaimed, countStyle: .file)
                    lastResult = "Removed \(DesignSystem.countString(result.expiredSnapshotsRemoved, singular: "old undo copy")), \(DesignSystem.countString(result.evictedThumbnailsRemoved, singular: "thumbnail")) · Freed \(freed)."
                    report = state.storageMaintenance.usageReport()
                }
                .buttonStyle(DesignSystem.PrimaryButtonStyle())
            }

            if let report {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        row("Search Index", report.indexBytes)
                        Divider()
                        row("Temporary index data", report.walBytes)
                        Divider()
                        row("Undo copies", report.snapshotBytes)
                        Divider()
                        row("Thumbnail Cache (cap 500 MB)", report.thumbnailBytes)
                        Divider()
                        row("Optional Models", report.modelBytes)
                        Divider()
                        row("Total", report.totalBytes, bold: true)
                    }
                    .padding(8)
                }
            }

            if let lastResult {
                Label(lastResult, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            }
            if let updateURL = DowseUpdateConfig.downloadURL() {
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Updates")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Opens the download page in your browser. Dowse never connects to the internet to check.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check for Updates…") {
                        NSWorkspace.shared.open(updateURL)
                    }
                }
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear { report = state.storageMaintenance.usageReport() }
    }

    private func row(_ label: String, _ bytes: Int64, bold: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: bold ? .semibold : .regular))
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file))
                .font(DesignSystem.monoFont)
                .foregroundStyle(bold ? .primary : .secondary)
        }
    }
}

private struct ModelsSettingsTab: View {
    @ObservedObject var state: DowseAppState
    @State private var appleStatus = AppleFoundationModelsSupport.currentAvailability()
    @State private var hasNLEmbeddings = AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(AppleFoundationModelsSupport.isRealIntelMac() ? "AI & Models (Intel)" : "AI & Models (Apple Silicon)")
                    .font(DesignSystem.windowTitleFont)
                Text("All inference runs locally on-device with zero telemetry and automatic 120s idle unload.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    statusRow(
                        title: "Tier 0 · Apple Foundation Models",
                        subtitle: appleStatus.detail,
                        badge: appleStatus.isAvailable ? "Active" : "Fallback active",
                        active: appleStatus.isAvailable
                    )
                    Divider()
                    statusRow(
                        title: "Tier 1 · Semantic Embeddings (NaturalLanguage)",
                        subtitle: hasNLEmbeddings
                            ? "On-device 512-dim NLEmbedding sentence vectors stored as INT8 in sqlite-vec — zero download."
                            : "OS sentence embedding asset unavailable; using deterministic lexical/vector fallback.",
                        badge: hasNLEmbeddings ? "Active" : "Fallback",
                        active: hasNLEmbeddings
                    )
                    Divider()
                    statusRow(
                        title: "Tier 1 (Optional) · EmbeddingGemma 300M Q8",
                        subtitle: "Manifest pinned for release. Download is always user-initiated via NetworkGate.",
                        badge: "Optional",
                        active: false
                    )
                }
                .padding(8)
            }

            HStack {
                Text("Ask (?) mode:")
                    .font(.system(size: 12, weight: .medium))
                Text(appleStatus.isAvailable ? "Apple Intelligence (verified citations)" : "Extractive cited answers (verified citations)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Refresh Status") {
                    appleStatus = AppleFoundationModelsSupport.currentAvailability()
                    hasNLEmbeddings = AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable
                }
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
    }

    private func statusRow(title: String, subtitle: String, badge: String, active: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(active ? .green : .secondary)
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(badge)
                .font(DesignSystem.monoFont)
                .foregroundStyle(active ? .green : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background((active ? Color.green : Color.secondary).opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

private struct ShortcutsSettingsTab: View {
    let onSelectHotkey: (HotkeyManager.Hotkey) -> HotkeyManager.RegistrationResult
    @AppStorage("dowse.hotkey") private var selectedPreset = "optionSpace"
    @State private var statusMessage: String?
    @State private var attemptedConflict = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Shortcuts")
                .font(DesignSystem.windowTitleFont)
            Text("Choose the global shortcut that toggles the Dowse Command Bar.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                presetRow(id: "optionSpace", label: "⌥Space (Default)", hotkey: .optionSpace)
                presetRow(id: "controlOptionSpace", label: "⌃⌥Space", hotkey: .controlOptionSpace)
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(attemptedConflict ? .orange : .green)
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
    }

    private func presetRow(id: String, label: String, hotkey: HotkeyManager.Hotkey) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: .medium))
            Spacer()
            Button(selectedPreset == id ? "Active" : "Use") {
                let result = onSelectHotkey(hotkey)
                attemptedConflict = result == .conflict
                if result == .registered {
                    selectedPreset = id
                    statusMessage = "\(hotkey.displayString) registered."
                } else {
                    statusMessage = "\(hotkey.displayString) is already used by another app."
                }
            }
            .disabled(selectedPreset == id)
        }
        .padding(10)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}



