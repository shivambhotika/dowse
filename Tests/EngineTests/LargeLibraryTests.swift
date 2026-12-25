import Foundation
import GRDB
import Testing
@testable import Engine

/// Dowse 1.1.0 became slow on a real library of 114,000 files. These tests use 40,000 made-up rows:
/// enough to show the problem, without slowing the speed tests that run at the same time.
@Suite("Large library", .serialized)
struct LargeLibraryTests {
    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-large-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private func fill(_ database: BrainDatabase, files: Int) throws {
        try database.queue.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO volumes (volume_uuid, label, is_mounted, last_seen_at) VALUES ('vol1', 'Test', 1, 0)")
            try db.execute(sql: """
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(files))
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                SELECT 'f' || i, i, 'vol1', '/made-up/folder-' || (i % 900) || '/file-' || i || '.txt', 'file-' || i || '.txt', 'txt', 100, 100, i, 0 FROM n
                """)
        }
    }

    private func milliseconds(_ work: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    @Test("Saving one file does not read the whole library, and reads do not wait for writes")
    func staysFast() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try BrainDatabase(path: folder.appendingPathComponent("test.sqlite").path)
        try fill(database, files: 40_000)
        let store = FileIdentityStore(database: database)

        let wholeTable = try milliseconds {
            let rows = try database.queue.read { try Row.fetchAll($0, sql: "SELECT * FROM files WHERE is_deleted = 0") }
            #expect(rows.map(FileRecord.init(row:)).count == 40_000)
        }
        var files: [URL] = []
        for i in 0..<20 {
            let url = folder.appendingPathComponent("new-\(i).txt")
            try "hello \(i)".write(to: url, atomically: true, encoding: .utf8)
            files.append(url)
        }
        let perFile = try milliseconds { for url in files { try store.registerFile(at: url) } } / Double(files.count)
        print("LARGE LIBRARY: reading every row \(Int(wholeTable)) ms, saving one file \(perFile) ms")
        #expect(perFile < wholeTable / 5)

        // A screen reads while background work holds a write open for one second.
        let writing = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try? database.write { db in
                try db.execute(sql: "UPDATE files SET byte_size = 101 WHERE id = 'f1'")
                writing.signal()
                Thread.sleep(forTimeInterval: 1)
            }
            finished.signal()
        }
        writing.wait()
        let read = try milliseconds {
            _ = try database.queue.read { try Int.fetchOne($0, sql: "SELECT byte_size FROM files WHERE id = 'f2'") }
        }
        finished.wait()
        print("LARGE LIBRARY: read during a one-second write \(read) ms")
        #expect(read < 500)

        // A long queue must not slow down adding to it.
        let queue = JobQueue(database: database)
        let jobs = (1...20_000).map { (payload: ["path": "/made-up/\($0)"], priority: 10) }
        let adding = try milliseconds { try queue.enqueueAll(type: .indexFile, jobs) }
        print("LARGE LIBRARY: queueing 20,000 files \(Int(adding)) ms")
        #expect(try queue.livePathsToIndex().count == 20_000)
    }

    @Test("A second scan skips files that were read and did not change")
    func rescanSkipsUnchanged() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["same", "edited", "resized"] {
            try name.write(to: folder.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        }
        let database = try BrainDatabase.inMemory()
        let store = FileIdentityStore(database: database)
        let coordinator = IndexingCoordinator(database: database, identityStore: store, throttleProbe: .system(), exclusions: ExclusionRules(directoryNames: []))
        coordinator.installExtractionPipeline()
        let roots = [FolderWatcher.WatchRoot(id: "r", path: folder.path)]
        #expect(try coordinator.scanRoots(roots) == 3)
        // Not read yet: the files are still queued, so nothing is queued twice.
        #expect(try coordinator.scanRoots(roots) == 0)
        while try await coordinator.processNextJob() {}

        #expect(try coordinator.scanRoots(roots) == 0)

        let edited = folder.appendingPathComponent("edited.txt")
        try "edlted".write(to: edited, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: edited.path)
        try "a longer text".write(to: folder.appendingPathComponent("resized.txt"), atomically: true, encoding: .utf8)
        try "new".write(to: folder.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        #expect(try coordinator.scanRoots(roots) == 3)
    }

    @Test("Coming Up ignores code, notes and project folders, and clears dates found there before")
    func datesOnlyFromPapers() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = folder.appendingPathComponent("app/docs")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "{}".write(to: folder.appendingPathComponent("app/package.json"), atomically: true, encoding: .utf8)

        let paths = [
            "lease": folder.appendingPathComponent("lease.pdf").path,
            "photo": folder.appendingPathComponent("passport.JPG").path,
            "notes": folder.appendingPathComponent("DECISIONS.md").path,
            "code": folder.appendingPathComponent("library.json").path,
            "project": project.appendingPathComponent("sample-lease.pdf").path,
            "tool": folder.appendingPathComponent("Codex/run/capture.png").path
        ]
        let database = try BrainDatabase.inMemory()
        try database.queue.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO volumes (volume_uuid, label, is_mounted, last_seen_at) VALUES ('vol1', 'Test', 1, 0)")
            for (index, file) in paths.enumerated() {
                let url = URL(fileURLWithPath: file.value)
                try db.execute(sql: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, is_deleted)
                    VALUES (?, ?, 'vol1', ?, ?, ?, 100, 100, 100, 0)
                    """, arguments: [file.key, index + 1, url.path, url.lastPathComponent, url.pathExtension])
                try db.execute(sql: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, page_number, token_count, created_at)
                    VALUES (?, ?, 0, 'This lease renews on 31 January 2027.', 1, 8, 100)
                    """, arguments: [UUID().uuidString, file.key])
                // What version 1.1.0 left behind.
                try db.execute(sql: """
                    INSERT INTO dated_facts (id, file_id, fact_kind, fact_date, page_number, sentence, file_mtime, created_at)
                    VALUES (?, ?, 'renews', '2027-01-31', 1, 'old', 100, 100)
                    """, arguments: [UUID().uuidString, file.key])
            }
        }
        let store = DatedFactStore(database: database)
        store.refreshAll()
        for id in paths.keys { store.refreshFile(id: id) }
        #expect(Set(store.upcoming().map(\.fileID)) == ["lease", "photo"])
        let saved = try database.queue.read { try String.fetchAll($0, sql: "SELECT DISTINCT file_id FROM dated_facts") }
        #expect(Set(saved) == ["lease", "photo"])
    }
}
