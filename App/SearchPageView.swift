import SwiftUI
import AppKit
import Engine
import AppUI
import DesignSystem

/// Holds one search or one question for the Search page. It keeps its own text, so typing here
/// never disturbs the Command Bar, but both use the same `UnifiedSearch` and `AskEngine`.
@MainActor
final class SearchPageModel: ObservableObject {
    let state: DowseAppState
    @Published var query = "" { didSet { if query != oldValue { queryChanged() } } }
    @Published private(set) var hits: [UnifiedSearch.Hit] = []
    @Published private(set) var tokens: [FilterToken] = []
    @Published private(set) var closeNames: [String] = []
    @Published private(set) var isSearching = false
    @Published private(set) var searchFailed = false
    @Published private(set) var matches: [RetrievedChunk] = []
    @Published var matchIndex = 0
    @Published var selectedID: String? { didSet { if selectedID != oldValue { loadMatches() } } }
    @Published private(set) var askedQuestion: String?
    @Published private(set) var isAsking = false
    @Published private(set) var response: AskResponse?
    @Published var selectedSourceID: String?
    private var searchTask: Task<Void, Never>?
    private var askTask: Task<Void, Never>?
    private var matchTask: Task<Void, Never>?

    init(state: DowseAppState) { self.state = state }

    var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var selectedHit: UnifiedSearch.Hit? { hits.first { $0.fileID == selectedID } }
    var isQuestion: Bool { Self.looksLikeQuestion(trimmed) }
    var question: String { trimmed.hasPrefix("?") ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) : trimmed }

    static func looksLikeQuestion(_ text: String) -> Bool {
        if text.hasPrefix("?") || (text.hasSuffix("?") && text.count > 3) { return true }
        let words = text.lowercased().split(separator: " ")
        guard words.count >= 3, let first = words.first else { return false }
        return ["when", "what", "who", "where", "how", "which", "why", "is", "does", "did", "do", "can"].contains(String(first))
    }

    private func queryChanged() {
        askTask?.cancel()
        askedQuestion = nil
        response = nil
        isAsking = false
        searchTask?.cancel()
        let text = trimmed.hasPrefix("?") ? question : trimmed
        guard !text.isEmpty else {
            hits = []; tokens = []; closeNames = []; selectedID = nil; isSearching = false; searchFailed = false
            return
        }
        let parsed = QueryFilterParser.parse(text)
        tokens = FilterToken.make(from: parsed, query: text)
        isSearching = true
        let unified = state.unifiedSearch
        let database = state.database
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let dated = await Task.detached { DatedFactStore(database: database).facts(forNaturalQuery: text) }.value
            let found: [UnifiedSearch.Hit]? = dated.isEmpty
                ? try? await unified.search(parsed: parsed, limit: 40).hits
                : dated.map(UnifiedSearch.Hit.init(fact:))
            guard !Task.isCancelled else { return }
            let names = found?.isEmpty == true ? await unified.closeFileNames(to: parsed.freeText) : []
            guard !Task.isCancelled else { return }
            searchFailed = found == nil
            hits = found ?? []
            closeNames = names
            selectedID = hits.contains { $0.fileID == selectedID } ? selectedID : hits.first?.fileID
            isSearching = false
            state.refreshHiddenFromAI(for: hits.map(\.fileID))
            loadMatches()
        }
    }

    func retry() { queryChanged() }

    private func loadMatches() {
        matchTask?.cancel()
        matches = []
        matchIndex = 0
        guard let selectedID, !trimmed.isEmpty, !trimmed.hasPrefix("?") else { return }
        let selectedHit = hits.first { $0.fileID == selectedID }
        let unified = state.unifiedSearch
        let text = trimmed
        matchTask = Task {
            let found = await unified.matches(in: selectedID, for: text)
            guard !Task.isCancelled else { return }
            matches = found
            // B9: Align preview matchIndex with the exact chunk/page shown in the search row.
            if let hit = selectedHit {
                if let idx = found.firstIndex(where: { $0.chunkID == hit.chunkID }) {
                    matchIndex = idx
                } else if let page = hit.pageNumber, let idx = found.firstIndex(where: { $0.pageNumber == page }) {
                    matchIndex = idx
                }
            }
        }
    }

    func move(_ step: Int) {
        guard !hits.isEmpty else { return }
        let index = hits.firstIndex { $0.fileID == selectedID } ?? 0
        selectedID = hits[min(max(index + step, 0), hits.count - 1)].fileID
    }

    func remove(_ token: FilterToken) { query = QueryFilterParser.removing(filter: token.rawText, from: query) }

    func ask() {
        let text = question
        guard !text.isEmpty else { return }
        askedQuestion = text
        response = nil
        selectedSourceID = nil
        isAsking = true
        let unified = state.unifiedSearch
        let engine = state.askEngine
        let wording = QueryFilterParser.parseExplicitFiltersOnly(text).freeText
        askTask?.cancel()
        askTask = Task {
            let answer = try? await engine.ask(question: wording.isEmpty ? text : wording) { _ in
                (try? await unified.passages(for: text, limit: 8)) ?? []
            }
            guard !Task.isCancelled else { return }
            response = answer ?? AskResponse(outcome: .abstained(closestFiles: [], closestFileIDs: []))
            if case .answered(let found) = response?.outcome { selectedSourceID = found.sources.first?.id }
            isAsking = false
        }
    }

    func leaveAnswer() {
        askTask?.cancel()
        askedQuestion = nil
        response = nil
        isAsking = false
    }

    func open(_ hit: UnifiedSearch.Hit) {
        state.recordInteraction(fileID: hit.fileID, action: .open)
        NSWorkspace.shared.open(URL(fileURLWithPath: hit.path))
    }
}

