import Foundation
import LocalAuthentication

struct VaultItem: Codable, Identifiable, Equatable {
    var id: String { fileID }
    let fileID: String
    let fileName: String
    let ext: String
    let category: String
    let byteSize: Int64
    let modifiedAt: Double?
    let pinnedAt: Double
    var localFileName: String

    var categoryLabel: String {
        switch category {
        case "id_proof": return "ID Proof"
        case "bank_doc": return "Bank"
        case "credentials": return "Credentials"
        case "travel": return "Travel"
        case "tax_return": return "Tax"
        default: return "Essential"
        }
    }
}

struct VaultSaveFailure: Identifiable, Equatable {
    let file: EssentialFile
    let reason: String
    var id: String { file.fileID }
}

/// Hardware-encrypted offline Essentials Vault on iPhone.
/// Files are saved under `Documents/DowseVault/` with `FileProtectionType.completeUnlessOpen`,
/// excluded from device backups, and strictly gated behind Face ID / Touch ID / device passcode.
@MainActor
final class EssentialsVault: ObservableObject {
    @Published var items: [VaultItem] = []
    @Published var isUnlocked = false
    @Published var isSyncing = false
    @Published var statusText = "Locked · On-device encrypted"
    @Published var perFileStatus: [String: String] = [:]
    @Published var failedSaves: [VaultSaveFailure] = []

    private let vaultDir: URL

    private var manifestURL: URL { vaultDir.appendingPathComponent("manifest.json") }

    init(storageRoot: URL? = nil) {
        if let storageRoot {
            vaultDir = storageRoot
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            vaultDir = docs.appendingPathComponent("DowseVault", isDirectory: true)
        }
        try? FileManager.default.createDirectory(
            at: vaultDir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUnlessOpen]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = vaultDir
        try? dir.setResourceValues(values)
        loadManifest()
        // In case the app was closed while showing the sample files.
        removeSamples()
    }

