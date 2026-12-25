import Foundation
import CryptoKit
import UIKit

struct SearchHit: Codable, Identifiable {
    var id: String { chunkID }
    let fileID: String
    let chunkID: String
    let fileName: String
    let path: String
    let ext: String?
    let byteSize: Int64?
    let modifiedAt: Double?
    let snippet: String?
    let pageNumber: Int?
    let lineStart: Int?
    let mediaTimestampMs: Int?
    let matchKind: String?
    let isICloudOffloaded: Bool?
    let category: String?
    let matchedConcepts: [String]?

    var categoryLabel: String? {
        switch category {
        case "id_proof": return "ID Proof"
        case "tax_return": return "Tax"
        case "bank_doc": return "Bank"
        case "invoice_receipt": return "Receipt"
        case "resume": return "Resume"
        case "contract": return "Contract"
        case "credentials": return "Credentials"
        case "travel": return "Travel"
        case "design_book": return "Book"
        default: return nil
        }
    }
}

enum CompanionClientError: LocalizedError {
    case unreachable(String)
    case accessRemoved
    case downloadingFromICloud(String)
    case serverError(Int)
    case invalidCode(String)
    case invalidAddress
    case keychainSaveFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unreachable(let mac): return "Can't reach \(mac). It may be asleep or on another network."
        case .accessRemoved: return "Pair with your Mac again."
        case .downloadingFromICloud(let msg): return msg
        case .serverError(let code): return "Your Mac returned an error (\(code)). Try again."
        case .invalidCode(let msg): return msg
        case .invalidAddress: return "Use a valid local Wi-Fi or Tailscale address."
        case .keychainSaveFailed: return "Couldn't save pairing on this iPhone. Try again."
        }
    }
}

struct RecentFile: Codable, Identifiable {
    var id: String { fileID }
    let fileID: String
    let fileName: String
    let path: String
    let ext: String
    let byteSize: Int64
    let modifiedAt: Double
}

struct SearchResponse: Codable {
    let query: String
    let latencyMs: Double
    let results: [SearchHit]
}

struct EssentialFile: Codable, Identifiable, Equatable {
    var id: String { fileID }
    let fileID: String
    let fileName: String
    let path: String?
    let ext: String?
    let byteSize: Int64?
    let modifiedAt: Double?
    let category: String?
    let printedDate: String?
    let isICloudOffloaded: Bool?
}

struct EssentialsResponse: Codable {
    let files: [EssentialFile]
}

struct RecentResponse: Codable {
    let files: [RecentFile]
}

struct AskSentence: Codable {
    let text: String
    let citations: [Int]
}

struct AskSource: Codable, Identifiable {
    var id: Int { index }
    let index: Int
    let fileID: String?
    let fileName: String
    let path: String
    let pageNumber: Int?
    let lineStart: Int?
    let passage: String?
}

struct ClosestFileItem: Codable, Identifiable {
    var id: String { fileID.isEmpty ? fileName : fileID }
    let fileID: String
    let fileName: String
}

struct AskAPIResponse: Codable {
    let outcome: String
    let latencyMs: Double?
    let sentences: [AskSentence]?
    let sources: [AskSource]?
    let closestFiles: [String]?
    let closestFileItems: [ClosestFileItem]?
}

struct PairResponse: Codable {
    let token: String
    let deviceName: String
    let expiresAt: Double
    let host: String
    let serverID: String?
    let fingerprint: String?
}

struct ParsedPairingURL: Identifiable, Equatable {
    var id: String { serverID + secret }
    let serverID: String
    let macName: String
    let addresses: [String]
    let secret: String
    let fingerprint: String

