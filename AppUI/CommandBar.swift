import SwiftUI
import AppKit
import Engine
import DesignSystem
import OSLog

/// Command Bar interaction mode: an empty query starting with `?` is Ask, `>` is Do.
public enum CommandBarMode: Equatable {
    case search
    case ask
    case `do`
}

/// Non-activating floating panel (DESIGN §4): 760 wide, grows to 500, radius 16,
/// hairline border, centred horizontally ~20% from the top of the active screen.
public final class CommandBarPanel: NSPanel {
    public init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 500),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .utilityWindow
        self.contentView = contentView
    }

    override public var canBecomeKey: Bool { true }
    override public var canBecomeMain: Bool { false }

    /// Centred horizontally, ~20% from the top of the active screen.
    public func positionOnActiveScreen() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let frame = screen?.visibleFrame else {
            return
        }
        let size = frame.size
        let x = frame.midX - self.frame.width / 2
        let top = frame.maxY - size.height * 0.2
        let y = max(frame.minY, top - self.frame.height)
        setFrameOrigin(NSPoint(x: x, y: y))
    }
}

/// Controls appearance timing: 120 ms fade+scale in, 80 ms out, no bounce (§9),
/// falling back to instant appear under Reduce Motion.
@MainActor
public final class CommandBarController {
    public private(set) var panel: CommandBarPanel?
    private var isVisible = false

    /// Signpost log: measure "CommandBarOpen" intervals in Instruments. The interval
    /// starts when a warm present begins and ends when the panel is fully visible.
    public nonisolated static let signpostLog = OSLog(subsystem: "com.dowsemac.Dowse", category: .pointsOfInterest)

    /// Invoked when a present finishes animating — used by the fixture harness to
    /// measure warm-open wall time.
    public var onPresented: (() -> Void)?

    public init() {}

    public func toggle<Content: View>(content: () -> Content) {
        if isVisible {
            dismiss()
        } else {
            present(content: content)
        }
    }

    public func present<Content: View>(content: () -> Content) {
        let signpostID = OSSignpostID(log: Self.signpostLog)
        os_signpost(.begin, log: Self.signpostLog, name: "CommandBarOpen", signpostID: signpostID)
        let finish: @Sendable () -> Void = { [weak self] in
            os_signpost(.end, log: Self.signpostLog, name: "CommandBarOpen", signpostID: signpostID)
            Task { @MainActor in
                self?.onPresented?()
            }
        }
        if panel == nil {
            let hosting = NSHostingView(rootView: content())
            let panel = CommandBarPanel(contentView: hosting)
            self.panel = panel
        }
        guard let panel else {
            finish()
            return
        }
        panel.positionOnActiveScreen()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.alphaValue = 1
            panel.makeKeyAndOrderFront(nil)
            finish()
        } else {
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = DesignSystem.appearDuration
                panel.animator().alphaValue = 1
            }, completionHandler: {
                finish()
            })
        }
        isVisible = true
    }

    public func resize(wide: Bool) {
        guard let panel else { return }
        let width: CGFloat = wide ? 1100 : 760
        if panel.frame.width != width {
            panel.setContentSize(NSSize(width: width, height: 500))
            panel.positionOnActiveScreen()
        }
    }

    public func dismiss() {
        guard let panel else {
            return
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.orderOut(nil)
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = DesignSystem.disappearDuration
                panel.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    guard self.isVisible == false else { return }
                    panel.orderOut(nil)
                    panel.alphaValue = 1
                }
            })
        }
        isVisible = false
    }
}

/// A filter token such as `Kind: PDF` (§4 header).
public struct FilterToken: Equatable, Identifiable {
    public let id = UUID()
    public let label: String
    public let rawText: String

    public init(label: String, rawText: String = "") {
        self.label = label
        self.rawText = rawText
    }
}

/// One row in the results list — file results plus "Do" actions share the row shape.
public struct CommandBarRow: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let snippet: String?
    public let location: String?
    public let fullPath: String?
    public let reason: String?
    public let matchCount: Int
    public let kindIcon: String
    public let kindTint: Color
    public let matchRanges: [Range<String.Index>]

    public init(
        id: String,
        title: String,
        snippet: String?,
        location: String?,
        kindIcon: String,
        kindTint: Color,
        matchRanges: [Range<String.Index>],
        fullPath: String? = nil,
        reason: String? = nil,
        matchCount: Int = 1
    ) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.location = location
        self.fullPath = fullPath
        self.reason = reason
        self.matchCount = matchCount
        self.kindIcon = kindIcon
        self.kindTint = kindTint
        self.matchRanges = matchRanges
    }
}

/// A result row paired with its flattened keyboard-selection index.
public struct IndexedRow: Identifiable {
    public let index: Int
    public let row: CommandBarRow

    public var id: String { row.id }
}

