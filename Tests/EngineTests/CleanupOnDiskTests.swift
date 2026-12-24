import Testing
@testable import Engine

@Suite("Clean Up only offers files that are still there")
struct CleanupOnDiskTests {
    private func file(_ path: String) -> CleanupAnalyzer.CleanupFile {
        CleanupAnalyzer.CleanupFile(id: path, path: path, fileName: path, byteSize: 100, modifiedAt: 0)
    }

    @Test func aGroupWithOneCopyLeftIsNotOffered() {
        let findings = CleanupAnalyzer.Findings(
            duplicateGroups: [
                .init(sha256: "a", files: [file("/a1"), file("/a2")], reclaimableBytes: 100),
                .init(sha256: "b", files: [file("/b1"), file("/b2"), file("/b3")], reclaimableBytes: 200),
            ],
            redundantInstallers: [file("/gone.dmg"), file("/here.dmg")],
            oldScreenshots: [file("/gone.png")]
        )
        let gone: Set = ["/a1", "/b1", "/gone.dmg", "/gone.png"]
        let left = findings.onDiskOnly { !gone.contains($0) }
        #expect(left.duplicateGroups.map(\.sha256) == ["b"])
        #expect(left.duplicateGroups[0].files.map(\.path) == ["/b2", "/b3"])
        #expect(left.redundantInstallers.map(\.path) == ["/here.dmg"])
        #expect(left.oldScreenshots.isEmpty)
        #expect(left.duplicateGroups[0].reclaimableBytes <= 100)
    }
}