extension FilterToken {
    /// The filters Dowse understood in a search, as removable chips.
    static func make(from parsed: ParsedQuery, query: String) -> [FilterToken] {
        var tokens: [FilterToken] = []
        if let kind = parsed.kindFilter { tokens.append(FilterToken(label: "Kind: \(kind.uppercased())", rawText: "kind:\(kind)")) }
        if let folder = parsed.folderFilter { tokens.append(FilterToken(label: "In: \(folder)", rawText: "in:\(folder)")) }
        if parsed.modifiedAfter != nil {
            let phrase = ["last week", "last month", "today", "yesterday"].first { query.lowercased().contains($0) } ?? "last week"
            tokens.append(FilterToken(label: phrase.capitalized, rawText: phrase))
        }
        return tokens
    }
}

extension UnifiedSearch.Hit {
    /// A file found by its date ("what expires soon") rather than by its words.
    init(fact: DatedFact) {
        self.init(fileID: fact.fileID, chunkID: fact.id, fileName: fact.fileName, path: fact.path,
                  ext: (fact.fileName as NSString).pathExtension.lowercased(), byteSize: 0, modifiedAt: fact.fileMtime,
                  snippet: fact.sentence, pageNumber: fact.pageNumber, lineStart: nil, mediaTimestampMs: nil,
                  matchKind: "content", score: 1_000, isICloudOffloaded: false, category: "other", matchedConcepts: [], matchRanges: [])
    }
}

/// Search: type words to find files, or a question to get an answer beside the page that proves it.
struct SearchPageView: View {
    @ObservedObject var state: DowseAppState
    @StateObject private var model: SearchPageModel
    @FocusState private var fieldFocused: Bool