/// The Command Bar content: header, grouped results, footer with status and actions.
/// Rows are fixed height so results update in place without layout jumps (§9).
public struct CommandBarView: View {
    @Binding var query: String
    @Binding var selection: Int
    let mode: CommandBarMode
    let tokens: [FilterToken]
    let groups: [(label: String, rows: [CommandBarRow])]
    let statusText: String
    let toast: String?
    let onSubmit: () -> Void
    let onReveal: () -> Void
    let onActions: () -> Void
    let isEmbedded: Bool
    let onTogglePreview: () -> Void
    let answerCard: AnswerCard?
    let onCopyAnswerCard: ((AnswerCard) -> Void)?
    let onShowAnswerSource: ((AnswerCard) -> Void)?
    let onRemoveToken: ((FilterToken) -> Void)?
    let onRemoveFilters: (() -> Void)?
    let closeSuggestions: [String]
    let onSelectSuggestion: ((String) -> Void)?
    @State private var revealedSensitiveValue = false
    @FocusState private var queryFocused: Bool
    @FocusState private var focusedRow: Int?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(
        query: Binding<String>,
        selection: Binding<Int>,
        mode: CommandBarMode,
        tokens: [FilterToken],
        groups: [(label: String, rows: [CommandBarRow])],
        statusText: String,
        toast: String?,
        onSubmit: @escaping () -> Void,
        onReveal: @escaping () -> Void,
        onActions: @escaping () -> Void,
        isEmbedded: Bool = false,
        onTogglePreview: @escaping () -> Void = {},
        answerCard: AnswerCard? = nil,
        onCopyAnswerCard: ((AnswerCard) -> Void)? = nil,
        onShowAnswerSource: ((AnswerCard) -> Void)? = nil,
        onRemoveToken: ((FilterToken) -> Void)? = nil,
        onRemoveFilters: (() -> Void)? = nil,
        closeSuggestions: [String] = [],
        onSelectSuggestion: ((String) -> Void)? = nil
    ) {
        _query = query
        _selection = selection
        self.mode = mode
        self.tokens = tokens
        self.groups = groups
        self.statusText = statusText
        self.toast = toast
        self.onSubmit = onSubmit
        self.onReveal = onReveal
        self.onActions = onActions
        self.isEmbedded = isEmbedded
        self.onTogglePreview = onTogglePreview
        self.answerCard = answerCard
        self.onCopyAnswerCard = onCopyAnswerCard
        self.onShowAnswerSource = onShowAnswerSource
        self.onRemoveToken = onRemoveToken
        self.onRemoveFilters = onRemoveFilters
        self.closeSuggestions = closeSuggestions
        self.onSelectSuggestion = onSelectSuggestion
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(DesignSystem.hairline)
            resultsList
            Divider().overlay(DesignSystem.hairline)
            footer
        }
        .frame(width: 760, height: 500)
        .background { if !isEmbedded { panelBackground } }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isEmbedded ? .clear : DesignSystem.hairline, lineWidth: 1)
        )
    }

    private var panelBackground: some View {
        Group {
            if reduceTransparency {
                DesignSystem.panelSolid
            } else {
                Rectangle().fill(.regularMaterial)
            }
        }
    }

    // MARK: - Header (60 pt)

    private var header: some View {
        HStack(spacing: 10) {
            if mode != .search {
                Text(mode == .ask ? "Ask" : "Do")
                    .font(DesignSystem.sectionLabelFont)
                    .foregroundStyle(DesignSystem.accentText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(DesignSystem.ore.opacity(0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(DesignSystem.ore.opacity(0.35), lineWidth: 1)
                    )
                    .accessibilityLabel(Text(mode == .ask ? "Ask mode" : "Do mode"))
            }
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search files", text: $query)
                .textFieldStyle(.plain)
                .font(DesignSystem.queryFont)
                .focused($queryFocused)
                .onAppear { queryFocused = true }
                .onSubmit(onSubmit)
                .accessibilityLabel(Text("Search query"))
            Spacer()
            ForEach(tokens) { token in
                HStack(spacing: 4) {
                    Text(token.label)
                        .font(DesignSystem.sectionLabelFont)
                        .foregroundStyle(DesignSystem.accentText)
                    if let onRemoveToken {
                        Button {
                            onRemoveToken(token)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(token.label) filter")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(DesignSystem.ore.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(DesignSystem.ore.opacity(0.35), lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 60)
    }

    // MARK: - Results

    private var resultsList: some View {
        VStack(spacing: 0) {
            if let card = answerCard, mode == .search, !query.isEmpty {
                answerCardView(card)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                    .onChange(of: card.value) { _, _ in revealedSensitiveValue = false }
            }
            Group {
                if groups.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        if query.isEmpty {
                            Text("Search files and their contents").font(.system(size: 15, weight: .medium))
                            Label("?  Ask a question with sources", systemImage: "quote.bubble")
                            Label(">  Do a file chore", systemImage: "arrow.right.square")
                        } else {
                            Text("No match for “\(query)”").font(.system(size: 15, weight: .medium))
                            HStack(spacing: 8) {
                                if !tokens.isEmpty, let onRemoveFilters {
                                    Button("Remove filters", action: onRemoveFilters)
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                            if !closeSuggestions.isEmpty {
                                Text("Close filenames")
                                    .font(DesignSystem.sectionLabelFont)
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 4)
                                ForEach(closeSuggestions.prefix(2), id: \.self) { suggestion in
                                    Button(suggestion) {
                                        onSelectSuggestion?(suggestion)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(DesignSystem.accentText)
                                }
                            }
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(indexedGroups, id: \.label) { group in
                                    Section {
                                        ForEach(group.rows) { indexed in
                                            rowView(indexed.row, selected: selection == indexed.index)
                                                .id(indexed.index)
                                                .contentShape(Rectangle())
                                                .onTapGesture(count: 2) { selection = indexed.index; onSubmit() }
                                                .onTapGesture {
                                                    selection = indexed.index
                                                    focusedRow = indexed.index
                                                }
                                                .onDrag {
                                                    if let path = indexed.row.fullPath {
                                                        return NSItemProvider(object: URL(fileURLWithPath: path) as NSURL)
                                                    }
                                                    return NSItemProvider(object: indexed.row.title as NSString)
                                                }
                                                .help(indexed.row.fullPath ?? indexed.row.title)
                                                .focusable()
                                                .focused($focusedRow, equals: indexed.index)
                                                .onKeyPress(.space) {
                                                    selection = indexed.index
                                                    onTogglePreview()
                                                    return .handled
                                                }
                                                .onKeyPress(.return) {
                                                    selection = indexed.index
                                                    onSubmit()
                                                    return .handled
                                                }
                                        }
                                    } header: {
                                        sectionLabel(group.label)
                                    }
                                }
                                if query.isEmpty {
                                    HStack(spacing: 16) {
                                        Text("? Ask a question")
                                        Text("> Do a file chore")
                                    }
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                }
                            }
                        }
                        .onChange(of: selection) { _, index in proxy.scrollTo(index) }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    private func answerCardView(_ card: AnswerCard) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(card.label)
                    .font(DesignSystem.sectionLabelFont)
                    .foregroundStyle(.secondary)
                if card.isSensitive && !revealedSensitiveValue {
                    HStack(spacing: 8) {
                        Text("Hidden for privacy")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Button("Reveal") {
                            revealedSensitiveValue = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                } else {
                    Text(card.value)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
                let loc = card.pageNumber.map { "\(card.fileName), page \($0)" } ?? card.fileName
                Text(loc)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer()
            if !card.isSensitive || revealedSensitiveValue {
                Button("Copy") {
                    onCopyAnswerCard?(card)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Button("Show source") {
                onShowAnswerSource?(card)
            }
            .buttonStyle(DesignSystem.OreButtonStyle())
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DesignSystem.rowSelected)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DesignSystem.ore.opacity(0.4), lineWidth: 1)
        )
    }

    /// Groups with stable global row indices baked in, so keyboard selection maps
    /// deterministically regardless of group boundaries.
    private var indexedGroups: [(label: String, rows: [IndexedRow])] {
        var index = 0
        var output: [(label: String, rows: [IndexedRow])] = []
        for group in groups {
            var rows: [IndexedRow] = []
            for row in group.rows {
                rows.append(IndexedRow(index: index, row: row))
                index += 1
            }
            output.append((label: group.label, rows: rows))
        }
        return output
    }

    /// Plain 11 pt tertiary labels with no background (DESIGN 4) — not bands.
    private func sectionLabel(_ label: String) -> some View {
        HStack {
            Text(label)
                .font(DesignSystem.sectionLabelFont)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private func rowView(_ row: CommandBarRow, selected: Bool) -> some View {
        let badgeLabel = FileKindVisuals.shortBadge(for: row.title)
        return HStack(spacing: 12) {
            Group {
                if let badgeLabel, row.kindIcon != "arrow.right" {
                    Text(badgeLabel)
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .foregroundStyle(row.kindTint)
                        .frame(width: 26, height: 26)
                        .background(row.kindTint.opacity(0.18))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Image(systemName: row.kindIcon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(row.kindIcon == "arrow.right" ? DesignSystem.ore : .white)
                        .frame(width: 26, height: 26)
                        .background(row.kindIcon == "arrow.right" ? DesignSystem.ore.opacity(0.16) : row.kindTint)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                highlightedTitle(row)
                    .font(DesignSystem.bodyFont)
                    .lineLimit(1)
                if let snippet = row.snippet {
                    Text(snippet)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let reason = row.reason {
                    Text(reason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if row.matchCount > 1 {
                Text("\(row.matchCount) matches")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DesignSystem.accentText)
                    .lineLimit(1)
            }
            if let location = row.location {
                Text(location)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44) // fixed row height: results update in place without jumps
        .background(selected ? DesignSystem.rowSelected : .clear)
        .clipShape(RoundedRectangle(cornerRadius: selected ? 8 : 0, style: .continuous))
        .padding(.horizontal, selected ? 8 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(row.title), \(row.kindIcon), \(row.location ?? ""), match"))
    }

    /// Matched text highlighted in the accent colour, not a background box (§3).
    private func highlightedTitle(_ row: CommandBarRow) -> Text {
        var text = Text("")
        var currentIndex = row.title.startIndex
        for range in row.matchRanges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if currentIndex < range.lowerBound {
                text = text + Text(String(row.title[currentIndex..<range.lowerBound]))
            }
            text = text + Text(String(row.title[range])).foregroundStyle(DesignSystem.accentText)
            currentIndex = range.upperBound
        }
        if currentIndex < row.title.endIndex {
            text = text + Text(String(row.title[currentIndex...]))
        }
        return text
    }

    // MARK: - Footer (40 pt): status left, actions right; toasts appear here

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill")
                .font(.system(size: 8))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text(toast ?? statusText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button(action: onSubmit) {
                HStack(spacing: 4) {
                    Text("Open")
                    DesignSystem.Keycap("↵")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text("Open selection"))
            Button(action: onActions) {
                HStack(spacing: 4) {
                    Text("Actions")
                    DesignSystem.Keycap("⌘K")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text("Open actions panel"))
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }
}

/// The ⌘K action panel: popover anchored bottom-right, width 300, rows 36 pt (§4).
public struct ActionPanelItem: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let keycap: String?
    public let isDestructive: Bool
    public let isDividerBefore: Bool

    public static let standard: [ActionPanelItem] = [
        ActionPanelItem(id: "open", title: "Open", keycap: "↵", isDestructive: false, isDividerBefore: false),
        ActionPanelItem(id: "reveal", title: "Show in Finder", keycap: "⌘↵", isDestructive: false, isDividerBefore: false),
        ActionPanelItem(id: "quicklook", title: "Quick Look", keycap: "Space", isDestructive: false, isDividerBefore: false),
        ActionPanelItem(id: "copypath", title: "Copy path", keycap: "⌘C", isDestructive: false, isDividerBefore: false),
        ActionPanelItem(id: "ask", title: "Ask about this file", keycap: nil, isDestructive: false, isDividerBefore: false),
        ActionPanelItem(id: "move", title: "Move to…", keycap: "⌘M", isDestructive: false, isDividerBefore: true),
        ActionPanelItem(id: "trash", title: "Move to Trash", keycap: "⌘⌫", isDestructive: true, isDividerBefore: false)
    ]
}

public struct ActionPanelView: View {
    let items: [ActionPanelItem]
    @State private var filter: String
    @FocusState private var filterFocused: Bool
    let onSelect: (ActionPanelItem) -> Void

    public init(items: [ActionPanelItem], filter: String, onSelect: @escaping (ActionPanelItem) -> Void) {
        self.items = items
        self._filter = State(initialValue: filter)
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(spacing: 0) {
            TextField("Find an action", text: $filter)
                .textFieldStyle(.plain)
                .padding(12)
                .focused($filterFocused)
                .onAppear { filterFocused = true }
                .onSubmit { if let item = filteredItems.first { onSelect(item) } }
            Divider()
            if filteredItems.isEmpty {
                Text("No matching actions").foregroundStyle(.secondary).padding(12)
            }
            ForEach(filteredItems) { item in
                if item.isDividerBefore {
                    Divider().overlay(DesignSystem.hairline).padding(.vertical, 4)
                }
                Button {
                    onSelect(item)
                } label: {
                    HStack {
                        Text(item.title)
                            .font(DesignSystem.bodyFont)
                            .foregroundStyle(item.isDestructive ? Color.red : .primary)
                        Spacer()
                        if let keycap = item.keycap {
                            DesignSystem.Keycap(keycap)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(item.title))
            }
        }
        .frame(width: 300)
        .padding(.vertical, 6)
    }

    /// Fuzzy filter: every character of the filter must appear in order.
    private var filteredItems: [ActionPanelItem] {
        guard !filter.isEmpty else {
            return items
        }
        return items.filter { item in
            var index = item.title.lowercased().startIndex
            for character in filter.lowercased() {
                guard let found = item.title.lowercased()[index...].firstIndex(of: character) else {
                    return false
                }
                index = item.title.lowercased().index(after: found)
            }
            return true
        }
    }
}
