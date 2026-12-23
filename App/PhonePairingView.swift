import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
import CompanionCore
import DesignSystem

/// Shared Phone Pairing UI reused by both Settings > Phone and First Run Step 4.
struct PhonePairingView: View {
    @ObservedObject var controller: CompanionServerController
    var compactForOnboarding: Bool = false
    var onDone: (() -> Void)? = nil

    @State private var showManualCode = false
    @State private var showAdvanced = false
    @State private var devicePendingRemoval: CompanionServerController.ConnectedDevice?
    @State private var devicePendingRename: CompanionServerController.ConnectedDevice?
    @State private var renameDraft = ""
    @State private var now = Date()
    @State private var launchAtLogin = false
    @State private var statusNote: String?

    private var secondsLeft: Int {
        max(0, Int(controller.pairingExpiresAt - now.timeIntervalSince1970))
    }

    private var isExpired: Bool {
        controller.isPairing && controller.pairingExpiresAt > 0 && secondsLeft == 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let connectedName = controller.justConnectedDeviceName {
                    connectedView(deviceName: connectedName)
                } else if controller.isPairing {
                    pairingView
                } else if controller.devices.isEmpty {
                    emptyView
                } else {
                    connectedDevicesView
                }

                if case .portInUse(let port) = controller.serverState {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Port \(port) is already used by another app.")
                            .font(.system(size: 12))
                        Spacer()
                        Button("Use Port \(port + 1)") { controller.tryNextFreePort() }
                            .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                } else if case .error(let message) = controller.serverState {
                    HStack(spacing: 10) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                        Text(message).font(.system(size: 12))
                        Spacer()
                        Button("Retry") { controller.start() }.controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                if !compactForOnboarding {
                    advancedSection
                }
            }
            .padding(compactForOnboarding ? 4 : 20)
        }
        .background(compactForOnboarding ? Color.clear : DesignSystem.canvas)
        .task(id: controller.isPairing) {
            guard controller.isPairing else { return }
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onAppear {
            launchAtLogin = controller.isLaunchAtLoginEnabled
            controller.refreshDevices()
        }
        .onKeyPress(.escape) {
            if controller.isPairing {
                controller.cancelPairing()
                return .handled
            }
            return .ignored
        }
        .confirmationDialog(
            "Remove \(devicePendingRemoval?.name ?? "this phone")?",
            isPresented: Binding(get: { devicePendingRemoval != nil }, set: { if !$0 { devicePendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let dev = devicePendingRemoval {
                    controller.removeDevice(id: dev.id)
                }
                devicePendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { devicePendingRemoval = nil }
        } message: {
            Text("This phone will lose access. Files already saved in its Vault stay on the phone.")
        }
        .alert("Rename phone", isPresented: Binding(get: { devicePendingRename != nil }, set: { if !$0 { devicePendingRename = nil } })) {
            TextField("Phone name", text: $renameDraft)
            Button("Save") {
                if let dev = devicePendingRename {
                    controller.renameDevice(id: dev.id, newName: renameDraft)
                }
                devicePendingRename = nil
            }
            Button("Cancel", role: .cancel) { devicePendingRename = nil }
        }
    }

    private var emptyView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Use Dowse on your phone")
                .font(DesignSystem.windowTitleFont)
            Text("Search your Mac, ask cited questions, and keep important files handy over encrypted local HTTPS.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Connect a Phone") {
                controller.startPairing()
            }
            .buttonStyle(DesignSystem.PrimaryButtonStyle())
            .controlSize(.large)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DesignSystem.hairline))
    }

