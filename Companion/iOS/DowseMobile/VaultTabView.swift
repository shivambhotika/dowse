import SwiftUI
import LocalAuthentication
import QuickLook

struct VaultTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @ObservedObject var vault: EssentialsVault

    @State private var previewURL: URL?
    @State private var showPicker = false
    @State private var availableEssentials: [EssentialFile] = []
    @State private var selectedIDs = Set<String>()
    @State private var isLoadingChoices = false
    @State private var loadError: String?

    private var unlockButtonTitle: String {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            return "Unlock with Passcode"
        }
        switch ctx.biometryType {
        case .faceID: return "Unlock with Face ID"
        case .touchID: return "Unlock with Touch ID"
        default: return "Unlock"
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !vault.isUnlocked {
                    VStack(spacing: 16) {
                        Spacer()
                        Image(systemName: "lock.shield")
                            .font(.system(size: 50, weight: .light))
                            .foregroundStyle(MobileTheme.oreText)
                        Text("Your most important papers, locked on this iPhone. They open even with no internet.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button(unlockButtonTitle) {
                            Task { await vault.unlock() }
                        }
                        .buttonStyle(PrimaryGoldButtonStyle())
                        .padding(.horizontal, 32)
                        Spacer()
                    }
                } else if vault.items.isEmpty && !vault.isSyncing && vault.failedSaves.isEmpty {
                    ContentUnavailableView {
                        Label("No saved files", systemImage: "lock.shield")
                    } description: {
                        Text("Choose which important files to keep on this iPhone for offline access.")
                    } actions: {
                        Button("Choose Files") { openPicker() }
                            .buttonStyle(.borderedProminent)
                            .tint(MobileTheme.oreFill)
                            .foregroundStyle(MobileTheme.onGold)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if vault.isSyncing {
                                HStack(spacing: 10) { ProgressView(); Text("Saving to this iPhone…").foregroundStyle(.secondary) }
                            }
                            if !vault.failedSaves.isEmpty { failedList }
                            if !vault.items.isEmpty { cardStack }
                            Text("\(vault.items.count == 1 ? "1 paper" : "\(vault.items.count) papers") saved on this iPhone. They open even with no internet.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 20).padding(.bottom, 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .navigationTitle("Vault")
            .toolbar {
                if vault.isUnlocked {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add") { openPicker() }
                    }
                }
            }
            .sheet(isPresented: $showPicker) {
                NavigationStack {
                    Group {
                        if isLoadingChoices {
                            ProgressView("Loading essentials from your Mac…")
                        } else if let loadError {
                            ContentUnavailableView("Couldn't load files", systemImage: "wifi.slash", description: Text(loadError))
                        } else {
                            List(availableEssentials) { file in
                                let picked = selectedIDs.contains(file.fileID)
                                Button {
                                    if picked { selectedIDs.remove(file.fileID) }
                                    else { selectedIDs.insert(file.fileID) }
                                } label: {
                                    HStack {
                                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(picked ? MobileTheme.oreText : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(file.fileName).foregroundStyle(.primary)
                                            if file.isICloudOffloaded == true {
                                                Text("In iCloud on your Mac")
                                                    .font(.caption)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(picked ? .isSelected : [])
                            }
                        }
                    }
                    .navigationTitle("Choose Files")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Cancel") { showPicker = false }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Save") {
                                let picked = availableEssentials.filter { selectedIDs.contains($0.fileID) }
                                showPicker = false
                                Task { await vault.syncSelected(picked, from: client) }
                            }
                            .disabled(selectedIDs.isEmpty)
                        }
                    }
                }
            }
            .sheet(isPresented: Binding(get: { previewURL != nil }, set: { if !$0 { previewURL = nil } })) {
                if let url = previewURL {
                    QuickLookVaultWrapper(url: url)
                }
            }
        }
        .tint(MobileTheme.oreText)
    }

    /// Cards lie over each other like papers in a wallet: each shows its name, the last shows in full.
    private var cardStack: some View {
        let ordered = PaperKind.allCases.flatMap { kind in vault.items.filter { PaperKind(item: $0) == kind } }
        return VStack(spacing: -96) {
            ForEach(ordered) { item in card(item, kind: PaperKind(item: item)) }
        }
    }

    private func card(_ item: VaultItem, kind: PaperKind) -> some View {
        let isSaved = vault.localURL(for: item) != nil
        return Button {
            if let url = vault.localURL(for: item) { previewURL = url }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top) {
                    Text((item.fileName as NSString).deletingPathExtension).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 44)
                }
                Text(kind.rawValue).font(.subheadline).opacity(0.85)
                Spacer()
                Text(isSaved ? "Saved: \(MobileTheme.friendlyDate(item.pinnedAt))" : "This copy is missing. Add it again.")
                    .font(.subheadline).opacity(0.85)
            }
            .foregroundStyle(.white)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 168)
            .background(kind.color, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.16)))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Menu {
                Button("Remove from iPhone", systemImage: "trash", role: .destructive) { vault.remove(item: item) }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .padding(4)
            .accessibilityLabel("More for \(item.fileName)")
        }
    }

    private var failedList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Couldn’t save", systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(.red)
            ForEach(vault.failedSaves) { failure in
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(failure.file.fileName).font(.body.weight(.medium)).lineLimit(2)
                        Text(vault.perFileStatus[failure.file.fileID] ?? failure.reason).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Try Again") { Task { await vault.retrySave(failure, from: client) } }
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44).disabled(vault.isSyncing)
                }
            }
        }
    }

    private func openPicker() {
        showPicker = true
        isLoadingChoices = true
        loadError = nil
        Task {
            do {
                availableEssentials = try await client.fetchEssentials()
            } catch {
                loadError = error.localizedDescription
            }
            isLoadingChoices = false
        }
    }
}

/// Groups saved papers, and gives each group its card colour. White text passes contrast on all of them.
enum PaperKind: String, CaseIterable {
    case id = "ID", bank = "Bank and bills", travel = "Travel", recovery = "Recovery codes", other = "Other"

    init(item: VaultItem) {
        let category = item.category.lowercased()
        let name = item.fileName.lowercased()
        if category == "id_proof" || name.contains("passport") || name.contains("aadhaar") { self = .id }
        else if ["bank_doc", "tax_return", "invoice_receipt"].contains(category) { self = .bank }
        else if category == "travel" { self = .travel }
        else if category == "credentials" || category == "recovery" { self = .recovery }
        else { self = .other }
    }

    var color: Color {
        switch self {
        case .id: Color(red: 0x3B/255, green: 0x4A/255, blue: 0x63/255)
        case .bank: Color(red: 0x2F/255, green: 0x5A/255, blue: 0x4A/255)
        case .travel: Color(red: 0x7A/255, green: 0x40/255, blue: 0x30/255)
        case .recovery: Color(red: 0x6B/255, green: 0x4F/255, blue: 0x12/255)
        case .other: Color(red: 0x4A/255, green: 0x4A/255, blue: 0x50/255)
        }
    }
}

private struct QuickLookVaultWrapper: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> QLPreviewController {
        let vc = QLPreviewController()
        vc.dataSource = context.coordinator
        return vc
    }
    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as QLPreviewItem }
    }
}
