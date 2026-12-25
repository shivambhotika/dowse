import Foundation

/// Turns indexFile jobs into searchable chunks: identify the file, pick the extractor
/// by extension (Spotlight metadata first when it has the text already), extract under
/// a timeout, chunk with source locations, and write chunks + hash + where-froms in one
/// transaction. `foreign_keys=ON` cascades mean re-extraction just deletes old rows.
///
/// Chaining: a finished extraction enqueues the embedding job, which the Milestone 3
/// inference phase picks up. Everything is temp-folder-only in tests.
public final class ExtractionPipeline: @unchecked Sendable {
    private let database: BrainDatabase
    private let identityStore: FileIdentityStore
    private let jobQueue: JobQueue
    private let chunker: Chunker
    private let extractors: [any FileExtractor]

    /// Per-file extraction timeout (SPEC: each extractor has a timeout and a size cap).
    public var timeout: TimeInterval = 60

    public init(database: BrainDatabase, identityStore: FileIdentityStore, jobQueue: JobQueue, chunker: Chunker = Chunker()) {
        self.database = database
        self.identityStore = identityStore
        self.jobQueue = jobQueue
        self.chunker = chunker
        self.extractors = [PlainTextExtractor(), PDFExtractor(), ImageOCRExtractor(), MediaTranscriptExtractor()]
    }

    public func extractor(forExtension ext: String) -> (any FileExtractor)? {
        let lowered = ext.lowercased()
        return extractors.first { type(of: $0).supportedExtensions.contains(lowered) }
    }

    /// The extractAndChunk job handler. Payload: fileID + path.
    public func handle(job: Job) async throws {
        guard let path = job.payload["path"] else {
            throw ExtractionError.corrupt("job missing path")
        }
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension

        // 1. Spotlight metadata first — cheap, and feeds source_url either way.
        let spotlight = SpotlightMetadata.read(url: url)

        // 2. Text content: Spotlight's copy when present, otherwise the extractor.
        var segments: [TextSegment] = []
        var extractionFailed = false
        if let text = spotlight.textContent, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            segments = [TextSegment(text: text)]
        } else if let extractor = extractor(forExtension: ext) {
            do {
                segments = try await withTimeout(seconds: timeout) {
                    try await extractor.extract(url: url)
                }
            } catch {
                // Corrupt/encrypted/oversized files are indexed by name only — never a crash.
                extractionFailed = true
            }
        }
        // Unsupported types are name-only entries, still searchable and openable.

        // 2b. Remove secret values (private keys, tokens, labeled passwords, recovery codes)
        // BEFORE chunking, so values never enter chunks, FTS, embeddings, dates, or answers.
        // Run on the whole joined text when safe, or per segment, tracking uncertain matches.
        var foundSecret = false
        var uncertainSecret = false
        segments = segments.map { seg in
            let res = SecretRedactor.redact(text: seg.text, fileExtension: ext)
            if res.foundSecret { foundSecret = true }
            if res.classification == .uncertain { uncertainSecret = true }
            return TextSegment(
                text: res.text,
                pageNumber: seg.pageNumber,
                lineStart: seg.lineStart,
                lineEnd: seg.lineEnd,
                mediaTimestampMs: seg.mediaTimestampMs
            )
        }

        // A value can run over from one page to the next. The pages are kept as they are,
        // but the file stays hidden from AI tools.
        if !foundSecret, !uncertainSecret, segments.count > 1 {
            let whole = segments.map(\.text).joined(separator: "\n")
            uncertainSecret = SecretRedactor.redact(text: whole, fileExtension: ext).shouldMarkPrivate
        }

        let chunks = chunker.chunk(segments: segments)

        // 3. Lazy hash (feeds exact-duplicate detection); large-file hashing is chunked internally.
        let sha256 = try? identityStore.ensureSHA256(forFileAt: url)

        // 4. One transaction: replace chunks, store hash + source metadata, clear the flag.
        let fileID: String? = job.payload["fileID"] ?? (try? identityStore.registerFile(at: url).id)
        if let fileID {
            try database.write { db in
                try db.execute(literal: "DELETE FROM chunks WHERE file_id = \(fileID)")
                let now = Date().timeIntervalSince1970
                for (index, chunk) in chunks.enumerated() {
                    let chunkID = UUID().uuidString
                    try db.execute(literal: """
                        INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, page_number, media_timestamp_ms, line_start, line_end, created_at)
                        VALUES (\(chunkID), \(fileID), \(index), \(chunk.text), \(chunk.tokenCount), \(chunk.pageNumber), \(chunk.mediaTimestampMs), \(chunk.lineStart), \(chunk.lineEnd), \(now))
                        """)
                }
                if let sha256 {
                    try db.execute(literal: "UPDATE files SET sha256 = \(sha256) WHERE id = \(fileID)")
                }
                if let whereFrom = spotlight.whereFroms.first {
                    try db.execute(literal: "UPDATE files SET source_url = \(whereFrom) WHERE id = \(fileID)")
                }
                if extractionFailed {
                    // needs_reindex stays off: the file is done as far as automatic retries go,
                    // the failure is stable state not a transient one.
                    try db.execute(literal: "UPDATE files SET needs_reindex = 0 WHERE id = \(fileID)")
                }
            }
            try? identityStore.clearNeedsReindex(id: fileID)

            if !chunks.isEmpty {
                _ = try? jobQueue.enqueueUnique(type: .embedChunks, payload: ["fileID": fileID], priority: 10)
                // Immediately classify doc type and extract dated facts for the newly saved text.
                EntityIndexer(database: database).classifyFile(id: fileID)
                _ = DatedFactStore(database: database).refreshFile(id: fileID)
                NotificationCenter.default.post(name: Notification.Name("dowse.datesUpdated"), object: nil)
            }
            // Update file_privacy for every extracted file (preserving any user_override).
            // B4/B6: Check full text signs; if a text-bearing file has no text yet, keep it private.
            let combinedText = chunks.map(\.text).joined(separator: "\n")
            let docCategory: String = (try? await database.queue.read { db in
                try String.fetchOne(db, sql: "SELECT category FROM file_entities WHERE file_id = ? AND entity_type = 'doc_type' LIMIT 1", arguments: [fileID])
            }) ?? "other"
            let lowerExt = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if chunks.isEmpty && FilePrivacy.textBearingExtensions.contains(lowerExt) {
                FilePrivacyStore(database: database).markUnchecked(fileID: fileID)
            } else {
                FilePrivacyStore(database: database).updateFile(
                    fileID: fileID,
                    fileName: url.lastPathComponent,
                    path: url.path,
                    ext: ext,
                    category: docCategory,
                    text: combinedText,
                    foundSecret: foundSecret,
                    uncertainSecret: uncertainSecret
                )
            }
        }
    }

    /// Timeout race for extraction: extractor hangs (corrupt files can wedge PDFKit or
    /// Vision) must not stall the queue.
    private func withTimeout<T: Sendable>(seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw ExtractionError.timeout
            }
            let result = try await group.next()
            group.cancelAll()
            guard let result else {
                throw ExtractionError.timeout
            }
            return result
        }
    }
}
