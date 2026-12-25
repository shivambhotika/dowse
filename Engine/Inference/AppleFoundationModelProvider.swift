import Foundation
import Darwin
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Runtime probe for Tier 0 (Apple Foundation Models on macOS 26+ / Apple Silicon).
public enum AppleFoundationModelsSupport {
    public struct Availability: Sendable, Equatable {
        public let isAvailable: Bool
        public let displayLabel: String
        public let detail: String
    }

    /// Returns `true` only on a real Intel Mac.
    /// On an Apple Silicon Mac running under Rosetta (`sysctl.proc_translated == 1`
    /// or `hw.optional.arm64 == 1`), returns `false`.
    public static func isRealIntelMac() -> Bool {
        #if arch(arm64)
        return false
        #else
        var translated: Int32 = 0
        var tSize = MemoryLayout<Int32>.size
        if sysctlbyname("sysctl.proc_translated", &translated, &tSize, nil, 0) == 0, translated == 1 {
            return false
        }
        var hasArm64: Int32 = 0
        var aSize = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &hasArm64, &aSize, nil, 0) == 0, hasArm64 == 1 {
            return false
        }
        return true
        #endif
    }

    /// Pure availability decision separated for unit testing across chip and OS combinations.
    public static func availability(
        isIntelMac: Bool,
        macOS26OrLater: Bool,
        systemModelAvailable: Bool
    ) -> Availability {
        if isIntelMac {
            return Availability(
                isAvailable: false,
                displayLabel: "Not available on Intel Macs",
                detail: "Not available on Intel Macs. Dowse answers by quoting your files."
            )
        }
        if macOS26OrLater {
            if systemModelAvailable {
                return Availability(
                    isAvailable: true,
                    displayLabel: "Apple Intelligence (On-Device)",
                    detail: "Active via FoundationModels on Apple Silicon — zero download, zero cloud."
                )
            }
            return Availability(
                isAvailable: false,
                displayLabel: "Apple Intelligence unavailable",
                detail: "Turn on Apple Intelligence in System Settings to enable Tier 0 answers. Extractive cited answers remain active."
            )
        }
        return Availability(
            isAvailable: false,
            displayLabel: "Requires macOS 26+",
            detail: "Extractive cited answers remain active locally on macOS 15."
        )
    }

    public static func currentAvailability() -> Availability {
        let intel = isRealIntelMac()
        if intel {
            return availability(isIntelMac: true, macOS26OrLater: false, systemModelAvailable: false)
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return availability(
                isIntelMac: false,
                macOS26OrLater: true,
                systemModelAvailable: SystemLanguageModel.default.isAvailable
            )
        }
        #endif
        return availability(isIntelMac: false, macOS26OrLater: false, systemModelAvailable: false)
    }

    public static var isAvailable: Bool {
        currentAvailability().isAvailable
    }
}

/// Tier 0 grounded answer generator using Apple Foundation Models when available.
/// The model is instructed strictly to cite retrieved chunks as `[n]`; `AskEngine`
/// verifies every citation independently and drops any uncited sentence.
public struct AppleFoundationAnswerGenerator: AnswerGenerating, Sendable {
    public init() {}

    public func answer(question: String, chunks: [RetrievedChunk]) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.isAvailable else {
                throw InferenceServiceError.modelNotInstalled
            }
            let instructions = """
                You are Dowse, a local-only file assistant.
                Answer the user's question using ONLY the numbered source passages provided.
                Rules:
                1. Every sentence MUST end with one or more citations like [1] or [1][2] matching the source number.
                2. Do not use outside knowledge or invent facts.
                3. Keep the answer concise (1 to 4 sentences).
                4. If the sources do not answer the question, respond with: I couldn't find that in the provided passages.
                """
            let session = LanguageModelSession(instructions: instructions)
            let context = chunks.prefix(6).enumerated().map { index, chunk in
                let location = chunk.pageNumber.map { "page \($0)" }
                    ?? chunk.lineStart.map { "line \($0)" }
                    ?? "passage"
                let snippet = String(chunk.text.prefix(800)).replacingOccurrences(of: "\n", with: " ")
                return "[\(index + 1)] \(chunk.fileName) (\(location)): \(snippet)"
            }.joined(separator: "\n\n")

            let prompt = "Question: \(question)\n\nSources:\n\(context)"
            let response = try await session.respond(to: prompt)
            return response.content
        }
        #endif
        throw InferenceServiceError.modelNotInstalled
    }
}

