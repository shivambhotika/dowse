import Foundation

/// Single place for the Dowse download page address.
/// Leave empty until the public download page is published; while empty,
/// "Check for Updates…" stays hidden from the Dowse menu and Settings.
/// Dowse itself never connects to the internet — clicking it only opens this URL in your browser.
public enum DowseUpdateConfig {
    public static let downloadPageURLString: String = "https://dowse-mac.vercel.app/"

    public static func downloadURL(from raw: String = downloadPageURLString) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }
}
