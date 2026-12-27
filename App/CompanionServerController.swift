import Foundation
import SwiftUI
import ServiceManagement
import CompanionCore

/// App-wide lifecycle controller for the managed `dowse-server` process.
/// Communicates solely via buffered JSON lines over stdin/stdout (never passes secrets on CLI).
@MainActor
final class CompanionServerController: ObservableObject {
    struct ConnectedDevice: Identifiable, Equatable {
        let id: String
        let name: String
        let type: String
        let lastSeenAt: TimeInterval
        let expiresAt: TimeInterval

        var statusLabel: String {
            let age = Date().timeIntervalSince1970 - lastSeenAt
            if age < 120 { return "Active now" }
            if age < 3600 { return "Last used \(max(1, Int(age / 60))) min ago" }
            if age < 86_400 { return "Last used \(max(1, Int(age / 3600))) hr ago" }
            if age < 172_800 { return "Last used yesterday" }
            let days = Int(age / 86_400)
            return "Last used \(days) days ago"
        }
    }

    enum ServerState: Equatable {
        case stopped
        case starting
        case running
        case portInUse(UInt16)
        case error(String)
    }

    @Published var serverState: ServerState = .stopped
    @Published var port: UInt16 = 7842
    @Published var lanIP: String = ""
    @Published var tailscaleIP: String = ""
    @Published var fingerprintShort: String = ""
    @Published var devices: [ConnectedDevice] = []

    // Active pairing session state
    @Published var isPairing = false
    @Published var pairingURL: String = ""
    @Published var formattedCode: String = ""
    @Published var pairingExpiresAt: TimeInterval = 0
    @Published var pairingLockedOut = false
    @Published var justConnectedDeviceName: String?

    @AppStorage var keepPhoneAccessOn: Bool
    @AppStorage("dowse.allowWifiBrowser") var allowWifiBrowser = false

    var isRunning: Bool { serverState == .running }
    var hasUsableAddress: Bool { !lanIP.isEmpty || !tailscaleIP.isEmpty }
    var connectionSummary: String {
        if !tailscaleIP.isEmpty { return "Anywhere with Tailscale" }
        if !lanIP.isEmpty { return "On this Wi-Fi" }
        return "No network"
    }

    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stdoutBuffer = Data()
    private var crashCount = 0
    private var intentionalStop = false
    private let maxCrashRestarts = 3

    private let serverPath: String?
    private let extraArguments: [String]

    /// The app uses the defaults. Tests give their own settings, server and folders, so real data is never used.
    init(
        settings: UserDefaults = .standard,
        port: UInt16 = 7842,
        serverPath: String? = nil,
        extraArguments: [String] = []
    ) {
        _keepPhoneAccessOn = AppStorage(wrappedValue: false, "dowse.keepPhoneAccessOn", store: settings)
        self.serverPath = serverPath
        self.extraArguments = extraArguments
        self.port = port
    }

    /// Called once when Dowse opens. The saved switch only means something if it is acted on here.
    func startIfKeptOn() {
        if keepPhoneAccessOn { start() }
    }

    func start(port overridePort: UInt16? = nil) {
        if let overridePort { self.port = overridePort }
        if case .running = serverState { return }
        if case .starting = serverState { return }

        guard let binaryPath = serverPath ?? Self.findServerBinary() else {
            serverState = .error("dowse-server binary not found beside app.")
            return
        }

        intentionalStop = false
        serverState = .starting
        stdoutBuffer.removeAll()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = ["--managed", "--port", "\(port)"] + extraArguments

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            Task { @MainActor in
                self?.consumeStdout(chunk)
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            Task { @MainActor in
                self?.handleTermination(status: terminated.terminationStatus)
            }
        }

        do {
            try proc.run()
            process = proc
            stdinPipe = inPipe
            stdoutPipe = outPipe
        } catch {
            serverState = .error(error.localizedDescription)
        }
    }

    func stop() {
        intentionalStop = true
        cancelPairing()
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe?.fileHandleForWriting.close()
        process?.terminate()
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        serverState = .stopped
    }

    func tryNextFreePort() {
        port = port >= 65500 ? 7842 : port + 1
        crashCount = 0
        start(port: port)
    }

    func startPairing() {
        justConnectedDeviceName = nil
        pairingLockedOut = false
        if !isRunning {
            start()
        }
        sendCommand(["cmd": "start_pairing"])
        isPairing = true
    }

    func cancelPairing() {
        isPairing = false
        pairingURL = ""
        formattedCode = ""
        pairingExpiresAt = 0
        pairingLockedOut = false
        if isRunning {
            sendCommand(["cmd": "cancel_pairing"])
        }
    }

