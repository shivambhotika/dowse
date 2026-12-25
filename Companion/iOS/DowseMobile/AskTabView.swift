import SwiftUI

struct AskTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @ObservedObject var vault: EssentialsVault
    @State private var question = ""
    @State private var isAsking = false
    @State private var errorText: String?
    @State private var history: [SessionTurn] = []
    @StateObject private var opener = FileOpener()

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
                            Text("Ask about anything in your files. Every answer shows where it came from.")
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
            .fileOpener(opener, client: client, vault: vault)
        }
        .tint(MobileTheme.oreText)
    }

    private func turnView(_ turn: SessionTurn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(turn.question)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let sentences = turn.response.sentences, !sentences.isEmpty {
                let isRedacted = sentences.contains { $0.text.contains("••••") }
                if isRedacted {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Dowse doesn't keep passwords. Open the file to see it.")
                            .font(.body)
                            .foregroundStyle(.primary)
                        if let first = turn.response.sources?.first, let fid = first.fileID, !fid.isEmpty {
                            Button("Open File") {
                                openItem(fileID: fid, fileName: first.fileName, pageNumber: first.pageNumber)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(MobileTheme.oreFill)
                            .foregroundStyle(Color(red: 0.1, green: 0.08, blue: 0.03))
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(sentences.enumerated()), id: \.offset) { _, s in
                            Text(citedText(sentence: s, numbered: (turn.response.sources?.count ?? 0) > 1))
                                .font(sentences.count == 1 ? .title2.bold() : .body)
                                .foregroundStyle(.primary)
                        }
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
                    Text("Where this came from")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(sources) { src in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if sources.count > 1 {
                                    Text("[\(src.index)]")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(MobileTheme.oreText)
                                }
                                Text(src.fileName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let page = src.pageNumber {
                                    Text("Page \(page)")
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
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .onTapGesture {
                            let targetID = (src.fileID?.isEmpty == false) ? src.fileID! : ""
                            guard !targetID.isEmpty else {
                                opener.show(error: "This source is missing a file ID. Please update Dowse on your Mac.", fileName: src.fileName)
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

    private func citedText(sentence: AskSentence, numbered: Bool) -> AttributedString {
        var attr = AttributedString(sentence.text)
        // One source needs no number.
        for num in sentence.citations where numbered {
            var badge = AttributedString(" [\(num)]")
            badge.foregroundColor = MobileTheme.oreText
            badge.font = .caption.weight(.bold)
            attr.append(badge)
        }
        return attr
    }

    private func openItem(fileID: String, fileName: String, pageNumber: Int?) {
        opener.open(fileID: fileID, fileName: fileName, pageNumber: pageNumber, client: client)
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
