import SwiftUI
import AppKit
import PDFKit
import AVFoundation
import Engine
import AppUI
import DesignSystem

/// Loads small pictures of files and keeps recent ones, so rows and cards don't redraw them.
enum FileThumbnailLoader {
    // NSCache is safe to use from any thread; it just is not marked Sendable.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB cap
        return cache
    }()

    private static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"]
    private static let videoTypes: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv"]

    static func image(for path: String) async -> NSImage? {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ext == "pdf" || imageTypes.contains(ext) || videoTypes.contains(ext) else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image = await Task.detached(priority: .utility) { await draw(path: path, ext: ext) }.value
        if let image {
            let cost = max(1, Int(image.size.width * image.size.height * 4))
            cache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    private static func draw(path: String, ext: String) async -> NSImage? {
        let url = URL(fileURLWithPath: path)
        if ext == "pdf" {
            guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
            return page.thumbnail(of: NSSize(width: 480, height: 480), for: .cropBox)
        }
        if videoTypes.contains(ext) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            guard let frame = try? await generator.image(at: .zero).image else { return nil }
            return NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
    }
}

/// The small square at the start of a file row: the real page or picture, or the file type's icon.
struct FileThumbnail: View {
    let path: String
    let fileName: String
    var size: CGFloat = 36
    /// Offloaded iCloud files must not be read, because reading would download them.
    var isOffloaded = false
    @State private var image: NSImage?

    var body: some View {
        RoundedRectangle(cornerRadius: size / 6, style: .continuous)
            .fill(DesignSystem.raised)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: size, height: size, alignment: .top)
                } else {
                    Image(systemName: FileKindVisuals.iconAndTint(for: fileName).icon)
                        .font(.system(size: size * 0.42))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size / 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size / 6, style: .continuous).strokeBorder(DesignSystem.hairline))
            .accessibilityHidden(true)
            .task(id: path) {
                image = nil
                guard !isOffloaded else { return }
                image = await FileThumbnailLoader.image(for: path)
            }
    }
}

/// One file in a quiet list: picture, name, one line of detail, then whatever the page needs.
struct FileRow<Trailing: View>: View {
    let path: String
    let fileName: String
    let detail: String
    var isOffloaded = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            FileThumbnail(path: path, fileName: fileName, isOffloaded: isOffloaded)
            VStack(alignment: .leading, spacing: 2) {
                Text(fileName).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(DesignSystem.detailFont).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .help(path)
    }
}

/// A page with a list and, beside it, the chosen item. Always exactly as wide as its page.
/// `HSplitView` was used here before: inside the main window it pushed the sidebar off the
/// left edge when both sides needed room, and left an empty strip on the right.
struct ListAndDetail<List: View, Detail: View>: View {
    /// How much of the page the detail takes, and the limits it stays within.
    var share: CGFloat
    var limits: ClosedRange<CGFloat>
    @ViewBuilder var list: List
    /// Nothing is shown beside the list when this is nil.
    var detail: Detail?

    var body: some View {
        GeometryReader { page in
            HStack(spacing: 0) {
                list.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let detail {
                    Rectangle().fill(DesignSystem.hairline).frame(width: 1).accessibilityHidden(true)
                    detail
                        .frame(width: min(max(page.size.width * share, limits.lowerBound), limits.upperBound))
                        .frame(maxHeight: .infinity)
                        .clipped()
                }
            }
        }
    }
}

/// Turns stored dates into the words people use: "4 days", "Tomorrow", "Pay by 28 December".
enum DueWords {
    static func daysLeft(_ fact: DatedFact, now: Date = Date()) -> Int? {
        guard let date = fact.parsedDate else { return nil }
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day
    }

    static func countdown(_ fact: DatedFact, now: Date = Date()) -> String {
        guard let days = daysLeft(fact, now: now) else { return "" }
        switch days {
        // Only a payment can be late. A lease or a passport date has simply passed.
        case ..<(-1): return "\(-days) days \(fact.kind == .paymentDue ? "late" : "ago")"
        case -1: return fact.kind == .paymentDue ? "1 day late" : "Yesterday"
        case 0: return "Today"
        case 1: return "Tomorrow"
        case ..<90: return "\(days) days"
        case ..<730: return "\(days / 30) months"
        default: return "\(days / 365) years"
        }
    }

    static func date(_ fact: DatedFact, now: Date = Date()) -> String {
        guard let date = fact.parsedDate else { return fact.displayDate }
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    static func sentence(_ fact: DatedFact) -> String {
        switch fact.kind {
        case .paymentDue: "Pay by \(date(fact))"
        case .expires: "Expires \(date(fact))"
        case .renews: "Renews \(date(fact))"
        case .ends: "Ends \(date(fact))"
        }
    }

    static func title(_ fact: DatedFact) -> String {
        (fact.fileName as NSString).deletingPathExtension
    }
}