    init(state: DowseAppState, query: String = "", askNow: Bool = false) {
        self.state = state
        let model = SearchPageModel(state: state)
        model.query = query
        if askNow { model.ask() }
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            field
            if !model.tokens.isEmpty { chips }
            Divider().overlay(DesignSystem.hairline)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DesignSystem.canvas)
        .onAppear { fieldFocused = true }
    }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 18)).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search, or ask a question", text: $model.query)
                .textFieldStyle(.plain).font(.system(size: 22)).focused($fieldFocused)
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onKeyPress(.escape) {
                    if model.askedQuestion != nil { model.leaveAnswer() } else if !model.query.isEmpty { model.query = "" } else { return .ignored }
                    return .handled
                }
                .onSubmit(submit)
            if model.isSearching || model.isAsking { ProgressView().controlSize(.small) }
            if !model.query.isEmpty {
                Button { model.query = ""; fieldFocused = true } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 15)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 18)
    }

    private func submit() {
        if model.isQuestion && model.askedQuestion == nil { model.ask() } else if let hit = model.selectedHit, model.askedQuestion == nil { model.open(hit) }
    }

    private var chips: some View {
        HStack(spacing: 8) {
            Text("Understood as").foregroundStyle(.secondary)
            ForEach(model.tokens) { token in
                Button { model.remove(token) } label: {
                    HStack(spacing: 6) { Text(token.label); Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary) }
                }
                .buttonStyle(DesignSystem.QuietButtonStyle())
                .accessibilityLabel("Remove filter \(token.label)")
            }
            Spacer()
        }
        .font(DesignSystem.detailFont)
        .padding(.horizontal, 28).padding(.bottom, 12)
    }

    @ViewBuilder private var content: some View {
        if model.askedQuestion != nil {
            AnswerPane(model: model)
        } else if model.trimmed.isEmpty {
            start
        } else if model.hits.isEmpty {
            noResults
        } else {
            HSplitView {
                results.frame(minWidth: 330, idealWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
                if let hit = model.selectedHit { preview(hit).frame(minWidth: 300, idealWidth: 400, maxWidth: .infinity, maxHeight: .infinity) }
            }
        }
    }

    // MARK: Results

    private var results: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if model.isQuestion { askRow.padding(.bottom, 6) }
                        Text(DesignSystem.countString(model.hits.count, singular: "file")).font(DesignSystem.groupTitleFont).padding(.vertical, 8)
                        ForEach(model.hits) { resultRow($0) }
                    }
                    .padding(.horizontal, 28).padding(.vertical, 10)
                }
                .onChange(of: model.selectedID) { _, id in if let id { scroller.scrollTo(id) } }
            }
            if !model.isQuestion {
                Divider().overlay(DesignSystem.hairline)
                askRow.padding(.horizontal, 28).padding(.vertical, 6)
            }
        }
    }

    private var askRow: some View {
        Button { model.ask() } label: {
            HStack(spacing: 10) {
                Image(systemName: "text.bubble").foregroundStyle(DesignSystem.accentText).frame(width: 36)
                Text(model.isQuestion ? "Answer from my files" : "Ask about “\(model.question)”").lineLimit(1).truncationMode(.tail)
                Spacer()
                if model.isQuestion { DesignSystem.Keycap("↵") }
            }
            .font(.system(size: 13, weight: .medium))
            .frame(height: 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func resultRow(_ hit: UnifiedSearch.Hit) -> some View {
        let isSelected = hit.fileID == model.selectedID
        return HStack(alignment: .top, spacing: 12) {
            FileThumbnail(path: hit.path, fileName: hit.fileName, isOffloaded: hit.isICloudOffloaded)
            VStack(alignment: .leading, spacing: 2) {
                Text(hit.fileName).font(.system(size: 13.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if !hit.snippet.isEmpty { strongMatches(hit.snippet).font(DesignSystem.detailFont).foregroundStyle(.secondary).lineLimit(2) }
                Text(place(hit)).font(DesignSystem.detailFont).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if hit.isICloudOffloaded { Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary).help("Stored in iCloud. Opening it downloads it.") }
            if isSelected && !model.isQuestion { DesignSystem.Keycap("↵").padding(.top, 8) }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(isSelected ? DesignSystem.rowSelected : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .padding(.horizontal, -12)
        .id(hit.fileID)
        .onTapGesture(count: 2) { model.open(hit) }
        .simultaneousGesture(TapGesture().onEnded { model.selectedID = hit.fileID })
        .onDrag { NSItemProvider(object: URL(fileURLWithPath: hit.path) as NSURL) }
        .contextMenu {
            Button("Open") { model.open(hit) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.path)]) }
            Button("Add to Shelf") { state.addToShelf(fileID: hit.fileID) }
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(hit.path, forType: .string) }
            Divider()
            Button {
                state.toggleHideFromAI(fileID: hit.fileID)
            } label: {
                if state.isHiddenFromAI(fileID: hit.fileID) {
                    Label("Hide from AI Tools", systemImage: "checkmark")
                } else {
                    Text("Hide from AI Tools")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { model.open(hit) }
    }

    private func place(_ hit: UnifiedSearch.Hit) -> String {
        let folder = ((hit.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        var parts = [folder, Date(timeIntervalSince1970: hit.modifiedAt).formatted(.dateTime.day().month(.abbreviated).year())]
        if hit.byteSize > 0 { parts.append(ByteCountFormatter.string(fromByteCount: hit.byteSize, countStyle: .file)) }
        if let badge = FileKindVisuals.locationBadge(page: hit.pageNumber, lineStart: hit.lineStart, mediaTimestampMs: hit.mediaTimestampMs) { parts.append(badge) }
        return parts.joined(separator: ", ")
    }

    /// The words that matched, in full strength against the quiet rest of the line.
    private func strongMatches(_ text: String) -> Text {
        var styled = AttributedString(text.replacingOccurrences(of: "\n", with: " "))
        for term in UnifiedSearch.tokenize(QueryFilterParser.parse(model.question).freeText) where term.count > 2 {
            var start = styled.startIndex
            while start < styled.endIndex, let range = styled[start...].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
                styled[range].foregroundColor = .primary
                styled[range].inlinePresentationIntent = .stronglyEmphasized
                start = range.upperBound
            }
        }
        return Text(styled)
    }

    private func preview(_ hit: UnifiedSearch.Hit) -> some View {
        let match = model.matches.indices.contains(model.matchIndex) ? model.matches[model.matchIndex] : nil
        return SplitPreviewView(
            path: hit.path, fileName: hit.fileName,
            snippet: match?.text ?? (hit.snippet.isEmpty ? nil : hit.snippet),
            pageNumber: match?.pageNumber ?? hit.pageNumber,
            lineStart: match?.lineStart ?? hit.lineStart,
            mediaTimestampMs: match?.mediaTimestampMs ?? hit.mediaTimestampMs,
            onOpen: { model.open(hit) },
            onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.path)]) },
            matchPosition: model.matches.count > 1 ? (model.matchIndex, model.matches.count) : nil,
            onStepMatch: { model.matchIndex = min(max(model.matchIndex + $0, 0), model.matches.count - 1) }
        )
        .background(DesignSystem.raised)
    }

    // MARK: Before and without results

    private var start: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Try").font(DesignSystem.groupTitleFont).padding(.bottom, 4)
            ForEach(["pdf last month", "what expires soon", "When does my home insurance end?"], id: \.self) { example in
                Button { model.query = example } label: {
                    HStack { Text(example).font(.system(size: 14)); Spacer(); Image(systemName: "arrow.up.left").foregroundStyle(.tertiary) }
                        .frame(height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().overlay(DesignSystem.hairline)
            }
            Text("Press Option and Space in any app to search without opening this window.")
                .font(DesignSystem.detailFont).foregroundStyle(.secondary).padding(.top, 14)
        }
        .frame(maxWidth: 460, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(28)
    }

    @ViewBuilder private var noResults: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isQuestion { askRow.frame(maxWidth: 420) }
            if model.searchFailed {
                Text("Search didn’t work").font(.system(size: 18, weight: .semibold))
                Text("Your files are safe. Try the search again.").foregroundStyle(.secondary)
                Button("Try Again") { model.retry() }.buttonStyle(DesignSystem.QuietButtonStyle())
            } else if !model.isSearching {
                if let art = NSImage(named: "ArtNothingFound") {
                    Image(nsImage: art)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 200)
                        .padding(.bottom, 6)
                        .accessibilityHidden(true)
                }
                Text("No file matches “\(model.question)”").font(.system(size: 18, weight: .semibold))
                Text(model.tokens.isEmpty ? "Try fewer words, or a word from inside the file." : "Try removing a filter above.").foregroundStyle(.secondary)
                if !model.tokens.isEmpty {
                    Button("Search Without Filters") {
                        model.query = QueryFilterParser.parse(model.query).freeText
                    }
                    .buttonStyle(DesignSystem.OreButtonStyle())
                    .padding(.top, 4)
                }
                ForEach(model.closeNames, id: \.self) { name in
                    Button("Did you mean \(name)?") { model.query = (name as NSString).deletingPathExtension }.buttonStyle(DesignSystem.QuietButtonStyle())
                }
            }
        }
        .font(DesignSystem.bodyFont)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(28)
    }
}

