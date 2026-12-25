import SwiftUI
import AVFoundation
import VisionKit

/// Welcome, QR Scanner, and two-step Manual Pairing flow.
struct PairingWelcomeView: View {
    @ObservedObject var client: DowseCompanionClient
    @State private var showScanner = false
    @State private var showManual = false
    @State private var pendingQR: ParsedPairingURL?
    @State private var isConnecting = false
    @State private var errorText: String?

    private var scannerSupported: Bool {
        DataScannerViewController.isSupported
    }

    @State private var cameraDenied = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer()
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 46, weight: .light))
                    .foregroundStyle(MobileTheme.oreText)
                    .accessibilityHidden(true)

                Text("Find anything on your Mac, from your phone.")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                VStack(spacing: 6) {
                    Label("Dowse on your Mac › Settings › Phone", systemImage: "laptopcomputer")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                Spacer()

                VStack(spacing: 12) {
                    Button(scannerSupported ? "Scan QR Code" : "Enter Code Instead") {
                        if scannerSupported {
                            requestCameraAndScan()
                        } else {
                            showManual = true
                        }
                    }
                    .buttonStyle(PrimaryGoldButtonStyle())
                    .disabled(isConnecting)

                    if cameraDenied {
                        VStack(spacing: 6) {
                            Text("Camera access is turned off. Allow it in Settings to scan the QR code.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .frame(minHeight: 44)
                            .foregroundStyle(MobileTheme.oreText)
                        }
                    }

                    if scannerSupported {
                        Button("Enter Code Instead") {
                            showManual = true
                        }
                        .frame(minHeight: 44)
                        .foregroundStyle(MobileTheme.oreText)
                    }

                    Button("Try with Sample Files") { client.startSample() }
                        .frame(minHeight: 44)
                        .foregroundStyle(MobileTheme.oreText)
                        .disabled(isConnecting)
                }
                .padding(.horizontal)
                .padding(.bottom, 16)
            }
            .navigationTitle("Dowse")
            .sheet(isPresented: $showScanner) {
                QRScannerSheet(
                    onValidQR: { qr in
                        showScanner = false
                        pendingQR = qr
                    },
                    onEnterCode: {
                        showScanner = false
                        showManual = true
                    }
                )
            }
            .sensoryFeedback(.impact(weight: .light), trigger: pendingQR != nil) { _, newValue in newValue }
            .sensoryFeedback(.success, trigger: client.isPaired) { _, newValue in newValue }
            .sheet(isPresented: $showManual) {
                ManualPairingSheet(client: client)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    let status = AVCaptureDevice.authorizationStatus(for: .video)
                    cameraDenied = (status == .denied || status == .restricted)
                }
            }
            .confirmationDialog(
                "Connect to \(pendingQR?.macName ?? "Mac")?",
                isPresented: Binding(get: { pendingQR != nil }, set: { if !$0 { pendingQR = nil } }),
                titleVisibility: .visible
            ) {
                Button("Connect") {
                    guard let qr = pendingQR else { return }
                    pendingQR = nil
                    connect(with: qr)
                }
                Button("Cancel", role: .cancel) { pendingQR = nil }
            }
        }
    }

    private func requestCameraAndScan() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraDenied = false
            showScanner = true
        case .notDetermined:
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                cameraDenied = !granted
                if granted { showScanner = true }
            }
        case .denied, .restricted:
            cameraDenied = true
        @unknown default:
            showManual = true
        }
    }

    private func connect(with qr: ParsedPairingURL) {
        isConnecting = true
        errorText = nil
        Task {
            do {
                try await client.pair(using: qr)
            } catch {
                errorText = error.localizedDescription
            }
            isConnecting = false
        }
    }
}

/// Two-step manual pairing: probes the Mac's fingerprint FIRST without sending the code,
/// asks "Does this match your Mac?", and only then sends the 6-digit code pinned to it.
struct ManualPairingSheet: View {
    @ObservedObject var client: DowseCompanionClient
    @Environment(\.dismiss) private var dismiss

    @State private var address = ""
    @State private var code = ""
    @State private var probedFingerprint: String?
    @State private var isWorking = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                if let fp = probedFingerprint {
                    Section("Confirm your Mac") {
                        Text("Check this code under “Can't scan?” on your Mac:")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(DowseCompanionClient.formatShortFingerprint(fp))
                            .font(.system(.title3, design: .monospaced).bold())
                            .foregroundStyle(MobileTheme.oreText)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 8)
                        Text("Does this match your Mac?")
                            .font(.headline)
                    }
                    Section {
                        Button("Yes, It Matches") {
                            submitCode(fingerprint: fp)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(MobileTheme.oreText)
                        .disabled(isWorking)
                        Button("Cancel", role: .cancel) {
                            probedFingerprint = nil
                        }
                    }
                } else {
                    Section("Mac address and code") {
                        TextField("192.168.1.10:7842", text: $address)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        TextField("6-digit code", text: $code)
                            .keyboardType(.numberPad)
                            .font(.system(.body, design: .monospaced))
                    }
                    if let errorText {
                        Section {
                            Text(errorText)
                                .foregroundStyle(.red)
                                .font(.footnote)
                        }
                    }
                    Section {
                        Button(isWorking ? "Checking Mac…" : "Continue") {
                            probeFingerprint()
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(MobileTheme.oreText)
                        .disabled(isWorking || address.trimmingCharacters(in: .whitespaces).isEmpty || code.filter(\.isNumber).count < 6)
                    }
                }
            }
            .navigationTitle("Enter Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func probeFingerprint() {
        isWorking = true
        errorText = nil
        Task {
            do {
                let fp = try await client.fetchServerFingerprint(for: address)
                probedFingerprint = fp
            } catch {
                errorText = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func submitCode(fingerprint: String) {
        isWorking = true
        errorText = nil
        Task {
            do {
                try await client.pair(code: code, confirmedFingerprint: fingerprint)
                dismiss()
            } catch {
                errorText = error.localizedDescription
                probedFingerprint = nil
            }
            isWorking = false
        }
    }
}

struct QRScannerSheet: View {
    let onValidQR: (ParsedPairingURL) -> Void
    let onEnterCode: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var wrongQR = false

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                VisionQRScannerRepresentable(
                    onPayload: { payload in
                        if let url = URL(string: payload), let qr = ParsedPairingURL.parse(url) {
                            wrongQR = false
                            onValidQR(qr)
                        } else {
                            wrongQR = true
                        }
                    }
                )
                .ignoresSafeArea()

                VStack(spacing: 12) {
                    if wrongQR {
                        Text("That isn't a Dowse code")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.thinMaterial, in: Capsule())
                    }
                    Button("Enter Code Instead", action: onEnterCode)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .padding(.bottom, 36)
            }
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

struct VisionQRScannerRepresentable: UIViewControllerRepresentable {
    let onPayload: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPayload: onPayload) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onPayload: (String) -> Void
        init(onPayload: @escaping (String) -> Void) { self.onPayload = onPayload }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let payload = barcode.payloadStringValue {
                    onPayload(payload)
                    return
                }
            }
        }
    }
}
