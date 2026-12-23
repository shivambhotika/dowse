import SwiftUI

struct AskTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @ObservedObject var vault: EssentialsVault
    @State private var question = ""
    @State private var isAsking = false
    @State private var errorText: String?
    @State private var history: [SessionTurn] = []
    @State private var previewState: SearchTabView.OpeningFileState?
    @State private var downloadTask: Task<Void, Never>?

    struct SessionTurn: Identifiable {
        let id = UUID()
        let question: String
        let response: AskAPIResponse
    }

    private let examples = [
        "When does my lease renew?",
        "What bills are due this month?",
        "Summarize my latest receipt"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if history.isEmpty && !isAsking && errorText == nil {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Ask your Mac anything. Answers come with cited sources.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            ForEach(examples, id: \.self) { ex in
                                Button {
                                    question = ex
                                    submit()
                                } label: {
                                    HStack {
                                        Text(ex)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: "arrow.up.right")
                                            .font(.caption)
                                            .foregroundStyle(MobileTheme.oreText)
                                    }
                                    .padding(14)
                                    .frame(minHeight: 44)
                                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(history) { turn in
                                turnView(turn)
                            }
                            if isAsking {
                                HStack(spacing: 10) {
                                    ProgressView()
                                    Text("Reading your files…")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 16)
                            }
                            if let errorText {
                                Text(errorText)
                                    .font(.subheadline)
                                    .foregroundStyle(.red)
                                    .padding(.horizontal, 16)
                            }
                        }
                        .padding(.vertical, 16)
                    }
                }

                Divider()
                HStack(spacing: 10) {
                    TextField("Ask a question…", text: $question)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit(submit)
                    Button {
                        submit()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAsking ? Color.secondary : MobileTheme.oreFill)
                    }
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAsking)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Send question")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.systemBackground))
            }
            .navigationTitle("Ask")
            .toolbar {
                if !history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear") {
                            history.removeAll()
                            errorText = nil
                        }
                    }
                }
            }
            .sheet(item: $previewState, onDismiss: { downloadTask?.cancel() }) { state in
                FilePreviewSheet(
                    state: state,
                    onCancel: {
                        downloadTask?.cancel()
                        previewState = nil
                    },
                    onRetry: {
                        openItem(fileID: state.fileID, fileName: state.fileName, pageNumber: state.pageNumber)
                    },
                    onSaveToVault: { url in
                        try? vault.saveLocalFile(url, fileID: state.fileID, fileName: state.fileName)
                    }
                )
            }
        }
        .tint(MobileTheme.oreText)
    }

    private func turnView(_ turn: SessionTurn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(turn.question)
                .font(.headline)
                .foregroundStyle(.secondary)
            if let sentences = turn.response.sentences, !sentences.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(sentences.enumerated()), id: \.offset) { _, s in
                        Text(citedText(sentence: s))
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                }
            } else {
                Text("I couldn't find an answer in your indexed files.")
                    .font(.body)
                    .foregroundStyle(.primary)
                if let closestItems = turn.response.closestFileItems, !closestItems.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Closest files")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(closestItems) { item in
                            Button {
                                guard !item.fileID.isEmpty else { return }
                                openItem(fileID: item.fileID, fileName: item.fileName, pageNumber: nil)
                            } label: {
                                Label(item.fileName, systemImage: "doc")
                                    .font(.footnote)
                                    .foregroundStyle(item.fileID.isEmpty ? Color.secondary : MobileTheme.oreText)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else if let closest = turn.response.closestFiles, !closest.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Closest files")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(closest, id: \.self) { name in
                            Label(name, systemImage: "doc")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let sources = turn.response.sources, !sources.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sources")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(sources) { src in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("[\(src.index)]")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(MobileTheme.oreText)
                                Text(src.fileName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let page = src.pageNumber {
                                    Text("p. \(page)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let passage = src.passage, !passage.isEmpty {
                                Text(passage)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            let targetID = (src.fileID?.isEmpty == false) ? src.fileID! : ""
                            guard !targetID.isEmpty else {
                                previewState = SearchTabView.OpeningFileState(
                                    fileID: src.path, fileName: src.fileName, pageNumber: src.pageNumber,
                                    localURL: nil, error: "This source is missing a file ID. Please update Dowse on your Mac.", isLoading: false
                                )
                                return
                            }
                            openItem(fileID: targetID, fileName: src.fileName, pageNumber: src.pageNumber)
                        }
                    }
                }
            }
            Divider()
        }
        .padding(.horizontal, 16)
    }

    private func citedText(sentence: AskSentence) -> AttributedString {
        var attr = AttributedString(sentence.text)
        for num in sentence.citations {
            var badge = AttributedString(" [\(num)]")
            badge.foregroundColor = MobileTheme.oreText
            badge.font = .caption.weight(.bold)
            attr.append(badge)
        }
        return attr
    }

    private func openItem(fileID: String, fileName: String, pageNumber: Int?) {
        downloadTask?.cancel()
        previewState = SearchTabView.OpeningFileState(
            fileID: fileID, fileName: fileName, pageNumber: pageNumber, localURL: nil, error: nil, isLoading: true
        )
        downloadTask = Task {
            do {
                let url = try await client.downloadFile(fileID: fileID, fileName: fileName)
                guard !Task.isCancelled else { return }
                previewState?.localURL = url
                previewState?.isLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                previewState?.error = error.localizedDescription
                previewState?.isLoading = false
            }
        }
    }

    private func submit() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAsking else { return }
        isAsking = true
        errorText = nil
        Task {
            do {
                let resp = try await client.ask(question: q)
                history.append(SessionTurn(question: q, response: resp))
                question = ""
            } catch {
                // Keep the user's question so they can retry.
                errorText = error.localizedDescription
            }
            isAsking = false
        }
    }
}
