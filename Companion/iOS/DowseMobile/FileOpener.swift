import SwiftUI

/// Downloads one file from the Mac and shows it. Home and Search share this,
/// so opening, cancelling, retrying and saving to the Vault work the same in both.
@MainActor
final class FileOpener: ObservableObject {
    struct State: Identifiable {
        let id = UUID()
        let fileID: String
        let fileName: String
        let pageNumber: Int?
        let category: String?
        var query = ""
        var localURL: URL?
        var error: String?
        var isLoading = true
    }

    @Published var current: State?
    private var task: Task<Void, Never>?

    func open(fileID: String, fileName: String, pageNumber: Int? = nil, category: String? = nil, query: String = "", client: DowseCompanionClient) {
        task?.cancel()
        let opening = State(fileID: fileID, fileName: fileName, pageNumber: pageNumber, category: category, query: query)
        current = opening
        task = Task {
            do {
                let url = try await client.downloadFile(fileID: fileID, fileName: fileName, query: query)
                guard !Task.isCancelled, current?.id == opening.id else { return }
                current?.localURL = url
            } catch {
                guard !Task.isCancelled, current?.id == opening.id else { return }
                current?.error = error.localizedDescription
            }
            current?.isLoading = false
        }
    }

    func show(error: String, fileName: String) {
        task?.cancel()
        current = State(fileID: "", fileName: fileName, pageNumber: nil, category: nil, error: error, isLoading: false)
    }

    func cancel() {
        task?.cancel()
        current = nil
    }

    func stopDownload() { task?.cancel() }
}

extension View {
    func fileOpener(_ opener: FileOpener, client: DowseCompanionClient, vault: EssentialsVault) -> some View {
        modifier(FileOpenerSheet(opener: opener, client: client, vault: vault))
    }
}

private struct FileOpenerSheet: ViewModifier {
    @ObservedObject var opener: FileOpener
    let client: DowseCompanionClient
    let vault: EssentialsVault

    func body(content: Content) -> some View {
        content.sheet(item: $opener.current, onDismiss: { opener.stopDownload() }) { state in
            FilePreviewSheet(
                state: state,
                onCancel: { opener.cancel() },
                onRetry: {
                    opener.open(fileID: state.fileID, fileName: state.fileName, pageNumber: state.pageNumber,
                                category: state.category, query: state.query, client: client)
                },
                onSaveToVault: { url in
                    try await vault.saveFromPreview(url, fileID: state.fileID, fileName: state.fileName,
                                                    knownCategory: state.category, client: client)
                }
            )
        }
    }
}
