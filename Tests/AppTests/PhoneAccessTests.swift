import Foundation
import Testing
@testable import App

@Suite("Phone access when Dowse opens")
@MainActor
struct PhoneAccessTests {
    /// Its own settings and a stand-in server that says it is ready and stops when Dowse closes the pipe.
    private func withController(
        keptOn: Bool?,
        _ body: @MainActor (CompanionServerController) async throws -> Void
    ) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "dowse-tests-\(UUID().uuidString)"
        let settings = try #require(UserDefaults(suiteName: suite))
        defer {
            settings.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        if let keptOn { settings.set(keptOn, forKey: "dowse.keepPhoneAccessOn") }

        let server = folder.appendingPathComponent("server.sh")
        try "#!/bin/sh\necho '{\"event\":\"ready\"}'\ncat > /dev/null\n".write(to: server, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)

        let controller = CompanionServerController(settings: settings, port: 18943, serverPath: server.path)
        defer { controller.stop() }
        try await body(controller)
    }

    @Test("Phone access comes back when it was left on")
    func startsWhenKeptOn() async throws {
        try await withController(keptOn: true) { controller in
            controller.startIfKeptOn()
            for _ in 0..<100 where !controller.isRunning {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(controller.isRunning)
        }
    }

    @Test("Phone access stays off when it was off or never chosen", arguments: [false, nil])
    func staysOff(keptOn: Bool?) async throws {
        try await withController(keptOn: keptOn) { controller in
            controller.startIfKeptOn()
            #expect(controller.serverState == .stopped)
        }
    }
}
