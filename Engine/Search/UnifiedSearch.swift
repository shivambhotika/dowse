import Foundation
import GRDB

/// Single source of truth for search, semantic concept matching, reranking, and
/// personal memory across **every** Dowse surface:
/// - Mac Command Bar (`DowseAppState`)
/// - Phone Web App & Native iOS/Android (`dowse-server`)
/// - Coding Agents (`dowse-mcp`)
///
/// Pipeline (Phases A + B + C):
/// 1. `QueryRewriter`: turns messy natural language ("march gst return", "my kyc docs",
///    "bank proof") into structured core terms, concepts, month/kind/category intent.
/// 2. Stage 1 retrieval:
///    - Filename/path search (FTS5 explicit AND + spelling variants + LIKE fallback)
///    - Structured `file_entities` concept & entity search (works on iCloud dataless files)
///    - Gated lexical chunk content search (never surfaces unrelated "card"-only noise)
/// 3. Stage 2 reranking (`TwoStageReranker`):
///    - Fuses base lexical/folder score + entity/concept match + month/category intent
///    - Gated contextual semantic cosine score (`SemanticVectorEngine`)
///    - Recency-decayed personal memory boost (`PersonalMemoryStore`)
public struct UnifiedSearch: Sendable {
    public struct Hit: Sendable, Identifiable, Equatable {
        public var id: String { fileID }
        public let fileID: String
        public let chunkID: String
        public let fileName: String
        public let path: String
        public let ext: String
        public let byteSize: Int64
        public let modifiedAt: Double
        public let snippet: String
        public let pageNumber: Int?
        public let lineStart: Int?
        public let mediaTimestampMs: Int?
        public let matchKind: String // "name", "concept", or "content"
        public let score: Int
        public let isICloudOffloaded: Bool
        public let category: String
        public let matchedConcepts: [String]
        public let matchRanges: [Range<String.Index>]

        public init(
            fileID: String, chunkID: String, fileName: String, path: String, ext: String, byteSize: Int64,
            modifiedAt: Double, snippet: String, pageNumber: Int?, lineStart: Int?, mediaTimestampMs: Int?,
            matchKind: String, score: Int, isICloudOffloaded: Bool, category: String,
            matchedConcepts: [String], matchRanges: [Range<String.Index>]
        ) {
            self.fileID = fileID
            self.chunkID = chunkID
            self.fileName = fileName
            self.path = path
            self.ext = ext
            self.byteSize = byteSize
            self.modifiedAt = modifiedAt
            self.snippet = ImageDetails.readable(snippet)
            self.pageNumber = pageNumber
            self.lineStart = lineStart
            self.mediaTimestampMs = mediaTimestampMs
            self.matchKind = matchKind
            self.score = score
            self.isICloudOffloaded = isICloudOffloaded
            self.category = category
            self.matchedConcepts = matchedConcepts
            self.matchRanges = matchRanges
        }
    }

    public let database: BrainDatabase
    public let entityIndexer: EntityIndexer
    public let memory: PersonalMemoryStore
    public let embeddingProvider: CoreMLEmbeddingProvider
    private let searchEngine: SearchEngine
    private let hybridSearch: HybridSearch
    private let vectorEngine: SemanticVectorEngine

    public init(database: BrainDatabase, embeddings: any EmbeddingProvider = AppleNaturalLanguageEmbeddingProvider()) {
        self.database = database
        self.entityIndexer = EntityIndexer(database: database)
        self.memory = PersonalMemoryStore(database: database)
        self.embeddingProvider = CoreMLEmbeddingProvider(fallback: embeddings)
        self.searchEngine = SearchEngine(database: database)
        self.hybridSearch = HybridSearch(database: database, embeddings: self.embeddingProvider)
        self.vectorEngine = SemanticVectorEngine(embedder: self.embeddingProvider, minCosineSimilarity: 0.58)
    }

    public func search(query: String, kindFilter: String = "all", limit: Int = 25, excludePrivateForAI: Bool = false) async throws -> (hits: [Hit], latencyMs: Double) {
        var parsed = QueryFilterParser.parse(query)
        let lowerKind = kindFilter.lowercased()
        if lowerKind != "all" && !lowerKind.isEmpty {
            parsed.kindFilter = lowerKind
        }
        return try await search(parsed: parsed, limit: limit, offset: 0, excludePrivateForAI: excludePrivateForAI)
    }

