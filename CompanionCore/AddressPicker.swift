import Foundation

/// Selects usable LAN and Tailscale addresses from a list of network interfaces,
/// and provides pure helpers for Host validation, Content-Disposition encoding, and Range parsing.
public enum AddressPicker {
    public struct InterfaceInfo: Equatable, Sendable {
        public let name: String
        public let ip: String
        public let isUp: Bool
        public let isLoopback: Bool

        public init(name: String, ip: String, isUp: Bool = true, isLoopback: Bool = false) {
            self.name = name
            self.ip = ip
            self.isUp = isUp
            self.isLoopback = isLoopback
        }
    }

    public struct SelectedAddresses: Equatable, Sendable {
        public let lan: String?
        public let tailscale: String?

        public var ordered: [String] {
            [lan, tailscale].compactMap { $0 }
        }

        public init(lan: String?, tailscale: String?) {
            self.lan = lan
            self.tailscale = tailscale
        }
    }

    private static let ignoredPrefixes = [
        "lo", "bridge", "vmenet", "vbox", "docker", "awdl", "llw", "anpi", "gif", "stf", "ipsec"
    ]

    public static func isTailscaleIP(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".").compactMap { Int($0) }
        return octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1])
    }

    public static func isPrivateLANIP(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        if octets[0] == 10 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        return false
    }

    public static func isLinkLocal(_ ip: String) -> Bool {
        ip.hasPrefix("169.254.") || ip.lowercased().hasPrefix("fe80:")
    }

    /// Offers Wi-Fi/Ethernet (`en*`) private IPv4 first and Tailscale (`100.64.0.0/10`) second.
    /// Ignores loopback, link-local, VM bridges, and non-Tailscale VPN interfaces.
    public static func pick(from interfaces: [InterfaceInfo]) -> SelectedAddresses {
        var lan: String?
        var tailscale: String?

        for iface in interfaces {
            guard iface.isUp, !iface.isLoopback else { continue }
            let lowerName = iface.name.lowercased()
            if ignoredPrefixes.contains(where: { lowerName.hasPrefix($0) }) { continue }
            if isLinkLocal(iface.ip) || iface.ip == "127.0.0.1" || iface.ip == "::1" { continue }

            if isTailscaleIP(iface.ip) {
                if tailscale == nil { tailscale = iface.ip }
                continue
            }
            if lowerName.hasPrefix("en"), isPrivateLANIP(iface.ip) {
                if lan == nil { lan = iface.ip }
            }
        }
        return SelectedAddresses(lan: lan, tailscale: tailscale)
    }

    /// Validates incoming HTTP `Host` header against allowed local/LAN/Tailscale hosts to prevent DNS rebinding.
    public static func isAllowedHost(_ hostHeader: String?, port: UInt16, allowedIPs: [String]) -> Bool {
        guard let raw = hostHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let hostOnly: String
        if raw.hasPrefix("["), let end = raw.firstIndex(of: "]") {
            hostOnly = String(raw[raw.index(after: raw.startIndex)..<end]).lowercased()
        } else if let colon = raw.lastIndex(of: ":") {
            hostOnly = String(raw[..<colon]).lowercased()
        } else {
            hostOnly = raw.lowercased()
        }
        if hostOnly == "localhost" || hostOnly == "127.0.0.1" || hostOnly == "::1" {
            return true
        }
        if allowedIPs.contains(where: { $0.lowercased() == hostOnly }) {
            return true
        }
        if isPrivateLANIP(hostOnly) || isTailscaleIP(hostOnly) {
            return true
        }
        return false
    }

    /// Encodes a `Content-Disposition` header safely, stripping CR/LF/quotes and adding RFC 5987 UTF-8 filename.
    public static func contentDisposition(inline: Bool, fileName: String) -> String {
        let mode = inline ? "inline" : "attachment"
        let cleaned = fileName
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\\", with: "_")
        let asciiFallback = String(cleaned.unicodeScalars.map { scalar -> Character in
            scalar.isASCII && scalar.value >= 0x20 && scalar.value < 0x7F ? Character(scalar) : "_"
        })
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = cleaned.addingPercentEncoding(withAllowedCharacters: allowed) ?? asciiFallback
        return "\(mode); filename=\"\(asciiFallback)\"; filename*=UTF-8''\(encoded)"
    }

    /// Parses a single HTTP `Range: bytes=start-end` header against `totalSize`.
    public static func parseRange(_ header: String?, totalSize: Int64) -> ClosedRange<Int64>? {
        guard totalSize > 0, let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.lowercased().hasPrefix("bytes=") else {
            return nil
        }
        let spec = String(raw.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        let startStr = parts[0].trimmingCharacters(in: .whitespaces)
        let endStr = parts[1].trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty, let suffix = Int64(endStr), suffix > 0 {
            let start = max(0, totalSize - suffix)
            return start...(totalSize - 1)
        }
        guard let start = Int64(startStr), start >= 0, start < totalSize else {
            return nil
        }
        if endStr.isEmpty {
            return start...(totalSize - 1)
        }
        guard let end = Int64(endStr), end >= start else {
            return nil
        }
        return start...min(end, totalSize - 1)
    }
}
