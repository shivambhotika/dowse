import Foundation
import Engine

/// Safely installs Dowse's read-only `dowse-mcp` stdio server entry into
/// Claude Code (`~/.claude.json`) or Cursor (`~/.cursor/mcp.json`) without
/// overwriting any existing MCP servers configured by the user.
public enum MCPInstaller {
    public enum Client: String, CaseIterable, Identifiable {
        case claudeCode = "Claude Code"
        case cursor = "Cursor"

        public var id: String { rawValue }

        public var configURL: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .claudeCode:
                return home.appendingPathComponent(".claude.json")
            case .cursor:
                return home.appendingPathComponent(".cursor/mcp.json")
            }
        }
    }

    /// Resolves the shipped `dowse-mcp` binary sibling inside `Dowse.app/Contents/MacOS/`.
    public static func serverBinaryPath() -> String {
        if let execURL = Bundle.main.executableURL {
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("dowse-mcp")
            if FileManager.default.fileExists(atPath: sibling.path) {
                return sibling.path
            }
        }
        return "/Applications/Dowse.app/Contents/MacOS/dowse-mcp"
    }

    public static func configSnippetJSON() -> String {
        let path = serverBinaryPath()
        return """
        {
          "mcpServers": {
            "dowse": {
              "command": "\(path)"
            }
          }
        }
        """
    }

    public enum InstallError: LocalizedError, Equatable {
        case unreadableConfig(String)
        case invalidJSON(String)
        case unexpectedRootType(String)
        case unexpectedMCPServersType(String)

        public var errorDescription: String? {
            switch self {
            case .unreadableConfig(let path):
                return "Could not read existing config at \(path). Nothing was changed."
            case .invalidJSON(let path):
                return "Existing config at \(path) is not valid JSON. Nothing was changed."
            case .unexpectedRootType(let path):
                return "Existing config at \(path) must be a JSON object. Nothing was changed."
            case .unexpectedMCPServersType(let path):
                return "The 'mcpServers' entry in \(path) has an unexpected type. Nothing was changed."
            }
        }
    }

    public static func install(for client: Client) throws -> URL {
        try install(to: client.configURL, binaryPath: serverBinaryPath())
    }

    /// Safely merges the `dowse` server entry into `url`, preserving every unrelated setting.
    /// - If `url` exists and cannot be read/parsed or `mcpServers` is not an object, throws without modifying `url`.
    /// - For valid existing files, writes a `.bak` backup beside `url` before the atomic write.
    @discardableResult
    public static func install(to url: URL, binaryPath: String = serverBinaryPath()) throws -> URL {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        var root: [String: Any] = [:]
        var existingData: Data?
        if fm.fileExists(atPath: url.path) {
            guard let data = fm.contents(atPath: url.path) else {
                throw InstallError.unreadableConfig(url.path)
            }
            let parsedAny: Any
            do {
                parsedAny = try JSONSerialization.jsonObject(with: data)
            } catch {
                throw InstallError.invalidJSON(url.path)
            }
            guard let parsedObject = parsedAny as? [String: Any] else {
                throw InstallError.unexpectedRootType(url.path)
            }
            if let existingServers = parsedObject["mcpServers"], !(existingServers is [String: Any]) {
                throw InstallError.unexpectedMCPServersType(url.path)
            }
            root = parsedObject
            existingData = data
        }

        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        servers["dowse"] = ["command": binaryPath]
        root["mcpServers"] = servers

        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])

        // Save backup beside original before atomic overwrite.
        if let existingData {
            let backupURL = url.appendingPathExtension("bak")
            try existingData.write(to: backupURL, options: .atomic)
        }
        try encoded.write(to: url, options: .atomic)
        return url
    }
}