    static func parse(_ url: URL) -> ParsedPairingURL? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.scheme?.lowercased() == "dowse",
              comps.host?.lowercased() == "pair",
              let items = comps.queryItems else { return nil }
        func first(_ k: String) -> String? { items.first { $0.name == k }?.value }
        guard first("v") == "1",
              let serverID = first("id"), !serverID.isEmpty,
              let macName = first("name"), !macName.isEmpty,
              let secret = first("s"), !secret.isEmpty,
              let fp = first("fp"), !fp.isEmpty else { return nil }
        let addrs = items.filter { $0.name == "u" }.compactMap(\.value).filter { isAllowedAddress($0) }
        guard !addrs.isEmpty else { return nil }
        return ParsedPairingURL(serverID: serverID, macName: macName, addresses: addrs, secret: secret, fingerprint: fp.lowercased())
    }

    static func isAllowedAddress(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return host.hasPrefix("fd7a:") }
        if octets[0] == 10 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        if octets[0] == 100 && (64...127).contains(octets[1]) { return true }
        return false
    }
}

/// Reads ONLY the server's leaf certificate SHA-256 fingerprint and immediately cancels
/// the TLS handshake so no HTTP request, pairing code, or token is ever sent unverified.
final class FingerprintProbeDelegate: NSObject, URLSessionDelegate {
    private let lock = NSLock()
    private var capturedFingerprint: String?

    var fingerprint: String? {
        lock.lock(); defer { lock.unlock() }
        return capturedFingerprint
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust,
           let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
           let leaf = chain.first {
            let der = SecCertificateCopyData(leaf) as Data
            let fp = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
            lock.lock(); capturedFingerprint = fp; lock.unlock()
        }
        // Always cancel — this probe never sends data over an unverified connection.
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}

/// Validates TLS server certificates strictly against the pinned SHA-256 fingerprint from pairing.
final class PinnedTLSDelegate: NSObject, URLSessionDelegate {
    private let expectedFingerprint: String?

    init(expectedFingerprint: String?) {
        self.expectedFingerprint = expectedFingerprint?.lowercased()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let expected = expectedFingerprint, !expected.isEmpty,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let actual = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        if actual == expected {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// Client for Dowse's local companion server (`dowse-server`) over pinned HTTPS.
@MainActor
final class DowseCompanionClient: ObservableObject {
    @Published var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: "dowse.serverURL") }
    }
    @Published var savedAddresses: [String] {
        didSet { UserDefaults.standard.set(savedAddresses, forKey: "dowse.savedAddresses") }
    }
    @Published var macHostName: String {
        didSet { UserDefaults.standard.set(macHostName, forKey: "dowse.macHost") }
    }
    @Published var token: String?
    @Published var pinnedFingerprint: String?
    @Published var isConnected = false
    @Published var isShowingCached = false
    @Published var lastLatencyMs: Double?

    /// Shows made-up files instead of a Mac's. Lasts until the app closes or the person leaves it.
    @Published private(set) var isSample = false

    var isPaired: Bool { isSample || !(token ?? "").isEmpty }

    func startSample() {
        isSample = true
        isConnected = true
        isShowingCached = false
    }

    func leaveSample() {
        isSample = false
        isConnected = false
    }

    private var activeSearchTask: URLSessionDataTask?

    init() {
        // Migrate away from old UserDefaults token storage immediately.
        UserDefaults.standard.removeObject(forKey: "dowse.token")
        self.serverURL = UserDefaults.standard.string(forKey: "dowse.serverURL") ?? ""
        self.savedAddresses = UserDefaults.standard.stringArray(forKey: "dowse.savedAddresses") ?? []
        self.macHostName = UserDefaults.standard.string(forKey: "dowse.macHost") ?? "Mac"
        self.token = KeychainStore.load(for: "bearer_token")
        self.pinnedFingerprint = KeychainStore.load(for: "tls_fingerprint")
    }

