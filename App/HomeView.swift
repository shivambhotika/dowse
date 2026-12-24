import SwiftUI
import AppKit
import Engine
import AppUI
import DesignSystem

/// Home: what needs you next, what just arrived, and what you had open.
struct HomeView: View {
    @ObservedObject var state: DowseAppState
    @StateObject private var triage: TriageModel
    @AppStorage("dowse.dismissedPhoneBanner") private var dismissedPhoneBanner = false
    @State private var showingPhonePairing = false

    init(state: DowseAppState) {
        self.state = state
        _triage = StateObject(wrappedValue: TriageModel(state: state))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DesignSystem.PageHeader(
                    Date().formatted(.dateTime.weekday(.wide).day().month(.wide)),
                    subtitle: summary
                ) { searchField }

                DowseTimeline(facts: Array(state.upcomingFacts.prefix(3)), isLoaded: state.comingUpLoaded) { fact in
                    state.focusedFactID = fact.id
                    state.requestedSection = .comingUp
                }
                .frame(height: 230)
                .padding(.horizontal, 28)
                .padding(.bottom, 28)

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 36) {
                        newDownloads.frame(minWidth: 300, maxWidth: .infinity)
                        recents.frame(minWidth: 280, maxWidth: .infinity)
                    }
                    VStack(alignment: .leading, spacing: 28) { newDownloads; recents }
                }
                .padding(.horizontal, 28)

                footer.padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 16)
            }
        }
        .background(DesignSystem.canvas)
        .onAppear {
            triage.load()
            state.refreshComingUp()
            state.loadOpeningRecents()
            state.checkReclaimableOnce()
        }
        .onChange(of: state.searchableCount) { _, _ in
            triage.load()
            state.loadOpeningRecents()
            state.checkReclaimableOnce()
        }
        .modifier(TriageMoveSheet(triage: triage))
        .sheet(isPresented: $showingPhonePairing, onDismiss: {
            if state.companionServer.isPairing { state.companionServer.cancelPairing() }
        }) {
            PhonePairingSheet(controller: state.companionServer) { showingPhonePairing = false }
        }
    }

    private var summary: String {
        guard state.comingUpLoaded else { return " " }
        let late = state.comingUp.overdue.count
        if late > 0 { return late == 1 ? "One date has passed." : "\(late) dates have passed." }
        let thisWeek = state.upcomingFacts.filter { (DueWords.daysLeft($0) ?? 99) <= 7 }.count
        switch thisWeek {
        case 0: return "Nothing is due this week."
        case 1: return "One thing is due this week."
        default: return "\(thisWeek) things are due this week."
        }
    }

    private var searchField: some View {
        Button { state.requestedSection = .search } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Search, or ask a question")
                Spacer(minLength: 0)
            }
            .font(DesignSystem.bodyFont)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(width: 236, height: 32)
            .background(DesignSystem.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DesignSystem.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Search")
    }

    private var newDownloads: some View {
        VStack(alignment: .leading, spacing: 6) {
            groupHeader("New in Downloads", action: triage.suggestions.count > 3 ? "See all \(triage.suggestions.count)" : nil) {
                state.requestedSection = .downloads
            }
            if let message = triage.message {
                Label(message, systemImage: "checkmark.circle").font(DesignSystem.detailFont).foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
            if triage.suggestions.isEmpty {
                quietLine(triage.isLoaded ? "Nothing to sort." : " ")
            } else {
                ForEach(triage.suggestions.prefix(3)) { item in
                    Divider().overlay(DesignSystem.hairline)
                    FileRow(path: item.currentPath, fileName: item.fileName, detail: "Goes in \(TriageModel.folderName(item))") {
                        Button("Move…") { triage.prepareMove(for: item) }
                            .buttonStyle(DesignSystem.QuietButtonStyle())
                            .accessibilityLabel("Move \(item.fileName)")
                    }
                }
            }
        }
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 6) {
            groupHeader("Recent files", action: state.openingRecents.isEmpty ? nil : "Library") {
                state.requestedSection = .library
            }
            if state.openingRecents.isEmpty {
                if state.watchedFolders.isEmpty {
                    quietLine("Add a folder and Dowse will find what is inside it.")
                    Button("Add Folder…") { state.promptAddWatchedFolder() }
                        .buttonStyle(DesignSystem.PrimaryButtonStyle())
                } else {
                    quietLine("Files will appear here as Dowse reads your folders.")
                }
            } else {
                ForEach(state.openingRecents.prefix(3)) { hit in
                    Divider().overlay(DesignSystem.hairline)
                    Button {
                        state.recordInteraction(fileID: hit.fileID, action: .open)
                        NSWorkspace.shared.open(URL(fileURLWithPath: hit.path))
                    } label: {
                        FileRow(path: hit.path, fileName: hit.fileName, detail: "\(Self.when(hit.modifiedAt)), in \(((hit.path as NSString).deletingLastPathComponent as NSString).lastPathComponent)", isOffloaded: hit.isICloudOffloaded) {
                            Text(hit.ext.uppercased()).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the file")
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().overlay(DesignSystem.hairline)
            footerRow(icon: "trash",
                      text: state.reclaimableText.isEmpty ? "See what you no longer need" : "\(state.reclaimableText) is safe to remove",
                      action: "Review") { state.requestedSection = .cleanup }
            if !dismissedPhoneBanner && state.companionServer.devices.isEmpty {
                Divider().overlay(DesignSystem.hairline)
                HStack(spacing: 14) {
                    footerRow(icon: "iphone",
                              text: state.companionServer.tailscaleIP.isEmpty ? "Search this Mac from your phone at home" : "Search this Mac from your phone, anywhere",
                              action: "Connect") {
                        showingPhonePairing = true
                        state.companionServer.startPairing()
                    }
                    Button { dismissedPhoneBanner = true } label: { Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Not now").accessibilityLabel("Hide phone suggestion")
                }
            }
        }
    }

    private func footerRow(icon: String, text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 18).accessibilityHidden(true)
            Text(text)
            Spacer()
            Button(action, action: perform).buttonStyle(.plain).foregroundStyle(DesignSystem.accentText).fontWeight(.medium)
        }
        .font(DesignSystem.bodyFont)
        .foregroundStyle(.secondary)
        .frame(height: 40)
    }

    private func groupHeader(_ title: String, action: String?, perform: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(DesignSystem.groupTitleFont).accessibilityAddTraits(.isHeader)
            Spacer()
            if let action {
                Button(action, action: perform).buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(DesignSystem.accentText)
            }
        }
        .frame(height: 22)
    }

    private func quietLine(_ text: String) -> some View {
        Text(text).font(DesignSystem.bodyFont).foregroundStyle(.secondary).padding(.vertical, 6)
    }

    static func when(_ timestamp: Double) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.wide).year())
    }
}

