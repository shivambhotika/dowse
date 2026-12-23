import SwiftUI
import DesignSystem

/// First run folder candidate with its real access status (§2.1).
public struct FirstRunFolder: Identifiable, Equatable {
    public enum AccessStatus: Equatable {
        case pending
        case checking
        case accessible(fileCount: Int)
        case denied
        case skipped
    }

    public let id = UUID()
    public let name: String
    public let path: String
    public var fileCountText: String
    public let estimateText: String
    public var isIncluded: Bool
    public var accessStatus: AccessStatus = .pending

    public init(
        name: String,
        path: String,
        fileCountText: String,
        estimateText: String,
        isIncluded: Bool = true,
        accessStatus: AccessStatus = .pending
    ) {
        self.name = name
        self.path = path
        self.fileCountText = fileCountText
        self.estimateText = estimateText
        self.isIncluded = isIncluded
        self.accessStatus = accessStatus
    }
}

/// Five-step attached onboarding sheet:
/// 1. Folders -> 2. Access check -> 3. Privacy & shortcut -> 4. Phone -> 5. Try it.
public struct FirstRunView: View {
    @Binding var step: Int
    @Binding var folders: [FirstRunFolder]
    @Binding var semanticSearchEnabled: Bool
    let hotkeyDisplay: String
    let hotkeyConflict: String?
    var shortcutConfirmed: Bool
    var isCheckingAccess: Bool
    var indexingProgressText: String
    var tryQuery: Binding<String>
    var tryResults: [String]
    var exampleQueries: [String]
    let onAddFolder: () -> Void
    let onCheckAccess: () -> Void
    let onOpenSystemSettings: (FirstRunFolder) -> Void
    let onRetryFolder: (FirstRunFolder) -> Void
    let onSkipFolder: (FirstRunFolder) -> Void
    let onUndoSkipFolder: (FirstRunFolder) -> Void
    let onChangeHotkey: () -> Void
    let onConfirmShortcut: () -> Void
    let onRunTrySearch: () -> Void
    let onFinish: () -> Void
    var onCancel: (() -> Void)?
    var phoneStepContent: AnyView?
    var askRuntime: String
    var semanticAvailable: Bool
    var setupError: String?

