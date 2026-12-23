import Foundation
import Security
import CryptoKit

/// Generates and loads a persistent self-signed TLS certificate stored inside the support
/// directory with `0600` permissions (never touches the user's login keychain).
struct TLSIdentity {
    let identity: SecIdentity
    let fingerprintSHA256: String

    static func loadOrCreate(in supportDir: URL) throws -> TLSIdentity {
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let certURL = supportDir.appendingPathComponent("dowse-server.crt")
        let keyURL = supportDir.appendingPathComponent("dowse-server.key")
        let p12URL = supportDir.appendingPathComponent("dowse-server.p12")
        let pass = "dowse-local-tls"

        if !FileManager.default.fileExists(atPath: certURL.path)
            || !FileManager.default.fileExists(atPath: keyURL.path)
            || !FileManager.default.fileExists(atPath: p12URL.path) {
            try generate(certURL: certURL, keyURL: keyURL, p12URL: p12URL, password: pass)
        }

        let p12Data = try Data(contentsOf: p12URL)
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: pass,
            kSecImportToMemoryOnly as String: true
        ]
        var items: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let array = items as? [[String: Any]],
              let first = array.first,
              let rawIdentity = first[kSecImportItemIdentity as String] else {
            throw NSError(
                domain: "DowseTLS",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Failed to import TLS identity (OSStatus \(status))"]
            )
        }
        let secIdentity = rawIdentity as! SecIdentity
        var certRef: SecCertificate?
        SecIdentityCopyCertificate(secIdentity, &certRef)
        guard let certRef else {
            throw NSError(domain: "DowseTLS", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing certificate in TLS identity"])
        }
        let der = SecCertificateCopyData(certRef) as Data
        let fp = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        return TLSIdentity(identity: secIdentity, fingerprintSHA256: fp)
    }

    private static func generate(certURL: URL, keyURL: URL, p12URL: URL, password: String) throws {
        let openssl = "/usr/bin/openssl"
        guard FileManager.default.isExecutableFile(atPath: openssl) else {
            throw NSError(domain: "DowseTLS", code: -2, userInfo: [NSLocalizedDescriptionKey: "/usr/bin/openssl not found"])
        }
        try run(openssl, args: [
            "req", "-x509", "-newkey", "rsa:2048",
            "-nodes", "-days", "3650",
            "-subj", "/CN=Dowse Local",
            "-keyout", keyURL.path,
            "-out", certURL.path
        ])
        try run(openssl, args: [
            "pkcs12", "-export",
            "-inkey", keyURL.path,
            "-in", certURL.path,
            "-out", p12URL.path,
            "-passout", "pass:\(password)"
        ])
        for url in [keyURL, p12URL, certURL] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    private static func run(_ executable: String, args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "DowseTLS",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "openssl failed: \(errText)"]
            )
        }
    }
}
