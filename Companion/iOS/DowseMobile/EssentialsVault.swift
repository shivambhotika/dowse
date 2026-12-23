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

    private static let vaultDir: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var dir = docs.appendingPathComponent("DowseVault", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUnlessOpen]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }()

    private static let manifestURL: URL = vaultDir.appendingPathComponent("manifest.json")

    init() {
        loadManifest()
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
        let url = Self.vaultDir.appendingPathComponent(safe)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Copies ONLY the explicitly selected files into the encrypted Vault (never anything unselected).
    func syncSelected(_ selected: [EssentialFile], from client: DowseCompanionClient) async {
        guard !selected.isEmpty else { return }
        isSyncing = true
        defer { isSyncing = false }
        var savedCount = 0
        for file in selected {
            if file.isICloudOffloaded == true {
                perFileStatus[file.fileID] = "In iCloud"
                continue
            }
            perFileStatus[file.fileID] = "Saving"
            do {
                let tmp = try await client.downloadFile(fileID: file.fileID, fileName: file.fileName)
                try saveLocalFile(tmp, fileID: file.fileID, fileName: file.fileName, category: file.category ?? "other")
                perFileStatus[file.fileID] = "Saved"
                savedCount += 1
            } catch CompanionClientError.downloadingFromICloud {
                perFileStatus[file.fileID] = "In iCloud"
            } catch {
                perFileStatus[file.fileID] = "Couldn't save"
            }
        }
        statusText = savedCount == 0 ? "Nothing saved" : "Saved \(savedCount) of \(selected.count)"
    }

    /// Saves a single already-downloaded file into the encrypted Vault.
    func saveLocalFile(_ sourceURL: URL, fileID: String, fileName: String, category: String = "other") throws {
        let vaultDir = try vaultDirectory()
        let safe = Self.sanitizeFileName(fileName)
        let dest = vaultDir.appendingPathComponent("\(fileID)_\(safe)")
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let size = (attrs[.size] as? Int64) ?? 0
        try FileManager.default.copyItem(at: sourceURL, to: dest)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: dest.path)
        var rvals = URLResourceValues()
        rvals.isExcludedFromBackup = true
        var mutableDest = dest
        try? mutableDest.setResourceValues(rvals)

        let ext = (fileName as NSString).pathExtension.lowercased()
        let item = VaultItem(
            fileID: fileID,
            fileName: fileName,
            ext: ext,
            category: category,
            byteSize: size,
            modifiedAt: nil,
            pinnedAt: Date().timeIntervalSince1970,
            localFileName: dest.lastPathComponent
        )
        items.removeAll { $0.fileID == fileID }
        items.append(item)
        saveManifest()
    }

    private func vaultDirectory() throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DowseVault", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var rvals = URLResourceValues()
        rvals.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(rvals)
        return dir
    }

    func syncEssentials(from client: DowseCompanionClient) async {
        isSyncing = true
        statusText = "Syncing from Mac…"
        defer { isSyncing = false }

        let essentials: [EssentialFile]
        do {
            essentials = try await client.fetchEssentials()
        } catch {
            statusText = "Mac unreachable (offline cache ready)"
            return
        }
        var synced = 0
        var skippedICloud = 0
        var failed = 0
        for entry in essentials {
            if entry.isICloudOffloaded == true {
                skippedICloud += 1
                continue
            }
            let incomingSize = entry.byteSize ?? 0
            let incomingMod = entry.modifiedAt ?? 0
            if let existing = items.first(where: { $0.fileID == entry.fileID }),
               existing.byteSize == incomingSize,
               (existing.modifiedAt ?? 0) == incomingMod,
               localURL(for: existing) != nil {
                synced += 1
                continue
            }
            var tempURL: URL?
            do {
                let downloaded = try await client.downloadFile(fileID: entry.fileID, fileName: entry.fileName)
                tempURL = downloaded
                let safeLocal = Self.sanitizeFileName("\(entry.fileID)-\(entry.fileName)")
                let dest = Self.vaultDir.appendingPathComponent(safeLocal)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: downloaded, to: dest)
                tempURL = nil
                try FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUnlessOpen],
                    ofItemAtPath: dest.path
                )
                let item = VaultItem(
                    fileID: entry.fileID,
                    fileName: entry.fileName,
                    ext: entry.ext ?? "",
                    category: entry.category ?? "other",
                    byteSize: incomingSize,
                    modifiedAt: incomingMod > 0 ? incomingMod : nil,
                    pinnedAt: Date().timeIntervalSince1970,
                    localFileName: safeLocal
                )
                items.removeAll { $0.fileID == entry.fileID }
                items.append(item)
                synced += 1
            } catch {
                if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
                failed += 1
            }
        }
        saveManifest()
        var parts = ["\(synced) saved"]
        if skippedICloud > 0 { parts.append("\(skippedICloud) in iCloud") }
        if failed > 0 { parts.append("\(failed) failed") }
        statusText = parts.joined(separator: " · ")
    }

    func remove(item: VaultItem) {
        let dest = Self.vaultDir.appendingPathComponent(Self.sanitizeFileName(item.localFileName))
        try? FileManager.default.removeItem(at: dest)
        items.removeAll { $0.fileID == item.fileID }
        saveManifest()
        statusText = "\(items.count) offline · Encrypted"
    }

    func removeAll() {
        for item in items {
            let dest = Self.vaultDir.appendingPathComponent(Self.sanitizeFileName(item.localFileName))
            try? FileManager.default.removeItem(at: dest)
        }
        items.removeAll()
        saveManifest()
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
        guard let data = try? Data(contentsOf: Self.manifestURL),
              let decoded = try? JSONDecoder().decode([VaultItem].self, from: data) else {
            items = []
            return
        }
        items = decoded.filter { localURL(for: $0) != nil }
    }

    private func saveManifest() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: Self.manifestURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
    }
}
