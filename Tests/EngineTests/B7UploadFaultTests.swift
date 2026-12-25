import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("B7 HTTP Upload & Capture Fault Injection")
struct B7UploadFaultTests {

    private final class TrustSelfSignedDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            if let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    /// Non-blocking line collector backed by `readabilityHandler` so pipe reads never hang.
    private final class PipeLineReader: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var lines: [String] = []
        private let handle: FileHandle

        init(handle: FileHandle) {
            self.handle = handle
            handle.readabilityHandler = { [weak self] fh in
                let data = fh.availableData
                guard !data.isEmpty, let self else { return }
                self.lock.lock()
                self.buffer.append(data)
                while let nl = self.buffer.firstIndex(of: 0x0A) {
                    let lineData = self.buffer.subdata(in: self.buffer.startIndex..<nl)
                    self.buffer.removeSubrange(self.buffer.startIndex...nl)
                    if let line = String(data: lineData, encoding: .utf8) {
                        self.lines.append(line)
                    }
                }
                self.lock.unlock()
            }
        }

        deinit {
            handle.readabilityHandler = nil
        }

        func waitForJSON(timeout: TimeInterval = 10, matching: ([String: Any]) -> Bool) -> [String: Any]? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                lock.lock()
                for line in lines {
                    if let data = line.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       matching(obj) {
                        lock.unlock()
                        return obj
                    }
                }
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.05)
            }
            return nil
        }
    }

    private func findBuiltServerBinary() -> URL? {
        let here = URL(fileURLWithPath: #filePath)
        let repoRoot = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".cache/dowse-11-arm64/debug/dowse-server"),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".cache/dowse-11-x86_64/debug/dowse-server"),
            repoRoot.appendingPathComponent(".build/debug/dowse-server"),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".cache/dowse-newlook/debug/dowse-server")
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func pairAndToken(session: URLSession, port: Int, code: String) async throws -> String {
        var req = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/api/pair")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "deviceName": "B7 Test Phone"])
        let (data, _) = try await session.data(for: req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let token = obj?["token"] as? String else {
            throw NSError(domain: "B7UploadFaultTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "pairing failed: \(String(data: data, encoding: .utf8) ?? "")"])
        }
        return token
    }

    @Test("Real dowse-server handles unwritable inbox retry, concurrent upload, capture move-dedupe, and startup cleanup")
    func serverFaultInjection() async throws {
        guard let serverBin = findBuiltServerBinary() else {
            Issue.record("dowse-server binary not found for B7 HTTP fault injection test")
            return
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-b7-http-\(UUID().uuidString)", isDirectory: true)
        let supportDir = root.appendingPathComponent("support", isDirectory: true)
        let inboxDir = root.appendingPathComponent("inbox", isDirectory: true)
        let movedDir = root.appendingPathComponent("moved", isDirectory: true)
        let dbPath = root.appendingPathComponent("dowse.sqlite")
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inboxDir.path)
            try? FileManager.default.removeItem(at: root)
        }

        // Seed a stale pending row and stale tmp file BEFORE starting server.
        let db = try BrainDatabase(path: dbPath.path)
        let store = ReceivedItemStore(database: db)
        #expect(store.beginPending(uploadID: "stale-pending-1", fileName: "stale.bin", byteSize: 42))
        let staleTmp = supportDir.appendingPathComponent("upload-stale-123.tmp")
        try Data("leftover".utf8).write(to: staleTmp)

        let port = Int.random(in: 19200...19800)
        let proc = Process()
        proc.executableURL = serverBin
        proc.arguments = [
            "--port", "\(port)",
            "--managed",
            "--support-dir", supportDir.path,
            "--inbox-dir", inboxDir.path,
            "--db", dbPath.path
        ]
        let outPipe = Pipe()
        let inPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardInput = inPipe
        proc.standardError = FileHandle.nullDevice
        let reader = PipeLineReader(handle: outPipe.fileHandleForReading)
        try proc.run()
        defer {
            outPipe.fileHandleForReading.readabilityHandler = nil
            if proc.isRunning { proc.terminate() }
        }

        guard reader.waitForJSON(timeout: 10, matching: { ($0["event"] as? String) == "ready" }) != nil else {
            Issue.record("dowse-server did not emit ready event")
            return
        }

        inPipe.fileHandleForWriting.write(Data("{\"cmd\":\"start_pairing\"}\n".utf8))
        guard let pairingObj = reader.waitForJSON(timeout: 5, matching: { ($0["event"] as? String) == "pairing_started" }),
              let pairingCode = pairingObj["code"] as? String else {
            Issue.record("Could not obtain pairing code from dowse-server")
            return
        }

        // Allow startup utility task to clean stale pending row & tmp file.
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: staleTmp.path))
        #expect(store.existing(uploadID: "stale-pending-1") == nil)

        let session = URLSession(configuration: .ephemeral, delegate: TrustSelfSignedDelegate(), delegateQueue: nil)
        let token = try await pairAndToken(session: session, port: port, code: pairingCode)

        // 1. Unwritable inboxDir -> server returns 500, no false duplicate on retry!
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: inboxDir.path)
        var failReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/api/upload?id=retry-id-1&name=note.txt")!)
        failReq.httpMethod = "POST"
        failReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        failReq.httpBody = Data("retry payload".utf8)
        let (_, failResp) = try await session.data(for: failReq)
        let failStatus = (failResp as? HTTPURLResponse)?.statusCode ?? 0
        #expect(failStatus >= 500)
        #expect(store.existingCompleted(uploadID: "retry-id-1") == nil)

        // Restore write permission and retry the EXACT SAME id -> must succeed with duplicate: false.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inboxDir.path)
        let (retryData, retryResp) = try await session.data(for: failReq)
        #expect((retryResp as? HTTPURLResponse)?.statusCode == 200)
        let retryJSON = try JSONSerialization.jsonObject(with: retryData) as? [String: Any]
        #expect((retryJSON?["duplicate"] as? Bool) == false)
        #expect(FileManager.default.fileExists(atPath: inboxDir.appendingPathComponent("note.txt").path))

        // 2. Concurrent identical upload ID -> creates exactly 1 file.
        func sendConcurrent() async throws -> Int {
            var r = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/api/upload?id=conc-id-1&name=twin.txt")!)
            r.httpMethod = "POST"
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.httpBody = Data("same file bytes".utf8)
            let (_, resp) = try await session.data(for: r)
            return (resp as? HTTPURLResponse)?.statusCode ?? 0
        }
        async let s1 = sendConcurrent()
        async let s2 = sendConcurrent()
        let statuses = try await [s1, s2]
        #expect(statuses.contains(200))
        let twinFiles = try FileManager.default.contentsOfDirectory(atPath: inboxDir.path).filter { $0.contains("twin") }
        #expect(twinFiles.count == 1)

        // 3. /api/capture dedupe even after first file is moved out of inboxDir.
        var capReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/api/capture")!)
        capReq.httpMethod = "POST"
        capReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        capReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        capReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "id": "cap-id-1",
            "title": "Sample Clip",
            "url": "https://example.com",
            "text": "Clip body text"
        ])
        let (cap1Data, cap1Resp) = try await session.data(for: capReq)
        #expect((cap1Resp as? HTTPURLResponse)?.statusCode == 200)
        let cap1JSON = try JSONSerialization.jsonObject(with: cap1Data) as? [String: Any]
        guard let capFileName = cap1JSON?["fileName"] as? String else {
            Issue.record("Missing fileName from /api/capture")
            return
        }
        try FileManager.default.moveItem(at: inboxDir.appendingPathComponent(capFileName), to: movedDir.appendingPathComponent(capFileName))

        let (cap2Data, cap2Resp) = try await session.data(for: capReq)
        #expect((cap2Resp as? HTTPURLResponse)?.statusCode == 200)
        let cap2JSON = try JSONSerialization.jsonObject(with: cap2Data) as? [String: Any]
        #expect((cap2JSON?["duplicate"] as? Bool) == true)
        #expect(!FileManager.default.fileExists(atPath: inboxDir.appendingPathComponent(capFileName).path))
    }
}