// MARK: - The line

/// The curve from the app icon, stretched across a page.
struct DowseCurve: Shape {
    private static let segments: [(CGPoint, CGPoint, CGPoint, CGPoint)] = [
        (.init(x: 0, y: 0.88), .init(x: 0.152, y: 0.864), .init(x: 0.175, y: 0.678), .init(x: 0.28, y: 0.636)),
        (.init(x: 0.28, y: 0.636), .init(x: 0.385, y: 0.594), .init(x: 0.460, y: 0.602), .init(x: 0.572, y: 0.483)),
        (.init(x: 0.572, y: 0.483), .init(x: 0.684, y: 0.364), .init(x: 0.806, y: 0.364), .init(x: 1, y: 0.076))
    ]

    func path(in rect: CGRect) -> Path {
        func place(_ p: CGPoint) -> CGPoint { CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height) }
        var path = Path()
        path.move(to: place(Self.segments[0].0))
        for s in Self.segments { path.addCurve(to: place(s.3), control1: place(s.1), control2: place(s.2)) }
        return path
    }

    /// Height of the curve (0…1) at a given horizontal position (0…1).
    static func height(at x: CGFloat) -> CGFloat {
        guard let s = segments.first(where: { x <= $0.3.x }) else { return segments[2].3.y }
        func bezier(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
            let u = 1 - t
            return u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d
        }
        // x only ever grows along each segment, so halving the range finds the matching point.
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if bezier(mid, s.0.x, s.1.x, s.2.x, s.3.x) < x { low = mid } else { high = mid }
        }
        return bezier((low + high) / 2, s.0.y, s.1.y, s.2.y, s.3.y)
    }
}

