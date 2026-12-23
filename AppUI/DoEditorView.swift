import SwiftUI
import Engine
import DesignSystem

/// Dry run for a file chore: pick files, change names or the destination, see conflicts as
/// you type. Nothing touches the disk until the primary button is pressed, and that button
/// runs exactly what is shown here.
public struct DoEditorView: View {
    @Binding var editor: DoChoreEditor?
    let candidates: [URL]
    let candidateLimit: Int
    let sizeChangeBytes: Int64?
    let errorMessage: String?
    let isRunning: Bool
    let onChooseDestination: () -> Void
    let onRun: () -> Void
    let onCancel: () -> Void

    public init(
        editor: Binding<DoChoreEditor?>,
        candidates: [URL] = [],
        candidateLimit: Int = .max,
        sizeChangeBytes: Int64? = nil,
        errorMessage: String? = nil,
        isRunning: Bool = false,
        onChooseDestination: @escaping () -> Void,
        onRun: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        _editor = editor
        self.candidates = candidates
        self.candidateLimit = candidateLimit
        self.sizeChangeBytes = sizeChangeBytes
        self.errorMessage = errorMessage
        self.isRunning = isRunning
        self.onChooseDestination = onChooseDestination
        self.onRun = onRun
        self.onCancel = onCancel
    }

    public var body: some View {
        if let current = editor {
            editing(current)
        } else {
            intro
        }
    }

    // MARK: - Before a preview

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let errorMessage {
                Label(errorMessage, systemImage: "info.circle")
                    .font(.system(size: 13))
            } else {
                Text("Say what to do, then press Return to preview it.")
                    .font(.system(size: 15, weight: .medium))
            }
            if candidates.isEmpty {
                Text("Chores work on your last search. Search for the files first.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Works on \(DesignSystem.countString(min(candidates.count, candidateLimit), singular: "file")) from your last search")
                        .font(DesignSystem.sectionLabelFont)
                        .foregroundStyle(.secondary)
                    ForEach(candidates.prefix(5), id: \.path) { url in
                        let visual = FileKindVisuals.iconAndTint(for: url.lastPathComponent)
                        HStack(spacing: 8) {
                            Image(systemName: visual.icon).foregroundStyle(visual.tint).frame(width: 18)
                            Text(url.lastPathComponent).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    if candidates.count > 5 {
                        let more = min(candidates.count, candidateLimit) - 5
                        Text("and \(more) more. You can leave files out in the preview.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    if candidates.count > candidateLimit { limitNote }
                }
            }
            Text("Try “zip as Report”, “merge pdfs as Combined”, “convert to heic”, “compress to 60%”, “prefix with 2026-” or “move to Documents”.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var limitNote: some View {
        Label("Only the first \(candidateLimit) of \(candidates.count) results are used.", systemImage: "info.circle")
            .font(.system(size: 12))
            .foregroundStyle(.orange)
    }

    // MARK: - Preview

    private func editing(_ current: DoChoreEditor) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Preview").font(.system(size: 13, weight: .semibold))
                    Text("Nothing has changed yet").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    if let sizeChangeBytes, sizeChangeBytes != 0 {
                        let size = ByteCountFormatter.string(fromByteCount: abs(sizeChangeBytes), countStyle: .file)
                        Text(sizeChangeBytes < 0 ? "about \(size) smaller" : "about \(size) larger")
                            .font(.system(size: 12))
                            .foregroundStyle(sizeChangeBytes < 0 ? .green : .secondary)
                    }
                }
                if case .single(let name) = current.output {
                    HStack(spacing: 8) {
                        Text("Name").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                        TextField("Name", text: Binding(
                            get: { name },
                            set: { editor?.updateOutputName($0) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320)
                    }
                }
                if current.canEditDestination {
                    HStack(spacing: 8) {
                        Text("To").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                        Text((current.destination.path as NSString).abbreviatingWithTildeInPath)
                            .font(DesignSystem.monoFont)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if current.willCreateDestination {
                            Text("New folder").font(.system(size: 11)).foregroundStyle(.orange)
                        }
                        Button("Change…", action: onChooseDestination).controlSize(.small)
                    }
                }
                if candidates.count > candidateLimit { limitNote }
                ForEach(current.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if case .single = current.output, let problem = current.warnings.first { warningLabel(problem) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().overlay(DesignSystem.hairline)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(current.rows) { row in rowView(row, in: current) }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: .infinity)

            Divider().overlay(DesignSystem.hairline)

            HStack(spacing: 10) {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else if current.includedCount == 0 {
                    Text("Select at least one file").foregroundStyle(.secondary)
                } else if !current.warnings.isEmpty {
                    Text("Fix or leave out \(DesignSystem.countString(current.warnings.count, singular: "conflict")) to continue")
                        .foregroundStyle(.orange)
                } else {
                    Text("You can undo this").foregroundStyle(.secondary)
                }
                Spacer()
                if isRunning { ProgressView().controlSize(.small) }
                Button("Cancel", action: onCancel).disabled(isRunning)
                Button(isRunning ? "Working…" : current.actionLabel, action: onRun)
                    .buttonStyle(DesignSystem.OreButtonStyle())
                    .opacity(current.canRun && !isRunning ? 1 : 0.45)
                    .disabled(!current.canRun || isRunning)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 16)
            .frame(height: 48)
        }
        .disabled(isRunning)
    }

    private func rowView(_ row: DoChoreEditor.Row, in current: DoChoreEditor) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(get: { row.included }, set: { _ in editor?.toggleInclude(id: row.id) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .accessibilityLabel("Include \(row.originalName)")
                Text(row.originalName)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.sourceURL.path)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if case .perFile = current.output {
                    Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Group {
                        if current.canEditNames {
                            TextField("New name", text: Binding(
                                get: { row.proposedName },
                                set: { editor?.updateProposedName(id: row.id, newName: $0) }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("New name for \(row.originalName)")
                        } else {
                            Text(row.proposedName).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(!row.included)
                }
            }
            .opacity(row.included ? 1 : 0.45)
            if let warning = row.warning {
                warningLabel(warning).padding(.leading, 26)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
    }

    private func warningLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11.5))
            .foregroundStyle(.orange)
    }
}
