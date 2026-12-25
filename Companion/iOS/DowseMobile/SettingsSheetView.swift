import SwiftUI

struct SettingsSheetView: View {
    @ObservedObject var client: DowseCompanionClient
    @ObservedObject var vault: EssentialsVault
    @Environment(\.dismiss) private var dismiss

    @State private var showDisconnectConfirm = false
    @State private var showRemoveVaultConfirm = false
    @State private var showAdvanced = false

    var body: some View {
        NavigationStack {
            List {
                if client.isSample {
                    Section {
                        Button("Leave Sample Files") {
                            vault.removeSamples()
                            client.leaveSample()
                            dismiss()
                        }
                    } footer: {
                        Text("You are looking at made-up files. Connect your Mac to see your own.")
                    }
                } else { Section("My Mac") {
                    HStack {
                        Text("Name")
                        Spacer()
                        Text(client.macHostName)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Status")
                        Spacer()
                        Text(client.isConnected ? "Connected" : "Last seen earlier")
                            .foregroundStyle(client.isConnected ? .green : .secondary)
                    }
                }

                }
                Section("How It Works") {
                    Text("Your files stay on your Mac. Searches and questions go straight between this iPhone and your Mac over your home Wi-Fi or Tailscale.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button("Remove Saved Files", role: .destructive) {
                        showRemoveVaultConfirm = true
                    }
                    if !client.isSample {
                        Button("Disconnect", role: .destructive) {
                            showDisconnectConfirm = true
                        }
                    }
                }

                Section {
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        if let fp = client.pinnedFingerprint {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Fingerprint").font(.caption).foregroundStyle(.secondary)
                                Text(fp).font(.system(.caption2, design: .monospaced))
                            }
                        }
                        ForEach(client.savedAddresses, id: \.self) { addr in
                            Text(addr)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Remove all saved Vault files?", isPresented: $showRemoveVaultConfirm, titleVisibility: .visible) {
                Button("Remove Saved Files", role: .destructive) {
                    vault.removeAll()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Files on your Mac are not touched.")
            }
            .confirmationDialog("Disconnect from \(client.macHostName)?", isPresented: $showDisconnectConfirm, titleVisibility: .visible) {
                Button("Disconnect & Keep Vault Files") {
                    client.disconnect()
                    dismiss()
                }
                Button("Disconnect & Remove Vault Files", role: .destructive) {
                    vault.removeAll()
                    client.disconnect()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .tint(MobileTheme.oreText)
    }
}