/// The answer on the left, the page that proves it on the right.
private struct AnswerPane: View {
    @ObservedObject var model: SearchPageModel

    var body: some View {
        switch model.response?.outcome {
        case nil:
            VStack(alignment: .leading, spacing: 8) {
                Text("Reading your files…").font(.system(size: 18, weight: .semibold))
                Text("Dowse only answers when it can show you the sentence.").font(DesignSystem.bodyFont).foregroundStyle(.secondary)
                Button("Stop") { model.leaveAnswer() }.buttonStyle(DesignSystem.QuietButtonStyle()).padding(.top, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(28)
        case .answered(let answer):
            let source = answer.sources.first { $0.id == model.selectedSourceID } ?? answer.sources.first
            HSplitView {
                answerColumn(answer, shown: source).frame(minWidth: 330, idealWidth: 430, maxWidth: .infinity, maxHeight: .infinity)
                if let source {
                    SplitPreviewView(
                        path: source.path, fileName: source.fileName, snippet: source.passage.isEmpty ? nil : source.passage,
                        pageNumber: source.pageNumber, lineStart: source.lineStart, mediaTimestampMs: source.mediaTimestampMs,
                        onOpen: { open(source) },
                        onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source.path)]) }
                    )
                    .id(source.id)
                    .background(DesignSystem.raised)
                    .frame(minWidth: 300, idealWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        case .abstained(let names, let ids):
            nothingFound(title: "I couldn’t find that.", detail: "Nothing in your files matched closely enough to answer with proof.", names: names, ids: ids)
        case .unanswerable:
            nothingFound(title: "I can’t back that up.", detail: "Some files matched, but none has a sentence that proves an answer.", names: [], ids: [])
        }
    }

    private func answerColumn(_ answer: AskResponse.Answer, shown: AskResponse.Source?) -> some View {
        let isRedacted = answer.sentences.contains { $0.text.contains(SecretRedactor.mask) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if isRedacted {
                        Text(SecretRedactor.redactedAnswerMessage)
                            .font(DesignSystem.answerFont)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(Array(answer.sentences.enumerated()), id: \.offset) { index, sentence in
                            Text(sentence.text)
                                .font(index == 0 && sentence.text.count < 90 ? DesignSystem.answerFont : .system(size: 16))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                if !answer.conflicts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Your files don’t agree", systemImage: "exclamationmark.triangle").font(DesignSystem.groupTitleFont).foregroundStyle(.orange)
                        ForEach(answer.conflicts) { Text("\($0.value) in \($0.fileName)").font(DesignSystem.bodyFont).foregroundStyle(.secondary) }
                    }
                    .padding(.top, 18)
                }
                Text(answer.sources.count == 1 ? "Where this comes from" : "Where this comes from (\(answer.sources.count))")
                    .font(DesignSystem.groupTitleFont).padding(.top, 26).padding(.bottom, 6)
                ForEach(answer.sources) { source in
                    let isShown = source.id == shown?.id
                    Button { model.selectedSourceID = source.id } label: {
                        HStack(spacing: 12) {
                            FileThumbnail(path: source.path, fileName: source.fileName)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.fileName).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                Text(FileKindVisuals.locationBadge(page: source.pageNumber, lineStart: source.lineStart, mediaTimestampMs: source.mediaTimestampMs)
                                    .map { isShown ? "\($0), shown here" : $0 } ?? (isShown ? "Shown here" : "Show"))
                                    .font(DesignSystem.detailFont)
                                    .foregroundStyle(isShown ? AnyShapeStyle(DesignSystem.accentText) : AnyShapeStyle(.secondary))
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(isShown ? DesignSystem.rowSelected : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.horizontal, -12)
                }
                HStack(spacing: 8) {
                    if let shown { Button("Open File") { open(shown) }.buttonStyle(DesignSystem.OreButtonStyle()) }
                    if !isRedacted {
                        Button("Copy Answer") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(answer.sentences.map(\.text).joined(separator: " "), forType: .string)
                            model.state.showToast("Answer copied.")
                        }.buttonStyle(DesignSystem.QuietButtonStyle())
                    }
                    Button("Show Files") { model.leaveAnswer() }.buttonStyle(DesignSystem.QuietButtonStyle())
                }
                .padding(.top, 18)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func open(_ source: AskResponse.Source) {
        model.state.recordInteraction(fileID: source.fileID, action: .open)
        NSWorkspace.shared.open(URL(fileURLWithPath: source.path))
    }

    private func nothingFound(title: String, detail: String, names: [String], ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(DesignSystem.answerFont)
            Text(detail).font(DesignSystem.bodyFont).foregroundStyle(.secondary)
            if !names.isEmpty {
                Text("Closest files").font(DesignSystem.groupTitleFont).padding(.top, 16)
                ForEach(names, id: \.self) { name in
                    Button(name) { model.query = (name as NSString).deletingPathExtension }
                        .buttonStyle(.plain).foregroundStyle(DesignSystem.accentText).frame(height: 24)
                }
            }
            Button("Show Files") { model.leaveAnswer() }.buttonStyle(DesignSystem.QuietButtonStyle()).padding(.top, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(28)
    }
}