/// Local, zero-LLM extractive answerer that guarantees grounded, citation-verified
/// answers even when Apple Intelligence is off or unavailable on macOS 15.
public struct ExtractiveAnswerGenerator: AnswerGenerating, Sendable {
    /// Words that phrase a question without saying what it is about.
    private static let questionWords: Set<String> = [
        "the", "what", "when", "where", "which", "who", "whom", "why", "how", "was", "were", "are", "does", "did",
        "has", "have", "had", "can", "could", "will", "would", "should", "and", "for", "from", "with", "about",
        "this", "that", "these", "those", "there", "any", "all", "you", "your", "our", "tell", "much", "many"
    ]

    public init() {}

    public func answer(question: String, chunks: [RetrievedChunk]) async throws -> String {
        let queryTerms = Set(
            question.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
                .filter { $0.count > 2 && !Self.questionWords.contains($0) }
        )
        var picked: [(score: Int, text: String, index: Int)] = []
        for (idx, chunk) in chunks.prefix(5).enumerated() {
            let normalized = chunk.text.replacingOccurrences(of: "\n", with: " ")
            let sentences = AskEngine.splitSentences(normalized)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 20 }
            for sentence in sentences {
                let words = Set(
                    sentence.lowercased()
                        .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                        .map(String.init)
                )
                let overlap = queryTerms.intersection(words).count
                if overlap > 0 {
                    picked.append((score: overlap, text: String(sentence.prefix(260)), index: idx + 1))
                }
            }
        }
        func formatWithCitation(_ raw: String, index: Int) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = trimmed.last, ".!?".contains(last) {
                let body = String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces)
                return "\(body) [\(index)]\(last)"
            }
            return "\(trimmed) [\(index)]."
        }
        if picked.isEmpty, let first = chunks.first {
            let cleaned = first.text
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return formatWithCitation(String(cleaned.prefix(240)), index: 1)
            }
        }
        // A sentence sharing far fewer words than the best one is about something else.
        let best = picked.map(\.score).max() ?? 0
        let top = picked
            .filter { $0.score * 2 > best }
            .sorted { ($0.score, -$0.index) > ($1.score, -$1.index) }
            .prefix(3)
        return top.map { formatWithCitation($0.text, index: $0.index) }.joined(separator: " ")
    }
}

/// Hybrid answerer: prefers Tier 0 Apple Foundation Models on macOS 26+ when enabled,
/// and seamlessly degrades to grounded extractive citations otherwise.
public struct NativeAnswerGenerator: AnswerGenerating, Sendable {
    private let apple = AppleFoundationAnswerGenerator()
    private let extractive = ExtractiveAnswerGenerator()

    public init() {}

    public func answer(question: String, chunks: [RetrievedChunk]) async throws -> String {
        if AppleFoundationModelsSupport.isAvailable {
            do {
                let result = try await apple.answer(question: question, chunks: chunks)
                if !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return result
                }
            } catch {
                // Graceful fallback to extractive citations.
            }
        }
        return try await extractive.answer(question: question, chunks: chunks)
    }
}

/// Tier 0 chore planner: tries deterministic `RuleBasedChorePlanner` first (instant,
/// zero hallucinations), then falls back to Apple Foundation Models on macOS 26+ to
/// normalize natural phrasing into a single-line rule command. Never executes code.
public struct NativeChorePlanner: ChorePlanning, Sendable {
    private let rules = RuleBasedChorePlanner()

    public init() {}

    public func plan(request: String, candidateFiles: [URL]) async throws -> ChorePlan? {
        if let direct = try await rules.plan(request: request, candidateFiles: candidateFiles) {
            return direct
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let instructions = """
                Convert the user's file chore request into ONE canonical command line from these exact forms, or reply NONE:
                - zip as <Name>
                - merge pdfs as <Name>
                - convert to <png|jpeg|heic>
                - compress to <10-95>%
                - rename <old> to <new>
                - prefix with <text>
                - suffix with <text>
                - move to <Desktop|Documents|Downloads|Pictures|Movies|Music>
                Output only the canonical command or NONE.
                """
            let session = LanguageModelSession(instructions: instructions)
            let sampleNames = candidateFiles.prefix(10).map(\.lastPathComponent).joined(separator: ", ")
            let prompt = "Files: \(sampleNames)\nRequest: \(request)"
            if let canonical = try? await session.respond(to: prompt).content
                .trimmingCharacters(in: .whitespacesAndNewlines),
               canonical.uppercased() != "NONE" {
                return try await rules.plan(request: canonical, candidateFiles: candidateFiles)
            }
        }
        #endif
        return nil
    }
}
