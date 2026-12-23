import Foundation

/// Builds and parses `dowse://pair` QR codes with percent-encoded query values.
/// Format:
/// `dowse://pair?v=1&id=<serverID>&name=<macName>&u=<url1>&u=<url2>&s=<secret>&fp=<sha256>`
public struct PairingLink: Equatable, Sendable {
    public let version: Int
    public let serverID: String
    public let macName: String
    public let addresses: [String]
    public let secret: String
    public let fingerprint: String

    public init(
        version: Int = 1,
        serverID: String,
        macName: String,
        addresses: [String],
        secret: String,
        fingerprint: String
    ) {
        self.version = version
        self.serverID = serverID
        self.macName = macName
        self.addresses = addresses
        self.secret = secret
        self.fingerprint = fingerprint.lowercased()
    }

    public func toURLString() -> String? {
        var comps = URLComponents()
        comps.scheme = "dowse"
        comps.host = "pair"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "v", value: String(version)),
            URLQueryItem(name: "id", value: serverID),
            URLQueryItem(name: "name", value: macName)
        ]
        for addr in addresses {
            items.append(URLQueryItem(name: "u", value: addr))
        }
        items.append(URLQueryItem(name: "s", value: secret))
        items.append(URLQueryItem(name: "fp", value: fingerprint))
        comps.queryItems = items
        return comps.url?.absoluteString
    }

    public static func parse(_ urlString: String) -> PairingLink? {
        guard let comps = URLComponents(string: urlString),
              comps.scheme?.lowercased() == "dowse",
              comps.host?.lowercased() == "pair",
              let items = comps.queryItems else {
            return nil
        }
        func first(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        let version = Int(first("v") ?? "") ?? 0
        guard version == 1,
              let serverID = first("id"), !serverID.isEmpty,
              let macName = first("name"), !macName.isEmpty,
              let secret = first("s"), !secret.isEmpty,
              let fp = first("fp"), !fp.isEmpty else {
            return nil
        }
        let addresses = items.filter { $0.name == "u" }.compactMap { $0.value }.filter { !$0.isEmpty }
        guard !addresses.isEmpty else { return nil }
        return PairingLink(
            version: version,
            serverID: serverID,
            macName: macName,
            addresses: addresses,
            secret: secret,
            fingerprint: fp
        )
    }

    /// Formats the first 16 hex characters of a certificate fingerprint into groups of 4.
    public static func shortFingerprint(_ fingerprint: String) -> String {
        let hex = fingerprint.lowercased().filter { $0.isHexDigit }.prefix(16)
        var groups: [String] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let end = hex.index(idx, offsetBy: 4, limitedBy: hex.endIndex) ?? hex.endIndex
            groups.append(String(hex[idx..<end]))
            idx = end
        }
        return groups.joined(separator: " ")
    }
}
