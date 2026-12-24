import SwiftUI
import UIKit

/// Shared adaptive colors, spacing, and formatting helpers for Dowse iOS.
enum MobileTheme {
    /// Brand anchor fill (#C99A2E light, #E5B84B dark).
    static let oreFill = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xE5/255, green: 0xB8/255, blue: 0x4B/255, alpha: 1)
            : UIColor(red: 0xC9/255, green: 0x9A/255, blue: 0x2E/255, alpha: 1)
    })

    /// Accessible Ore ink (#9A5B0B light for strong contrast on white, #E5B84B dark).
    static let oreText = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xE5/255, green: 0xB8/255, blue: 0x4B/255, alpha: 1)
            : UIColor(red: 0x9A/255, green: 0x5B/255, blue: 0x0B/255, alpha: 1)
    })

    static let onGold = Color(red: 0x1A/255, green: 0x14/255, blue: 0x08/255)

    /// The one gold card on Home. The same in light and dark, so its dark text always reads well.
    static let cardGold = Color(red: 0xE5/255, green: 0xB8/255, blue: 0x4B/255)

    static func fileIcon(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "heic", "webp": return "photo"
        case "swift", "py", "js", "ts", "json": return "chevron.left.forwardslash.chevron.right"
        case "txt", "md", "rtf": return "doc.text"
        default: return "doc"
        }
    }

    /// Formats `/Users/name/Documents/Finance/invoice.pdf` as `Documents > Finance`.
    static func friendlyLocation(path: String) -> String {
        let components = (path as NSString).deletingLastPathComponent
            .split(separator: "/")
            .map(String.init)
        let anchors = ["Documents", "Downloads", "Desktop", "Pictures", "Movies", "Music"]
        if let idx = components.firstIndex(where: { anchors.contains($0) }) {
            let tail = components[idx...]
            return tail.prefix(3).joined(separator: " › ")
        }
        let tail = components.suffix(2)
        return tail.isEmpty ? "Mac" : tail.joined(separator: " › ")
    }

    static func friendlyDate(_ timestamp: Double?) -> String {
        guard let timestamp, timestamp > 0 else { return "" }
        let date = Date(timeIntervalSince1970: timestamp)
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f.string(from: date)
    }
}

struct PrimaryGoldButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(MobileTheme.cardGold, in: Capsule())
            .foregroundStyle(MobileTheme.onGold)
            .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1)
            .opacity(configuration.isPressed && reduced ? 0.75 : 1)
            .animation(DowseMotion.pick(DowseMotion.press, reduced: reduced), value: configuration.isPressed)
    }
}
