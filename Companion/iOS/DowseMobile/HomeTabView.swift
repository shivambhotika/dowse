import SwiftUI

/// Home: the next date that matters, what follows it, then recent files from the Mac.
struct HomeTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @ObservedObject var vault: EssentialsVault
    @StateObject private var opener = FileOpener()

    @State private var comingUp: [DowseCompanionClient.RemoteComingUpItem] = []
    @State private var recent: [RecentFile] = []
    @State private var collections: [DowseCompanionClient.RemoteCollection] = []
    @State private var openCollection: DowseCompanionClient.RemoteCollection?
    @State private var isLoaded = false
    @State private var errorMessage: String?
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if let errorMessage { offlineNotice(errorMessage) }
                    if let first = comingUp.first {
                        upNext(first)
                        if comingUp.count > 1 { following }
                    } else if isLoaded && errorMessage == nil {
                        Text("Nothing is due soon. When a file on your Mac has a date in it, you will see it here.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !collections.isEmpty { collectionList }
                    if !recent.isEmpty { recentList }
                    if client.isSample && isLoaded { sampleNote }
                    if !isLoaded { ProgressView().frame(maxWidth: .infinity).padding(.top, 80) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .navigationTitle("Home")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape").foregroundStyle(.primary) }
                        .accessibilityLabel("Settings")
                }
            }
            .refreshable { await load() }
            .task { if !isLoaded { await load() } }
            .sheet(isPresented: $showSettings) { SettingsSheetView(client: client, vault: vault) }
            .sheet(item: $openCollection) { collection in
                CollectionSheet(collection: collection, client: client) { item in
                    openCollection = nil
                    opener.open(fileID: item.fileID, fileName: item.fileName ?? "Document", client: client)
                }
            }
            .fileOpener(opener, client: client, vault: vault)
        }
        .tint(MobileTheme.oreText)
    }

    private func load() async {
        do {
            recent = try await client.recent(kind: "all")
            comingUp = (try? await client.fetchComingUp()) ?? []
            collections = (try? await client.fetchCollections()) ?? []
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoaded = true
    }

    private var sampleNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("These are sample files").font(.headline)
            Text("Connect your Mac to see your own.").font(.subheadline).foregroundStyle(.secondary)
            Button("Leave Sample Files") {
                vault.removeSamples()
                client.leaveSample()
            }
            .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func offlineNotice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Can’t reach your Mac", systemImage: "wifi.slash").font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            Text("Papers saved in your Vault still open.").font(.subheadline).foregroundStyle(.secondary)
            Button("Try Again") { Task { await load() } }
                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func open(_ item: DowseCompanionClient.RemoteComingUpItem) {
        opener.open(fileID: item.fileID, fileName: item.fileName, pageNumber: item.pageNumber, client: client)
    }

    private func upNext(_ item: DowseCompanionClient.RemoteComingUpItem) -> some View {
        Button { open(item) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(DueWords.title(item.fileName)).font(.headline)
                Text(DueWords.countdown(item.isoDate) ?? item.displayDate)
                    .font(.system(size: 52, weight: .bold)).minimumScaleFactor(0.6).lineLimit(1)
                Text(DueWords.sentence(kind: item.kind, label: item.kindLabel, date: item.displayDate))
                    .font(.subheadline)
                Label(item.pageNumber.map { "Open page \($0)" } ?? "Open the file", systemImage: "arrow.up.right")
                    .font(.subheadline.weight(.semibold)).padding(.top, 14)
            }
            .foregroundStyle(MobileTheme.onGold)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(MobileTheme.cardGold, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var following: some View {
        VStack(spacing: 0) {
            ForEach(comingUp.dropFirst().prefix(3)) { item in
                Button { open(item) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DueWords.title(item.fileName)).font(.body.weight(.medium)).lineLimit(1)
                            Text(DueWords.sentence(kind: item.kind, label: item.kindLabel, date: item.displayDate))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(DueWords.countdown(item.isoDate) ?? "").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 60).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
            }
        }
        .padding(.top, -12)
    }

    private var collectionList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Collections").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(collections) { collection in
                Button { openCollection = collection } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "tray.full").foregroundStyle(.secondary).frame(width: 40)
                        Text(collection.name)
                        Spacer()
                        Text("\(collection.fileCount)").font(.subheadline).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var recentList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Recent on your Mac").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(recent.prefix(8)) { file in
                Button { opener.open(fileID: file.fileID, fileName: file.fileName, client: client) } label: {
                    HStack(spacing: 12) {
                        FileBadge(fileName: file.fileName)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.fileName).lineLimit(1).truncationMode(.middle)
                            Text([MobileTheme.friendlyDate(file.modifiedAt), MobileTheme.friendlyLocation(path: file.path)]
                                .filter { !$0.isEmpty }.joined(separator: ", "))
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 60).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// The files in one of the Mac's collections.
struct CollectionSheet: View {
    let collection: DowseCompanionClient.RemoteCollection
    let client: DowseCompanionClient
    let onOpen: (DowseCompanionClient.RemoteCollectionItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [DowseCompanionClient.RemoteCollectionItem] = []
    @State private var isLoading = true
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if isLoading { ProgressView() } else if failed {
                    ContentUnavailableView {
                        Label("Can’t open this collection", systemImage: "wifi.slash")
                    } description: { Text("Check that your Mac is awake, then try again.") } actions: {
                        Button("Try Again") { Task { await load() } }
                    }
                } else if items.isEmpty {
                    ContentUnavailableView("No files yet", systemImage: "tray", description: Text("Add files to this collection on your Mac."))
                } else {
                    List(items) { item in
                        Button { onOpen(item) } label: {
                            HStack(spacing: 12) {
                                FileBadge(fileName: item.fileName ?? "")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.fileName ?? "Document").lineLimit(1).truncationMode(.middle)
                                    Text(item.isAvailable ? MobileTheme.friendlyLocation(path: item.path ?? "") : "Not available")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!item.isAvailable)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(collection.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .task { await load() }
        }
        .tint(MobileTheme.oreText)
    }

    private func load() async {
        isLoading = true
        do {
            items = try await client.fetchCollectionItems(id: collection.id)
            failed = false
        } catch { failed = true }
        isLoading = false
    }
}

/// Small square with the file type, used at the start of file rows.
struct FileBadge: View {
    let fileName: String

    var body: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color(.secondarySystemBackground))
            .frame(width: 40, height: 40)
            .overlay { Image(systemName: MobileTheme.fileIcon(for: fileName)).foregroundStyle(.secondary) }
            .accessibilityHidden(true)
    }
}

/// Turns dates from the Mac into the words people use.
enum DueWords {
    static func title(_ fileName: String) -> String { (fileName as NSString).deletingPathExtension }

    static func countdown(_ isoDate: String, now: Date = Date()) -> String? {
        let parts = isoDate.prefix(10).split(separator: "-").compactMap { Int($0) }
        let calendar = Calendar(identifier: .gregorian)
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: date).day else { return nil }
        switch days {
        case ..<(-1): return "\(-days) days late"
        case -1: return "1 day late"
        case 0: return "Today"
        case 1: return "Tomorrow"
        case ..<90: return "\(days) days"
        case ..<730: return "\(days / 30) months"
        default: return "\(days / 365) years"
        }
    }

    static func sentence(kind: String, label: String, date: String) -> String {
        kind == "payment_due" ? "Pay by \(date)" : "\(label) \(date)"
    }
}
