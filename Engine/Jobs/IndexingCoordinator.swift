import Foundation
import GRDB

/// Coordinates the indexing pipeline: initial recency-first scan of granted roots,
/// watcher events, the durable job queue and the throttle. The worker loop is
/// deliberately simple — one job at a time, re-evaluating the environment every
/// cycle, so a pause condition takes effect within seconds (well under 10 s).
///
/// Job handlers are registered per type so later milestone phases plug extraction
/// and embedding in without touching the loop.
public final class IndexingCoordinator: @unchecked Sendable {
    public struct Progress: Sendable, Equatable {
        public var queued = 0
        public var processing = 0
        public var done = 0
        public var dead = 0
        public var pauseReason: String?
        public var isPaused: Bool {
            pauseReason != nil
        }
    }

    let database: BrainDatabase
    let identityStore: FileIdentityStore
    private let jobQueue: JobQueue
    private let throttleProbe: ThrottleProbe
    private let exclusions: ExclusionRules

    private var handlers: [JobType: @Sendable (Job) async throws -> Void] = [:]
    private var workerTask: Task<Void, Never>?
    private let progressLock = NSLock()
    private var progressHandlers: [@Sendable (Progress) -> Void] = []
    private let wakeLock = NSLock()
    private var wakeContinuation: CheckedContinuation<Void, Never>?
    private var pendingWake = false

    /// Wakes the idle worker loop immediately when new jobs are enqueued.
    public func wake() {
        wakeLock.lock()
        let cont = wakeContinuation
        wakeContinuation = nil
        if cont == nil {
            pendingWake = true
        }
        wakeLock.unlock()
        cont?.resume()
    }

