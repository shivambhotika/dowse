import SwiftUI
import AppKit
import PDFKit
import QuickLookUI
import AVKit
import DesignSystem

/// Maps file extensions to clean native SF Symbols and semantic icon tints.
public enum FileKindVisuals {
    public static func iconAndTint(for fileName: String) -> (icon: String, tint: Color) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let lower = fileName.lowercased()
        if lower.hasPrefix("screenshot ") || lower.hasPrefix("screen shot ") || lower.hasPrefix("cleanshot ") {
            return ("camera.viewfinder", .purple)
        }
        switch ext {
        case "pdf":
            return ("doc.richtext", .red)
        case "png", "jpg", "jpeg", "heic", "webp", "tiff", "gif", "bmp":
            return ("photo", .indigo)
        case "mp4", "mov", "mkv", "avi", "m4v":
            return ("film", .orange)
        case "mp3", "m4a", "wav", "flac", "aac":
            return ("waveform", .pink)
        case "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "c", "cpp", "h", "json", "yaml", "yml", "toml", "sql", "sh":
            return ("chevron.left.forwardslash.chevron.right", .teal)
        case "md", "txt", "rtf", "doc", "docx", "pages":
            return ("doc.text", .blue)
        case "csv", "xlsx", "xls", "numbers":
            return ("tablecells", .green)
        case "zip", "tar", "gz", "dmg", "pkg":
            return ("shippingbox", .gray)
        default:
            return ("doc", .secondary)
        }
    }

    public static func shortBadge(for fileName: String) -> String? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "PDF"
        case "png": return "PNG"
        case "jpg", "jpeg": return "JPG"
        case "heic": return "HEIC"
        case "xlsx", "xls", "csv": return "XLS"
        case "docx", "doc": return "DOC"
        case "key": return "KEY"
        case "mp4", "mov", "m4v": return ext.uppercased()
        case "mp3", "m4a", "wav": return "AUD"
        case "zip", "dmg", "pkg": return ext.uppercased()
        case "md", "txt": return "TXT"
        default: return nil
        }
    }

    public static func locationBadge(page: Int?, lineStart: Int?, mediaTimestampMs: Int?) -> String? {
        if let page {
            return "p. \(page)"
        }
        if let ms = mediaTimestampMs {
            let seconds = ms / 1000
            let mins = seconds / 60
            let secs = seconds % 60
            return String(format: "%d:%02d", mins, secs)
        }
        if let lineStart {
            return "L\(lineStart)"
        }
        return nil
    }
}

/// Native right-hand split preview pane for the Command Bar.
/// Uses PDFKit for page-accurate jumps on PDFs and QuickLookUI (`QLPreviewView`)
/// for everything else, keeping rendering 100% native and hardware-accelerated.
public struct SplitPreviewView: View {
    public let path: String
    public let fileName: String
    public let snippet: String?
    public let pageNumber: Int?
    public let lineStart: Int?
    public let mediaTimestampMs: Int?
    public let onOpen: () -> Void
    public let onReveal: () -> Void
    /// "2 of 5" plus stepping, shown when the file contains several matches.
    public let matchPosition: (index: Int, count: Int)?
    public let onStepMatch: (Int) -> Void

    public init(
        path: String,
        fileName: String,
        snippet: String?,
        pageNumber: Int? = nil,
        lineStart: Int? = nil,
        mediaTimestampMs: Int? = nil,
        onOpen: @escaping () -> Void,
        onReveal: @escaping () -> Void,
        matchPosition: (index: Int, count: Int)? = nil,
        onStepMatch: @escaping (Int) -> Void = { _ in }
    ) {
        self.path = path
        self.fileName = fileName
        self.snippet = snippet
        self.pageNumber = pageNumber
        self.lineStart = lineStart
        self.mediaTimestampMs = mediaTimestampMs
        self.onOpen = onOpen
        self.onReveal = onReveal
        self.matchPosition = matchPosition
        self.onStepMatch = onStepMatch
    }

