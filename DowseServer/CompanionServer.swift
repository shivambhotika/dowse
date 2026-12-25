import Foundation
import Network
import Security
import CryptoKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import GRDB
import Engine
import CompanionCore

/// Dowse Companion Server (`dowse-server`).
/// - Serves pinned **HTTPS** to native iOS & Android companion apps.
/// - Advertises `_dowse._tcp` via Bonjour using only the opaque `serverID`.
/// - Uses `CompanionCore` for single-use expiring pairing, hashed `0600` device sessions,
///   incremental HTTP parsing, safe headers, and LAN/Tailscale address selection.
final class CompanionServer: @unchecked Sendable {
    private let database: BrainDatabase
    private let unifiedSearch: UnifiedSearch
    private let askEngine: AskEngine
    private let port: UInt16
    private let supportDir: URL
    private let inboxDir: URL
    private let serverID: String
    private let tlsIdentity: TLSIdentity
    private let pairingManager: PairingManager
    private let sessionStore: SessionStore
    private let managed: Bool
    private let queue = DispatchQueue(label: "com.dowsemac.dowse.server", attributes: .concurrent)
    private let stdoutLock = NSLock()
    private var listener: NWListener?
    private var pathMonitor: NWPathMonitor?
    private var allowWifiBrowser = false

    init(
        database: BrainDatabase,
        supportDir: URL,
        inboxDir: URL,
        port: UInt16,
        tlsIdentity: TLSIdentity,
        managed: Bool
    ) {
        self.database = database
        self.supportDir = supportDir
        self.inboxDir = inboxDir
        self.port = port
        self.tlsIdentity = tlsIdentity
        self.managed = managed
        self.serverID = Self.loadOrCreateServerID(in: supportDir)
        self.pairingManager = PairingManager()
        self.sessionStore = SessionStore(fileURL: supportDir.appendingPathComponent("sessions.json"))
        self.unifiedSearch = UnifiedSearch(database: database, embeddings: AppleNaturalLanguageEmbeddingProvider())
        self.askEngine = AskEngine(answerer: NativeAnswerGenerator())
    }

    func start() throws {
        let tlsOptions = NWProtocolTLS.Options()
        guard let secIdentity = sec_identity_create(tlsIdentity.identity) else {
            throw NSError(domain: "DowseTLS", code: -3, userInfo: [NSLocalizedDescriptionKey: "Could not create sec_identity_t"])
        }
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)