    func unlock() async {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // Fail closed when no passcode is configured.
            isUnlocked = false
            statusText = "Set a passcode on this iPhone to use the Vault."
            return
        }
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock your offline Essentials Vault"
            )
            isUnlocked = ok
            statusText = ok ? "\(items.count) offline · Encrypted" : "Locked"
        } catch {
            isUnlocked = false
            statusText = "Unlock cancelled"
        }
    }

    func lock() {
        isUnlocked = false
        statusText = "Locked · On-device encrypted"
    }

    func localURL(for item: VaultItem) -> URL? {
        let safe = Self.sanitizeFileName(item.localFileName)
        let url = vaultDir.appendingPathComponent(safe)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Copies ONLY the explicitly selected files into the encrypted Vault (never anything unselected).
    func syncSelected(_ selected: [EssentialFile], from client: DowseCompanionClient) async {
        await syncPicked(selected) { file in
            try await client.downloadFile(fileID: file.fileID, fileName: file.fileName)
        }
    }

    /// Same flow as `syncSelected`, with the download injectable for tests.
    func syncPicked(_ selected: [EssentialFile], download: (EssentialFile) async throws -> URL) async {
        guard !selected.isEmpty else { return }
        isSyncing = true
        defer { isSyncing = false }
        let selectedIDs = Set(selected.map(\.fileID))
        failedSaves.removeAll { selectedIDs.contains($0.file.fileID) }
        var savedCount = 0

        for file in selected {
            perFileStatus[file.fileID] = "Saving"
            if file.isICloudOffloaded == true {
                recordFailure(file, reason: "Still in iCloud on your Mac.")
                continue
            }
            do {
                let tmp = try await download(file)
                try saveLocalFile(tmp, fileID: file.fileID, fileName: file.fileName, category: file.category ?? "other")
                perFileStatus[file.fileID] = "Saved"
                failedSaves.removeAll { $0.file.fileID == file.fileID }
                savedCount += 1
            } catch CompanionClientError.downloadingFromICloud {
                recordFailure(file, reason: "Still in iCloud on your Mac.")
            } catch {
                recordFailure(file, reason: Self.plainReason(for: error))
            }
        }
        if failedSaves.isEmpty {
            statusText = "Saved \(savedCount) of \(selected.count)"
        } else if savedCount == 0 {
            statusText = "Nothing saved"
        } else {
            statusText = "Saved \(savedCount) of \(selected.count) · \(failedSaves.count) failed"
        }
    }

    func retrySave(_ failure: VaultSaveFailure, from client: DowseCompanionClient) async {
        guard !isSyncing else { return }
        await syncSelected([failure.file], from: client)
    }

    private func recordFailure(_ file: EssentialFile, reason: String) {
        perFileStatus[file.fileID] = reason
        failedSaves.removeAll { $0.file.fileID == file.fileID }
        failedSaves.append(VaultSaveFailure(file: file, reason: reason))
    }

    static func plainReason(for error: Error) -> String {
        if let clientError = error as? CompanionClientError {
            switch clientError {
            case .serverError(let code) where code == 404 || code == 410:
                return "This file is no longer on your Mac."
            case .serverError(let code):
                return "Your Mac couldn't send this file (error \(code))."
            case .downloadingFromICloud(let msg):
                return msg
            case .unreachable(let mac):
                return "Can't reach \(mac). It may be asleep or on another network."
            case .accessRemoved:
                return "Pair with your Mac again."
            case .invalidCode(let msg):
                return msg
            case .invalidAddress:
                return "Use a valid local Wi-Fi or Tailscale address."
            case .keychainSaveFailed:
                return "Couldn't save this file on your iPhone."
            }
        }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return "The downloaded file was missing."
            case .fileWriteNoPermission, .fileWriteVolumeReadOnly:
                return "Couldn't write to the Vault on this iPhone."
            default:
                break
            }
        }
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "Couldn't save this file." : message
    }

    /// Used from previews: resolves the real category, never changing an already-saved file's category.
    func saveFromPreview(
        _ sourceURL: URL,
        fileID: String,
        fileName: String,
        knownCategory: String?,
        client: DowseCompanionClient
    ) async throws {
        let known = knownCategory.flatMap { $0.isEmpty || $0 == "other" ? nil : $0 }
        try await saveFromPreview(
            sourceURL,
            fileID: fileID,
            fileName: fileName,
            knownCategory: known,
            categoryFetcher: { try await client.fetchFileCategory(fileID: $0) }
        )
    }

    /// Testable core of preview saving. An already-saved file always keeps its category;
    /// otherwise the real category is preferred over the `"other"` fallback.
    func saveFromPreview(
        _ sourceURL: URL,
        fileID: String,
        fileName: String,
        knownCategory: String?,
        categoryFetcher: (String) async throws -> String
    ) async throws {
        let category: String
        if let existing = items.first(where: { $0.fileID == fileID }) {
            category = existing.category
        } else if let known = knownCategory, !known.isEmpty {
            category = known
        } else if let fetched = try? await categoryFetcher(fileID), !fetched.isEmpty {
            category = fetched
        } else {
            category = "other"
        }
        try saveLocalFile(sourceURL, fileID: fileID, fileName: fileName, category: category)
    }

    /// Saves a single already-downloaded file into the encrypted Vault.
    /// Succeeds only after both the file and manifest are written.
    func saveLocalFile(_ sourceURL: URL, fileID: String, fileName: String, category: String = "other") throws {
        let dir = try vaultDirectory()
        let safe = Self.sanitizeFileName(fileName)
        let dest = dir.appendingPathComponent("\(fileID)_\(safe)")
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: sourceURL, to: dest)
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: dest.path)
            var rvals = URLResourceValues()
            rvals.isExcludedFromBackup = true
            var mutableDest = dest
            try? mutableDest.setResourceValues(rvals)

            let attrs = try FileManager.default.attributesOfItem(atPath: dest.path)
            let size = (attrs[.size] as? Int64) ?? 0
            let ext = (fileName as NSString).pathExtension.lowercased()
            // Never change the category of a file already in the Vault.
            let finalCategory = items.first(where: { $0.fileID == fileID })?.category ?? category
            let item = VaultItem(
                fileID: fileID,
                fileName: fileName,
                ext: ext,
                category: finalCategory,
                byteSize: size,
                modifiedAt: nil,
                pinnedAt: Date().timeIntervalSince1970,
                localFileName: dest.lastPathComponent
            )
            let previous = items
            items.removeAll { $0.fileID == fileID }
            items.append(item)
            do {
                try saveManifest()
            } catch {
                items = previous
                try? FileManager.default.removeItem(at: dest)
                throw error
            }
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
    }

    private func vaultDirectory() throws -> URL {
        if !FileManager.default.fileExists(atPath: vaultDir.path) {
            try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)
        }
        var rvals = URLResourceValues()
        rvals.isExcludedFromBackup = true
        var mutableDir = vaultDir
        try? mutableDir.setResourceValues(rvals)
        return vaultDir
    }

    func remove(item: VaultItem) {
        let dest = vaultDir.appendingPathComponent(Self.sanitizeFileName(item.localFileName))
        try? FileManager.default.removeItem(at: dest)
        items.removeAll { $0.fileID == item.fileID }
        try? saveManifest()
        statusText = "\(items.count) offline · Encrypted"
    }

    /// Clears made-up papers when someone leaves the sample files.
    func removeSamples() {
        for item in items where item.fileID.hasPrefix(SampleMac.idPrefix) { remove(item: item) }
    }

    func removeAll() {
        for item in items {
            let dest = vaultDir.appendingPathComponent(Self.sanitizeFileName(item.localFileName))
            try? FileManager.default.removeItem(at: dest)
        }
        items.removeAll()
        try? saveManifest()
        statusText = "0 offline · Encrypted"
    }

    static func sanitizeFileName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let stripped = last
            .replacingOccurrences(of: "..", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? "file" : String(stripped.prefix(120))
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([VaultItem].self, from: data) else {
            items = []
            return
        }
        items = decoded.filter { localURL(for: $0) != nil }
    }

    private func saveManifest() throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: manifestURL, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
