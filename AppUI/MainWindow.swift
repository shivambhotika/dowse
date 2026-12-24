import SwiftUI
import DesignSystem

/// Sidebar sections. The first group is where people look; the second is for set-up and records.
public enum SidebarItem: String, CaseIterable, Identifiable, Sendable {
    case home = "Home"
    case search = "Search"
    case library = "Library"
    case downloads = "Downloads"
    case comingUp = "Coming Up"
    case cleanup = "Clean Up"
    case rules = "Rules"
    case history = "History"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .home: "house"
        case .search: "magnifyingglass"
        case .library: "square.grid.2x2"
        case .downloads: "arrow.down.to.line"
        case .comingUp: "calendar"
        case .cleanup: "trash"
        case .rules: "slider.horizontal.3"
        case .history: "clock"
        }
    }

    static let main: [SidebarItem] = [.home, .search, .library, .downloads, .comingUp, .cleanup]
    static let more: [SidebarItem] = [.rules, .history]
}

public struct WatchedFolder: Identifiable, Equatable {
    public let id = UUID()
    public let name: String
    public let isUnplugged: Bool

    public init(name: String, isUnplugged: Bool = false) {
        self.name = name
        self.isUnplugged = isUnplugged
    }
}

/// Main Window shell: NavigationSplitView, 220 pt vibrant sidebar, offline footer.
public struct MainWindowView: View {
    @Binding var selection: SidebarItem?
    let inboxCount: Int
    let comingUpCount: Int
    let reclaimableText: String
    let watchedFolders: [WatchedFolder]
    let searchableCount: Int
    let indexingStatus: String
    let content: (SidebarItem) -> AnyView

    public init(
        selection: Binding<SidebarItem?>,
        inboxCount: Int,
        comingUpCount: Int = 0,
        reclaimableText: String,
        watchedFolders: [WatchedFolder],
        searchableCount: Int,
        indexingStatus: String = "Idle",
        content: @escaping (SidebarItem) -> AnyView
    ) {
        _selection = selection
        self.inboxCount = inboxCount
        self.comingUpCount = comingUpCount
        self.reclaimableText = reclaimableText
        self.watchedFolders = watchedFolders
        self.searchableCount = searchableCount
        self.indexingStatus = indexingStatus
        self.content = content
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(220)
        } detail: {
            if let selection {
                content(selection)
            } else {
                Text("Select an item")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 900, minHeight: 560)
    }

    private var sidebar: some View {
        List {
            Section {
                ForEach(SidebarItem.main) { sidebarRow($0, trailing: trailing(for: $0)) }
            }
            Section("More") {
                ForEach(SidebarItem.more) { sidebarRow($0, trailing: nil) }
            }
            if !watchedFolders.isEmpty {
                Section("Watching") {
                    ForEach(watchedFolders) { folder in
                        HStack(spacing: 8) {
                            Image(systemName: folder.isUnplugged ? "externaldrive.badge.xmark" : "folder")
                                .frame(width: 18)
                                .accessibilityHidden(true)
                            Text(folder.isUnplugged ? "\(folder.name), unplugged" : folder.name)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .foregroundStyle(folder.isUnplugged ? .tertiary : .secondary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                if indexingStatus.hasPrefix("Indexing") || indexingStatus.hasPrefix("Paused") {
                    Label(indexingStatus, systemImage: indexingStatus.hasPrefix("Paused") ? "pause.circle" : "clock")
                        .font(.caption)
                        .foregroundStyle(indexingStatus.hasPrefix("Paused") ? .orange : .secondary)
                        .help(indexingStatus.hasPrefix("Paused") ? "Indexing resumes automatically when conditions improve." : "Indexed files are available while Dowse works.")
                }
                HStack(spacing: 6) {
                    Circle().fill(.green).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text("Offline").font(.system(size: 12))
                    Text("·")
                    Text(DesignSystem.countString(searchableCount, singular: "file"))
                        .font(DesignSystem.monoFont)
                }
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .accessibilityElement(children: .combine)

        }
    }

    private func trailing(for item: SidebarItem) -> String? {
        switch item {
        case .downloads: inboxCount > 0 ? "\(inboxCount)" : nil
        case .comingUp: comingUpCount > 0 ? "\(comingUpCount)" : nil
        case .cleanup: reclaimableText.isEmpty ? nil : reclaimableText
        default: nil
        }
    }

    /// Drawn by hand so the current page uses Dowse's own colours instead of the system accent.
    /// Command and a number opens each page, which replaces moving through the list with arrow keys.
    private func sidebarRow(_ item: SidebarItem, trailing: String?) -> some View {
        let isCurrent = selection == item
        let number = (SidebarItem.allCases.firstIndex(of: item) ?? 0) + 1
        return Button { selection = item } label: {
            HStack(spacing: 8) {
                // Gold marks where you are; every other icon stays grey.
                Image(systemName: item.icon)
                    .foregroundStyle(isCurrent ? AnyShapeStyle(DesignSystem.accentText) : AnyShapeStyle(.secondary))
                    .frame(width: 18)
                Text(item.rawValue).fontWeight(isCurrent ? .semibold : .regular)
                Spacer()
                if let trailing {
                    Text(trailing).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(isCurrent ? Color.primary.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
        .padding(.horizontal, -8)
        .listRowSeparator(.hidden)
        .help("\(item.rawValue) (⌘\(number))")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