    public func search(parsed: ParsedQuery, limit: Int = 25, offset: Int = 0, excludePrivateForAI: Bool = false) async throws -> (hits: [Hit], latencyMs: Double) {
        let start = Date()
        let trimmed = parsed.freeText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasStructuredFilter = parsed.kindFilter != nil || parsed.folderFilter != nil || parsed.modifiedAfter != nil || parsed.modifiedBefore != nil
        guard !trimmed.isEmpty || hasStructuredFilter else {
            return ([], 0)
        }

        // Filter-only search (e.g. `in:Downloads`, `kind:pdf`, `last week`) directly queries SQLite with paging.
        if trimmed.isEmpty && hasStructuredFilter {
            let hits = await fetchFilteredOnly(parsed: parsed, limit: limit, offset: offset, excludePrivateForAI: excludePrivateForAI)
            let latencyMs = ((Date().timeIntervalSince(start) * 1000) * 10).rounded() / 10
            return (hits, latencyMs)
        }

        // Phase C: structured query rewriting.
        let rewritten = QueryRewriter.rewrite(trimmed)
        let queryTokens = UnifiedSearch.tokenize(trimmed)
        let coreTokens = rewritten.coreTerms
        let effectiveFilter: String = {
            if let k = parsed.kindFilter?.lowercased(), k != "all", !k.isEmpty { return k }
            return rewritten.kindFilter ?? "all"
        }()
        let highlightTerms = Array(Set(queryTokens.flatMap { SearchEngine.spellingVariants(for: $0) } + coreTokens))

        func passesStructuredFilters(path: String, modifiedAt: Double) -> Bool {
            if let folder = parsed.folderFilter?.lowercased(), !folder.isEmpty {
                if !path.lowercased().contains(folder) { return false }
            }
            if let after = parsed.modifiedAfter, modifiedAt < after { return false }
            if let before = parsed.modifiedBefore, modifiedAt >= before { return false }
            return true
        }

        var seenFileIDs = Set<String>()
        struct RawCandidate: Sendable {
            let fileID: String
            var chunkID: String
            let fileName: String
            let path: String
            let ext: String
            let byteSize: Int64
            let modifiedAt: Double
            let isICloudOffloaded: Bool
            var snippet: String
            var pageNumber: Int?
            var lineStart: Int?
            var mediaTimestampMs: Int?
            let matchKind: String
            let baseScore: Int
            let category: String
            let matchedConcepts: [String]
            let entityValues: Set<String>
        }
        var rawCandidates: [RawCandidate] = []

        // Stage 1a: Filename/path search (FTS5 prefix + spelling variants + LIKE fallback).
        let fetchWindow = max(limit + offset, limit) * 3
        let nameHits = (try? searchEngine.search(parsed: parsed, limit: fetchWindow, excludePrivateForAI: excludePrivateForAI)) ?? []
        let extraNameHits: [FileSearchResult]
        if !coreTokens.isEmpty && coreTokens.count < queryTokens.count {
            var coreParsed = parsed
            coreParsed.freeText = coreTokens.joined(separator: " ")
            extraNameHits = (try? searchEngine.search(parsed: coreParsed, limit: max(limit + offset, limit) * 2, excludePrivateForAI: excludePrivateForAI)) ?? []
        } else {
            extraNameHits = []
        }
        let allNameHits = nameHits + extraNameHits
        let nameIDs = allNameHits.map(\.id)
        let nameMeta = await fetchFileMeta(ids: nameIDs)
        let nameEntities = entityIndexer.fetchEntities(forFileIDs: nameIDs)
        for hit in allNameHits where seenFileIDs.insert(hit.id).inserted {
            let ext = (hit.fileName as NSString).pathExtension.lowercased()
            guard Self.matchesKind(ext: ext, fileName: hit.fileName, filter: effectiveFilter) else { continue }
            let meta = nameMeta[hit.id] ?? (hit.byteSize, 0, false)
            guard passesStructuredFilters(path: hit.path, modifiedAt: meta.modifiedAt) else { continue }
            let precomputed = nameEntities[hit.id]
            let category = precomputed?.category ?? SemanticConcepts.classify(fileName: hit.fileName, path: hit.path, ext: ext).rawValue
            let entitySet = Set(precomputed?.entities ?? [])
            let base = Self.score(
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                matchKind: "name",
                queryTokens: queryTokens,
                rawQueryLower: trimmed.lowercased()
            )
            rawCandidates.append(RawCandidate(
                fileID: hit.id,
                chunkID: hit.id,
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                byteSize: meta.byteSize,
                modifiedAt: meta.modifiedAt,
                isICloudOffloaded: meta.isICloudOffloaded,
                snippet: "",
                pageNumber: nil,
                lineStart: nil,
                mediaTimestampMs: nil,
                matchKind: "name",
                baseScore: base,
                category: category,
                matchedConcepts: rewritten.matchedConcepts,
                entityValues: entitySet
            ))
        }

        // Stage 1b: Structured Entity & Concept Graph lookup (works for "my kyc docs", "bank proof", "tax filing").
        let entityQueryValues = Array(Set(rewritten.expandedTerms + rewritten.matchedConcepts))
        if !rewritten.matchedConcepts.isEmpty || rewritten.categoryHint != nil || rewritten.monthFilter != nil {
            let entityMatches = entityIndexer.findFileIDs(
                matchingEntities: entityQueryValues,
                categoryFilter: rewritten.categoryHint,
                limit: limit * 2,
                excludePrivateForAI: excludePrivateForAI
            )
            let missingIDs = entityMatches.keys.filter { !seenFileIDs.contains($0) }
            let metaRows = await fetchFullFileRows(ids: missingIDs)
            for row in metaRows where seenFileIDs.insert(row.id).inserted {
                guard Self.matchesKind(ext: row.ext, fileName: row.fileName, filter: effectiveFilter) else { continue }
                guard passesStructuredFilters(path: row.path, modifiedAt: row.modifiedAt) else { continue }
                let matchInfo = entityMatches[row.id]
                let category = matchInfo?.category ?? SemanticConcepts.classify(fileName: row.fileName, path: row.path, ext: row.ext).rawValue
                let entitySet = Set(matchInfo?.matchedEntities ?? [])
                let base = Self.score(
                    fileName: row.fileName,
                    path: row.path,
                    ext: row.ext,
                    matchKind: "concept",
                    queryTokens: rewritten.expandedTerms,
                    rawQueryLower: trimmed.lowercased()
                )
                rawCandidates.append(RawCandidate(
                    fileID: row.id,
                    chunkID: row.id,
                    fileName: row.fileName,
                    path: row.path,
                    ext: row.ext,
                    byteSize: row.byteSize,
                    modifiedAt: row.modifiedAt,
                    isICloudOffloaded: row.isICloudOffloaded,
                    snippet: "",
                    pageNumber: nil,
                    lineStart: nil,
                    mediaTimestampMs: nil,
                    matchKind: "concept",
                    baseScore: base,
                    category: category,
                    matchedConcepts: matchInfo?.matchedEntities ?? rewritten.matchedConcepts,
                    entityValues: entitySet
                ))
            }
        }

        // Stage 1c: Lexical chunk content search (with core-token guard against generic noise).
        let contentHits = (try? await hybridSearch.search(parsed: parsed, limit: limit * 3, includeVectorLeg: false, excludePrivateForAI: excludePrivateForAI).results) ?? []
        let contentIDs = contentHits.map(\.fileID).filter { !seenFileIDs.contains($0) }
        let contentMeta = await fetchFileMeta(ids: contentIDs)
        let contentEntities = entityIndexer.fetchEntities(forFileIDs: contentIDs)
        // A file found by topic can also contain the words themselves; show where.
        for index in rawCandidates.indices where rawCandidates[index].matchKind == "concept" && rawCandidates[index].snippet.isEmpty {
            guard let hit = contentHits.first(where: { $0.fileID == rawCandidates[index].fileID }) else { continue }
            let text = hit.snippet.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard coreTokens.contains(where: { text.lowercased().contains($0) }) else { continue }
            rawCandidates[index].snippet = String(text.prefix(180))
            rawCandidates[index].chunkID = hit.chunkID
            rawCandidates[index].pageNumber = hit.pageNumber
            rawCandidates[index].lineStart = hit.lineStart
            rawCandidates[index].mediaTimestampMs = hit.mediaTimestampMs
        }
        for hit in contentHits where seenFileIDs.insert(hit.fileID).inserted {
            let ext = (hit.fileName as NSString).pathExtension.lowercased()
            guard Self.matchesKind(ext: ext, fileName: hit.fileName, filter: effectiveFilter) else { continue }
            let meta = contentMeta[hit.fileID] ?? (0, 0, false)
            guard passesStructuredFilters(path: hit.path, modifiedAt: meta.modifiedAt) else { continue }
            let cleanSnippet = hit.snippet
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !coreTokens.isEmpty {
                let haystack = (hit.fileName + " " + cleanSnippet).lowercased()
                let hasCoreMatch = coreTokens.contains { token in
                    let variants = Set(SearchEngine.spellingVariants(for: token) + (SemanticConcepts.conceptGroups[token] ?? []))
                    return variants.contains { haystack.contains($0) }
                }
                if !hasCoreMatch { continue }
            }
            let precomputed = contentEntities[hit.fileID]
            let category = precomputed?.category ?? SemanticConcepts.classify(fileName: hit.fileName, path: hit.path, ext: ext, textSnippet: cleanSnippet).rawValue
            let entitySet = Set(precomputed?.entities ?? [])
            let base = Self.score(
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                matchKind: "content",
                queryTokens: queryTokens,
                rawQueryLower: trimmed.lowercased(),
                snippet: cleanSnippet
            )
            rawCandidates.append(RawCandidate(
                fileID: hit.fileID,
                chunkID: hit.chunkID,
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                byteSize: meta.byteSize,
                modifiedAt: meta.modifiedAt,
                isICloudOffloaded: meta.isICloudOffloaded,
                snippet: cleanSnippet.count >= 12 ? String(cleanSnippet.prefix(180)) : "",
                pageNumber: hit.pageNumber,
                lineStart: hit.lineStart,
                mediaTimestampMs: hit.mediaTimestampMs,
                matchKind: "content",
                baseScore: base,
                category: category,
                matchedConcepts: rewritten.matchedConcepts,
                entityValues: entitySet
            ))
        }

        // Phase B: Calibrated semantic cosine scoring over contextual headers
        // (skipped when a strong lexical/concept match already dominates cleanly).
        let topBase = rawCandidates.map(\.baseScore).max() ?? 0
        let semanticScores: [String: Double]
        if topBase < 150 && !rawCandidates.isEmpty {
            let semanticInput = rawCandidates.prefix(16).map { c in
                let header = SemanticConcepts.contextualHeader(
                    fileName: c.fileName,
                    path: c.path,
                    ext: c.ext,
                    category: DocumentCategory(rawValue: c.category) ?? .other,
                    entities: c.entityValues.map { ExtractedEntity(type: "concept", value: $0) },
                    modifiedAt: c.modifiedAt
                )
                return (fileID: c.fileID, contextualText: header + (c.snippet.isEmpty ? "" : " " + c.snippet))
            }
            semanticScores = await vectorEngine.filterAndScore(
                query: rewritten.expandedTerms.joined(separator: " "),
                candidates: semanticInput
            )
        } else {
            semanticScores = [:]
        }

        // Phase C: Personal memory boost + two-stage reranking fusion.
        let memoryBoosts = memory.boosts(
            for: queryTokens,
            candidateIDs: rawCandidates.map(\.fileID)
        )

        let hits: [Hit] = rawCandidates.map { c in
            let entityHits = rewritten.expandedTerms.filter { c.entityValues.contains($0) }.count
            let categoryMatched = rewritten.categoryHint != nil && c.category == rewritten.categoryHint
            let monthMatched = rewritten.monthFilter != nil && c.entityValues.contains(rewritten.monthFilter!)
            let finalScore = TwoStageReranker.fuse(.init(
                baseScore: c.baseScore,
                entityMatchCount: entityHits,
                categoryMatchedIntent: categoryMatched,
                monthMatchedIntent: monthMatched,
                semanticSimilarity: semanticScores[c.fileID] ?? 0,
                personalMemoryBoost: memoryBoosts[c.fileID] ?? 0
            ))
            return Hit(
                fileID: c.fileID,
                chunkID: c.chunkID,
                fileName: c.fileName,
                path: c.path,
                ext: c.ext,
                byteSize: c.byteSize,
                modifiedAt: c.modifiedAt,
                snippet: c.snippet,
                pageNumber: c.pageNumber,
                lineStart: c.lineStart,
                mediaTimestampMs: c.mediaTimestampMs,
                matchKind: c.matchKind,
                score: finalScore,
                isICloudOffloaded: c.isICloudOffloaded,
                category: c.category,
                matchedConcepts: c.matchedConcepts,
                matchRanges: SearchEngine.matchRanges(in: c.fileName, terms: highlightTerms)
            )
        }

        let ranked = hits.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.modifiedAt > b.modifiedAt
        }
        let latencyMs = ((Date().timeIntervalSince(start) * 1000) * 10).rounded() / 10
        let startIndex = min(max(0, offset), ranked.count)
        let endIndex = min(startIndex + limit, ranked.count)
        return (Array(ranked[startIndex..<endIndex]), latencyMs)
    }

    /// Returns **full** chunk passages (not 180-char snippets) from the top matching files
    /// for grounded `?` Ask across Mac, `dowse-server`, and `dowse-mcp`.
    /// - Parses only explicit `kind:` / `in:` filters (never turns "today" or "last week" into file-date filters).
    /// - Never caps globally at `ORDER BY chunk_index LIMIT 64`: queries `chunks_fts` directly
    ///   for the best matching chunks across ALL pages (so page 91 of 100 is always found).
    /// Rebuilds a query that keeps the kind and folder filters, for callers that need passages
    /// from the same files the search showed.
    public static func explicitFilterQuery(_ parsed: ParsedQuery) -> String {
        var parts = [parsed.freeText]
        if let kind = parsed.kindFilter { parts.append(QueryFilterParser.quotedFilter("kind:" + kind)) }
        if let folder = parsed.folderFilter { parts.append(QueryFilterParser.folderFilter(folder)) }
        return parts.joined(separator: " ")
    }

    /// Every place in one file that contains all the words searched for, in reading order.
    /// Powers "2 of 5" stepping in the preview.
    public func matches(in fileID: String, for query: String, limit: Int = 50) async -> [RetrievedChunk] {
        let words = FactFinder.words(in: QueryFilterParser.parse(query).freeText).filter { $0.count > 1 }
        guard !words.isEmpty else { return [] }
        let expression = words.map { word in
            let variants = SearchEngine.spellingVariants(for: word).map { "\"\($0)\"*" }
            return "(" + (variants.isEmpty ? "\"\(word)\"*" : variants.joined(separator: " OR ")) + ")"
        }.joined(separator: " AND ")
        return (try? await database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.id, c.text_content, c.page_number, c.line_start, c.line_end, c.media_timestamp_ms,
                       f.file_name, f.current_path
                FROM chunks_fts
                JOIN chunks c ON c.pk = chunks_fts.rowid
                JOIN files f ON f.id = c.file_id
                WHERE chunks_fts MATCH ? AND c.file_id = ? AND f.is_deleted = 0
                ORDER BY c.chunk_index
                LIMIT ?
                """, arguments: [expression, fileID, limit]).map { row in
                RetrievedChunk(
                    chunkID: row["id"], fileID: fileID, fileName: row["file_name"], path: row["current_path"],
                    text: FactFinder.excerpt(from: row["text_content"], matching: words, limit: 220),
                    pageNumber: row["page_number"], mediaTimestampMs: row["media_timestamp_ms"],
                    lineStart: row["line_start"], lineEnd: row["line_end"]
                )
            }
        }) ?? []
    }

    /// Up to `limit` indexed filenames that are a small typo away from the query, for the
    /// no-results screen. Looks at the most recently changed files only, to stay quick.
    public func closeFileNames(to query: String, limit: Int = 2) async -> [String] {
        let wanted = UnifiedSearch.tokenize(QueryFilterParser.parse(query).freeText).filter { $0.count >= 4 }
        guard !wanted.isEmpty else { return [] }
        let names: [String] = (try? await database.queue.read { db in
            try String.fetchAll(db, sql: "SELECT file_name FROM files WHERE is_deleted = 0 ORDER BY modified_at DESC LIMIT 8000")
        }) ?? []
        var scored: [(name: String, distance: Int)] = []
        for name in names {
            if Task.isCancelled { return [] }
            let words = UnifiedSearch.tokenize(name).filter { $0.count >= 3 }
            var total = 0
            var matchedAll = true
            for target in wanted {
                let allowed = target.count >= 7 ? 2 : 1
                guard let nearest = words.compactMap({ Self.editDistance($0, target, atMost: allowed) }).min() else {
                    matchedAll = false
                    break
                }
                total += nearest
            }
            if matchedAll { scored.append((name, total)) }
        }
        var seen = Set<String>()
        return scored.sorted { $0.distance < $1.distance }.map(\.name).filter { seen.insert($0).inserted }.prefix(limit).map { $0 }
    }

    /// Edit distance counting a swap of neighbouring letters as one mistake; nil above `atMost`.
    static func editDistance(_ a: String, _ b: String, atMost: Int) -> Int? {
        let a = Array(a), b = Array(b)
        guard abs(a.count - b.count) <= atMost, !a.isEmpty, !b.isEmpty else { return nil }
        var beforePrevious = [Int](repeating: 0, count: b.count + 1)
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                row[j] = min(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    row[j] = min(row[j], beforePrevious[j - 2] + 1)
                }
            }
            beforePrevious = previous
            previous = row
        }
        return previous[b.count] <= atMost ? previous[b.count] : nil
    }

    public func passages(for query: String, limit: Int = 8, excludePrivateForAI: Bool = false) async throws -> [RetrievedChunk] {
        let parsed = QueryFilterParser.parseExplicitFiltersOnly(query)
        let trimmed = parsed.freeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let queryTerms = UnifiedSearch.tokenize(trimmed)
        let searchOutcome = try await search(parsed: parsed, limit: max(limit, 8), excludePrivateForAI: excludePrivateForAI)
        let topHits = searchOutcome.hits.filter { hit in
            let lower = hit.path.lowercased()
            return !lower.contains("/dist-site/") && !lower.contains("/dist/") && !lower.contains("/public/llms")
        }

        // 1. Direct FTS5 chunk hits across the ENTIRE corpus (finds page 91 of 100!)
        let ftsHits = (try? await hybridSearch.search(parsed: parsed, limit: limit * 2, includeVectorLeg: false, excludePrivateForAI: excludePrivateForAI).results) ?? []
        let exactChunkIDs = ftsHits.map(\.chunkID)
        let topFileIDs = topHits.map(\.fileID)

        struct ChunkRow: Sendable {
            let chunkID: String
            let fileID: String
            let fileName: String
            let path: String
            let text: String
            let pageNumber: Int?
            let lineStart: Int?
            let lineEnd: Int?
            let mediaTimestampMs: Int?
        }

        let fetchedRows: [ChunkRow] = (try? await database.queue.read { db in
            var rows: [ChunkRow] = []
            var seen = Set<String>()

            // Always fetch the exact chunks that matched the FTS search first.
            if !exactChunkIDs.isEmpty {
                let ph = exactChunkIDs.map { _ in "?" }.joined(separator: ",")
                let ftsRows = try Row.fetchAll(db, sql: """
                    SELECT c.id AS chunk_id, c.file_id, f.file_name, f.current_path, c.text_content,
                           c.page_number, c.line_start, c.line_end, c.media_timestamp_ms
                    FROM chunks c
                    JOIN files f ON f.id = c.file_id
                    WHERE f.is_deleted = 0 AND c.id IN (\(ph))
                    """, arguments: StatementArguments(exactChunkIDs))
                for row in ftsRows {
                    let cid: String = row["chunk_id"]
                    if seen.insert(cid).inserted {
                        rows.append(ChunkRow(
                            chunkID: cid,
                            fileID: row["file_id"],
                            fileName: row["file_name"],
                            path: row["current_path"],
                            text: row["text_content"],
                            pageNumber: row["page_number"],
                            lineStart: row["line_start"],
                            lineEnd: row["line_end"],
                            mediaTimestampMs: row["media_timestamp_ms"]
                        ))
                    }
                }
            }

            // Backfill up to 3 chunks per top filename-matched file that had no FTS chunk hit yet.
            for fid in topFileIDs {
                let already = rows.contains { $0.fileID == fid }
                if already { continue }
                let perFile = try Row.fetchAll(db, sql: """
                    SELECT c.id AS chunk_id, c.file_id, f.file_name, f.current_path, c.text_content,
                           c.page_number, c.line_start, c.line_end, c.media_timestamp_ms
                    FROM chunks c
                    JOIN files f ON f.id = c.file_id
                    WHERE f.is_deleted = 0 AND c.file_id = ?
                    ORDER BY c.chunk_index ASC
                    LIMIT 3
                    """, arguments: [fid])
                for row in perFile {
                    let cid: String = row["chunk_id"]
                    if seen.insert(cid).inserted {
                        rows.append(ChunkRow(
                            chunkID: cid,
                            fileID: row["file_id"],
                            fileName: row["file_name"],
                            path: row["current_path"],
                            text: row["text_content"],
                            pageNumber: row["page_number"],
                            lineStart: row["line_start"],
                            lineEnd: row["line_end"],
                            mediaTimestampMs: row["media_timestamp_ms"]
                        ))
                    }
                }
            }
            return rows
        }) ?? []

        var fileRank: [String: Int] = [:]
        for (idx, h) in topHits.enumerated() {
            fileRank[h.fileID] = idx
        }
        let rankedChunks = fetchedRows.sorted { a, b in
            let la = a.text.lowercased()
            let lb = b.text.lowercased()
            let hitsA = queryTerms.filter { la.contains($0) }.count
            let hitsB = queryTerms.filter { lb.contains($0) }.count
            if hitsA != hitsB { return hitsA > hitsB }
            return (fileRank[a.fileID] ?? 999) < (fileRank[b.fileID] ?? 999)
        }

        var result: [RetrievedChunk] = []
        var seenChunks = Set<String>()
        for row in rankedChunks where seenChunks.insert(row.chunkID).inserted {
            let clean = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            result.append(RetrievedChunk(
                chunkID: row.chunkID,
                fileID: row.fileID,
                fileName: row.fileName,
                path: row.path,
                text: String(clean.prefix(4000)),
                pageNumber: row.pageNumber,
                mediaTimestampMs: row.mediaTimestampMs,
                lineStart: row.lineStart,
                lineEnd: row.lineEnd
            ))
            if result.count >= limit { break }
        }
        return result
    }

    /// Paged Library browser applying the selected `SmartSpace` **before** paging
    /// for both browsing (empty query) and full-library search.
    public func browseLibrary(space: SmartSpace, query: String, offset: Int, limit: Int, fileIDs: Set<String>? = nil) async throws -> (hits: [Hit], hasMore: Bool) {
        if let fileIDs, fileIDs.isEmpty {
            return ([], false)
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            var parsed = QueryFilterParser.parse(trimmed)
            // Apply SmartSpace extension/age constraints IN SQL before LIMIT so a rare
            // match behind 1,000+ other files is always found!
            if !space.extensions.isEmpty, parsed.kindFilter == nil {
                if space.extensions.count == 1 {
                    parsed.kindFilter = space.extensions[0]
                }
            }
            if let maxAgeDays = space.maxAgeDays {
                let cutoff = Date().timeIntervalSince1970 - Double(maxAgeDays) * 86_400
                parsed.modifiedAfter = max(parsed.modifiedAfter ?? 0, cutoff)
            }
            let outcome = try await search(parsed: parsed, limit: max(limit + offset + 1, 200))
            var filtered = outcome.hits.filter { hit in
                if let fileIDs, !fileIDs.contains(hit.fileID) { return false }
                return space.matches(fileName: hit.fileName, ext: hit.ext, previewText: hit.snippet, modifiedAt: hit.modifiedAt)
            }
            // The ranked search only knows about one file type and no collection scope, so top up
            // straight from SQL when filtering by collection, multiple types, or keywords.
            if fileIDs != nil || space.extensions.count > 1 || !space.keywords.isEmpty {
                let direct = await searchWithSpaceSQL(space: space, parsed: parsed, limit: offset + limit + 1)
                let scoped = fileIDs.map { allowed in direct.filter { allowed.contains($0.fileID) } } ?? direct
                let known = Set(filtered.map(\.fileID))
                filtered += scoped.filter { !known.contains($0.fileID) }
                // If a collection member didn't appear in searchWithSpaceSQL's global limit,
                // query it directly inside the collection's IDs.
                if let fileIDs, filtered.count < offset + limit + 1 {
                    let allowedJSON = (try? JSONEncoder().encode(fileIDs.sorted())).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
                    let term = parsed.freeText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let directCollection: [Hit] = (try? await database.queue.read { db in
                        try Row.fetchAll(db, sql: """
                            SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                                   f.byte_size, f.modified_at, f.is_icloud_offloaded,
                                   COALESCE((SELECT category FROM file_entities e WHERE e.file_id = f.id LIMIT 1), 'other') AS category,
                                   (SELECT substr(text_content, 1, 220) FROM chunks c WHERE c.file_id = f.id LIMIT 1) AS preview_text
                            FROM files f
                            WHERE f.is_deleted = 0
                              AND f.id IN (SELECT value FROM json_each(?))
                              AND (
                                  ? = ''
                                  OR instr(lower(f.file_name), lower(?)) > 0
                                  OR EXISTS (SELECT 1 FROM chunks c WHERE c.file_id = f.id AND instr(lower(c.text_content), lower(?)) > 0)
                              )
                            ORDER BY f.modified_at DESC
                            LIMIT ?
                            """, arguments: [allowedJSON, term, term, term, offset + limit + 1]).map { row in
                            Hit(
                                fileID: row["id"],
                                chunkID: row["id"],
                                fileName: row["file_name"],
                                path: row["current_path"],
                                ext: (row["ext"] as String).lowercased(),
                                byteSize: (row["byte_size"] as Int64?) ?? 0,
                                modifiedAt: (row["modified_at"] as Double?) ?? 0,
                                snippet: (row["preview_text"] as String?) ?? "",
                                pageNumber: nil,
                                lineStart: nil,
                                mediaTimestampMs: nil,
                                matchKind: "name",
                                score: 90,
                                isICloudOffloaded: ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0,
                                category: (row["category"] as String?) ?? "other",
                                matchedConcepts: [],
                                matchRanges: []
                            )
                        }
                    }) ?? []
                    let seen = Set(filtered.map(\.fileID))
                    filtered += directCollection.filter { !seen.contains($0.fileID) }
                }
            }
            let start = min(max(0, offset), filtered.count)
            let end = min(start + limit, filtered.count)
            return (Array(filtered[start..<end]), end < filtered.count)
        }

        var clauses = ["f.is_deleted = 0"]
        var args: StatementArguments = []
        if let fileIDs {
            let allowedJSON = (try? JSONEncoder().encode(fileIDs.sorted())).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
            clauses.append("f.id IN (SELECT value FROM json_each(?))")
            args += [allowedJSON]
        }
        if let maxAgeDays = space.maxAgeDays {
            let cutoff = Date().timeIntervalSince1970 - Double(maxAgeDays) * 86_400
            clauses.append("f.modified_at >= ?")
            args += [cutoff]
        }
        if !space.extensions.isEmpty {
            let ph = space.extensions.map { _ in "?" }.joined(separator: ",")
            clauses.append("lower(COALESCE(f.file_extension, '')) IN (\(ph))")
            args += StatementArguments(space.extensions.map { $0.lowercased() })
        }
        if !space.keywords.isEmpty {
            let kwClauses = space.keywords.map { _ in
                "(instr(lower(f.file_name), lower(?)) > 0 OR EXISTS (SELECT 1 FROM chunks c WHERE c.file_id = f.id AND instr(lower(c.text_content), lower(?)) > 0))"
            }.joined(separator: " OR ")
            clauses.append("(\(kwClauses))")
            for kw in space.keywords {
                args += [kw, kw]
            }
        }
        let whereSQL = clauses.joined(separator: " AND ")
        let finalArgs = args + [limit + 1, max(0, offset)]
        return (try? await database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                       f.byte_size, f.modified_at, f.is_icloud_offloaded,
                       COALESCE((SELECT category FROM file_entities e WHERE e.file_id = f.id LIMIT 1), 'other') AS category,
                       (SELECT substr(text_content, 1, 220) FROM chunks c WHERE c.file_id = f.id LIMIT 1) AS preview_text
                FROM files f
                WHERE \(whereSQL)
                ORDER BY f.modified_at DESC
                LIMIT ? OFFSET ?
                """, arguments: finalArgs)
            let hasMore = rows.count > limit
            let hits = rows.prefix(limit).map { row in
                Hit(
                    fileID: row["id"],
                    chunkID: row["id"],
                    fileName: row["file_name"],
                    path: row["current_path"],
                    ext: (row["ext"] as String).lowercased(),
                    byteSize: (row["byte_size"] as Int64?) ?? 0,
                    modifiedAt: (row["modified_at"] as Double?) ?? 0,
                    snippet: (row["preview_text"] as String?) ?? "",
                    pageNumber: nil,
                    lineStart: nil,
                    mediaTimestampMs: nil,
                    matchKind: "name",
                    score: 100,
                    isICloudOffloaded: ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0,
                    category: (row["category"] as String?) ?? "other",
                    matchedConcepts: [],
                    matchRanges: []
                )
            }
            return (hits, hasMore)
        }) ?? ([], false)
    }

    private func searchWithSpaceSQL(space: SmartSpace, parsed: ParsedQuery, limit: Int) async -> [Hit] {
        let query = parsed.freeText
        var clauses = ["f.is_deleted = 0"]
        var args: StatementArguments = []
        if !space.extensions.isEmpty {
            let ph = space.extensions.map { _ in "?" }.joined(separator: ",")
            clauses.append("lower(COALESCE(f.file_extension, '')) IN (\(ph))")
            args += StatementArguments(space.extensions.map { $0.lowercased() })
        }
        if let kind = parsed.kindFilter, let kindSQL = Self.sqlKindClause(for: kind, fileExtensionColumn: "f.file_extension", fileNameColumn: "f.file_name") {
            clauses.append(kindSQL.sql)
            args += kindSQL.args
        }
        if let folder = parsed.folderFilter?.lowercased(), !folder.isEmpty {
            clauses.append("instr(lower(f.current_path), ?) > 0")
            args += [folder]
        }
        // `parsed` already carries the space's age limit.
        if let after = parsed.modifiedAfter {
            clauses.append("f.modified_at >= ?")
            args += [after]
        }
        if let before = parsed.modifiedBefore {
            clauses.append("f.modified_at < ?")
            args += [before]
        }
        let containsWord = "(instr(lower(f.file_name), lower(?)) > 0 OR EXISTS (SELECT 1 FROM chunks c WHERE c.file_id = f.id AND instr(lower(c.text_content), lower(?)) > 0))"
        for word in query.split(separator: " ").map(String.init) {
            clauses.append(containsWord)
            args += [word, word]
        }
        if !space.keywords.isEmpty {
            clauses.append("(" + space.keywords.map { _ in containsWord }.joined(separator: " OR ") + ")")
            for keyword in space.keywords { args += [keyword, keyword] }
        }
        let whereSQL = clauses.joined(separator: " AND ")
        let finalArgs = args + [limit]
        return (try? await database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                       f.byte_size, f.modified_at, f.is_icloud_offloaded,
                       COALESCE((SELECT category FROM file_entities e WHERE e.file_id = f.id LIMIT 1), 'other') AS category,
                       (SELECT substr(text_content, 1, 220) FROM chunks c WHERE c.file_id = f.id LIMIT 1) AS preview_text
                FROM files f
                WHERE \(whereSQL)
                ORDER BY f.modified_at DESC
                LIMIT ?
                """, arguments: finalArgs)
            return rows.map { row in
                Hit(
                    fileID: row["id"], chunkID: row["id"], fileName: row["file_name"],
                    path: row["current_path"], ext: (row["ext"] as String).lowercased(),
                    byteSize: (row["byte_size"] as Int64?) ?? 0, modifiedAt: (row["modified_at"] as Double?) ?? 0,
                    snippet: (row["preview_text"] as String?) ?? "", pageNumber: nil, lineStart: nil,
                    mediaTimestampMs: nil, matchKind: "name", score: 100,
                    isICloudOffloaded: ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0,
                    category: (row["category"] as String?) ?? "other", matchedConcepts: [], matchRanges: []
                )
            }
        }) ?? []
    }

    private func fetchFilteredOnly(parsed: ParsedQuery, limit: Int, offset: Int, excludePrivateForAI: Bool = false) async -> [Hit] {
        var clauses = ["f.is_deleted = 0"]
        var args: StatementArguments = []
        if let kind = parsed.kindFilter, let kindSQL = Self.sqlKindClause(for: kind, fileExtensionColumn: "f.file_extension", fileNameColumn: "f.file_name") {
            clauses.append(kindSQL.sql)
            args += kindSQL.args
        }
        if let folder = parsed.folderFilter?.lowercased(), !folder.isEmpty {
            clauses.append("instr(lower(f.current_path), ?) > 0")
            args += [folder]
        }
        if let after = parsed.modifiedAfter {
            clauses.append("f.modified_at >= ?")
            args += [after]
        }
        if let before = parsed.modifiedBefore {
            clauses.append("f.modified_at < ?")
            args += [before]
        }
        if excludePrivateForAI {
            let privacy = FilePrivacy.sqlVisibleToAIClause(fileAlias: "f")
            clauses.append(privacy.sql)
            args += privacy.args
        }
        let whereSQL = clauses.joined(separator: " AND ")
        let finalArgs = args + [limit, max(0, offset)]
        return (try? await database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                       f.byte_size, f.modified_at, f.is_icloud_offloaded,
                       COALESCE((SELECT category FROM file_entities e WHERE e.file_id = f.id LIMIT 1), 'other') AS category,
                       (SELECT substr(text_content, 1, 220) FROM chunks c WHERE c.file_id = f.id LIMIT 1) AS preview_text
                FROM files f
                WHERE \(whereSQL)
                ORDER BY f.modified_at DESC
                LIMIT ? OFFSET ?
                """, arguments: finalArgs)
            return rows.map { row in
                Hit(
                    fileID: row["id"],
                    chunkID: row["id"],
                    fileName: row["file_name"],
                    path: row["current_path"],
                    ext: (row["ext"] as String).lowercased(),
                    byteSize: (row["byte_size"] as Int64?) ?? 0,
                    modifiedAt: (row["modified_at"] as Double?) ?? 0,
                    snippet: (row["preview_text"] as String?) ?? "",
                    pageNumber: nil,
                    lineStart: nil,
                    mediaTimestampMs: nil,
                    matchKind: "name",
                    score: 100,
                    isICloudOffloaded: ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0,
                    category: (row["category"] as String?) ?? "other",
                    matchedConcepts: [],
                    matchRanges: []
                )
            }
        }) ?? []
    }

    // MARK: - Unified Tokenization & Scoring

    /// Splits text on punctuation, underscores, hyphens, dots, AND CamelCase boundaries.
    /// Example: `AshaVerma_DriversLicense.pdf` -> `["asha", "verma", "drivers", "license", "pdf"]`.
    public static func tokenize(_ text: String) -> [String] {
        var result = ""
        let chars = Array(text)
        for i in 0..<chars.count {
            let c = chars[i]
            if c.isUppercase && i > 0 {
                let prev = chars[i - 1]
                if prev.isLowercase || prev.isNumber {
                    result.append(" ")
                }
            }
            if c.isLetter || c.isNumber {
                result.append(c.lowercased())
            } else {
                result.append(" ")
            }
        }
        return result.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    public static func score(
        fileName: String,
        path: String,
        ext: String,
        matchKind: String,
        queryTokens: [String],
        rawQueryLower: String,
        snippet: String = ""
    ) -> Int {
        var score = 0
        let lowerName = fileName.lowercased()
        let lowerPath = path.lowercased()
        let lowerSnippet = snippet.lowercased()
        let nameTokens = Set(tokenize(fileName))

        if matchKind == "name" { score += 35 }
        else if matchKind == "concept" { score += 20 }
        if !rawQueryLower.isEmpty && lowerName.contains(rawQueryLower) { score += 50 }

        var matchedTokens = 0
        var snippetMatchedTokens = 0
        for qt in queryTokens {
            let variants = Set(SearchEngine.spellingVariants(for: qt))
            if nameTokens.contains(where: { nt in variants.contains(where: { v in nt == v || nt.hasPrefix(v) }) }) {
                matchedTokens += 1
            } else if variants.contains(where: { lowerName.contains($0) }) {
                matchedTokens += 1
            } else if !lowerSnippet.isEmpty && variants.contains(where: { lowerSnippet.contains($0) }) {
                snippetMatchedTokens += 1
            }
        }
        score += matchedTokens * 45 + snippetMatchedTokens * 20
        if !queryTokens.isEmpty && matchedTokens == queryTokens.count {
            score += 35
        } else if !queryTokens.isEmpty && (matchedTokens + snippetMatchedTokens) == queryTokens.count {
            score += 20
        }

        // Human documents > screenshots/images > code/dev configs.
        let humanDocs: Set<String> = ["pdf", "docx", "doc", "xlsx", "xls", "pptx", "ppt", "pages", "numbers", "key", "rtf", "csv"]
        let codeFiles: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "py", "cpp", "c", "h", "xml", "json", "jar", "kt", "rs", "go", "css", "html", "lock"]
        if humanDocs.contains(ext) {
            score += 55
        } else if codeFiles.contains(ext) {
            score -= 35
        }

        // Folder signal: real personal folders beat dev repos & UI mockups.
        if lowerPath.contains("/documents/") || lowerPath.contains("/downloads/") {
            score += 25
        }
        if lowerPath.contains("/essentials/") {
            score += 20
        }
        if lowerPath.contains("/local-mac-brain/")
            || lowerPath.contains("/antigravity projects/")
            || lowerPath.contains("/docs/design/")
            || lowerPath.contains("/sahayak-android/")
            || lowerPath.contains("/dist-site/")
            || lowerPath.contains("/dist/") {
            score -= 55
        }
        if lowerName.contains(".test.") || lowerName.contains(".spec.") || lowerName.contains("mock") {
            score -= 30
        }

        return score
    }

    public static func matchesKind(ext: String, fileName: String, filter: String) -> Bool {
        let lower = fileName.lowercased()
        let lowerFilter = filter.lowercased()
        switch lowerFilter {
        case "all", "": return true
        case "pdf": return ext == "pdf"
        case "img", "images": return imageExtensions.contains(ext)
        case "screenshots": return lower.hasPrefix("screenshot") || lower.hasPrefix("screen shot") || lower.hasPrefix("cleanshot")
        case "doc", "docs": return docExtensions.contains(ext)
        case "code": return codeExtensions.contains(ext)
        default: return ext == lowerFilter
        }
    }

    public static let imageExtensions: [String] = ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"]
    public static let docExtensions: [String] = ["md", "txt", "rtf", "doc", "docx", "pages", "csv", "xlsx", "xls", "key"]
    public static let codeExtensions: [String] = ["swift", "py", "js", "ts", "tsx", "rs", "go", "c", "cpp", "h", "json", "sql", "sh", "kt"]

    /// Shared SQL WHERE predicate matching `matchesKind` **before** `LIMIT` so older
    /// files of a requested type never vanish behind thousands of newer files of other types.
    public static func sqlKindClause(
        for filter: String,
        fileExtensionColumn: String = "file_extension",
        fileNameColumn: String = "file_name"
    ) -> (sql: String, args: StatementArguments)? {
        let lower = filter.lowercased()
        switch lower {
        case "all", "": return nil
        case "pdf":
            return ("lower(COALESCE(\(fileExtensionColumn), '')) = ?", StatementArguments(["pdf"]))
        case "img", "images":
            let ph = imageExtensions.map { _ in "?" }.joined(separator: ",")
            return ("lower(COALESCE(\(fileExtensionColumn), '')) IN (\(ph))", StatementArguments(imageExtensions))
        case "doc", "docs":
            let ph = docExtensions.map { _ in "?" }.joined(separator: ",")
            return ("lower(COALESCE(\(fileExtensionColumn), '')) IN (\(ph))", StatementArguments(docExtensions))
        case "code":
            let ph = codeExtensions.map { _ in "?" }.joined(separator: ",")
            return ("lower(COALESCE(\(fileExtensionColumn), '')) IN (\(ph))", StatementArguments(codeExtensions))
        case "screenshots":
            return ("(lower(\(fileNameColumn)) LIKE 'screenshot%' OR lower(\(fileNameColumn)) LIKE 'screen shot%' OR lower(\(fileNameColumn)) LIKE 'cleanshot%')", StatementArguments())
        default:
            return ("lower(COALESCE(\(fileExtensionColumn), '')) = ?", StatementArguments([lower]))
        }
    }
}