    private func waitForWorkOrTimeout(nanoseconds: UInt64 = 60_000_000_000) async {
        let shouldSkip: Bool = {
            wakeLock.lock()
            defer { wakeLock.unlock() }
            if pendingWake {
                pendingWake = false
                return true
            }
            return false
        }()
        if shouldSkip { return }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    self.wakeLock.lock()
                    if self.pendingWake {
                        self.pendingWake = false
                        self.wakeLock.unlock()
                        cont.resume()
                    } else {
                        self.wakeContinuation = cont
                        self.wakeLock.unlock()
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: nanoseconds)
                self.wake()
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    public init(database: BrainDatabase, identityStore: FileIdentityStore, throttleProbe: ThrottleProbe, exclusions: ExclusionRules) {
        self.database = database
        self.identityStore = identityStore
        self.jobQueue = JobQueue(database: database)
        self.throttleProbe = throttleProbe
        self.exclusions = exclusions
    }

    public var queue: JobQueue {
        jobQueue
    }

    public func registerHandler(_ type: JobType, handler: @escaping @Sendable (Job) async throws -> Void) {
        handlers[type] = handler
    }

    public func onProgress(_ handler: @escaping @Sendable (Progress) -> Void) {
        progressLock.lock()
        progressHandlers.append(handler)
        progressLock.unlock()
    }

    // MARK: - Scanning

    /// Enqueue index jobs for every non-excluded file under the roots, recency-first.
    /// Files unseen for 30 days+ still index, just after the recent ones. Files that were
    /// already read and have not changed since are skipped. Returns the
    /// number of jobs enqueued. Runs synchronously — call it off the main thread.
    @discardableResult
    public func scanRoots(_ roots: [FolderWatcher.WatchRoot]) throws -> Int {
        var enqueued = 0
        let now = Date().timeIntervalSince1970
        let fm = FileManager.default

        // Pass 1 (instant, shallow-first, depth 0..3): register real personal files
        // across EVERY root first — including iCloud dataless placeholders — so
        // nested Essentials folders (e.g. Documents/Essentials/Asha Verma/...)
        // become searchable in < 1 second without waiting behind deep repo trees.
        var pass1URLs: [URL] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        func collectShallow(dir: URL, depth: Int) {
            guard depth <= 3,
                  let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
                return
            }
            for item in items {
                if exclusions.isExcluded(path: item.path) { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                if isDir {
                    collectShallow(dir: item, depth: depth + 1)
                } else {
                    pass1URLs.append(item)
                }
            }
        }
        for root in roots {
            collectShallow(dir: URL(fileURLWithPath: root.path, isDirectory: true), depth: 0)
        }
        if !pass1URLs.isEmpty {
            _ = try? identityStore.registerFiles(at: pass1URLs)
        }
        // Track unique job paths queued in Pass 2 (Pass 1 is metadata-only registration, never double-counted).
        var queuedPaths = try jobQueue.livePathsToIndex()
        let finished = try identityStore.finishedFiles()
        var waiting: [(payload: [String: String], priority: Int)] = []
        func saveWaiting() throws {
            guard !waiting.isEmpty else { return }
            try jobQueue.enqueueAll(type: .indexFile, waiting)
            waiting.removeAll(keepingCapacity: true)
            wake()
        }
        // Files that are only in iCloud are saved in groups of 100, not one at a time.
        var placeholders: [URL] = []
        func savePlaceholders() {
            guard !placeholders.isEmpty else { return }
            if (try? identityStore.registerFiles(at: placeholders)) == nil {
                // One file vanished while scanning: save the others.
                for url in placeholders { _ = try? identityStore.registerFile(at: url) }
            }
            placeholders.removeAll(keepingCapacity: true)
        }

        // Pass 2 (full depth, priority-tiered): enqueue extraction jobs.
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: root.path),
                includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for case let url as URL in enumerator {
                let path = url.path
                if exclusions.isExcluded(path: path) {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    continue
                }
                // iCloud Drive dataless placeholders: register filename/path metadata
                // immediately so they stay searchable, without triggering any byte download.
                if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
                   status == .notDownloaded {
                    placeholders.append(url)
                    if placeholders.count == 100 { savePlaceholders() }
                    enqueued += 1
                    continue
                }
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? now
                if let known = finished[url.standardizedFileURL.path], let size = values?.fileSize,
                   known.byteSize == Int64(size), abs(known.modifiedAt - modified) < 0.001 {
                    continue
                }
                if queuedPaths.insert(path).inserted {
                    waiting.append((
                        payload: ["path": path, "rootID": root.id],
                        priority: IndexingPriority.jobPriority(forPath: path, modifiedAt: modified, now: now)
                    ))
                    if waiting.count == 100 { try saveWaiting() }
                    enqueued += 1
                }
            }
        }
        savePlaceholders()
        try saveWaiting()
        if enqueued > 0 {
            wake()
        }
        return enqueued
    }

    /// Registers and enqueues extraction for a single file without watching or scanning its parent folder.
    @discardableResult
    public func indexSingleFile(at url: URL) throws -> FileRecord {
        let now = Date().timeIntervalSince1970
        let record = try identityStore.registerFile(at: url)
        _ = try identityStore.flagNeedsReindexIfChanged(at: url)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? now
        _ = try jobQueue.enqueueUnique(
            type: .indexFile,
            payload: ["path": url.path],
            priority: IndexingPriority.jobPriority(forPath: url.path, modifiedAt: modified, now: now)
        )
        wake()
        return record
    }

    /// Claims and runs one queued job through the real worker path (`execute`). Returns `false` if the queue is empty.
    @discardableResult
    public func processNextJob() async throws -> Bool {
        guard let job = try jobQueue.claim() else { return false }
        do {
            try await execute(job)
            try jobQueue.complete(job.id)
            return true
        } catch {
            try jobQueue.fail(job.id)
            throw error
        }
    }

    /// Watcher events: paths that changed while the app was running or during the
    /// replay gap. Each existing record is flagged needs_reindex when its content
    /// actually changed, then re-queued recency-first.
    public func handleWatcherEvents(paths: [String]) throws {
        let now = Date().timeIntervalSince1970
        for path in paths {
            if exclusions.isExcluded(path: path) {
                continue
            }
            let url = URL(fileURLWithPath: path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                // Gone from disk: removal handling lands with extraction (chunks must go too).
                if let record = try identityStore.markMissing(at: url) {
                    _ = try jobQueue.enqueueUnique(type: .removeFile, payload: ["fileID": record.id, "path": path], priority: 0)
                }
                continue
            }
            if isDirectory.boolValue {
                continue
            }
            if try identityStore.flagNeedsReindexIfChanged(at: url),
               let fileID: String = try? database.queue.read({ db in
                   try String.fetchOne(db, sql: "SELECT id FROM files WHERE current_path = ? AND +is_deleted = 0 LIMIT 1", arguments: [path])
               }) {
                FilePrivacyStore(database: database).markUnchecked(fileID: fileID)
            }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? now
            _ = try jobQueue.enqueueUnique(
                type: .indexFile,
                payload: ["path": path],
                priority: JobQueue.priority(forModifiedAt: modified, now: now)
            )
            wake()
        }
    }

    // MARK: - Worker loop

    /// Starts the background worker. Idempotent.
    public func start() {
        guard workerTask == nil else {
            return
        }
        workerTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else {
                return
            }
            // Crash recovery first: anything claimed-but-unfinished requeues.
            _ = try? self.jobQueue.requeueInterruptedJobs()
            var lastProgressAt = Date.distantPast
            while !Task.isCancelled {
                let throttle = self.throttleProbe.evaluate()
                if throttle.shouldPauseIndexing {
                    await self.emitProgress(pauseReason: throttle.pauseReason)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                do {
                    guard let job = try self.jobQueue.claim() else {
                        await self.emitProgress(pauseReason: nil)
                        await self.waitForWorkOrTimeout(nanoseconds: 60_000_000_000)
                        continue
                    }
                    // Counting the queue for every file is slow, so report at most once a second.
                    if Date().timeIntervalSince(lastProgressAt) >= 1 {
                        lastProgressAt = Date()
                        await self.emitProgress(pauseReason: nil)
                    }
                    do {
                        try await self.execute(job)
                        try self.jobQueue.complete(job.id)
                    } catch {
                        try self.jobQueue.fail(job.id)
                    }
                } catch {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }

    public func stop() {
        workerTask?.cancel()
        workerTask = nil
        wake()
    }

    /// The built-in indexFile handler: register identity, then chain extraction.
    /// Later phases register handlers for extractAndChunk / embedChunks / removeFile;
    /// an unhandled type completes without error so the queue never stalls.
    private func execute(_ job: Job) async throws {
        if let handler = handlers[job.type] {
            try await handler(job)
            return
        }
        if job.type == .indexFile, let path = job.payload["path"] {
            // Default chain step: identify, then extraction picks it up. The payload
            // gains the stable fileID so later steps never re-stat identity. The index job is
            // already unique, so this skips the check that reads the whole queue.
            let record = try identityStore.registerFile(at: URL(fileURLWithPath: path))
            _ = try jobQueue.enqueue(type: .extractAndChunk, payload: ["fileID": record.id, "path": path], priority: job.priority)
        }
        if job.type == .removeFile, let fileID = job.payload["fileID"] {
            // Chunk rows cascade through the foreign key, so content and name
            // disappear from search together.
            try database.write { db in
                try db.execute(literal: "DELETE FROM files WHERE id = \(fileID)")
            }
        }
    }

    private func emitProgress(pauseReason: String?) async {
        guard let counts = try? jobQueue.counts() else {
            return
        }
        let progress = Progress(queued: counts.queued, processing: counts.processing, done: counts.done, dead: counts.dead, pauseReason: pauseReason)
        for handler in snapshotProgressHandlers() {
            handler(progress)
        }
    }

    /// NSLock is unavailable directly in async contexts; the copy happens in a
    /// synchronous helper instead.
    private nonisolated func snapshotProgressHandlers() -> [@Sendable (Progress) -> Void] {
        progressLock.lock()
        defer { progressLock.unlock() }
        return progressHandlers
    }
}