    private var url: URL { URL(fileURLWithPath: path) }
    private var isPDF: Bool { url.pathExtension.lowercased() == "pdf" }
    private var isMedia: Bool {
        ["mp4", "mov", "m4v", "mp3", "m4a", "wav", "aac"].contains(url.pathExtension.lowercased())
    }
    private var locationBadge: String? {
        FileKindVisuals.locationBadge(page: pageNumber, lineStart: lineStart, mediaTimestampMs: mediaTimestampMs)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Text(fileName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
                if let locationBadge {
                    Text(locationBadge)
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(DesignSystem.accentText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(DesignSystem.ore.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                Spacer()
                Button(action: onReveal) {
                    Image(systemName: "folder")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Show in Finder (⌘↵)")
                .accessibilityLabel("Show in Finder")
                Button(action: onOpen) {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open (↵)")
                .accessibilityLabel("Open file")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().overlay(DesignSystem.hairline)

            // Native preview surface
            Group {
                if FileManager.default.fileExists(atPath: path) {
                    if isPDF {
                        PDFJumpPreview(url: url, pageNumber: pageNumber, highlightText: snippet)
                    } else if isMedia, mediaTimestampMs != nil {
                        MediaJumpPreview(url: url, timestampMs: mediaTimestampMs ?? 0)
                    } else {
                        QuickLookNativePreview(url: url)
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "externaldrive.badge.xmark")
                            .font(.system(size: 20))
                            .foregroundStyle(.tertiary)
                        Text("File unavailable or drive unplugged")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if let matchPosition, matchPosition.count > 1 {
                Divider().overlay(DesignSystem.hairline)
                HStack(spacing: 10) {
                    Text("Match \(matchPosition.index + 1) of \(matchPosition.count)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button { onStepMatch(-1) } label: { Image(systemName: "chevron.up").frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .disabled(matchPosition.index == 0)
                        .help("Previous match")
                        .accessibilityLabel("Previous match")
                    Button { onStepMatch(1) } label: { Image(systemName: "chevron.down").frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .disabled(matchPosition.index >= matchPosition.count - 1)
                        .help("Next match")
                        .accessibilityLabel("Next match")
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .frame(height: 30)
            }

            if let snippet, !snippet.isEmpty {
                Divider().overlay(DesignSystem.hairline)
                Text(snippet)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.black.opacity(0.03))
    }
}

/// PDFKit wrapper that jumps straight to the matched 1-based page number and highlights the passage.
struct PDFJumpPreview: NSViewRepresentable {
    let url: URL
    let pageNumber: Int?
    var highlightText: String? = nil

    /// Remembers the last jump, so a redraw doesn't pull the reader back to the match
    /// after they have scrolled away from it.
    final class Coordinator { var shown: (url: URL, page: Int?, highlight: String?)? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The page changes size while the window settles, which moves the match out of view.
    /// So the jump is repeated on each new size, until the reader scrolls.
    final class JumpingPDFView: PDFView {
        private var target: (point: NSPoint, page: PDFPage)?
        private var jumpedAt: NSSize = .zero

        func jump(to point: NSPoint, on page: PDFPage) {
            target = (point, page)
            jumpedAt = .zero
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let target, bounds.width > 0, bounds.height > 0, bounds.size != jumpedAt else { return }
            jumpedAt = bounds.size
            go(to: PDFDestination(page: target.page, at: target.point))
        }

        override func scrollWheel(with event: NSEvent) {
            target = nil
            super.scrollWheel(with: event)
        }
    }

    func makeNSView(context: Context) -> JumpingPDFView {
        let view = JumpingPDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .clear
        return view
    }

    func updateNSView(_ pdfView: JumpingPDFView, context: Context) {
        if let shown = context.coordinator.shown,
           shown.url == url,
           shown.page == pageNumber,
           shown.highlight == highlightText { return }
        context.coordinator.shown = (url, pageNumber, highlightText)
        if pdfView.document?.documentURL != url {
            pdfView.document = PDFDocument(url: url)
        }
        guard let doc = pdfView.document else { return }
        var targetPage: PDFPage?
        if let pageNumber, pageNumber >= 1, pageNumber <= doc.pageCount {
            targetPage = doc.page(at: pageNumber - 1)
        }
        pdfView.highlightedSelections = nil
        if let raw = highlightText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let candidates = [raw, String(raw.prefix(64)), String(raw.prefix(36))]
            for term in candidates where term.count >= 4 {
                let hits = doc.findString(term, withOptions: [.caseInsensitive, .diacriticInsensitive])
                let scoped = pageNumber.map { pn in
                    hits.filter { $0.pages.contains { p in doc.index(for: p) == pn - 1 } }
                } ?? hits
                let chosen = scoped.isEmpty ? hits : scoped
                if !chosen.isEmpty {
                    // Gold always means "this is the proof".
                    for hit in chosen { hit.color = NSColor(DesignSystem.ore).withAlphaComponent(0.55) }
                    pdfView.highlightedSelections = chosen
                    if let first = chosen.first, let page = first.pages.first {
                        // Leave some of the page above the sentence, so it can be read in place.
                        let top = page.bounds(for: .cropBox).maxY
                        pdfView.jump(to: NSPoint(x: 0, y: min(first.bounds(for: page).maxY + 120, top)), on: page)
                        return
                    }
                }
            }
        }
        if let targetPage {
            pdfView.jump(to: NSPoint(x: 0, y: targetPage.bounds(for: .cropBox).maxY), on: targetPage)
        }
    }
}

/// QuickLookUI wrapper for zero-overhead native previewing of images, docs, code, and media.
struct QuickLookNativePreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = url as QLPreviewItem
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url {
            view.previewItem = url as QLPreviewItem
        }
    }
}

/// AVKit wrapper that seeks directly to a matched audio/video transcript timestamp.
struct MediaJumpPreview: NSViewRepresentable {
    let url: URL
    let timestampMs: Int

    final class Coordinator { var shownMs: Int? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        let player = AVPlayer(url: url)
        view.player = player
        let target = CMTime(value: Int64(timestampMs), timescale: 1000)
        player.seek(to: target)
        context.coordinator.shownMs = timestampMs
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        let currentAssetURL = (view.player?.currentItem?.asset as? AVURLAsset)?.url
        if currentAssetURL != url {
            let player = AVPlayer(url: url)
            view.player = player
            context.coordinator.shownMs = nil
        }
        guard context.coordinator.shownMs != timestampMs else { return }
        context.coordinator.shownMs = timestampMs
        let target = CMTime(value: Int64(timestampMs), timescale: 1000)
        view.player?.seek(to: target)
    }
}
