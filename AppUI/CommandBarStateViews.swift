import SwiftUI
import Engine
import DesignSystem

/// Renders grounded `?` Ask responses matching Docs/design/02-command-bar-ask.png:
/// big 26 pt headline answer + 15 pt prose with citation keycaps on the left,
/// 270 pt Sources column on the right, and "No source, no answer" footer.
public struct AskResultView: View {
    public let isLoading: Bool
    public let response: AskResponse?
    public let tierLabel: String
    public let onOpenSource: (AskResponse.Source) -> Void
    public let onSearchFile: (String) -> Void
    public var onBackToSearch: (() -> Void)? = nil
    public var onCopyWithSources: ((AskResponse.Answer) -> Void)? = nil
    public var onAskFollowUp: (() -> Void)? = nil
    public var onLimitToFile: ((String) -> Void)? = nil
    public var searchedFileCount: Int = 0
    public var toast: String? = nil
    @Binding private var selectedSourceIndex: Int
    @State private var hoveredCitationIndex: Int? = nil

    public init(
        isLoading: Bool,
        response: AskResponse?,
        tierLabel: String,
        onOpenSource: @escaping (AskResponse.Source) -> Void,
        onSearchFile: @escaping (String) -> Void,
        onBackToSearch: (() -> Void)? = nil,
        onCopyWithSources: ((AskResponse.Answer) -> Void)? = nil,
        onAskFollowUp: (() -> Void)? = nil,
        onLimitToFile: ((String) -> Void)? = nil,
        searchedFileCount: Int = 0,
        toast: String? = nil,
        selectedSourceIndex: Binding<Int> = .constant(0)
    ) {
        self.isLoading = isLoading
        self.response = response
        self.tierLabel = tierLabel
        self.onOpenSource = onOpenSource
        self.onSearchFile = onSearchFile
        self.onBackToSearch = onBackToSearch
        self.onCopyWithSources = onCopyWithSources
        self.onAskFollowUp = onAskFollowUp
        self.onLimitToFile = onLimitToFile
        self.searchedFileCount = searchedFileCount
        self.toast = toast
        _selectedSourceIndex = selectedSourceIndex
    }