/// Single ordered list builder shared by Command Bar display, selection, Return, preview, and actions.
/// Preserves `UnifiedSearch` ranking strictly (strong filename matches never drop below weak content matches).
public enum CommandBarOrder {
    public static func build(from hits: [UnifiedSearch.Hit]) -> [UnifiedSearch.Hit] {
        var seen = Set<String>()
        return hits
            .sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.modifiedAt > b.modifiedAt
            }
            .filter { seen.insert($0.fileID).inserted }
    }
}

/// Pure, testable selection policy shared by the Command Bar and `DowseAppState`.
/// - If the user has not moved selection, follow the new best match (index 0).
/// - If the user moved selection, keep that file ID selected wherever it lands.
public enum CommandBarSelection {
    public static func resolve(
        orderedIDs: [String],
        previousID: String?,
        userMovedSelection: Bool
    ) -> (index: Int, selectedID: String?) {
        guard !orderedIDs.isEmpty else { return (0, nil) }
        if userMovedSelection, let previousID, let idx = orderedIDs.firstIndex(of: previousID) {
            return (idx, previousID)
        }
        return (0, orderedIDs[0])
    }
}

extension UnifiedSearch {

    public static func isICloudOffloaded(path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
              let status = values.ubiquitousItemDownloadingStatus else {
            return false
        }
        return status == .notDownloaded
    }

