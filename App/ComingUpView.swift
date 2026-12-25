import SwiftUI
import AppKit
import Engine
import AppUI
import DesignSystem

/// Coming Up: every date found in your files, beside the sentence it came from.
struct ComingUpView: View {
    @ObservedObject var state: DowseAppState
    @State private var selectedID: String?

    private struct Month: Identifiable {
        let id: String
        let name: String
        let year: String
        var facts: [DatedFact]
    }

    private var facts: [DatedFact] { state.upcomingFacts }
    private var selected: DatedFact? { facts.first { $0.id == selectedID } ?? facts.first }

    private var months: [Month] {
        var result: [Month] = []
        for fact in state.comingUp.next30Days + state.comingUp.later {
            guard let date = fact.parsedDate else { continue }
            let id = String(fact.isoDate.prefix(7))
            if result.last?.id == id { result[result.count - 1].facts.append(fact) } else {
                result.append(Month(id: id, name: date.formatted(.dateTime.month(.wide)), year: date.formatted(.dateTime.year()), facts: [fact]))
            }
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            DesignSystem.PageHeader("Coming Up")
            if facts.isEmpty {
                if state.comingUpLoaded { emptyState } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else {
                ListAndDetail(share: 0.48, limits: 300...560, list: { list }, detail: selected.map { detail($0) })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignSystem.canvas)
        .onAppear {
            state.refreshComingUp()
            if let focused = state.focusedFactID { selectedID = focused; state.focusedFactID = nil }
        }
    }

    private var list: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !state.comingUp.overdue.isEmpty {
                        monthTitle("Passed", year: "")
                        ForEach(state.comingUp.overdue) { row($0) }
                    }
                    todayLine
                    ForEach(months) { month in
                        monthTitle(month.name, year: month.year)
                        ForEach(month.facts) { row($0) }
                    }
                    Text("Dates come from your own files. Choose one to see the sentence.")
                        .font(DesignSystem.detailFont).foregroundStyle(.secondary).padding(.top, 24)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(1, scroller) }
            .onKeyPress(.upArrow) { move(-1, scroller) }
            .onKeyPress(.return) { if let selected { open(selected) }; return .handled }
        }
    }

    private func move(_ step: Int, _ scroller: ScrollViewProxy) -> KeyPress.Result {
        guard let current = selected, let index = facts.firstIndex(of: current) else { return .ignored }
        let next = facts[min(max(index + step, 0), facts.count - 1)]
        selectedID = next.id
        scroller.scrollTo(next.id)
        return .handled
    }

    private func monthTitle(_ name: String, year: String) -> some View {
        (Text(name).fontWeight(.bold) + Text(year.isEmpty ? "" : " \(year)").fontWeight(.light).foregroundStyle(.secondary))
            .font(.system(size: 22)).padding(.top, 18).padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private var todayLine: some View {
        HStack(spacing: 10) {
            Text("Today, \(Date().formatted(.dateTime.day().month(.wide)))").font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(DesignSystem.accentText).fixedSize()
            Rectangle().fill(DesignSystem.ore).frame(height: 2).accessibilityHidden(true)
        }
        .padding(.top, 10)
    }

    private func row(_ fact: DatedFact) -> some View {
        let isSelected = fact.id == selected?.id
        return Button { selectedID = fact.id } label: {
            HStack(spacing: 14) {
                VStack(spacing: 0) {
                    Text(fact.parsedDate?.formatted(.dateTime.day()) ?? "").font(.system(size: 22, weight: .semibold)).monospacedDigit()
                    Text(fact.parsedDate?.formatted(.dateTime.weekday(.abbreviated)) ?? "").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                .frame(width: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(DueWords.title(fact)).font(.system(size: 13.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text(fact.kind.label).font(DesignSystem.detailFont).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(DueWords.countdown(fact)).font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(isSelected ? DesignSystem.rowSelected : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -12)
        .id(fact.id)
        .contextMenu { reminderActions(fact) }
        .accessibilityLabel("\(DueWords.title(fact)). \(DueWords.sentence(fact)). \(DueWords.countdown(fact)).")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func detail(_ fact: DatedFact) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(DueWords.sentence(fact)).font(DesignSystem.answerFont).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)

            SplitPreviewView(
                path: fact.path, fileName: fact.fileName, snippet: fact.sentence, pageNumber: fact.pageNumber,
                onOpen: { open(fact) },
                onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: fact.path)]) }
            )
            .id(fact.id)

            // In a narrow window the two menus become one, so no button is squeezed.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Button("Open File") { open(fact) }.buttonStyle(DesignSystem.OreButtonStyle())
                    Menu("Remind Me") { reminders(fact) }
                    Menu("Wrong?") { corrections(fact) }
                }
                .fixedSize()
                HStack(spacing: 8) {
                    Button("Open File") { open(fact) }.buttonStyle(DesignSystem.OreButtonStyle())
                    Menu("More") { reminders(fact); Divider(); corrections(fact) }
                }
                .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .background(DesignSystem.raised)
    }

    private func open(_ fact: DatedFact) { NSWorkspace.shared.open(URL(fileURLWithPath: fact.path)) }

    @ViewBuilder private func reminderActions(_ fact: DatedFact) -> some View {
        Button("Open File") { open(fact) }
        Divider()
        reminders(fact)
        Divider()
        corrections(fact)
    }

    @ViewBuilder private func reminders(_ fact: DatedFact) -> some View {
        Button("Tomorrow") { snooze(fact, until: Calendar.current.date(byAdding: .day, value: 1, to: Date())) }
        Button("Next Week") { snooze(fact, until: Calendar.current.date(byAdding: .day, value: 7, to: Date())) }
        if let date = fact.parsedDate, let before = Calendar.current.date(byAdding: .day, value: -7, to: date), before > Date() {
            Button("1 Week Before") { snooze(fact, until: before) }
        }
    }

    @ViewBuilder private func corrections(_ fact: DatedFact) -> some View {
        Button("Not a Real Date") { dismiss(fact, reason: "not_real_date") }
        Button("Hide This Document") { dismiss(fact, reason: "hide_document") }
    }

    private func snooze(_ fact: DatedFact, until: Date?) {
        guard let until else { return }
        DatedFactStore(database: state.database).snooze(fileID: fact.fileID, kind: fact.kind, isoDate: fact.isoDate, until: until)
        changed("Dowse will remind you \(until.formatted(.dateTime.weekday(.wide).day().month(.wide))).")
    }

    private func dismiss(_ fact: DatedFact, reason: String) {
        DatedFactStore(database: state.database).dismiss(fileID: fact.fileID, kind: fact.kind, isoDate: fact.isoDate, reason: reason)
        changed("Removed from Coming Up.")
    }

    private func changed(_ message: String) {
        selectedID = nil
        state.refreshComingUp()
        state.showToast(message)
        NotificationCenter.default.post(name: Notification.Name("dowse.syncNotifications"), object: nil)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if let art = NSImage(named: "ArtNothingDue") {
                Image(nsImage: art).resizable().scaledToFit().frame(width: 200).accessibilityHidden(true)
            } else {
                Image(systemName: "calendar").font(.system(size: 26)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            Text("No dates yet").font(.system(size: 15, weight: .semibold))
            Text("When a file says something expires, ends or must be paid, Dowse shows the date here with the sentence it found.")
                .font(DesignSystem.bodyFont).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }
}