    func refreshDevices() {
        if isRunning { sendCommand(["cmd": "list_devices"]) }
    }

    func removeDevice(id: String) {
        sendCommand(["cmd": "remove_device", "id": id])
    }

    func renameDevice(id: String, newName: String) {
        sendCommand(["cmd": "rename_device", "id": id, "name": newName])
    }

    func setAllowWifiBrowser(_ enabled: Bool) {
        allowWifiBrowser = enabled
        if isRunning {
            sendCommand(["cmd": "set_wifi_browser", "enabled": enabled])
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            return false
        }
    }

    var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    private func sendCommand(_ obj: [String: Any]) {
        guard let pipe = stdinPipe,
              let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        var line = data
        line.append(0x0A)
        try? pipe.fileHandleForWriting.write(contentsOf: line)
    }

    private func consumeStdout(_ chunk: Data) {
        stdoutBuffer.append(chunk)
        while let nl = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer[..<nl]
            stdoutBuffer.removeSubrange(...nl)
            guard !lineData.isEmpty else { continue }
            handleEventLine(lineData)
        }
    }

    private func handleEventLine(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let event = (obj["event"] as? String) ?? (obj["status"] as? String) ?? ""

        switch event {
        case "ready":
            serverState = .running
            crashCount = 0
            lanIP = (obj["lanIP"] as? String) ?? ""
            tailscaleIP = (obj["tailscaleIP"] as? String) ?? ""
            fingerprintShort = (obj["fingerprintShort"] as? String) ?? ""
            sendCommand(["cmd": "list_devices"])
            sendCommand(["cmd": "set_wifi_browser", "enabled": allowWifiBrowser])
            if isPairing {
                sendCommand(["cmd": "start_pairing"])
            }
        case "addresses_updated":
            lanIP = (obj["lanIP"] as? String) ?? ""
            tailscaleIP = (obj["tailscaleIP"] as? String) ?? ""
        case "pairing_started":
            pairingURL = (obj["pairingURL"] as? String) ?? ""
            formattedCode = (obj["formattedCode"] as? String) ?? ""
            pairingExpiresAt = (obj["expiresAt"] as? TimeInterval) ?? 0
            fingerprintShort = (obj["fingerprintShort"] as? String) ?? fingerprintShort
            pairingLockedOut = false
            isPairing = true
        case "pairing_cancelled":
            isPairing = false
        case "pairing_locked_out":
            pairingLockedOut = true
            pairingURL = ""
            formattedCode = ""
        case "device_paired":
            if let dev = obj["device"] as? [String: Any] {
                justConnectedDeviceName = (dev["name"] as? String) ?? "Phone"
            }
            isPairing = false
            pairingURL = ""
            formattedCode = ""
            applyDevices(obj["devices"])
        case "devices", "device_removed", "device_renamed", "status":
            applyDevices(obj["devices"])
        case "error":
            let msg = (obj["error"] as? String) ?? "Server error"
            if msg.lowercased().contains("address already in use") {
                serverState = .portInUse(port)
            } else {
                serverState = .error(msg)
            }
        default:
            break
        }
    }

    private func applyDevices(_ raw: Any?) {
        guard let list = raw as? [[String: Any]] else { return }
        devices = list.compactMap { item in
            guard let id = item["id"] as? String,
                  let name = item["name"] as? String else { return nil }
            return ConnectedDevice(
                id: id,
                name: name,
                type: (item["type"] as? String) ?? "phone",
                lastSeenAt: (item["lastSeenAt"] as? TimeInterval) ?? 0,
                expiresAt: (item["expiresAt"] as? TimeInterval) ?? 0
            )
        }
    }

    private func handleTermination(status: Int32) {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        process = nil
        stdinPipe = nil
        stdoutPipe = nil

        if intentionalStop {
            serverState = .stopped
            return
        }
        if case .portInUse = serverState { return }

        crashCount += 1
        if crashCount <= maxCrashRestarts {
            serverState = .starting
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800 * crashCount))
                guard !self.intentionalStop else { return }
                self.start()
            }
        } else {
            serverState = .error("Phone access stopped unexpectedly (exit \(status)).")
        }
    }

    private static func findServerBinary() -> String? {
        let candidates: [String?] = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("dowse-server").path(percentEncoded: false),
            "/Applications/Dowse.app/Contents/MacOS/dowse-server",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/dowse-build/debug/dowse-server").path(percentEncoded: false)
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
