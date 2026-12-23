import Foundation
import Testing
@testable import CompanionCore

@Suite("CompanionCore")
struct CompanionCoreTests {
    @Test("PairingLink round-trips spaces, &, Unicode, and IPv6")
    func pairingLinkRoundTrip() {
        let link = PairingLink(
            serverID: "srv-1234",
            macName: "Asha's Mac & Studio ☕️",
            addresses: ["https://192.168.1.10:7842", "https://[fd7a:115c:a1e0::1]:7842"],
            secret: "0123456789abcdef0123456789abcdef",
            fingerprint: "AABBCCDDEEFF00112233445566778899"
        )
        let urlString = link.toURLString()
        #expect(urlString != nil)
        let parsed = urlString.flatMap(PairingLink.parse)
        #expect(parsed == link)
        #expect(PairingLink.shortFingerprint(link.fingerprint) == "aabb ccdd eeff 0011")
    }

    @Test("PairingManager handles expiry, single use, and 5-attempt lockout")
    func pairingManagerLifecycle() {
        final class FakeClock: @unchecked Sendable {
            var now = Date(timeIntervalSince1970: 1_700_000_000)
        }
        let clock = FakeClock()
        let manager = PairingManager(clock: { clock.now })

        func failureOf(_ r: Result<Void, PairingManager.PairingError>) -> PairingManager.PairingError? {
            if case .failure(let e) = r { return e }
            return nil
        }

        // Closed by default
        #expect(failureOf(manager.verify(code: "123456", secret: nil)) == .pairingClosed)

        // Expiry
        let s1 = manager.startPairing()
        clock.now = clock.now.addingTimeInterval(PairingManager.sessionTTL + 1)
        #expect(failureOf(manager.verify(code: s1.code, secret: nil)) == .expired)

        // Single use
        let s2 = manager.startPairing()
        #expect(failureOf(manager.verify(code: s2.code, secret: nil)) == nil)
        #expect(failureOf(manager.verify(code: s2.code, secret: nil)) == .pairingClosed)

        // Lockout after 5 wrong attempts
        let s3 = manager.startPairing()
        for _ in 0..<4 {
            #expect(failureOf(manager.verify(code: "000000", secret: nil)) == .wrongCode)
        }
        #expect(failureOf(manager.verify(code: "000000", secret: nil)) == .tooManyAttempts)
        #expect(failureOf(manager.verify(code: s3.code, secret: nil)) == .tooManyAttempts)
        #expect(manager.isLockedOut)
    }

    @Test("SessionStore hashes tokens, enforces 0600 permissions, and revokes immediately")
    func sessionStoreSecurity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-sess-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sessions.json")

        let store = SessionStore(fileURL: file)
        let issued = store.issueToken(deviceName: "Test iPhone", deviceType: "ios")
        let raw = try String(contentsOf: file, encoding: .utf8)
        #expect(!raw.contains(issued.token))
        #expect(raw.contains(SessionStore.sha256(issued.token)))

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(perms == 0o600)

        #expect(store.validateAndRenew(token: issued.token)?.deviceID == issued.device.deviceID)
        #expect(store.removeDevice(id: issued.device.deviceID))
        #expect(store.validateAndRenew(token: issued.token) == nil)

        let ticket = store.issueFileTicket(fileID: "file-1")
        #expect(store.consumeFileTicket(ticket.ticket, fileID: "file-1"))
        #expect(!store.consumeFileTicket(ticket.ticket, fileID: "other-file"))
    }

    @Test("HTTPRequestParser handles split UTF-8 and oversized bodies")
    func httpParserSplitAndLimits() {
        let body = Data(#"{"q":"café ☕️"}"#.utf8)
        let header = Data("POST /api/ask HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
        let full = header + body

        var parser = HTTPRequestParser()
        var result: HTTPRequestParser.ParseState = .incomplete
        for i in 0..<full.count {
            result = parser.append(full.subdata(in: i..<(i + 1)))
            if case .complete = result { break }
        }
        guard case .complete(let req) = result else {
            Issue.record("Expected complete request, got \(result)")
            return
        }
        #expect(req.method == "POST")
        #expect(req.body == body)
        #expect(String(data: req.body, encoding: .utf8) == #"{"q":"café ☕️"}"#)

        var bigParser = HTTPRequestParser(maxBodyBytes: 64)
        let big = Data("POST /api/ask HTTP/1.1\r\nContent-Length: 128\r\n\r\n".utf8)
        #expect(bigParser.append(big) == .error(status: 413, message: "Request body too large"))
    }

    @Test("AddressPicker selects Wi-Fi first, Tailscale second, and ignores VM/link-local")
    func addressPickerSelection() {
        let ifaces: [AddressPicker.InterfaceInfo] = [
            .init(name: "lo0", ip: "127.0.0.1", isUp: true, isLoopback: true),
            .init(name: "bridge100", ip: "192.168.64.1"),
            .init(name: "en0", ip: "169.254.10.20"),
            .init(name: "utun3", ip: "100.88.12.34"),
            .init(name: "en0", ip: "192.168.1.42"),
            .init(name: "utun5", ip: "10.9.0.5")
        ]
        let picked = AddressPicker.pick(from: ifaces)
        #expect(picked.lan == "192.168.1.42")
        #expect(picked.tailscale == "100.88.12.34")
        #expect(picked.ordered == ["192.168.1.42", "100.88.12.34"])

        #expect(AddressPicker.isAllowedHost("localhost:7842", port: 7842, allowedIPs: []))
        #expect(!AddressPicker.isAllowedHost("evil.example.com:7842", port: 7842, allowedIPs: []))
        #expect(AddressPicker.isAllowedHost("192.168.1.42:7842", port: 7842, allowedIPs: ["192.168.1.42"]))

        let disp = AddressPicker.contentDisposition(inline: false, fileName: "bad\"\r\nname café.pdf")
        #expect(!disp.contains("\r"))
        #expect(!disp.contains("\n"))
        #expect(disp.contains("filename*=UTF-8''"))

        #expect(AddressPicker.parseRange("bytes=0-9", totalSize: 100) == 0...9)
        #expect(AddressPicker.parseRange("bytes=50-", totalSize: 100) == 50...99)
        #expect(AddressPicker.parseRange("bytes=-10", totalSize: 100) == 90...99)
        #expect(AddressPicker.parseRange("bytes=200-300", totalSize: 100) == nil)
    }
}
