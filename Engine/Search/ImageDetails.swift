import Foundation

/// Pictures are indexed with details such as "color:pink beach orientation:landscape dimensions:960x600".
/// They help search, but nobody should have to read them.
public enum ImageDetails {
    /// Keeps the words found in the picture and leaves the details out.
    public static func readable(_ text: String) -> String {
        guard text.contains("orientation:") || text.contains("color:") else { return text }
        return text
            .replacing(/\bcolor:(dark|light|gray|red|orange|yellow|green|blue|purple|pink)\b ?/, with: "")
            .replacing(/\borientation:(landscape|portrait|square)\b( dimensions:\d+x\d+)?( camera:[^\n]*)?/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
