import SwiftUI

@main
struct DowseMobileApp: App {
    @StateObject private var client = DowseCompanionClient()
    @StateObject private var vault = EssentialsVault()
    @Environment(\.scenePhase) private var scenePhase
    @State private var pendingQR: ParsedPairingURL?
    @State private var isConnectingLink = false
    @State private var pairError: String?

    var body: some Scene {
        WindowGroup {
            ZStack {
                Group {
                    if client.isPaired {
                        MainTabView(client: client, vault: vault)
                    } else {
                        PairingWelcomeView(client: client)
                    }
                }
                .tint(MobileTheme.oreText)

                if isConnectingLink {
                    Color(.systemBackground).opacity(0.92).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Connecting…")
                            .font(.headline)
                    }
                }

                if scenePhase != .active && vault.isUnlocked {
                    Color(.systemBackground).ignoresSafeArea()
                        .overlay {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 48, weight: .light))
                                .foregroundStyle(MobileTheme.oreText)
                        }
                }
            }
            .onOpenURL { url in
                if let parsed = ParsedPairingURL.parse(url) {
                    pendingQR = parsed
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // Lock only when fully backgrounded so Face ID, camera, and share sheets don't cause repeated locking.
                if phase == .background {
                    vault.lock()
                }
            }
            .confirmationDialog(
                client.isPaired
                    ? "Replace \(client.macHostName) with \(pendingQR?.macName ?? "new Mac")?"
                    : "Connect to \(pendingQR?.macName ?? "Mac")?",
                isPresented: Binding(get: { pendingQR != nil }, set: { if !$0 { pendingQR = nil } }),
                titleVisibility: .visible
            ) {
                Button("Connect") {
                    guard let qr = pendingQR else { return }
                    pendingQR = nil
                    isConnectingLink = true
                    Task {
                        do {
                            try await client.pair(using: qr)
                        } catch {
                            pairError = error.localizedDescription
                        }
                        isConnectingLink = false
                    }
                }
                Button("Cancel", role: .cancel) { pendingQR = nil }
            }
            .alert("Couldn't connect", isPresented: Binding(get: { pairError != nil }, set: { if !$0 { pairError = nil } })) {
                Button("OK", role: .cancel) { pairError = nil }
            } message: {
                Text(pairError ?? "")
            }
        }
    }
}

struct MainTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @ObservedObject var vault: EssentialsVault

    var body: some View {
        TabView {
            HomeTabView(client: client, vault: vault)
                .tabItem { Label("Home", systemImage: "house") }
            SearchTabView(client: client, vault: vault)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            AskTabView(client: client, vault: vault)
                .tabItem { Label("Ask", systemImage: "text.bubble") }
            VaultTabView(client: client, vault: vault)
                .tabItem { Label("Vault", systemImage: "lock.shield") }
        }
    }
}
