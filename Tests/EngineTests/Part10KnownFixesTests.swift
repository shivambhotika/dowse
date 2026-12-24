import Foundation
import Testing
@testable import Engine

@Suite("Part 10 Known Fixes")
struct Part10KnownFixesTests {
    @Test("stripLeadingTitle removes repeated document title across 3 layouts without changing cited body")
    func stripsRepeatedTitleThreeLayouts() {
        // Layout 1: Markdown heading on first line
        let l1 = AskEngine.stripLeadingTitle(
            from: "# Apartment Lease\nWritten notice is due by 31 January 2027.",
            fileName: "Apartment_Lease.pdf"
        )
        #expect(l1 == "Written notice is due by 31 January 2027.")

        // Layout 2: Em-dash separator
        let l2 = AskEngine.stripLeadingTitle(
            from: "Apartment Lease — Written notice is due by 31 January 2027.",
            fileName: "Apartment Lease.pdf"
        )
        #expect(l2 == "Written notice is due by 31 January 2027.")

        // Layout 3: Colon separator
        let l3 = AskEngine.stripLeadingTitle(
            from: "Apartment Lease: Written notice is due by 31 January 2027.",
            fileName: "Apartment-Lease.pdf"
        )
        #expect(l3 == "Written notice is due by 31 January 2027.")

        // Non-matching prefix stays intact.
        let keep = AskEngine.stripLeadingTitle(
            from: "Renewal terms: Written notice is due by 31 January 2027.",
            fileName: "Apartment Lease.pdf"
        )
        #expect(keep == "Renewal terms: Written notice is due by 31 January 2027.")
    }
}
