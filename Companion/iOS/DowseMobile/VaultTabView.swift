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
                        Text("Your saved essentials stay encrypted on this iPhone.")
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
                } else if vault.items.isEmpty && !vault.isSyncing {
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
                    List {
                        ForEach(["ID", "Bank", "Travel", "Recovery", "Other"], id: \.self) { groupName in
                            let groupItems = items(in: groupName)
                            if !groupItems.isEmpty {
                                Section(groupName) {
                                    ForEach(groupItems) { item in
                                        HStack(spacing: 12) {
                                            Image(systemName: "doc.fill")
                                                .foregroundStyle(.secondary)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.fileName)
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(2)
                                                let savedDate = MobileTheme.friendlyDate(item.pinnedAt)
                                                Text(savedDate.isEmpty ? "Saved on this iPhone" : "Saved on this iPhone · \(savedDate)")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if vault.localURL(for: item) != nil {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(.green)
                                            }
                                        }
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if let url = vault.localURL(for: item) {
                                                previewURL = url
                                            }
                                        }
                                        .swipeActions(edge: .trailing) {
                                            Button("Remove", role: .destructive) {
                                                vault.remove(item: item)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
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
                                    }
                                }
                                .buttonStyle(.plain)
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

    private func items(in group: String) -> [VaultItem] {
        vault.items.filter { item in
            let cat = item.category.lowercased()
            let lower = item.fileName.lowercased()
            let isID = cat == "id_proof" || lower.contains("passport") || lower.contains("aadhaar")
            let isBank = cat == "bank_doc" || cat == "tax_return" || cat == "invoice_receipt"
            let isTravel = cat == "travel"
            let isRecovery = cat == "credentials" || cat == "recovery"
            switch group {
            case "ID": return isID
            case "Bank": return isBank
            case "Travel": return isTravel
            case "Recovery": return isRecovery
            case "Other": return !isID && !isBank && !isTravel && !isRecovery
            default: return false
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
