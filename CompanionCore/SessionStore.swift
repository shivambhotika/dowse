import Foundation
import CryptoKit

/// Persists paired devices storing only the SHA-256 hash of each bearer token.
/// Written atomically with `0600` POSIX permissions.
public final class SessionStore: @unchecked Sendable {
    public struct Device: Codable, Equatable, Identifiable, Sendable {
        public var id: String { deviceID }
        public let deviceID: String
        public var deviceName: String
        public let deviceType: String
        public let tokenHash: String
        public let createdAt: TimeInterval
        public var lastSeenAt: TimeInterval
        public var expiresAt: TimeInterval

        public init(
            deviceID: String,
            deviceName: String,
            deviceType: String,
            tokenHash: String,
            createdAt: TimeInterval,
            lastSeenAt: TimeInterval,
            expiresAt: TimeInterval
        ) {
            self.deviceID = deviceID
            self.deviceName = deviceName
            self.deviceType = deviceType
            self.tokenHash = tokenHash
            self.createdAt = createdAt
            self.lastSeenAt = lastSeenAt
            self.expiresAt = expiresAt
        }
    }

    public struct IssuedSession: Equatable, Sendable {
        public let token: String
        public let device: Device
    }

    public struct FileTicket: Equatable, Sendable {
        public let ticket: String
        public let fileID: String
        public let expiresAt: TimeInterval
    }

    public static let tokenTTL: TimeInterval = 30 * 86_400
    public static let ticketTTL: TimeInterval = 60

    private let fileURL: URL
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var devices: [Device] = []
    private var tickets: [String: FileTicket] = [:]

    public init(fileURL: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.clock = clock
        self.devices = Self.loadFromDisk(url: fileURL)
    }

    public func issueToken(deviceName: String, deviceType: String = "phone") -> IssuedSession {
        lock.lock()
        defer { lock.unlock() }
        let now = clock().timeIntervalSince1970
        let token = Self.randomHex(byteCount: 32)
        let device = Device(
            deviceID: UUID().uuidString,
            deviceName: deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Phone" : deviceName,
            deviceType: deviceType,
            tokenHash: Self.sha256(token),
            createdAt: now,
            lastSeenAt: now,
            expiresAt: now + Self.tokenTTL
        )
        devices.removeAll { $0.expiresAt <= now }
        devices.append(device)
        persistLocked()
        return IssuedSession(token: token, device: device)
    }

    /// Validates a bearer token in constant time, renewing `lastSeenAt` and `expiresAt` when valid.
    @discardableResult
    public func validateAndRenew(token: String) -> Device? {
        lock.lock()
        defer { lock.unlock() }
        let now = clock().timeIntervalSince1970
        let hash = Self.sha256(token)
        guard let idx = devices.firstIndex(where: { PairingManager.constantTimeEqual($0.tokenHash, hash) }) else {
            return nil
        }
        guard devices[idx].expiresAt > now else {
            devices.remove(at: idx)
            persistLocked()
            return nil
        }
        let shouldPersist = (now - devices[idx].lastSeenAt) > 60
        devices[idx].lastSeenAt = now
        devices[idx].expiresAt = now + Self.tokenTTL
        let device = devices[idx]
        if shouldPersist {
            persistLocked()
        }
        return device
    }

    public func listDevices() -> [Device] {
        lock.lock()
        defer { lock.unlock() }
        let now = clock().timeIntervalSince1970
        return devices.filter { $0.expiresAt > now }.sorted { $0.lastSeenAt > $1.lastSeenAt }
    }

    @discardableResult
    public func removeDevice(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let before = devices.count
        devices.removeAll { $0.deviceID == id }
        let removed = devices.count != before
        if removed {
            persistLocked()
        }
        return removed
    }

    @discardableResult
    public func renameDevice(id: String, newName: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = devices.firstIndex(where: { $0.deviceID == id }) else {
            return false
        }
        devices[idx].deviceName = trimmed
        persistLocked()
        return true
    }

    /// Creates a short-lived (60s) one-file ticket for direct browser preview/download links
    /// so bearer tokens never appear in URLs.
    public func issueFileTicket(fileID: String) -> FileTicket {
        lock.lock()
        defer { lock.unlock() }
        let now = clock().timeIntervalSince1970
        tickets = tickets.filter { $0.value.expiresAt > now }
        let t = Self.randomHex(byteCount: 16)
        let ticket = FileTicket(ticket: t, fileID: fileID, expiresAt: now + Self.ticketTTL)
        tickets[t] = ticket
        return ticket
    }

    public func consumeFileTicket(_ ticket: String, fileID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = clock().timeIntervalSince1970
        guard let found = tickets[ticket] else { return false }
        guard found.expiresAt > now, found.fileID == fileID else {
            if found.expiresAt <= now { tickets.removeValue(forKey: ticket) }
            return false
        }
        return true
    }

    public static func sha256(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func persistLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(devices) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private static func loadFromDisk(url: URL) -> [Device] {
        guard let data = FileManager.default.contents(atPath: url.path),
              let decoded = try? JSONDecoder().decode([Device].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func randomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
