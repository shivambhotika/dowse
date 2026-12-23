import Foundation
import Testing
@testable import Engine

@Suite("Phase 5 Safer Cleanup")
struct Phase5SaferCleanupTests {
    @Test("Verdict rules protect sensitive files, only copies, and explain installers with domain only")
    func verdictRules() {
        #expect(CleanupSafety.explain(fileName: "Passport.pdf", kind: "duplicate", hasOtherExactCopy: true).verdict == .keep)
        #expect(CleanupSafety.explain(fileName: "1Password-Kit.pdf", kind: "duplicate", hasOtherExactCopy: true).verdict == .keep)
        #expect(CleanupSafety.explain(fileName: "notes.txt", kind: "duplicate", hasOtherExactCopy: false).verdict == .keep)
        #expect(CleanupSafety.explain(fileName: "notes.txt", kind: "duplicate", hasOtherExactCopy: true).verdict == .safeToRemove)

        let inst = CleanupSafety.explain(
            fileName: "App.dmg",
            kind: "installer",
            hasOtherExactCopy: false,
            isAppInstalled: true,
            sourceURL: "https://example.com/downloads/App.dmg?secret=123"
        )
        #expect(inst.verdict == .safeToRemove)
        #expect(inst.sourceDomain == "example.com")
        #expect(inst.reason.contains("example.com"))
        #expect(!inst.reason.contains("secret=123"))

        #expect(CleanupSafety.explain(fileName: "Screenshot 2024-01-01.png", kind: "screenshot", hasOtherExactCopy: false).verdict == .lookFirst)
        #expect(CleanupSafety.explain(fileName: "App.dmg", kind: "installer", hasOtherExactCopy: false, isAppInstalled: true, isProtected: true).verdict == .keep)
    }

    @Test("Hard links do not double-count reclaimable bytes")
    func hardLinkSpaceSavings() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-hl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let a = dir.appendingPathComponent("a.bin")
        let b = dir.appendingPathComponent("b.bin")
        let c = dir.appendingPathComponent("c.bin")
        try Data(repeating: 1, count: 1024).write(to: a)
        try FileManager.default.linkItem(at: a, to: b)
        try Data(repeating: 2, count: 2048).write(to: c)

        #expect(CleanupSafety.areHardLinked(a.path, b.path))
        #expect(!CleanupSafety.areHardLinked(a.path, c.path))

        let saved = CleanupSafety.reclaimableBytes(keptPath: a.path, candidatePaths: [(b.path, 1024), (c.path, 2048)])
        #expect(saved == 2048)
    }

    @Test("Protected folders handle nesting and symlinks without matching sibling prefixes")
    func protectedFoldersAndSymlinks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-pf-\(UUID().uuidString)")
        let realProtected = dir.appendingPathComponent("Safe/Nested")
        let sibling = dir.appendingPathComponent("Safe2")
        let link = dir.appendingPathComponent("alias-to-safe")
        try FileManager.default.createDirectory(at: realProtected, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir.appendingPathComponent("Safe"))
        defer { try? FileManager.default.removeItem(at: dir) }

        let protected = [dir.appendingPathComponent("Safe").path]
        #expect(CleanupSafety.isProtected(path: realProtected.appendingPathComponent("doc.pdf").path, protectedFolders: protected))
        #expect(CleanupSafety.isProtected(path: link.appendingPathComponent("Nested/doc.pdf").path, protectedFolders: protected))
        #expect(!CleanupSafety.isProtected(path: sibling.appendingPathComponent("doc.pdf").path, protectedFolders: protected))
    }

    @Test("3-day cooldown and undo learning persist in BrainDatabase")
    func cooldownAndUndoLearning() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-cd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try BrainDatabase(path: dir.appendingPathComponent("brain.sqlite").path)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let twoDaysAgo = now.timeIntervalSince1970 - 2 * 86_400
        let fiveDaysAgo = now.timeIntervalSince1970 - 5 * 86_400
        #expect(CleanupSafety.isWithinCooldown(addedAt: twoDaysAgo, cooldownDays: 3, now: now))
        #expect(!CleanupSafety.isWithinCooldown(addedAt: fiveDaysAgo, cooldownDays: 3, now: now))
        #expect(!CleanupSafety.isWithinCooldown(addedAt: twoDaysAgo, cooldownDays: 0, now: now))

        #expect(SafetySettingsStore.cooldownDays(database: db) == 3)
        SafetySettingsStore.recordUndoneSuggestedMove(fileID: "f1", destinationFolder: "/Docs/Finance", database: db)
        #expect(SafetySettingsStore.undoneSuggestedMoves(database: db).contains("f1|/Docs/Finance"))
        SafetySettingsStore.resetSuggestions(database: db)
        #expect(SafetySettingsStore.undoneSuggestedMoves(database: db).isEmpty)
    }
}