        let tcpOptions = NWProtocolTCP.Options()
        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "DowseServer", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }
        let listener = try NWListener(using: params, on: nwPort)
        // Advertise _dowse._tcp with only the opaque serverID (no Mac name or file count).
        listener.service = NWListener.Service(name: serverID, type: "_dowse._tcp")
        self.listener = listener

        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let picked = Self.detectAddresses()
                let urls = picked.ordered.map { "https://\($0):\(self.port)" }
                var info: [String: Any] = [
                    "event": "ready",
                    "status": "ready",
                    "serverID": self.serverID,
                    "port": self.port,
                    "lanIP": picked.lan ?? "",
                    "tailscaleIP": picked.tailscale ?? "",
                    "addresses": urls,
                    "url": urls.first ?? "https://127.0.0.1:\(self.port)",
                    "fingerprint": self.tlsIdentity.fingerprintSHA256,
                    "fingerprintShort": PairingLink.shortFingerprint(self.tlsIdentity.fingerprintSHA256),
                    "tls": true
                ]
                if !self.managed {
                    let session = self.pairingManager.startPairing()
                    info["pairingCode"] = session.formattedCode
                    info["pairingExpiresAt"] = session.expiresAt
                    if let link = self.buildPairingLink(secret: session.secret, addresses: urls) {
                        info["pairingURL"] = link
                    }
                }
                self.emitJSON(info)
                self.startNetworkMonitor()
                // Clean up stale partial uploads and unfinished DB reservations, and import legacy uploads.json once.
                let support = self.supportDir
                let db = self.database
                Task.detached(priority: .utility) {
                    if let entries = try? FileManager.default.contentsOfDirectory(at: support, includingPropertiesForKeys: nil) {
                        for url in entries where url.lastPathComponent.hasPrefix("upload-") && url.pathExtension == "tmp" {
                            try? FileManager.default.removeItem(at: url)
                        }
                    }
                    ReceivedItemStore(database: db).cleanupPending()
                    let legacyURL = support.appendingPathComponent("uploads.json")
                    if let data = try? Data(contentsOf: legacyURL),
                       let entries = try? JSONDecoder().decode([String: String].self, from: data) {
                        _ = ReceivedItemStore(database: db).migrateLegacyUploads(entries)
                        try? FileManager.default.removeItem(at: legacyURL)
                    }
                    let owner = "dowse-server-\(ProcessInfo.processInfo.processIdentifier)"
                    await self.unifiedSearch.entityIndexer.runStartupBackfills(owner: owner)
                    _ = await FilePrivacyStore(database: db).recheckExistingFilesAsync(owner: owner)
                }
            case .failed(let error):
                self.emitJSON(["event": "error", "error": "\(error)"])
                fputs("dowse-server failed: \(error)\n", stderr)
                exit(1)
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }
        listener.start(queue: queue)

        if managed {
            startStdinControlLoop()
        }
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            guard let self else { return }
            let picked = Self.detectAddresses()
            let urls = picked.ordered.map { "https://\($0):\(self.port)" }
            self.emitJSON([
                "event": "addresses_updated",
                "lanIP": picked.lan ?? "",
                "tailscaleIP": picked.tailscale ?? "",
                "addresses": urls,
                "url": urls.first ?? ""
            ])
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
    }

    private func startStdinControlLoop() {
        Task.detached { [weak self] in
            var buffer = Data()
            let stdin = FileHandle.standardInput
            while let self {
                let chunk = stdin.availableData
                if chunk.isEmpty {
                    // Parent app closed stdin — exit cleanly so we cannot outlive Dowse.
                    exit(0)
                }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[..<nl]
                    buffer.removeSubrange(...nl)
                    guard !lineData.isEmpty else { continue }
                    self.handleControlCommand(lineData)
                }
            }
        }
    }

    private func handleControlCommand(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cmd = obj["cmd"] as? String else {
            emitJSON(["event": "error", "error": "Invalid control JSON"])
            return
        }
        switch cmd {
        case "start_pairing":
            let session = pairingManager.startPairing()
            let urls = Self.detectAddresses().ordered.map { "https://\($0):\(port)" }
            let link = buildPairingLink(secret: session.secret, addresses: urls) ?? ""
            emitJSON([
                "event": "pairing_started",
                "code": session.code,
                "formattedCode": session.formattedCode,
                "expiresAt": session.expiresAt,
                "pairingURL": link,
                "addresses": urls,
                "fingerprint": tlsIdentity.fingerprintSHA256,
                "fingerprintShort": PairingLink.shortFingerprint(tlsIdentity.fingerprintSHA256)
            ])
        case "cancel_pairing":
            pairingManager.cancelPairing()
            emitJSON(["event": "pairing_cancelled"])
        case "list_devices":
            emitJSON(["event": "devices", "devices": serializedDevices()])
        case "remove_device":
            if let id = obj["id"] as? String {
                let removed = sessionStore.removeDevice(id: id)
                emitJSON(["event": "device_removed", "id": id, "removed": removed, "devices": serializedDevices()])
            }
        case "rename_device":
            if let id = obj["id"] as? String, let name = obj["name"] as? String {
                let renamed = sessionStore.renameDevice(id: id, newName: name)
                emitJSON(["event": "device_renamed", "id": id, "renamed": renamed, "devices": serializedDevices()])
            }
        case "set_wifi_browser":
            allowWifiBrowser = (obj["enabled"] as? Bool) ?? false
            emitJSON(["event": "wifi_browser_updated", "enabled": allowWifiBrowser])
        case "status":
            let picked = Self.detectAddresses()
            emitJSON([
                "event": "status",
                "serverID": serverID,
                "port": port,
                "lanIP": picked.lan ?? "",
                "tailscaleIP": picked.tailscale ?? "",
                "addresses": picked.ordered.map { "https://\($0):\(port)" },
                "fingerprint": tlsIdentity.fingerprintSHA256,
                "fingerprintShort": PairingLink.shortFingerprint(tlsIdentity.fingerprintSHA256),
                "devices": serializedDevices(),
                "pairingActive": pairingManager.currentSession() != nil
            ])
        default:
            emitJSON(["event": "error", "error": "Unknown command: \(cmd)"])
        }
    }

    private func serializedDevices() -> [[String: Any]] {
        sessionStore.listDevices().map { d in
            [
                "id": d.deviceID,
                "name": d.deviceName,
                "type": d.deviceType,
                "createdAt": d.createdAt,
                "lastSeenAt": d.lastSeenAt,
                "expiresAt": d.expiresAt
            ]
        }
    }

    private func buildPairingLink(secret: String, addresses: [String]) -> String? {
        guard !addresses.isEmpty else { return nil }
        return PairingLink(
            serverID: serverID,
            macName: Host.current().localizedName ?? "Mac",
            addresses: addresses,
            secret: secret,
            fingerprint: tlsIdentity.fingerprintSHA256
        ).toURLString()
    }

    // MARK: - Incremental HTTP Connection Handling (15s timeout)

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        let parserBox = ParserBox()
        let doneBox = DoneBox()

        queue.asyncAfter(deadline: .now() + 15) {
            guard !doneBox.isDone else { return }
            doneBox.markDone()
            self.sendJSON(connection, status: "408 Request Timeout", object: ["error": "Request timed out"])
        }

        @Sendable func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
                guard let self, !doneBox.isDone else { return }
                if let error {
                    doneBox.markDone()
                    fputs("receive error: \(error)\n", stderr)
                    connection.cancel()
                    return
                }
                if let data, !data.isEmpty {
                    let state = parserBox.append(data)
                    switch state {
                    case .incomplete:
                        if isComplete {
                            doneBox.markDone()
                            self.sendJSON(connection, status: "400 Bad Request", object: ["error": "Incomplete HTTP request"])
                        } else {
                            receiveNext()
                        }
                    case .error(let status, let message):
                        doneBox.markDone()
                        let reason: String
                        switch status {
                        case 413: reason = "413 Payload Too Large"
                        case 431: reason = "431 Request Header Fields Too Large"
                        default: reason = "400 Bad Request"
                        }
                        self.sendJSON(connection, status: reason, object: ["error": message])
                    case .complete(let request):
                        doneBox.markDone()
                        Task {
                            await self.route(request, connection: connection)
                        }
                    }
                } else if isComplete {
                    doneBox.markDone()
                    connection.cancel()
                }
            }
        }
        receiveNext()
    }

    private final class ParserBox: @unchecked Sendable {
        private let lock = NSLock()
        private var parser = HTTPRequestParser()
        func append(_ data: Data) -> HTTPRequestParser.ParseState {
            lock.lock()
            defer { lock.unlock() }
            return parser.append(data)
        }
    }

    private final class DoneBox: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var isDone: Bool {
            lock.lock(); defer { lock.unlock() }; return done
        }
        func markDone() {
            lock.lock(); done = true; lock.unlock()
        }
    }

    // MARK: - HTTP Routing

    private func route(_ req: HTTPRequestParser.Request, connection: NWConnection) async {
        let allowedIPs = Self.detectAddresses().ordered
        guard AddressPicker.isAllowedHost(req.headers["host"], port: port, allowedIPs: allowedIPs) else {
            sendJSON(connection, status: "403 Forbidden", object: ["error": "Disallowed Host header"])
            return
        }

        let urlComps = URLComponents(string: "https://localhost" + req.target)
        let path = urlComps?.path ?? req.target
        let queryItems = urlComps?.queryItems ?? []

        if req.method == "OPTIONS" {
            send(connection, status: "204 No Content", contentType: "text/plain", body: Data())
            return
        }

        if req.method == "GET" && path == "/api/health" {
            let bearer = extractBearer(from: req.headers)
            let isAuthed = bearer.map { sessionStore.validateAndRenew(token: $0) != nil } ?? false
            if isAuthed {
                let fileCount = (try? await database.queue.read { db in
                    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM files WHERE is_deleted = 0") ?? 0
                }) ?? 0
                let picked = Self.detectAddresses()
                sendJSON(connection, object: [
                    "ok": true,
                    "service": "dowse-server",
                    "version": "2.0.0",
                    "serverID": serverID,
                    "host": Host.current().localizedName ?? "Mac",
                    "files": fileCount,
                    "semanticBackend": unifiedSearch.embeddingProvider.activeBackendLabel,
                    "lanIP": picked.lan ?? NSNull(),
                    "tailscaleIP": picked.tailscale ?? NSNull(),
                    "fingerprintShort": PairingLink.shortFingerprint(tlsIdentity.fingerprintSHA256)
                ])
            } else {
                sendJSON(connection, object: [
                    "ok": true,
                    "service": "dowse-server",
                    "version": "2.0.0",
                    "serverID": serverID
                ])
            }
            return
        }

        if req.method == "POST" && path == "/api/pair" {
            guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "invalid_json", "message": "Invalid JSON body."])
                return
            }
            let code = obj["code"] as? String
            let secret = obj["secret"] as? String
            switch pairingManager.verify(code: code, secret: secret) {
            case .failure(let err):
                let status = err == .tooManyAttempts ? "429 Too Many Requests" : "401 Unauthorized"
                let codeKey: String
                switch err {
                case .wrongCode: codeKey = "wrong_code"
                case .expired: codeKey = "expired"
                case .tooManyAttempts: codeKey = "too_many_attempts"
                case .pairingClosed: codeKey = "pairing_closed"
                }
                if err == .tooManyAttempts {
                    emitJSON(["event": "pairing_locked_out"])
                }
                sendJSON(connection, status: status, object: ["error": codeKey, "message": err.message])
                return
            case .success:
                let deviceName = (obj["deviceName"] as? String) ?? "Phone"
                let deviceType = (obj["deviceType"] as? String) ?? "phone"
                let issued = sessionStore.issueToken(deviceName: deviceName, deviceType: deviceType)
                emitJSON([
                    "event": "device_paired",
                    "device": [
                        "id": issued.device.deviceID,
                        "name": issued.device.deviceName,
                        "type": issued.device.deviceType,
                        "createdAt": issued.device.createdAt,
                        "lastSeenAt": issued.device.lastSeenAt,
                        "expiresAt": issued.device.expiresAt
                    ],
                    "devices": serializedDevices()
                ])
                sendJSON(connection, object: [
                    "token": issued.token,
                    "deviceID": issued.device.deviceID,
                    "deviceName": issued.device.deviceName,
                    "serverID": serverID,
                    "host": Host.current().localizedName ?? "Mac",
                    "expiresAt": issued.device.expiresAt,
                    "fingerprint": tlsIdentity.fingerprintSHA256
                ])
                return
            }
        }

        // One-file 60-second ticket allows direct browser preview/download links without putting tokens in URLs.
        if req.method == "GET" && path == "/api/file",
           let fileID = queryItems.first(where: { $0.name == "id" })?.value,
           let ticket = queryItems.first(where: { $0.name == "ticket" })?.value,
           sessionStore.consumeFileTicket(ticket, fileID: fileID) {
            await serveFile(fileID: fileID, req: req, queryItems: queryItems, connection: connection)
            return
        }

        guard let bearer = extractBearer(from: req.headers),
              let _ = sessionStore.validateAndRenew(token: bearer) else {
            sendJSON(connection, status: "401 Unauthorized", object: ["error": "pairing_required", "message": "Pair with your Mac again."])
            return
        }

        switch (req.method, path) {
        case ("GET", "/api/devices"):
            sendJSON(connection, object: ["devices": serializedDevices()])

        case ("POST", "/api/devices/remove"):
            guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                  let id = obj["id"] as? String else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "id is required"])
                return
            }
            let removed = sessionStore.removeDevice(id: id)
            emitJSON(["event": "device_removed", "id": id, "removed": removed, "devices": serializedDevices()])
            sendJSON(connection, object: ["ok": removed])

        case ("POST", "/api/ticket"):
            guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                  let fileID = obj["fileID"] as? String else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "fileID is required"])
                return
            }
            let ticket = sessionStore.issueFileTicket(fileID: fileID)
            sendJSON(connection, object: ["ticket": ticket.ticket, "expiresAt": ticket.expiresAt])

        case ("POST", "/api/upload"):
            let maxBytes = 1_073_741_824 // 1 GB
            let rawID = (queryItems.first(where: { $0.name == "id" })?.value ?? UUID().uuidString)
                .filter { $0.isLetter || $0.isNumber || $0 == "-" }
            let uploadID = rawID.isEmpty ? UUID().uuidString : String(rawID.prefix(36))
            let rawName = (queryItems.first(where: { $0.name == "name" })?.value ?? "shared-file.bin")
            let cleaned = (rawName as NSString).lastPathComponent
                .replacingOccurrences(of: "..", with: "_")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let safeName = cleaned.isEmpty ? "shared-file.bin" : String(cleaned.prefix(120))
            let receivedStore = ReceivedItemStore(database: database)
            if let existing = receivedStore.existingCompleted(uploadID: uploadID) {
                sendJSON(connection, object: ["ok": true, "id": uploadID, "fileName": existing.fileName, "duplicate": true])
                return
            }
            if req.body.count > maxBytes {
                sendJSON(connection, status: "413 Payload Too Large", object: ["error": "This file is larger than 1 GB."])
                return
            }
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: supportDir.path),
               let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value,
               free < Int64(req.body.count) + 50_000_000 {
                sendJSON(connection, status: "507 Insufficient Storage", object: ["error": "Not enough free space on your Mac to save this file."])
                return
            }
            let phoneName = req.headers["x-dowse-device-name"]
            let phoneID = req.headers["x-dowse-device-id"]
            var didReservePending = false
            var movedURL: URL?
            do {
                try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
                var destURL = inboxDir.appendingPathComponent(safeName)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    let stem = (safeName as NSString).deletingPathExtension
                    let ext = (safeName as NSString).pathExtension
                    let suffix = String(uploadID.prefix(8))
                    let uniqueName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                    destURL = inboxDir.appendingPathComponent(uniqueName)
                }
                let reserved = receivedStore.beginPending(
                    uploadID: uploadID,
                    fileName: destURL.lastPathComponent,
                    phoneID: phoneID,
                    phoneName: phoneName,
                    byteSize: Int64(req.body.count)
                )
                if !reserved {
                    if let existing = receivedStore.existingCompleted(uploadID: uploadID) {
                        sendJSON(connection, object: ["ok": true, "id": uploadID, "fileName": existing.fileName, "duplicate": true])
                    } else {
                        sendJSON(connection, status: "409 Conflict", object: ["error": "This upload is already in progress. Please retry in a moment."])
                    }
                    return
                }
                didReservePending = true
                let tempURL = supportDir.appendingPathComponent("upload-\(UUID().uuidString).tmp")
                try req.body.write(to: tempURL, options: .atomic)
                defer { try? FileManager.default.removeItem(at: tempURL) }
                try FileManager.default.moveItem(at: tempURL, to: destURL)
                movedURL = destURL
                receivedStore.markComplete(uploadID: uploadID, fileName: destURL.lastPathComponent, byteSize: Int64(req.body.count))
                sendJSON(connection, object: ["ok": true, "id": uploadID, "fileName": destURL.lastPathComponent, "duplicate": false])
                emitJSON([
                    "event": "item_received",
                    "id": uploadID,
                    "fileName": destURL.lastPathComponent,
                    "phoneName": phoneName ?? "Phone",
                    "byteSize": req.body.count
                ])
                let db = self.database
                let finalURL = destURL
                Task.detached(priority: .utility) {
                    let coordinator = IndexingCoordinator(
                        database: db,
                        identityStore: FileIdentityStore(database: db),
                        throttleProbe: ThrottleProbe.system(),
                        exclusions: ExclusionRules(directoryNames: [])
                    )
                    if let rec = try? coordinator.indexSingleFile(at: finalURL) {
                        ReceivedItemStore(database: db).attachFileID(rec.id, forUploadID: uploadID)
                    }
                }
            } catch {
                if let movedURL { try? FileManager.default.removeItem(at: movedURL) }
                if didReservePending { receivedStore.removePending(uploadID: uploadID) }
                sendJSON(connection, status: "500 Internal Server Error", object: ["error": error.localizedDescription])
            }

        case ("POST", "/api/capture"):
            guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "Invalid JSON"])
                return
            }
            let rawTitle = ((obj["title"] as? String) ?? "Web Clip").trimmingCharacters(in: .whitespacesAndNewlines)
            let urlStr = (obj["url"] as? String) ?? ""
            let noteText = (obj["text"] as? String) ?? ""
            let captureID = ((obj["id"] as? String) ?? UUID().uuidString).filter { $0.isLetter || $0.isNumber || $0 == "-" }
            let receivedStore = ReceivedItemStore(database: database)
            if let existing = receivedStore.existingCompleted(uploadID: captureID) {
                sendJSON(connection, object: ["ok": true, "fileName": existing.fileName, "id": captureID, "duplicate": true])
                return
            }
            let safeStem = rawTitle
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .replacingOccurrences(of: "..", with: "")
                .prefix(60)
            let fileName = "\(safeStem.isEmpty ? "Clip" : String(safeStem))-\(captureID.prefix(8)).md"
            let phoneName = (obj["phoneName"] as? String) ?? req.headers["x-dowse-device-name"]
            let phoneID = (obj["phoneID"] as? String) ?? req.headers["x-dowse-device-id"]
            var didReservePending = false
            var movedURL: URL?
            do {
                try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
                let reserved = receivedStore.beginPending(
                    uploadID: captureID,
                    fileName: fileName,
                    phoneID: phoneID,
                    phoneName: phoneName,
                    byteSize: 0
                )
                if !reserved {
                    if let existing = receivedStore.existingCompleted(uploadID: captureID) {
                        sendJSON(connection, object: ["ok": true, "fileName": existing.fileName, "id": captureID, "duplicate": true])
                    } else {
                        sendJSON(connection, status: "409 Conflict", object: ["error": "This capture is already in progress."])
                    }
                    return
                }
                didReservePending = true
                let fileURL = inboxDir.appendingPathComponent(fileName)
                let markdown = """
                # \(rawTitle)

                \(urlStr.isEmpty ? "" : "Source: \(urlStr)\n")Captured: \(ISO8601DateFormatter().string(from: Date()))

                \(noteText)
                """
                let data = Data(markdown.utf8)
                let tempURL = supportDir.appendingPathComponent("upload-\(UUID().uuidString).tmp")
                try data.write(to: tempURL, options: .atomic)
                defer { try? FileManager.default.removeItem(at: tempURL) }
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    try? FileManager.default.removeItem(at: tempURL)
                } else {
                    try FileManager.default.moveItem(at: tempURL, to: fileURL)
                    movedURL = fileURL
                }
                let size = Int64(data.count)
                receivedStore.markComplete(uploadID: captureID, fileName: fileName, byteSize: size)
                sendJSON(connection, object: ["ok": true, "fileName": fileName, "id": captureID, "duplicate": false])
                emitJSON([
                    "event": "item_received",
                    "id": captureID,
                    "fileName": fileName,
                    "phoneName": phoneName ?? "Phone",
                    "byteSize": size
                ])
                let db = self.database
                Task.detached(priority: .utility) {
                    let coordinator = IndexingCoordinator(
                        database: db,
                        identityStore: FileIdentityStore(database: db),
                        throttleProbe: ThrottleProbe.system(),
                        exclusions: ExclusionRules(directoryNames: [])
                    )
                    if let rec = try? coordinator.indexSingleFile(at: fileURL) {
                        ReceivedItemStore(database: db).attachFileID(rec.id, forUploadID: captureID)
                    }
                }
            } catch {
                if let movedURL { try? FileManager.default.removeItem(at: movedURL) }
                if didReservePending { receivedStore.removePending(uploadID: captureID) }
                sendJSON(connection, status: "500 Internal Server Error", object: ["error": error.localizedDescription])
            }

        case ("GET", "/api/filters/folders"):
            let watched: [(String, String)] = (try? await database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT g.url_path,
                           (SELECT COUNT(*) FROM files f WHERE f.is_deleted = 0 AND instr(f.current_path, g.url_path || '/') = 1) AS cnt
                    FROM granted_folders g
                    WHERE g.is_active = 1
                    ORDER BY g.url_path ASC
                    """).map { ($0["url_path"], String(Int64($0["cnt"] as Int64? ?? 0))) }
            }) ?? []
            let mine = CollectionStore(database: database).list()
            var items: [[String: Any]] = []
            for c in mine {
                items.append(["id": c.id, "name": c.name, "kind": "mine", "fileCount": c.fileCount])
            }
            for (path, cntStr) in watched {
                items.append(["id": path, "name": (path as NSString).lastPathComponent, "kind": "watched", "path": path, "fileCount": Int(cntStr) ?? 0])
            }
            sendJSON(connection, object: ["folders": items])

        case ("GET", "/api/search"):
            let q = (queryItems.first(where: { $0.name == "q" })?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kindFilter = (queryItems.first(where: { $0.name == "kind" })?.value ?? "all").lowercased()
            let limit = min(max(Int(queryItems.first(where: { $0.name == "limit" })?.value ?? "25") ?? 25, 1), 60)
            let offset = max(0, Int(queryItems.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0)
            let after = queryItems.first(where: { $0.name == "after" })?.value.flatMap(Double.init)
            let before = queryItems.first(where: { $0.name == "before" })?.value.flatMap(Double.init)
            let folderParam = queryItems.first(where: { $0.name == "folder" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)

            var parsed = QueryFilterParser.parse(q)
            if kindFilter != "all" && !kindFilter.isEmpty {
                parsed.kindFilter = kindFilter
            }
            if let after { parsed.modifiedAfter = after }
            if let before { parsed.modifiedBefore = before }

            var outcomeHits: [UnifiedSearch.Hit] = []
            var latencyMs: Double = 0
            var hasMore = false

            if let folderParam, !folderParam.isEmpty {
                let smartSpace = SmartSpace.builtIns.first(where: { $0.id == folderParam })
                let customCollection = CollectionStore(database: database).list().first(where: { $0.id == folderParam })
                if let smartSpace {
                    let scopeIDs: Set<String>? = smartSpace.id == "on-the-go" ? Set(SmartSpace.importantPaperFileIDs(database: database)) : nil
                    let effSpace = smartSpace.id == "on-the-go" ? SmartSpace(id: "all", name: smartSpace.name, isBuiltIn: true) : smartSpace
                    let res = (try? await unifiedSearch.browseLibrary(space: effSpace, query: q, offset: offset, limit: limit, fileIDs: scopeIDs)) ?? ([], false)
                    outcomeHits = res.0
                    hasMore = res.1
                } else if let customCollection {
                    let ids = Set(CollectionStore(database: database).members(of: customCollection.id).filter(\.isAvailable).map(\.fileID))
                    let res = (try? await unifiedSearch.browseLibrary(space: SmartSpace.builtIns[0], query: q, offset: offset, limit: limit, fileIDs: ids)) ?? ([], false)
                    outcomeHits = res.0
                    hasMore = res.1
                } else {
                    // Must be inside a watched folder.
                    let watchedRoots: [String] = (try? await database.queue.read { db in
                        try String.fetchAll(db, sql: "SELECT url_path FROM granted_folders WHERE is_active = 1")
                    }) ?? []
                    let normalized = (folderParam as NSString).standardizingPath
                    guard watchedRoots.contains(where: { normalized == $0 || normalized.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) else {
                        sendJSON(connection, status: "400 Bad Request", object: ["error": "Folder is outside watched folders"])
                        return
                    }
                    parsed.folderFilter = normalized.hasSuffix("/") ? normalized : normalized + "/"
                    let res = (try? await unifiedSearch.search(parsed: parsed, limit: limit + 1, offset: offset)) ?? (hits: [], latencyMs: 0)
                    hasMore = res.hits.count > limit
                    outcomeHits = Array(res.hits.prefix(limit))
                    latencyMs = res.latencyMs
                }
            } else {
                let res = (try? await unifiedSearch.search(parsed: parsed, limit: limit + 1, offset: offset)) ?? (hits: [], latencyMs: 0)
                hasMore = res.hits.count > limit
                outcomeHits = Array(res.hits.prefix(limit))
                latencyMs = res.latencyMs
            }

            let items: [[String: Any]] = outcomeHits.map { hit in
                [
                    "fileID": hit.fileID,
                    "chunkID": hit.chunkID,
                    "fileName": hit.fileName,
                    "path": hit.path,
                    "ext": hit.ext,
                    "byteSize": hit.byteSize,
                    "modifiedAt": hit.modifiedAt,
                    "snippet": hit.snippet,
                    "pageNumber": hit.pageNumber as Any,
                    "lineStart": hit.lineStart as Any,
                    "mediaTimestampMs": hit.mediaTimestampMs as Any,
                    "matchKind": hit.matchKind,
                    "isICloudOffloaded": hit.isICloudOffloaded,
                    "category": hit.category,
                    "matchedConcepts": hit.matchedConcepts
                ]
            }
            sendJSON(connection, object: ["query": q, "latencyMs": latencyMs, "hasMore": hasMore, "results": items])

        case ("GET", "/api/recent"):
            struct RecentRow: Sendable {
                let fileID: String; let fileName: String; let path: String; let ext: String; let byteSize: Int64; let modifiedAt: Double
            }
            let kindFilter = (queryItems.first(where: { $0.name == "kind" })?.value ?? "all").lowercased()
            let limit = min(max(Int(queryItems.first(where: { $0.name == "limit" })?.value ?? "30") ?? 30, 1), 60)
            let fetchedRows: [RecentRow] = (try? await database.queue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT id, file_name, current_path, file_extension, byte_size, modified_at
                    FROM files WHERE is_deleted = 0
                    ORDER BY modified_at DESC LIMIT 120
                    """).map { row in
                    RecentRow(
                        fileID: (row["id"] as String?) ?? "",
                        fileName: (row["file_name"] as String?) ?? "",
                        path: (row["current_path"] as String?) ?? "",
                        ext: ((row["file_extension"] as String?) ?? "").lowercased(),
                        byteSize: (row["byte_size"] as Int64?) ?? 0,
                        modifiedAt: (row["modified_at"] as Double?) ?? 0
                    )
                }
            }) ?? []
            let filtered = fetchedRows
                .filter { UnifiedSearch.matchesKind(ext: $0.ext, fileName: $0.fileName, filter: kindFilter) }
                .sorted { a, b in
                    let ta = IndexingPriority.tier(forPath: a.path)
                    let tb = IndexingPriority.tier(forPath: b.path)
                    if ta != tb { return ta > tb }
                    return a.modifiedAt > b.modifiedAt
                }
                .prefix(limit)
            sendJSON(connection, object: ["files": filtered.map { r in
                ["fileID": r.fileID, "fileName": r.fileName, "path": r.path, "ext": r.ext, "byteSize": r.byteSize, "modifiedAt": r.modifiedAt]
            }])

        case ("POST", "/api/ask"):
            guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                  let question = obj["question"] as? String, !question.isEmpty else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "question is required"])
                return
            }
            let start = Date()
            let response = try? await askEngine.ask(question: question) { q in
                (try? await self.unifiedSearch.passages(for: q, limit: 8)) ?? []
            }
            let latencyMs = Date().timeIntervalSince(start) * 1000
            guard let response else {
                sendJSON(connection, status: "500 Internal Server Error", object: ["error": "Ask failed"])
                return
            }
            sendJSON(connection, object: AskAPISerializer.object(from: response, latencyMs: latencyMs))

        case ("GET", "/api/collections"):
            let cols = CollectionStore(database: database).list().map { c -> [String: Any] in
                ["id": c.id, "name": c.name, "fileCount": c.fileCount, "color": c.color, "icon": c.icon]
            }
            sendJSON(connection, object: ["collections": cols])

        case ("GET", "/api/folders"):
            let smarts = SmartSpace.builtIns.filter { $0.id != "all" }
            let mine = CollectionStore(database: database).list()
            let essentialIDs = Set(SmartSpace.importantPaperFileIDs(database: database))
            let upcoming = DatedFactStore(database: database).upcomingGrouped(limitPerGroup: 50)
            let dueSoon = upcoming.overdue + upcoming.next30Days

            func dueNote(for fileIDs: Set<String>?, space: SmartSpace?) -> String? {
                if space?.id == "recent-7d" || space?.id == "pdfs" { return nil }
                let now = Date()
                let cal = Calendar.current
                let matching = dueSoon.filter { fact in
                    if let fileIDs { return fileIDs.contains(fact.fileID) }
                    if let space {
                        let ext = (fact.fileName as NSString).pathExtension.lowercased()
                        return space.matches(fileName: fact.fileName, ext: ext, previewText: fact.sentence, modifiedAt: now.timeIntervalSince1970)
                    }
                    return false
                }
                guard !matching.isEmpty else { return nil }
                let lateCount = matching.filter { ($0.parsedDate ?? now) < cal.startOfDay(for: now) }.count
                if lateCount > 0 { return "\(lateCount) late" }
                if matching.count == 1, let date = matching[0].parsedDate {
                    let days = max(0, cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 0)
                    return days == 0 ? "1 due today" : "1 due in \(days) \(days == 1 ? "day" : "days")"
                }
                return "\(matching.count) due soon"
            }

            var folders: [[String: Any]] = []
            func appendSmart(_ space: SmartSpace) async {
                let ids: Set<String>? = space.id == "on-the-go" ? essentialIDs : nil
                let countSpace = space.id == "on-the-go" ? SmartSpace(id: "all", name: "Important papers", isBuiltIn: true) : space
                let page = (try? await unifiedSearch.browseLibrary(space: countSpace, query: "", offset: 0, limit: 3, fileIDs: ids)) ?? ([], false)
                let total: Int
                if let ids {
                    total = ids.count
                } else {
                    let allPage = (try? await unifiedSearch.browseLibrary(space: countSpace, query: "", offset: 0, limit: 500, fileIDs: nil)) ?? ([], false)
                    total = allPage.0.count
                }
                let papers = space.isPrivate ? [] : page.0.filter { !$0.isICloudOffloaded }.prefix(3).map(\.fileID)
                folders.append([
                    "id": space.id,
                    "name": space.name,
                    "kind": "smart",
                    "icon": space.icon,
                    "color": space.colorName,
                    "fileCount": total,
                    "dueNote": dueNote(for: ids, space: space) as Any,
                    "isPrivate": space.isPrivate,
                    "paperIDs": Array(papers)
                ])
            }

            for s in smarts where s.id == "on-the-go" || s.id == "receipts" {
                await appendSmart(s)
            }
            for c in mine {
                let members = CollectionStore(database: database).members(of: c.id).filter(\.isAvailable)
                let memberIDs = Set(members.map(\.fileID))
                let papers = members.filter { !$0.isICloudOffloaded }.prefix(3).map(\.fileID)
                folders.append([
                    "id": c.id,
                    "name": c.name,
                    "kind": "mine",
                    "icon": c.icon,
                    "color": c.color,
                    "fileCount": members.count,
                    "dueNote": dueNote(for: memberIDs, space: nil) as Any,
                    "isPrivate": false,
                    "paperIDs": Array(papers)
                ])
            }
            for s in smarts where s.id != "on-the-go" && s.id != "receipts" {
                await appendSmart(s)
            }
            sendJSON(connection, object: ["folders": folders])

        case ("GET", "/api/folders/items"):
            guard let id = queryItems.first(where: { $0.name == "id" })?.value else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "id is required"])
                return
            }
            let offset = max(0, Int(queryItems.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0)
            let limit = max(1, min(120, Int(queryItems.first(where: { $0.name == "limit" })?.value ?? "40") ?? 40))
            let space: SmartSpace
            let scopeIDs: Set<String>?
            if id == "on-the-go" {
                space = SmartSpace(id: "all", name: "Important papers", isBuiltIn: true)
                scopeIDs = Set(SmartSpace.importantPaperFileIDs(database: database))
            } else if let builtIn = SmartSpace.builtIns.first(where: { $0.id == id }) {
                space = builtIn
                scopeIDs = nil
            } else {
                space = SmartSpace(id: "all", name: "Folder", isBuiltIn: true)
                scopeIDs = Set(CollectionStore(database: database).members(of: id).filter(\.isAvailable).map(\.fileID))
            }
            let (hits, hasMore) = (try? await unifiedSearch.browseLibrary(space: space, query: "", offset: offset, limit: limit, fileIDs: scopeIDs)) ?? ([], false)
            let items = hits.map { hit -> [String: Any] in
                [
                    "fileID": hit.fileID,
                    "fileName": hit.fileName,
                    "path": hit.path,
                    "ext": hit.ext,
                    "snippet": hit.snippet,
                    "pageNumber": hit.pageNumber as Any,
                    "category": hit.category,
                    "isICloudOffloaded": hit.isICloudOffloaded,
                    "modifiedAt": hit.modifiedAt
                ]
            }
            sendJSON(connection, object: ["id": id, "items": items, "hasMore": hasMore])

        case ("GET", "/api/thumbnail"):
            guard let fileID = queryItems.first(where: { $0.name == "id" })?.value else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "id is required"])
                return
            }
            let reqSize = Int(queryItems.first(where: { $0.name == "size" })?.value ?? "320") ?? 320
            let maxSide = max(64, min(320, reqSize))
            let essentialIDs = Set(SmartSpace.importantPaperFileIDs(database: database))
            guard !essentialIDs.contains(fileID) else {
                sendJSON(connection, status: "404 Not Found", object: ["error": "Thumbnail hidden for privacy"])
                return
            }
            let row: (String, String, Int64)? = try? await database.queue.read { db in
                guard let r = try Row.fetchOne(db, sql: """
                    SELECT current_path, COALESCE(file_extension, '') AS ext, COALESCE(is_icloud_offloaded, 0) AS offloaded
                    FROM files WHERE id = ? AND is_deleted = 0
                    """, arguments: [fileID]) else { return nil }
                return (r["current_path"], r["ext"], r["offloaded"])
            }
            guard let (filePath, rawExt, offloaded) = row, offloaded == 0, FileManager.default.fileExists(atPath: filePath) else {
                sendJSON(connection, status: "404 Not Found", object: ["error": "Thumbnail not available"])
                return
            }
            let thumbDir = supportDir.appendingPathComponent("thumbnails", isDirectory: true)
            try? FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
            let safeID = fileID.replacingOccurrences(of: "/", with: "_")
            let cachedURL = thumbDir.appendingPathComponent("\(safeID)-\(maxSide).jpg")
            let jpegData: Data?
            if let existing = try? Data(contentsOf: cachedURL), !existing.isEmpty {
                jpegData = existing
            } else {
                jpegData = Self.renderThumbnailJPEG(path: filePath, ext: rawExt.lowercased(), maxSide: maxSide)
                if let jpegData {
                    try? jpegData.write(to: cachedURL, options: .atomic)
                }
            }
            guard let jpegData else {
                sendJSON(connection, status: "404 Not Found", object: ["error": "Thumbnail not available"])
                return
            }
            send(connection, status: "200 OK", contentType: "image/jpeg", body: jpegData)

        case ("GET", "/api/collections/items"):
            guard let id = queryItems.first(where: { $0.name == "id" })?.value else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "id is required"])
                return
            }
            let rawMembers = CollectionStore(database: database).members(of: id)
            let ids = rawMembers.map(\.fileID)
            let categoriesByID: [String: String] = (try? await database.queue.read { db in
                guard !ids.isEmpty else { return [:] }
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                let rows = try Row.fetchAll(db, sql: """
                    SELECT file_id, category
                    FROM file_entities
                    WHERE file_id IN (\(placeholders)) AND entity_type = 'doc_type'
                    """, arguments: StatementArguments(ids))
                var map: [String: String] = [:]
                for row in rows {
                    if let fid: String = row["file_id"], let cat: String = row["category"], !cat.isEmpty {
                        map[fid] = cat
                    }
                }
                return map
            }) ?? [:]
            let members = rawMembers.map { m -> [String: Any] in
                let stored = categoriesByID[m.fileID] ?? ""
                let category: String
                if !stored.isEmpty && stored != "other" {
                    category = stored
                } else if let name = m.fileName, let path = m.path {
                    category = SemanticConcepts.classify(fileName: name, path: path, ext: m.ext ?? "").rawValue
                } else {
                    category = "other"
                }
                return [
                    "fileID": m.fileID,
                    "fileName": m.fileName as Any,
                    "path": m.path as Any,
                    "ext": (m.ext ?? "") as Any,
                    "byteSize": m.byteSize,
                    "modifiedAt": m.modifiedAt,
                    "isICloudOffloaded": m.isICloudOffloaded,
                    "category": category,
                    "isAvailable": m.isAvailable
                ]
            }
            sendJSON(connection, object: ["id": id, "items": members])

        case ("GET", "/api/essentials"):
            let proactive = ProactiveEngine(database: database)
            let items = proactive.documentRadar(limit: 40)
                .filter { ["id_proof", "credentials", "bank_doc", "travel"].contains($0.category) }
                .map { item -> [String: Any] in
                    let ext = (item.fileName as NSString).pathExtension.lowercased()
                    let attrs = try? FileManager.default.attributesOfItem(atPath: item.path)
                    let size = (attrs?[.size] as? Int64) ?? 0
                    let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                    return [
                        "fileID": item.fileID,
                        "fileName": item.fileName,
                        "path": item.path,
                        "ext": ext,
                        "byteSize": size,
                        "modifiedAt": mtime,
                        "category": item.category,
                        "printedDate": item.printedDate as Any,
                        "isICloudOffloaded": item.isICloudOffloaded
                    ]
                }
            sendJSON(connection, object: ["files": items])

        case ("GET", "/api/proactive"):
            let proactive = ProactiveEngine(database: database)
            let triage = proactive.inboxTriageSuggestions(limit: 20).map { s -> [String: Any] in
                [
                    "fileID": s.fileID, "fileName": s.fileName, "currentPath": s.currentPath,
                    "category": s.category, "suggestedFolder": s.suggestedFolder, "reason": s.reason
                ]
            }
            let radar = proactive.documentRadar(limit: 25).map { r -> [String: Any] in
                [
                    "fileID": r.fileID, "fileName": r.fileName, "path": r.path,
                    "category": r.category, "printedDate": r.printedDate as Any, "isICloudOffloaded": r.isICloudOffloaded
                ]
            }
            let datedStore = DatedFactStore(database: database)
            let grouped = datedStore.upcomingGrouped(limitPerGroup: 15)
            func serializeFact(_ f: DatedFact) -> [String: Any] {
                let comps = (f.path as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
                let anchors = ["Documents", "Downloads", "Desktop", "Pictures", "Movies", "Music"]
                let friendly: String
                if let idx = comps.firstIndex(where: { anchors.contains($0) }) {
                    friendly = comps[idx...].prefix(3).joined(separator: " › ")
                } else {
                    friendly = comps.suffix(2).joined(separator: " › ")
                }
                return [
                    "id": f.id, "fileID": f.fileID, "fileName": f.fileName,
                    "friendlyLocation": friendly.isEmpty ? "Mac" : friendly,
                    "kind": f.kind.rawValue, "kindLabel": f.kind.label, "date": f.isoDate,
                    "displayDate": f.displayDate, "pageNumber": f.pageNumber as Any,
                    "sentence": f.sentence
                ]
            }
            let comingUp = (grouped.overdue + grouped.next30Days + grouped.later).map(serializeFact)
            sendJSON(connection, object: [
                "triage": triage,
                "radar": radar,
                "comingUp": comingUp,
                "comingUpGroups": [
                    "overdue": grouped.overdue.map(serializeFact),
                    "next30Days": grouped.next30Days.map(serializeFact),
                    "later": grouped.later.map(serializeFact)
                ]
            ])

        case ("POST", "/api/event"):
            guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                  let fileID = obj["fileID"] as? String else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "fileID is required"])
                return
            }
            let query = (obj["query"] as? String) ?? ""
            let actionStr = (obj["action"] as? String) ?? "open"
            let action = PersonalMemoryStore.Action(rawValue: actionStr) ?? .open
            unifiedSearch.memory.record(query: query, fileID: fileID, action: action)
            sendJSON(connection, object: ["ok": true])

        case ("GET", "/api/file/meta"):
            guard let fileID = queryItems.first(where: { $0.name == "id" })?.value else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "id is required"])
                return
            }
            let meta: (String, String, String, String)? = try? await database.queue.read { db in
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                           COALESCE((SELECT category FROM file_entities e WHERE e.file_id = f.id LIMIT 1), 'other') AS category
                    FROM files f WHERE f.id = ? AND f.is_deleted = 0
                    """, arguments: [fileID]) else { return nil }
                return (row["file_name"], row["current_path"], row["ext"], row["category"])
            }
            guard let meta else {
                sendJSON(connection, status: "404 Not Found", object: ["error": "File not found in index"])
                return
            }
            let stored = meta.3
            let category = stored.isEmpty || stored == "other"
                ? SemanticConcepts.classify(fileName: meta.0, path: meta.1, ext: meta.2).rawValue
                : stored
            sendJSON(connection, object: ["fileID": fileID, "category": category])

        case ("GET", "/api/file"):
            guard let fileID = queryItems.first(where: { $0.name == "id" })?.value else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "id is required"])
                return
            }
            await serveFile(fileID: fileID, req: req, queryItems: queryItems, connection: connection)

        default:
            sendJSON(connection, status: "404 Not Found", object: ["error": "Not found"])
        }
    }

    private func serveFile(fileID: String, req: HTTPRequestParser.Request, queryItems: [URLQueryItem], connection: NWConnection) async {
        let inline = queryItems.first(where: { $0.name == "inline" })?.value == "1"
        let sourceQuery = queryItems.first(where: { $0.name == "q" })?.value ?? ""
        if !sourceQuery.isEmpty {
            unifiedSearch.memory.record(query: sourceQuery, fileID: fileID, action: inline ? .preview : .download)
        }
        let record: (name: String, path: String)? = try? await database.queue.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT file_name, current_path FROM files WHERE id = ? AND is_deleted = 0
                """, arguments: [fileID]) else { return nil }
            return (row["file_name"], row["current_path"])
        }
        guard let record else {
            sendJSON(connection, status: "404 Not Found", object: ["error": "File not found in index"])
            return
        }
        let fileURL = URL(fileURLWithPath: record.path)
        if UnifiedSearch.isICloudOffloaded(path: record.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: fileURL)
            sendJSON(connection, status: "202 Accepted", object: [
                "status": "downloading_from_icloud",
                "fileName": record.name,
                "message": "This file is still downloading from iCloud Drive on your Mac."
            ])
            return
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: record.path),
              let totalSize = (attrs[.size] as? NSNumber)?.int64Value,
              let handle = FileHandle(forReadingAtPath: record.path) else {
            sendJSON(connection, status: "404 Not Found", object: ["error": "File unavailable or drive unplugged"])
            return
        }

        let mime = inline ? Self.mimeType(for: record.name) : "application/octet-stream"
        let disposition = AddressPicker.contentDisposition(inline: inline, fileName: record.name)
        var extraHeaders = [
            "Content-Disposition": disposition,
            "Accept-Ranges": "bytes"
        ]

        let range = AddressPicker.parseRange(req.headers["range"], totalSize: totalSize)
        let status: String
        let startOffset: Int64
        let lengthToSend: Int64
        if let range {
            status = "206 Partial Content"
            startOffset = range.lowerBound
            lengthToSend = range.upperBound - range.lowerBound + 1
            extraHeaders["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(totalSize)"
        } else {
            status = "200 OK"
            startOffset = 0
            lengthToSend = totalSize
        }

        var header = "HTTP/1.1 \(status)\r\nContent-Type: \(mime)\r\nContent-Length: \(lengthToSend)\r\nConnection: close\r\n"
        for (k, v) in extraHeaders { header += "\(k): \(v)\r\n" }
        header += "\r\n"

        do {
            try handle.seek(toOffset: UInt64(startOffset))
        } catch {
            try? handle.close()
            sendJSON(connection, status: "500 Internal Server Error", object: ["error": "Could not seek file"])
            return
        }

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] _ in
            self?.streamChunks(handle: handle, remaining: lengthToSend, connection: connection)
        })
    }

    private func streamChunks(handle: FileHandle, remaining: Int64, connection: NWConnection) {
        if remaining <= 0 {
            try? handle.close()
            connection.cancel()
            return
        }
        let chunkSize = Int(min(remaining, 64 * 1024))
        let chunk = (try? handle.read(upToCount: chunkSize)) ?? Data()
        if chunk.isEmpty {
            try? handle.close()
            connection.cancel()
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.streamChunks(handle: handle, remaining: remaining - Int64(chunk.count), connection: connection)
        })
    }

    // MARK: - Helpers

    private func extractBearer(from headers: [String: String]) -> String? {
        guard let auth = headers["authorization"],
              auth.lowercased().hasPrefix("bearer ") else { return nil }
        let token = String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    private func emitJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let line = String(data: data, encoding: .utf8) else { return }
        stdoutLock.lock()
        print(line)
        fflush(stdout)
        stdoutLock.unlock()
    }

    private func sendJSON(_ connection: NWConnection, status: String = "200 OK", object: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        send(connection, status: status, contentType: "application/json", body: data)
    }

    private func send(_ connection: NWConnection, status: String, contentType: String, extraHeaders: [String: String] = [:], body: Data) {
        var header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n"
        for (k, v) in extraHeaders { header += "\(k): \(v)\r\n" }
        header += "\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func renderThumbnailJPEG(path: String, ext: String, maxSide: Int) -> Data? {
        let url = URL(fileURLWithPath: path)
        let cgImage: CGImage?
        if ext == "pdf" {
            guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
            let box = page.bounds(for: .cropBox)
            let scale = min(CGFloat(maxSide) / max(box.width, 1), CGFloat(maxSide) / max(box.height, 1))
            let size = NSSize(width: max(1, box.width * scale), height: max(1, box.height * scale))
            let image = page.thumbnail(of: size, for: .cropBox)
            var rect = NSRect(origin: .zero, size: image.size)
            cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        } else if ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"].contains(ext) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        } else {
            return nil
        }
        guard let cgImage else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func mimeType(for fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic": return "image/heic"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "txt", "md", "swift", "py", "js", "ts", "json", "csv": return "text/plain; charset=utf-8"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        default: return "application/octet-stream"
        }
    }

    private static func loadOrCreateServerID(in supportDir: URL) -> String {
        let url = supportDir.appendingPathComponent("server_id.txt")
        if let existing = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        let id = "dowse-" + UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try? Data(id.utf8).write(to: url, options: .atomic)
        return id
    }

    static func detectAddresses() -> AddressPicker.SelectedAddresses {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return AddressPicker.SelectedAddresses(lan: nil, tailscale: nil)
        }
        defer { freeifaddrs(ifaddr) }
        var infos: [AddressPicker.InterfaceInfo] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                infos.append(.init(name: name, ip: ip, isUp: isUp, isLoopback: isLoopback))
            }
        }
        return AddressPicker.pick(from: infos)
    }
}