    public var body: some View {
        VStack(spacing: 0) {
            Group {
            if isLoading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking your indexed files…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let response {
                switch response.outcome {
                case .answered(let answer):
                    HStack(alignment: .top, spacing: 0) {
                        // Left column: headline answer + cited prose
                        ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if let headline = answer.sentences.first?.text {
                                // A short fact reads well large; a full sentence doesn't.
                                Text(headline)
                                    .font(headline.count > 90 ? .system(size: 18, weight: .semibold) : DesignSystem.answerFont)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                            if let first = answer.sentences.first, !first.citations.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(first.citations, id: \.self) { index in
                                        citationKeycap(index: index, sources: answer.sources)
                                    }
                                }
                            }

                            if answer.sentences.count > 1 {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(Array(answer.sentences.dropFirst().enumerated()), id: \.offset) { _, sentence in
                                        citedSentenceRow(sentence, sources: answer.sources)
                                    }
                                }
                            }

                            if !answer.conflicts.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Label("Sources disagree", systemImage: "exclamationmark.triangle.fill")
                                        .font(DesignSystem.sectionLabelFont)
                                        .foregroundStyle(.orange)
                                    ForEach(answer.conflicts) { conflict in
                                        HStack(spacing: 8) {
                                            Text(conflict.value)
                                                .font(.system(size: 12.5, weight: .semibold))
                                            Text(conflict.fileName)
                                                .font(.system(size: 12))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            citationKeycap(index: conflict.sourceIndex, sources: answer.sources)
                                        }
                                    }
                                }
                                .padding(10)
                                .background(Color.orange.opacity(0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }

                            HStack(spacing: 8) {
                                if let onCopyWithSources {
                                    Button("Copy with sources") { onCopyWithSources(answer) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                                if let onAskFollowUp {
                                    Button("Ask something else", action: onAskFollowUp)
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                                if let onLimitToFile, Set(answer.sources.map(\.path)).count > 1,
                                   answer.sources.indices.contains(selectedSourceIndex) {
                                    let file = answer.sources[selectedSourceIndex].fileName
                                    Button("Use only source \(answer.sources[selectedSourceIndex].index)") { onLimitToFile(file) }
                                        .help("Ask again using only \(file)")
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }

                            Text("Answered on this Mac · \(tierLabel)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .padding(22)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        Divider().overlay(DesignSystem.hairline)

                        // Right column: 270 pt Sources list
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Sources · \(answer.sources.count)")
                                .font(DesignSystem.sectionLabelFont)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)

                            ScrollView {
                                VStack(spacing: 4) {
                                    ForEach(Array(answer.sources.enumerated()), id: \.element.id) { idx, source in
                                        Button {
                                            selectedSourceIndex = idx
                                            onOpenSource(source)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 3) {
                                                HStack(spacing: 6) {
                                                    Text("\(source.index)")
                                                        .font(DesignSystem.keycapFont)
                                                        .foregroundStyle(DesignSystem.accentText)
                                                    Text(source.fileName)
                                                        .font(.system(size: 12.5, weight: .medium))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                }
                                                let loc = FileKindVisuals.locationBadge(
                                                    page: source.pageNumber,
                                                    lineStart: source.lineStart,
                                                    mediaTimestampMs: source.mediaTimestampMs
                                                )
                                                Text(loc.map { "\($0) · \((source.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" }
                                                     ?? (source.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                // The cited words themselves, so checking a source
                                                // doesn't depend on hovering a citation.
                                                if selectedSourceIndex == idx, !source.passage.isEmpty {
                                                    Text("“\(source.passage.split(whereSeparator: \.isWhitespace).joined(separator: " "))”")
                                                        .font(.system(size: 11.5))
                                                        .foregroundStyle(.primary.opacity(0.85))
                                                        .lineLimit(5)
                                                        .padding(.top, 2)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .background(selectedSourceIndex == idx ? DesignSystem.rowSelected : .clear)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 16)
                        .frame(width: 270, alignment: .topLeading)
                    }

                case .abstained(let closestFiles, _):
                    VStack(alignment: .leading, spacing: 10) {
                        Text("I couldn’t find that.")
                            .font(DesignSystem.answerFont)
                            .foregroundStyle(.primary)
                        Text(searchedFileCount > 0
                             ? "Searched \(DesignSystem.countString(searchedFileCount, singular: "file")). Nothing matched closely enough to answer with sources."
                             : "Nothing in your indexed files matched closely enough to answer with sources.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        if !closestFiles.isEmpty {
                            Text("Closest files")
                                .font(DesignSystem.sectionLabelFont)
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                            ForEach(closestFiles, id: \.self) { name in
                                Button {
                                    onSearchFile(name)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "doc")
                                            .foregroundStyle(.secondary)
                                        Text(name)
                                            .font(.system(size: 13))
                                        Spacer()
                                        Text("Search")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(DesignSystem.rowSelected)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)

                case .unanswerable:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("I can’t back that up.")
                            .font(DesignSystem.answerFont)
                        Text("Some files matched, but none contain a passage that proves an answer.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ask anything across your indexed files.")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                    Text("Every sentence links to the file and page it came from. Nothing leaves your Mac.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider().overlay(DesignSystem.hairline)

            // DESIGN.md §4 footer
            HStack(spacing: 10) {
                Text(toast ?? "No source, no answer")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if case .answered(let answer) = response?.outcome,
                   answer.sources.indices.contains(selectedSourceIndex) {
                    Button {
                        onOpenSource(answer.sources[selectedSourceIndex])
                    } label: {
                        HStack(spacing: 4) {
                            Text("Show source")
                            DesignSystem.Keycap("↵")
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                if let onBackToSearch {
                    Button(action: onBackToSearch) {
                        HStack(spacing: 4) {
                            Text("Back to search")
                            DesignSystem.Keycap("Esc")
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
        }
    }

    private func citedSentenceRow(_ sentence: AskResponse.Sentence, sources: [AskResponse.Source]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(sentence.text)
                .font(.system(size: 14.5))
                .foregroundStyle(.primary.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            ForEach(sentence.citations, id: \.self) { index in
                citationKeycap(index: index, sources: sources)
            }
        }
    }

    private func citationKeycap(index: Int, sources: [AskResponse.Source]) -> some View {
        let matchedSource = sources.first(where: { $0.index == index })
        return Button {
            if let source = matchedSource {
                if let position = sources.firstIndex(of: source) { selectedSourceIndex = position }
                onOpenSource(source)
            }
        } label: {
            Text("\(index)")
                .font(DesignSystem.keycapFont)
                .foregroundStyle(DesignSystem.accentText)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(DesignSystem.hairline, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Source \(index)\(matchedSource.map { ", \($0.fileName)" } ?? "")")
        .onHover { hovering in
            hoveredCitationIndex = hovering ? index : (hoveredCitationIndex == index ? nil : hoveredCitationIndex)
        }
        .popover(isPresented: Binding(
            get: { hoveredCitationIndex == index && (matchedSource?.passage.isEmpty == false) },
            set: { if !$0 && hoveredCitationIndex == index { hoveredCitationIndex = nil } }
        ), arrowEdge: .bottom) {
            if let source = matchedSource {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.fileName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DesignSystem.accentText)
                    Text(source.passage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.primary)
                        .lineLimit(6)
                }
                .padding(10)
                .frame(width: 280, alignment: .leading)
            }
        }
    }
}