    private func fetchFileMeta(ids: [String]) async -> [String: (byteSize: Int64, modifiedAt: Double, isICloudOffloaded: Bool)] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [:] }
        return (try? await database.queue.read { db in
            var map: [String: (Int64, Double, Bool)] = [:]
            let placeholders = unique.map { _ in "?" }.joined(separator: ",")
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, byte_size, modified_at, is_icloud_offloaded FROM files WHERE id IN (\(placeholders))",
                arguments: StatementArguments(unique)
            )
            for row in rows {
                if let id = row["id"] as String? {
                    let offloaded = ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0
                    map[id] = ((row["byte_size"] as Int64?) ?? 0, (row["modified_at"] as Double?) ?? 0, offloaded)
                }
            }
            return map
        }) ?? [:]
    }

    private struct FullFileRow: Sendable {
        let id: String
        let fileName: String
        let path: String
        let ext: String
        let byteSize: Int64
        let modifiedAt: Double
        let isICloudOffloaded: Bool
    }

    private func fetchFullFileRows(ids: [String]) async -> [FullFileRow] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [] }
        return (try? await database.queue.read { db in
            let placeholders = unique.map { _ in "?" }.joined(separator: ",")
            let fetched = try Row.fetchAll(db, sql: """
                SELECT id, file_name, current_path, COALESCE(file_extension, '') AS ext, byte_size, modified_at, is_icloud_offloaded
                FROM files WHERE is_deleted = 0 AND id IN (\(placeholders))
                """, arguments: StatementArguments(unique))
            return fetched.map { row in
                FullFileRow(
                    id: row["id"],
                    fileName: row["file_name"],
                    path: row["current_path"],
                    ext: (row["ext"] as String).lowercased(),
                    byteSize: (row["byte_size"] as Int64?) ?? 0,
                    modifiedAt: (row["modified_at"] as Double?) ?? 0,
                    isICloudOffloaded: ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0
                )
            }
        }) ?? []
    }
}
