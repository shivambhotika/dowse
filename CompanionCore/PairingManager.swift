import Foundation
import CryptoKit

/// Manages single-use, expiring pairing sessions with attempt lockout and constant-time secret checks.
public final class PairingManager: @unchecked Sendable {
    public struct ActiveSession: Equatable, Sendable {
        public let secret: String
        public let code: String
        public let createdAt: TimeInterval
        public let expiresAt: TimeInterval
        public var failedAttempts: Int

        public var formattedCode: String {
            guard code.count == 6 else { return code }
            let idx = code.index(code.startIndex, offsetBy: 3)
            return "\(code[..<idx]) \(code[idx...])"
        }
    }

    public enum PairingError: Error, Equatable, Sendable {
        case pairingClosed
        case expired
        case tooManyAttempts
        case wrongCode

        public var message: String {
            switch self {
            case .pairingClosed: return "Pairing is closed. Open Settings > Phone on your Mac to start."
            case .expired: return "This pairing code expired. Create a new code on your Mac."
            case .tooManyAttempts: return "Too many attempts. Create a new code."
            case .wrongCode: return "Wrong pairing code. Check the code on your Mac and try again."
            }
        }
    }

    public static let sessionTTL: TimeInterval = 5 * 60
    public static let maxFailedAttempts: Int = 5

    private let lock = NSLock()
    private let clock: @Sendable () -> Date
    private var active: ActiveSession?
    private var lockedOut = false

    public init(clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
    }

    @discardableResult
    public func startPairing() -> ActiveSession {
        lock.lock()
        defer { lock.unlock() }
        let now = clock().timeIntervalSince1970
        let secret = Self.randomHex(byteCount: 16) // 128-bit secret
        let code = Self.randomSixDigitCode()
        let session = ActiveSession(
            secret: secret,
            code: code,
            createdAt: now,
            expiresAt: now + Self.sessionTTL,
            failedAttempts: 0
        )
        active = session
        lockedOut = false
        return session
    }

    public func cancelPairing() {
        lock.lock()
        defer { lock.unlock() }
        active = nil
        lockedOut = false
    }

    public func currentSession() -> ActiveSession? {
        lock.lock()
        defer { lock.unlock() }
        guard let session = active else { return nil }
        if clock().timeIntervalSince1970 >= session.expiresAt {
            active = nil
            return nil
        }
        return session
    }

    public var isLockedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lockedOut
    }

    /// Validates either the 128-bit QR secret or the 6-digit manual code in constant time.
    /// Single-use: clears the session immediately on success.
    public func verify(code: String?, secret: String?) -> Result<Void, PairingError> {
        lock.lock()
        defer { lock.unlock() }
        if lockedOut {
            return .failure(.tooManyAttempts)
        }
        guard var session = active else {
            return .failure(.pairingClosed)
        }
        if clock().timeIntervalSince1970 >= session.expiresAt {
            active = nil
            return .failure(.expired)
        }

        let normalizedCode = code?.filter(\.isNumber)
        let normalizedSecret = secret?.trimmingCharacters(in: .whitespacesAndNewlines)

        let secretMatch = normalizedSecret.map { Self.constantTimeEqual($0, session.secret) } ?? false
        let codeMatch = normalizedCode.map { Self.constantTimeEqual($0, session.code) } ?? false

        if secretMatch || codeMatch {
            active = nil
            lockedOut = false
            return .success(())
        }

        session.failedAttempts += 1
        if session.failedAttempts >= Self.maxFailedAttempts {
            active = nil
            lockedOut = true
            return .failure(.tooManyAttempts)
        }
        active = session
        return .failure(.wrongCode)
    }

    public static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        var diff: UInt8 = ab.count == bb.count ? 0 : 1
        let maxLen = max(ab.count, bb.count)
        for i in 0..<maxLen {
            let av: UInt8 = i < ab.count ? ab[i] : 0
            let bv: UInt8 = i < bb.count ? bb[i] : 0
            diff |= (av ^ bv)
        }
        return diff == 0
    }

    private static func randomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func randomSixDigitCode() -> String {
        var value: UInt32 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
        let code = Int(value % 900_000) + 100_000
        return String(format: "%06d", code)
    }
}