    private func makeSession(fingerprint: String? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        let delegate = PinnedTLSDelegate(expectedFingerprint: fingerprint ?? pinnedFingerprint)
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    private func normalized(_ url: String) -> String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func candidateBases() -> [String] {
        var list: [String] = []
        let primary = normalized(serverURL)
        if !primary.isEmpty { list.append(primary) }
        for addr in savedAddresses {
            let n = normalized(addr)
            if !n.isEmpty && !list.contains(n) { list.append(n) }
        }
        return list
    }

    func pair(using qr: ParsedPairingURL) async throws {
        var lastError: Error = CompanionClientError.unreachable(qr.macName)
        for addr in qr.addresses {
            let base = normalized(addr)
            guard let url = URL(string: "\(base)/api/pair") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "secret": qr.secret,
                "deviceName": UIDevice.current.model,
                "deviceType": "ios"
            ])
            do {
                let (data, response) = try await makeSession(fingerprint: qr.fingerprint).data(for: req)
                try checkPairStatus(data: data, response: response)
                let paired = try JSONDecoder().decode(PairResponse.self, from: data)
                try savePairing(token: paired.token, fingerprint: paired.fingerprint ?? qr.fingerprint, host: paired.host, activeURL: base, allAddresses: qr.addresses)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Step 1 of manual pairing: reads the Mac's certificate fingerprint without sending the code.
    func fetchServerFingerprint(for rawAddress: String) async throws -> String {
        var base = normalized(rawAddress)
        if !base.contains("://") {
            base = "https://\(base)"
        }
        guard base.lowercased().hasPrefix("https://"),
              ParsedPairingURL.isAllowedAddress(base),
              let url = URL(string: "\(base)/api/health") else {
            throw CompanionClientError.invalidAddress
        }
        let probe = FingerprintProbeDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: config, delegate: probe, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        _ = try? await session.data(from: url)
        guard let fp = probe.fingerprint, !fp.isEmpty else {
            throw CompanionClientError.unreachable(macHostName)
        }
        self.serverURL = base
        return fp
    }

    /// Formats the first 16 hex characters into groups of 4 to match the Mac's "Can't scan?" display.
    static func formatShortFingerprint(_ fp: String) -> String {
        let hex = fp.lowercased().filter(\.isHexDigit).prefix(16)
        var groups: [String] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let end = hex.index(idx, offsetBy: 4, limitedBy: hex.endIndex) ?? hex.endIndex
            groups.append(String(hex[idx..<end]))
            idx = end
        }
        return groups.joined(separator: " ")
    }

    func pair(code: String, confirmedFingerprint: String? = nil) async throws {
        var base = normalized(serverURL)
        if !base.contains("://") { base = "https://\(base)" }
        guard base.lowercased().hasPrefix("https://"),
              ParsedPairingURL.isAllowedAddress(base),
              let url = URL(string: "\(base)/api/pair") else {
            throw CompanionClientError.invalidAddress
        }
        let fpToPin = (confirmedFingerprint ?? pinnedFingerprint)?.lowercased() ?? ""
        guard !fpToPin.isEmpty else {
            throw CompanionClientError.invalidCode("Confirm your Mac's security code first.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code.filter(\.isNumber),
            "deviceName": UIDevice.current.model,
            "deviceType": "ios"
        ])
        let (data, response) = try await makeSession(fingerprint: fpToPin).data(for: request)
        try checkPairStatus(data: data, response: response)
        let paired = try JSONDecoder().decode(PairResponse.self, from: data)
        try savePairing(token: paired.token, fingerprint: paired.fingerprint ?? fpToPin, host: paired.host, activeURL: base, allAddresses: [base])
    }

    private func checkPairStatus(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw CompanionClientError.unreachable(macHostName) }
        if http.statusCode == 200 { return }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = (obj?["message"] as? String) ?? "Pairing failed."
        throw CompanionClientError.invalidCode(message)
    }