    public init(
        step: Binding<Int>,
        folders: Binding<[FirstRunFolder]>,
        semanticSearchEnabled: Binding<Bool>,
        hotkeyDisplay: String,
        hotkeyConflict: String?,
        shortcutConfirmed: Bool = false,
        isCheckingAccess: Bool = false,
        indexingProgressText: String = "Indexing ready",
        tryQuery: Binding<String> = .constant(""),
        tryResults: [String] = [],
        exampleQueries: [String] = [],
        onAddFolder: @escaping () -> Void,
        onCheckAccess: @escaping () -> Void = {},
        onOpenSystemSettings: @escaping (FirstRunFolder) -> Void = { _ in },
        onRetryFolder: @escaping (FirstRunFolder) -> Void = { _ in },
        onSkipFolder: @escaping (FirstRunFolder) -> Void = { _ in },
        onUndoSkipFolder: @escaping (FirstRunFolder) -> Void = { _ in },
        onChangeHotkey: @escaping () -> Void,
        onConfirmShortcut: @escaping () -> Void = {},
        onRunTrySearch: @escaping () -> Void = {},
        onFinish: @escaping () -> Void,
        onCancel: (() -> Void)? = nil,
        phoneStepContent: AnyView? = nil,
        askRuntime: String = "Local cited extraction",
        semanticAvailable: Bool = true,
        setupError: String? = nil
    ) {
        _step = step
        _folders = folders
        _semanticSearchEnabled = semanticSearchEnabled
        self.hotkeyDisplay = hotkeyDisplay
        self.hotkeyConflict = hotkeyConflict
        self.shortcutConfirmed = shortcutConfirmed
        self.isCheckingAccess = isCheckingAccess
        self.indexingProgressText = indexingProgressText
        self.tryQuery = tryQuery
        self.tryResults = tryResults
        self.exampleQueries = exampleQueries
        self.onAddFolder = onAddFolder
        self.onCheckAccess = onCheckAccess
        self.onOpenSystemSettings = onOpenSystemSettings
        self.onRetryFolder = onRetryFolder
        self.onSkipFolder = onSkipFolder
        self.onUndoSkipFolder = onUndoSkipFolder
        self.onChangeHotkey = onChangeHotkey
        self.onConfirmShortcut = onConfirmShortcut
        self.onRunTrySearch = onRunTrySearch
        self.onFinish = onFinish
        self.onCancel = onCancel
        self.phoneStepContent = phoneStepContent
        self.askRuntime = askRuntime
        self.semanticAvailable = semanticAvailable
        self.setupError = setupError
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Set up Dowse", systemImage: "scope")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Step \(step) of 5")
                    .font(DesignSystem.sectionLabelFont).foregroundStyle(.secondary)
            }
            .padding(.bottom, 22)

            Group {
                switch step {
                case 1: foldersStep
                case 2: accessStep
                case 3: privacyAndShortcutStep
                case 4: phoneStep
                default: tryItStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let setupError {
                Label(setupError, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .padding(.bottom, 10)
            }

            Divider().padding(.bottom, 14)
            HStack {
                if let onCancel { Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction) }
                if step > 1 { Button("Back") { step -= 1 } }
                Spacer()
                if step == 4 {
                    Button("Not Now") { step = 5 }
                        .buttonStyle(.bordered)
                }
                Button(primaryLabel) {
                    switch step {
                    case 1:
                        step = 2
                        onCheckAccess()
                    case 2:
                        step = 3
                    case 3:
                        step = 4
                    case 4:
                        step = 5
                    default:
                        onFinish()
                    }
                }
                .buttonStyle(DesignSystem.PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(step == 2 && isCheckingAccess)
            }
        }
        .padding(26)
        .frame(width: 560, height: 500)
        .background(DesignSystem.canvas)
    }

    private var primaryLabel: String {
        switch step {
        case 1: return "Continue"
        case 2: return isCheckingAccess ? "Checking…" : "Continue"
        case 3, 4: return "Continue"
        default: return "Open Dowse"
        }
    }

    private var foldersStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Choose folders to search", detail: "Files stay where they are. Dowse won’t read them until the next step.")
            ScrollView {
                VStack(spacing: 7) {
                    ForEach($folders) { $folder in
                        Toggle(isOn: $folder.isIncluded) {
                            HStack(spacing: 10) {
                                Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name).font(.callout.weight(.medium))
                                    Text(folder.path).font(DesignSystem.monoFont).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(10)
                        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            Button(action: onAddFolder) { Label("Add Folder…", systemImage: "plus") }
            Spacer(minLength: 0)
        }
    }

    private var accessStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Checking folder access", detail: "One blocked folder won’t stop the others. You can skip and add it later in Settings.")
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(folders.filter { $0.isIncluded || $0.accessStatus == .skipped }) { folder in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                statusIcon(for: folder.accessStatus)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name).font(.callout.weight(.medium))
                                    Text(folder.path).font(DesignSystem.monoFont).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(folder.fileCountText)
                                    .font(.caption)
                                    .foregroundStyle(folder.accessStatus == .denied ? .orange : .secondary)
                                if folder.accessStatus == .skipped {
                                    Button("Undo Skip") { onUndoSkipFolder(folder) }
                                        .controlSize(.small)
                                }
                            }
                            if folder.accessStatus == .denied {
                                HStack(spacing: 8) {
                                    Button("Open System Settings") { onOpenSystemSettings(folder) }
                                        .controlSize(.small)
                                    Button("Try Again") { onRetryFolder(folder) }
                                        .controlSize(.small)
                                    Button("Skip") { onSkipFolder(folder) }
                                        .controlSize(.small)
                                }
                                .padding(.leading, 26)
                            }
                        }
                        .padding(10)
                        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func statusIcon(for status: FirstRunFolder.AccessStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "clock").foregroundStyle(.secondary).frame(width: 16)
        case .checking:
            ProgressView().controlSize(.small).frame(width: 16)
        case .accessible:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).frame(width: 16)
        case .denied:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).frame(width: 16)
        case .skipped:
            Image(systemName: "forward.circle").foregroundStyle(.secondary).frame(width: 16)
        }
    }

    private var privacyAndShortcutStep: some View {
        VStack(alignment: .leading, spacing: 15) {
            heading("Private by default", detail: "Nothing leaves your Mac while you search, ask, or organize. Network access starts off.")
            Toggle(isOn: $semanticSearchEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rank matches by meaning").font(.callout.weight(.semibold))
                    Text(semanticAvailable ? "Uses Apple’s built-in NaturalLanguage model on this Mac." : "System embedding unavailable; keyword search still works.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!semanticAvailable)
            Divider()
            Text("Try your shortcut").font(.callout.weight(.semibold))
            HStack(spacing: 14) {
                Text(hotkeyDisplay)
                    .font(.system(size: 22, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(shortcutConfirmed ? Color.green : DesignSystem.hairline))
                if shortcutConfirmed && hotkeyConflict == nil {
                    Label("Shortcut worked", systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.green)
                } else {
                    Text("Press \(hotkeyDisplay) now to test it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let hotkeyConflict {
                Label(hotkeyConflict, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Button("Use the other shortcut", action: onChangeHotkey)
                .controlSize(.small)
        }
    }

    private var phoneStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Connect your phone (optional)", detail: "Search your Mac from your phone over local Wi-Fi or Tailscale. You can also set this up later.")
            if let phoneStepContent {
                phoneStepContent
            } else {
                Text("Phone pairing is available in Settings → Phone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var tryItStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Try your first search", detail: indexingProgressText)
            HStack(spacing: 8) {
                TextField("Search your indexed files…", text: tryQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onRunTrySearch)
                Button("Search", action: onRunTrySearch)
                    .controlSize(.small)
            }
            if !exampleQueries.isEmpty {
                HStack(spacing: 6) {
                    Text("Try:").font(.caption).foregroundStyle(.secondary)
                    ForEach(exampleQueries.prefix(3), id: \.self) { ex in
                        Button(ex) {
                            tryQuery.wrappedValue = ex
                            onRunTrySearch()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
            Divider()
            if tryResults.isEmpty {
                Text(tryQuery.wrappedValue.isEmpty ? "Type a word or pick an example above." : "No matches yet. Indexing may still be finishing.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(tryResults, id: \.self) { name in
                            Label(name, systemImage: "doc")
                                .font(.callout)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func heading(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(DesignSystem.firstRunTitleFont).accessibilityAddTraits(.isHeader)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