    private var pairingView: some View {
        VStack(alignment: .center, spacing: 14) {
            if !controller.hasUsableAddress && controller.isRunning {
                VStack(spacing: 8) {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("Connect this Mac to Wi-Fi to pair a phone.")
                        .font(.system(size: 14, weight: .medium))
                }
                .frame(height: 220)
            } else if controller.pairingLockedOut {
                VStack(spacing: 10) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.orange)
                    Text("Too many attempts. Create a new code.")
                        .font(.system(size: 14, weight: .medium))
                    Button("Create New Code") { controller.startPairing() }
                        .buttonStyle(DesignSystem.PrimaryButtonStyle())
                }
                .frame(height: 220)
            } else if let qrImage = Self.makeQRCode(from: controller.pairingURL), !controller.pairingURL.isEmpty {
                ZStack {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 220, height: 220)
                        .padding(14)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .opacity(isExpired ? 0.25 : 1.0)
                    if isExpired {
                        Button("Create New Code") { controller.startPairing() }
                            .buttonStyle(DesignSystem.PrimaryButtonStyle())
                    }
                }
                Text("Scan with the Dowse app or your phone's camera.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                if !isExpired && controller.pairingExpiresAt > 0 {
                    let mins = secondsLeft / 60
                    let secs = secondsLeft % 60
                    Text(String(format: "Code expires in %d:%02d", mins, secs))
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(.tertiary)
                }
            } else {
                ProgressView("Preparing secure pairing code…")
                    .frame(height: 220)
            }

            if !controller.pairingLockedOut && !controller.formattedCode.isEmpty {
                DisclosureGroup("Can't scan?", isExpanded: $showManualCode) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(controller.formattedCode)
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundStyle(DesignSystem.accentText)
                            .textSelection(.enabled)
                        Text("Address: \(controller.lanIP.isEmpty ? controller.tailscaleIP : controller.lanIP):\(controller.port)")
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(.secondary)
                        Text("Fingerprint: \(controller.fingerprintShort)")
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .frame(maxWidth: 360)
            }

            HStack {
                Button("Cancel") { controller.cancelPairing() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DesignSystem.hairline))
    }

    private func connectedView(deviceName: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.green)
            Text("\(deviceName) is connected")
                .font(.system(size: 16, weight: .semibold))
            Button("Done") {
                controller.justConnectedDeviceName = nil
                onDone?()
            }
            .buttonStyle(DesignSystem.PrimaryButtonStyle())
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background(Color.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.green.opacity(0.35)))
    }

    private var connectedDevicesView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Phones")
                        .font(DesignSystem.windowTitleFont)
                    Text(controller.isRunning ? controller.connectionSummary : "Phone access is off")
                        .font(.system(size: 12))
                        .foregroundStyle(controller.isRunning ? .green : .secondary)
                }
                Spacer()
                Button("Connect a Phone") { controller.startPairing() }
                    .buttonStyle(DesignSystem.PrimaryButtonStyle())
            }

            GroupBox {
                VStack(spacing: 0) {
                    ForEach(Array(controller.devices.enumerated()), id: \.element.id) { idx, device in
                        if idx > 0 { Divider() }
                        HStack {
                            Image(systemName: device.type.lowercased().contains("android") ? "smartphone" : "iphone")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .font(.system(size: 13, weight: .medium))
                                Text(device.statusLabel)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Rename") {
                                renameDraft = device.name
                                devicePendingRename = device
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            Button("Remove") {
                                devicePendingRemoval = device
                            }
                            .controlSize(.small)
                            .foregroundStyle(.red)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                    }
                }
            }
        }
    }

    private var advancedSection: some View {
        DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Keep phone access on", isOn: Binding(
                    get: { controller.keepPhoneAccessOn },
                    set: { enabled in
                        controller.keepPhoneAccessOn = enabled
                        if enabled { controller.start() } else { controller.stop() }
                    }
                ))
                Toggle("Open Dowse at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { enabled in
                        if controller.setLaunchAtLogin(enabled) {
                            launchAtLogin = enabled
                            statusNote = nil
                        } else {
                            statusNote = "Login item permission was denied in System Settings."
                        }
                    }
                ))
                Toggle("Allow phone browsers on Wi-Fi", isOn: Binding(
                    get: { controller.allowWifiBrowser },
                    set: { controller.setAllowWifiBrowser($0) }
                ))
                Text("This connection isn't encrypted. Use it only on a network you trust.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Divider()
                HStack {
                    Text("Port")
                    Spacer()
                    Text("\(controller.port)").font(DesignSystem.monoFont)
                }
                if !controller.lanIP.isEmpty {
                    HStack {
                        Text("Wi-Fi address")
                        Spacer()
                        Text("https://\(controller.lanIP):\(controller.port)").font(DesignSystem.monoFont).textSelection(.enabled)
                    }
                }
                if !controller.tailscaleIP.isEmpty {
                    HStack {
                        Text("Tailscale address")
                        Spacer()
                        Text("https://\(controller.tailscaleIP):\(controller.port)").font(DesignSystem.monoFont).textSelection(.enabled)
                    }
                }
                if !controller.fingerprintShort.isEmpty {
                    HStack {
                        Text("Fingerprint")
                        Spacer()
                        Text(controller.fingerprintShort).font(DesignSystem.monoFont).textSelection(.enabled)
                    }
                }
                if let statusNote {
                    Text(statusNote).font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            .padding(.top, 8)
            .font(.system(size: 12))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
    }

    static func makeQRCode(from string: String) -> NSImage? {
        guard !string.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