    private func savePairing(token: String, fingerprint: String, host: String, activeURL: String, allAddresses: [String]) throws {
        let tokenStatus = KeychainStore.save(token, for: "bearer_token")
        guard tokenStatus == errSecSuccess else {
            throw CompanionClientError.keychainSaveFailed(tokenStatus)
        }
        if !fingerprint.isEmpty {
            let fpStatus = KeychainStore.save(fingerprint, for: "tls_fingerprint")
            guard fpStatus == errSecSuccess else {
                KeychainStore.delete(for: "bearer_token")
                throw CompanionClientError.keychainSaveFailed(fpStatus)
            }
        }
        self.isSample = false
        self.token = token
        self.pinnedFingerprint = fingerprint
        self.macHostName = host
        self.serverURL = activeURL
        self.savedAddresses = allAddresses
        self.isConnected = true
        self.isShowingCached = false
    }

    func disconnect() {
        self.token = nil
        self.pinnedFingerprint = nil
        self.isConnected = false
        KeychainStore.delete(for: "bearer_token")
        KeychainStore.delete(for: "tls_fingerprint")
    }

    private func performAuthed(path: String, queryItems: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) async throws -> Data {
        if isSample { return try SampleMac.reply(path: path, query: queryItems, body: body) }
        guard let token, !token.isEmpty else { throw CompanionClientError.accessRemoved }
        let bases = candidateBases()
        guard !bases.isEmpty else { throw CompanionClientError.unreachable(macHostName) }
        var lastError: Error = CompanionClientError.unreachable(macHostName)
        for base in bases {
            guard var comps = URLComponents(string: "\(base)\(path)") else { continue }
            if !queryItems.isEmpty { comps.queryItems = queryItems }
            guard let url = comps.url else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = body
            }
            do {
                let (data, response) = try await makeSession().data(for: req)
                guard let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 401 {
                    self.isConnected = false
                    throw CompanionClientError.accessRemoved
                }
                if http.statusCode >= 500 {
                    throw CompanionClientError.serverError(http.statusCode)
                }
                if base != normalized(serverURL) {
                    serverURL = base
                }
                isConnected = true
                isShowingCached = false
                return data
            } catch let err as CompanionClientError {
                throw err
            } catch {
                lastError = error
            }
        }
        isConnected = false
        isShowingCached = true
        throw lastError
    }

