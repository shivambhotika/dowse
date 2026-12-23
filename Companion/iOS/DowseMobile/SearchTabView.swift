import SwiftUI
import PDFKit
import QuickLook

struct SearchTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @ObservedObject var vault: EssentialsVault

    @State private var query = ""
    @State private var selectedKind = "all"
    @State private var results: [SearchHit] = []
    @State private var recentFiles: [RecentFile] = []
    @State private var comingUp: [DowseCompanionClient.RemoteComingUpItem] = []
    @State private var collections: [DowseCompanionClient.RemoteCollection] = []
    @State private var selectedCollection: DowseCompanionClient.RemoteCollection?
    @State private var collectionItems: [DowseCompanionClient.RemoteCollectionItem] = []

    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    @State private var openingFile: OpeningFileState?
    @State private var downloadTask: Task<Void, Never>?
    @State private var showSettings = false

    private let filters: [(id: String, label: String)] = [
        ("all", "All"),
        ("pdf", "PDFs"),
        ("doc", "Documents"),
        ("img", "Images"),
        ("code", "Code")
    ]

    struct OpeningFileState: Identifiable {
        let id = UUID()
        let fileID: String
        let fileName: String
        let pageNumber: Int?
        var localURL: URL?
        var error: String?
        var isLoading: Bool
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let errorMessage, !results.isEmpty || !recentFiles.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer()
                        Button("Retry") { reloadCurrent() }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MobileTheme.oreText)
                            .frame(minHeight: 44)
                    }
                    .padding(.horizontal, 16)
                    .background(Color(.secondarySystemBackground))
                    Divider()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(filters, id: \.id) { filter in
                            let active = selectedKind == filter.id
                            Button {
                                selectedKind = filter.id
                                reloadCurrent()
                            } label: {
                                Text(filter.label)
                                    .font(.subheadline.weight(active ? .semibold : .regular))
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 34)
                                    .background(active ? MobileTheme.oreFill.opacity(0.20) : Color(.secondarySystemBackground))
                                    .foregroundStyle(active ? MobileTheme.oreText : .primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                Divider()

                contentList
            }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Search your Mac")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .onChange(of: query) { _, _ in scheduleSearch() }
            .onAppear {
                if recentFiles.isEmpty && results.isEmpty {
                    loadIdleState()
                }
            }
            .refreshable { reloadCurrent() }
            .sheet(isPresented: $showSettings) {
                SettingsSheetView(client: client, vault: vault)
            }
            .sheet(item: $selectedCollection) { col in
                NavigationStack {
                    List(collectionItems) { item in
                        HStack(spacing: 12) {
                            Image(systemName: fileIcon(for: item.fileName ?? ""))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.fileName ?? item.fileID)
                                    .foregroundStyle(item.isAvailable ? .primary : .secondary)
                                    .lineLimit(2)
                                if let path = item.path {
                                    Text(item.isAvailable ? MobileTheme.friendlyLocation(path: path) : "Not available")
                                        .font(.caption)
                                        .foregroundStyle(item.isAvailable ? Color.secondary : Color.orange)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard item.isAvailable else { return }
                            selectedCollection = nil
                            openFile(fileID: item.fileID, fileName: item.fileName ?? "Document", pageNumber: nil)
                        }
                    }
                    .navigationTitle(col.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { selectedCollection = nil }
                        }
                    }
                }
            }
            .sheet(item: $openingFile, onDismiss: { downloadTask?.cancel() }) { state in
                FilePreviewSheet(
                    state: state,
                    onCancel: {
                        downloadTask?.cancel()
                        openingFile = nil
                    },
                    onRetry: {
                        openFile(fileID: state.fileID, fileName: state.fileName, pageNumber: state.pageNumber)
                    },
                    onSaveToVault: { url in
                        try? vault.saveLocalFile(url, fileID: state.fileID, fileName: state.fileName)
                    }
                )
            }
        }
        .tint(MobileTheme.oreText)
    }

    @ViewBuilder private var contentList: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if isLoading && results.isEmpty && recentFiles.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text(trimmed.isEmpty ? "Loading files…" : "Searching your Mac…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, results.isEmpty && recentFiles.isEmpty {
            ContentUnavailableView {
                Label("Can't reach your Mac", systemImage: "wifi.slash")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Retry") { reloadCurrent() }
                    .buttonStyle(.borderedProminent)
                    .tint(MobileTheme.oreFill)
                    .foregroundStyle(MobileTheme.onGold)
            }
        } else if !trimmed.isEmpty {
            if results.isEmpty && !isLoading {
                ContentUnavailableView {
                    Label("No results", systemImage: "magnifyingglass")
                } description: {
                    Text("Nothing matched “\(trimmed)”.")
                } actions: {
                    Button("Clear Search") { query = "" }
                }
            } else {
                List(results) { hit in
                    Button {
                        client.recordEvent(query: trimmed, fileID: hit.fileID, action: "open")
                        openFile(fileID: hit.fileID, fileName: hit.fileName, pageNumber: hit.pageNumber)
                    } label: {
                        searchRow(hit: hit, query: trimmed)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        } else {
            List {
                if !comingUp.isEmpty {
                    Section("Coming Up") {
                        ForEach(comingUp.prefix(3)) { item in
                            Button {
                                openFile(fileID: item.fileID, fileName: item.fileName, pageNumber: item.pageNumber)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "calendar")
                                        .foregroundStyle(MobileTheme.oreText)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.fileName)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                        Text("\(item.kindLabel) · \(item.displayDate)")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(minHeight: 44)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !collections.isEmpty {
                    Section("Collections") {
                        ForEach(collections) { col in
                            Button {
                                loadCollection(col)
                            } label: {
                                HStack {
                                    Label(col.name, systemImage: "tray.full")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(col.fileCount)")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(minHeight: 44)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section("Recent") {
                    ForEach(recentFiles) { file in
                        Button {
                            openFile(fileID: file.fileID, fileName: file.fileName, pageNumber: nil)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: fileIcon(for: file.fileName))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(file.fileName)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    let date = MobileTheme.friendlyDate(file.modifiedAt)
                                    let loc = MobileTheme.friendlyLocation(path: file.path)
                                    Text(date.isEmpty ? loc : "\(loc) · \(date)")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func searchRow(hit: SearchHit, query: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: fileIcon(for: hit.fileName))
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(hit.fileName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let snippet = hit.snippet, !snippet.isEmpty {
                    Text(highlightedSnippet(snippet, matching: query))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text(MobileTheme.friendlyLocation(path: hit.path))
                        .lineLimit(1)
                    if let page = hit.pageNumber {
                        Text("· Page \(page)")
                    }
                    let date = MobileTheme.friendlyDate(hit.modifiedAt)
                    if !date.isEmpty {
                        Text("· \(date)")
                    }
                    if hit.isICloudOffloaded == true {
                        Text("· In iCloud")
                            .foregroundStyle(MobileTheme.oreText)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
    }

    private func highlightedSnippet(_ text: String, matching query: String) -> AttributedString {
        var attr = AttributedString(text)
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count >= 2 }
        for term in terms {
            var searchStart = attr.startIndex
            while searchStart < attr.endIndex,
                  let range = attr[searchStart...].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
                attr[range].foregroundColor = MobileTheme.oreText
                attr[range].font = .subheadline.weight(.semibold)
                searchStart = range.upperBound
            }
        }
        return attr
    }

    private func fileIcon(for name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "heic": return "photo"
        case "swift", "py", "js", "ts", "json": return "chevron.left.forwardslash.chevron.right"
        case "txt", "md", "rtf": return "doc.text"
        default: return "doc"
        }
    }

    private func reloadCurrent() {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            loadIdleState()
        } else {
            runSearch()
        }
    }

    private func loadIdleState() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                let rec = try await client.recent(kind: selectedKind)
                recentFiles = rec
                comingUp = (try? await client.fetchComingUp()) ?? []
                collections = (try? await client.fetchCollections()) ?? []
                isLoading = false
            } catch {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            results = []
            loadIdleState()
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { runSearch() }
        }
    }

    private func runSearch() {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        searchTask = Task {
            do {
                let resp = try await client.search(query: trimmed, kind: selectedKind)
                guard !Task.isCancelled else { return }
                results = resp.results
                isLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func loadCollection(_ col: DowseCompanionClient.RemoteCollection) {
        selectedCollection = col
        collectionItems = []
        Task {
            collectionItems = (try? await client.fetchCollectionItems(id: col.id)) ?? []
        }
    }

    private func openFile(fileID: String, fileName: String, pageNumber: Int?) {
        downloadTask?.cancel()
        openingFile = OpeningFileState(fileID: fileID, fileName: fileName, pageNumber: pageNumber, isLoading: true)
        downloadTask = Task {
            do {
                let url = try await client.downloadFile(fileID: fileID, fileName: fileName, query: query)
                guard !Task.isCancelled else { return }
                openingFile?.localURL = url
                openingFile?.isLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                openingFile?.error = error.localizedDescription
                openingFile?.isLoading = false
            }
        }
    }
}

struct FilePreviewSheet: View {
    let state: SearchTabView.OpeningFileState
    let onCancel: () -> Void
    var onRetry: (() -> Void)? = nil
    let onSaveToVault: (URL) -> Void

    @State private var showExporter = false
    @State private var vaultSavedToast = false

    var body: some View {
        NavigationStack {
            Group {
                if state.isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Opening \(state.fileName)…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Cancel", action: onCancel)
                            .frame(minHeight: 44)
                    }
                } else if let error = state.error {
                    ContentUnavailableView {
                        Label("Couldn't open file", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        if let onRetry {
                            Button("Try Again", action: onRetry)
                                .buttonStyle(.borderedProminent)
                                .tint(MobileTheme.oreFill)
                                .foregroundStyle(MobileTheme.onGold)
                        }
                    }
                } else if let url = state.localURL {
                    VStack(spacing: 0) {
                        if vaultSavedToast {
                            Label("Saved to Vault", systemImage: "checkmark.circle.fill")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.green)
                                .padding(.vertical, 8)
                        }
                        if url.pathExtension.lowercased() == "pdf" {
                            MobilePDFPreview(url: url, pageNumber: state.pageNumber)
                        } else {
                            QuickLookSheetWrapper(url: url)
                        }
                    }
                }
            }
            .navigationTitle(state.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", action: onCancel)
                }
                if let url = state.localURL {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            ShareLink(item: url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            Button {
                                showExporter = true
                            } label: {
                                Label("Save to Files", systemImage: "folder")
                            }
                            Button {
                                onSaveToVault(url)
                                vaultSavedToast = true
                            } label: {
                                Label("Save to Vault", systemImage: "lock.shield")
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
            .fileExporter(
                isPresented: $showExporter,
                document: state.localURL.map { URLFileDocument(url: $0) },
                contentType: .data,
                defaultFilename: state.fileName
            ) { _ in }
        }
    }
}

private struct MobilePDFPreview: UIViewRepresentable {
    let url: URL
    let pageNumber: Int?

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        if let pageNumber, pageNumber >= 1, let doc = view.document, pageNumber <= doc.pageCount, let page = doc.page(at: pageNumber - 1) {
            view.go(to: page)
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}

private struct QuickLookSheetWrapper: UIViewControllerRepresentable {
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

import UniformTypeIdentifiers
struct URLFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let url: URL

    init(url: URL) {
        self.url = url
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url, options: .immediate)
    }
}