/// The next dates found in your files, placed in order along the line. Spacing shows order, not exact time.
struct DowseTimeline: View {
    let facts: [DatedFact]
    let isLoaded: Bool
    let onOpen: (DatedFact) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn: CGFloat = 0

    /// Where each date sits along the line. A narrow window moves the middle one left, clear of the last.
    private func slot(_ index: Int, in size: CGSize) -> CGFloat {
        [0.22, size.width < 720 ? 0.49 : 0.56, 0.92][index]
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                Rectangle().fill(DesignSystem.hairline).frame(height: 1).offset(y: size.height - 1)
                ForEach(Array(facts.enumerated()), id: \.element.id) { index, _ in
                    let point = position(index, in: size)
                    Rectangle().fill(DesignSystem.hairline)
                        .frame(width: 1, height: max(0, size.height - point.y)).offset(x: point.x, y: point.y)
                }
                DowseCurve().trim(from: 0, to: drawn)
                    .stroke(DesignSystem.lineGradient, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .accessibilityHidden(true)
                today(in: size)
                ForEach(Array(facts.enumerated()), id: \.element.id) { index, fact in
                    marker(fact, index: index, in: size)
                }
                if facts.isEmpty && isLoaded { empty(in: size) }
            }
        }
        .onAppear {
            if reduceMotion { drawn = 1 } else { withAnimation(.easeOut(duration: 0.6)) { drawn = 1 } }
        }
    }

    private func position(_ index: Int, in size: CGSize) -> CGPoint {
        let x = slot(index, in: size)
        return CGPoint(x: x * size.width, y: DowseCurve.height(at: x) * size.height)
    }

    private func today(in size: CGSize) -> some View {
        let x: CGFloat = 0.028
        let y = DowseCurve.height(at: x) * size.height
        return ZStack(alignment: .topLeading) {
            Text("Today").font(DesignSystem.bodyFont).foregroundStyle(.secondary).offset(x: 0, y: y - 36)
            Circle().fill(DesignSystem.canvas).overlay(Circle().strokeBorder(DesignSystem.ore, lineWidth: 3))
                .frame(width: 14, height: 14).offset(x: x * size.width - 7, y: y - 7)
                .accessibilityHidden(true)
        }
    }

    private func marker(_ fact: DatedFact, index: Int, in size: CGSize) -> some View {
        let point = position(index, in: size)
        let first = index == 0
        let last = index == 2
        let dot: CGFloat = first ? 18 : 12
        let width: CGFloat = min(210, size.width * 0.3)
        // The line climbs to the right, so a label has to clear it where the words end, not at the dot.
        let textEnd = last ? slot(index, in: size) + 10 / size.width : min(1, slot(index, in: size) + 160 / size.width)
        let labelBottom = DowseCurve.height(at: textEnd) * size.height - 12
        return ZStack(alignment: .topLeading) {
            Circle().fill(DesignSystem.ore)
                .overlay(Circle().strokeBorder(DesignSystem.canvas, lineWidth: 2.5).padding(-2.5))
                .frame(width: dot, height: dot).offset(x: point.x - dot / 2, y: point.y - dot / 2)
                .accessibilityHidden(true)
            Button { onOpen(fact) } label: {
                VStack(alignment: last ? .trailing : .leading, spacing: 2) {
                    if first { Text(DueWords.countdown(fact)).font(DesignSystem.heroFont).lineLimit(1).minimumScaleFactor(0.7) }
                    Text(DueWords.title(fact)).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(DueWords.sentence(fact)).font(DesignSystem.bodyFont).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(fact.fileName): “\(fact.sentence)”")
            .accessibilityLabel("\(DueWords.title(fact)). \(DueWords.sentence(fact)). \(DueWords.countdown(fact)).")
            .frame(width: width, height: 92, alignment: last ? .bottomTrailing : .bottomLeading)
            .offset(x: last ? min(point.x + 10, size.width) - width : point.x - 8, y: labelBottom - 92)
        }
    }

    private func empty(in size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Nothing coming up").font(.system(size: 18, weight: .semibold))
            Text("When a file says something expires, ends or must be paid, the date shows up here.")
                .font(DesignSystem.bodyFont).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: min(320, size.width * 0.5), alignment: .leading)
        .offset(x: size.width * 0.16, y: size.height * 0.16)
    }
}