    func search(query: String, kind: String = "all") async throws -> SearchResponse {
        let data = try await performAuthed(path: "/api/search", queryItems: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "kind", value: kind),
            URLQueryItem(name: "limit", value: "30")
        ])
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        self.lastLatencyMs = decoded.latencyMs
        return decoded
    }

    func fetchEssentials() async throws -> [EssentialFile] {
        let data = try await performAuthed(path: "/api/essentials")
        var seen = Set<String>()
        return try JSONDecoder().decode(EssentialsResponse.self, from: data).files.filter { seen.insert($0.fileID).inserted }
    }

    /// Reads the file's real document category from the Mac, used when saving from a
    /// preview whose source didn't carry a category.
    func fetchFileCategory(fileID: String) async throws -> String {
        struct Meta: Codable { let category: String }
        let data = try await performAuthed(path: "/api/file/meta", queryItems: [URLQueryItem(name: "id", value: fileID)])
        let meta = try JSONDecoder().decode(Meta.self, from: data)
        return meta.category.isEmpty ? "other" : meta.category
    }

    struct RemoteCollection: Codable, Identifiable, Equatable {
        let id: String
        let name: String
        let fileCount: Int
    }

    struct RemoteCollectionItem: Codable, Identifiable, Equatable {
        var id: String { fileID }
        let fileID: String
        let fileName: String?
        let path: String?
        let isAvailable: Bool
    }

    struct RemoteComingUpItem: Codable, Identifiable, Equatable {
        let id: String
        let fileID: String
        let fileName: String
        let kind: String
        let kindLabel: String
        let isoDate: String
        let displayDate: String
        let pageNumber: Int?
    }

    func fetchCollections() async throws -> [RemoteCollection] {
        struct Resp: Codable { let collections: [RemoteCollection] }
        let data = try await performAuthed(path: "/api/collections")
        return (try? JSONDecoder().decode(Resp.self, from: data).collections) ?? []
    }

    func fetchCollectionItems(id: String) async throws -> [RemoteCollectionItem] {
        struct Resp: Codable { let items: [RemoteCollectionItem] }
        let data = try await performAuthed(path: "/api/collections/items", queryItems: [URLQueryItem(name: "id", value: id)])
        return (try? JSONDecoder().decode(Resp.self, from: data).items) ?? []
    }

    func fetchComingUp() async throws -> [RemoteComingUpItem] {
        let data = try await performAuthed(path: "/api/proactive")
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["comingUp"] as? [[String: Any]] else { return [] }
        return list.prefix(4).compactMap { row in
            guard let id = row["id"] as? String,
                  let fid = row["fileID"] as? String,
                  let name = row["fileName"] as? String else { return nil }
            let kind = (row["kind"] as? String) ?? "date"
            let kindLabel = (row["kindLabel"] as? String) ?? kind.capitalized
            let date = (row["date"] as? String) ?? ""
            let displayDate = (row["displayDate"] as? String) ?? date
            let page = row["pageNumber"] as? Int
            return RemoteComingUpItem(id: id, fileID: fid, fileName: name, kind: kind, kindLabel: kindLabel, isoDate: date, displayDate: displayDate, pageNumber: page)
        }
    }

    func recent(kind: String = "all") async throws -> [RecentFile] {
        let data = try await performAuthed(path: "/api/recent", queryItems: [
            URLQueryItem(name: "kind", value: kind),
            URLQueryItem(name: "limit", value: "30")
        ])
        return try JSONDecoder().decode(RecentResponse.self, from: data).files
    }

    func ask(question: String) async throws -> AskAPIResponse {
        let body = try JSONSerialization.data(withJSONObject: ["question": question])
        let data = try await performAuthed(path: "/api/ask", method: "POST", body: body)
        let decoded = try JSONDecoder().decode(AskAPIResponse.self, from: data)
        self.lastLatencyMs = decoded.latencyMs
        return decoded
    }

    func recordEvent(query: String, fileID: String, action: String = "open") {
        guard let body = try? JSONSerialization.data(withJSONObject: [
            "query": query, "fileID": fileID, "action": action
        ]) else { return }
        Task.detached { [weak self] in
            _ = try? await self?.performAuthed(path: "/api/event", method: "POST", body: body)
        }
    }

    func downloadFile(fileID: String, fileName: String, query: String? = nil) async throws -> URL {
        if isSample { return try SampleMac.writeFile(id: fileID) }
        guard let token, !token.isEmpty else { throw CompanionClientError.accessRemoved }
        var items = [URLQueryItem(name: "id", value: fileID)]
        if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        let bases = candidateBases()
        guard !bases.isEmpty else { throw CompanionClientError.invalidAddress }

        var lastError: Error = CompanionClientError.unreachable(macHostName)
        for base in bases {
            guard var comps = URLComponents(string: "\(base)/api/file") else { continue }
            comps.queryItems = items
            guard let url = comps.url else { continue }

            var req = URLRequest(url: url)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            do {
                let (tempURL, response) = try await makeSession().download(for: req)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 401 {
                        try? FileManager.default.removeItem(at: tempURL)
                        throw CompanionClientError.accessRemoved
                    }
                    if http.statusCode == 202 {
                        let data = try? Data(contentsOf: tempURL)
                        try? FileManager.default.removeItem(at: tempURL)
                        let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                        let msg = (obj?["message"] as? String) ?? "This file is still downloading from iCloud Drive on your Mac."
                        throw CompanionClientError.downloadingFromICloud(msg)
                    }
                    if http.statusCode >= 400 {
                        try? FileManager.default.removeItem(at: tempURL)
                        throw CompanionClientError.serverError(http.statusCode)
                    }
                }
                let safeName = EssentialsVault.sanitizeFileName(fileName)
                let target = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: tempURL, to: target)
                serverURL = base
                return target
            } catch let err as CompanionClientError {
                // Stop retrying other addresses on authoritative server errors.
                throw err
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
