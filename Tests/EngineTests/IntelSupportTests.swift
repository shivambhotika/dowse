import Foundation
import Testing
@testable import Engine

@Suite("Intel Mac Support")
struct IntelSupportTests {

    @Test("Intel Macs show the right plain wording on both macOS 15 and macOS 26")
    func intelWordingOnAllMacOSVersions() {
        let intel15 = AppleFoundationModelsSupport.availability(
            isIntelMac: true,
            macOS26OrLater: false,
            systemModelAvailable: false
        )
        #expect(!intel15.isAvailable)
        #expect(intel15.detail == "Not available on Intel Macs. Dowse answers by quoting your files.")
        #expect(!intel15.detail.contains("macOS 26"))
        #expect(!intel15.detail.contains("System Settings"))

        let intel26 = AppleFoundationModelsSupport.availability(
            isIntelMac: true,
            macOS26OrLater: true,
            systemModelAvailable: false
        )
        #expect(!intel26.isAvailable)
        #expect(intel26.detail == "Not available on Intel Macs. Dowse answers by quoting your files.")
        #expect(!intel26.detail.contains("System Settings"))
    }

    @Test("Apple Silicon Macs keep existing macOS 15 and macOS 26 wording unchanged")
    func appleSiliconWordingUnchanged() {
        let m15 = AppleFoundationModelsSupport.availability(
            isIntelMac: false,
            macOS26OrLater: false,
            systemModelAvailable: false
        )
        #expect(!m15.isAvailable)
        #expect(m15.displayLabel == "Requires macOS 26+")

        let m26Off = AppleFoundationModelsSupport.availability(
            isIntelMac: false,
            macOS26OrLater: true,
            systemModelAvailable: false
        )
        #expect(!m26Off.isAvailable)
        #expect(m26Off.detail.contains("System Settings"))

        let m26On = AppleFoundationModelsSupport.availability(
            isIntelMac: false,
            macOS26OrLater: true,
            systemModelAvailable: true
        )
        #expect(m26On.isAvailable)
        #expect(m26On.displayLabel == "Apple Intelligence (On-Device)")
    }

    @Test("NativeAnswerGenerator answers with quoted citations when Apple Intelligence is off")
    func extractiveFallbackProducesCitations() async throws {
        let chunk = RetrievedChunk(
            chunkID: "c1",
            fileID: "f1",
            fileName: "Lease 2027.pdf",
            path: "/tmp/fake/Lease 2027.pdf",
            text: "Written lease renewal notice is due by 31 January 2027.",
            pageNumber: 4
        )
        let answer = try await ExtractiveAnswerGenerator().answer(
            question: "When is my lease renewal notice due?",
            chunks: [chunk]
        )
        #expect(answer.contains("31 January 2027"))
        #expect(answer.contains("[1]"))
    }
}