@main
struct DowseServerMain {
    static func main() throws {
        let args = CommandLine.arguments
        let defaultSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dowse", isDirectory: true)
        let supportDir: URL
        if let idx = args.firstIndex(of: "--support-dir"), idx + 1 < args.count {
            supportDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
        } else {
            supportDir = defaultSupport
        }
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let dbPath: String
        if let idx = args.firstIndex(of: "--db"), idx + 1 < args.count {
            dbPath = args[idx + 1]
        } else {
            dbPath = supportDir.appendingPathComponent("dowse.sqlite").path
        }
        let port: UInt16
        if let idx = args.firstIndex(of: "--port"), idx + 1 < args.count, let parsed = UInt16(args[idx + 1]) {
            port = parsed
        } else {
            port = 7842
        }
        let managed = args.contains("--managed")
        let inboxDir: URL
        if let idx = args.firstIndex(of: "--inbox-dir"), idx + 1 < args.count {
            inboxDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
        } else {
            inboxDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents/Dowse Inbox", isDirectory: true)
        }

        let tlsIdentity = try TLSIdentity.loadOrCreate(in: supportDir)
        let database = try BrainDatabase(path: dbPath)
        let server = CompanionServer(
            database: database,
            supportDir: supportDir,
            inboxDir: inboxDir,
            port: port,
            tlsIdentity: tlsIdentity,
            managed: managed
        )
        try server.start()
        dispatchMain()
    }
}
