import UIKit

/// Made-up files, so people can try Dowse (and Apple can review it) without a Mac.
/// It answers the same requests a real Mac does. Nothing here leaves the iPhone.
enum SampleMac {
    static let idPrefix = "sample-"

    struct Paper {
        let id: String
        let name: String
        let folder: String
        let category: String
        let kind: String
        let daysAgo: Double
        let related: String
        let lines: [String]
        /// The line shown in search, and used as proof in Ask.
        let proof: Int
        /// The sentence Ask gives back, for papers that hold an answer.
        var answer: String?
        var due: (kind: String, label: String, days: Int)?

        var fileID: String { SampleMac.idPrefix + id }
        var path: String { "/Users/sam/\(folder)/\(name)" }
        var ext: String { (name as NSString).pathExtension }
    }

    private static func day(_ days: Int) -> Date { Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date() }

    private static func text(_ days: Int, _ format: String = "d MMMM yyyy") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter.string(from: day(days))
    }

    static var papers: [Paper] {
        let insurance = text(4), power = text(9), lease = text(38), passport = text(509)
        return [
            Paper(id: "insurance", name: "Car insurance.pdf", folder: "Documents/Car", category: "contract", kind: "pdf", daysAgo: 0,
                  related: "motor vehicle cover expire end renew policy",
                  lines: ["Lakeside Insurance", "Your car policy", "Policy number LS-204518", "Car: blue hatchback", "This policy is valid until midnight on \(insurance).", "To renew, reply to this letter before that date."],
                  proof: 4, answer: "Your car insurance ends on \(insurance).", due: ("expires", "Ends", 4)),
            Paper(id: "power", name: "Electricity bill.pdf", folder: "Documents/Home", category: "invoice_receipt", kind: "pdf", daysAgo: 1,
                  related: "power utility due payment bills month",
                  lines: ["Northwind Power", "Bill for flat 12, Lake View", "Units used: 214", "Please pay 48.20 by \(power)."],
                  proof: 3, answer: "Your electricity bill of 48.20 is due by \(power).", due: ("payment_due", "Pay by", 9)),
            Paper(id: "lease", name: "Flat lease.pdf", folder: "Documents/Home", category: "contract", kind: "pdf", daysAgo: 12,
                  related: "rent house landlord renew renewal agreement",
                  lines: ["Lease agreement", "Flat 12, Lake View", "Tenant: Sam Rivers", "The lease renews on \(lease) unless either side writes first.", "Notice period: one month."],
                  proof: 3, answer: "Your lease renews on \(lease).", due: ("renews", "Renews", 38)),
            Paper(id: "passport", name: "Passport.pdf", folder: "Documents/Important", category: "id_proof", kind: "pdf", daysAgo: 60,
                  related: "travel identity id proof expire end",
                  lines: ["Sample passport", "Name: Sam Rivers", "Date of expiry: \(passport)"],
                  proof: 2, answer: "Your passport ends on \(passport).", due: ("expires", "Ends", 509)),
            Paper(id: "rent", name: "Rent receipt.pdf", folder: "Downloads", category: "invoice_receipt", kind: "pdf", daysAgo: 0,
                  related: "flat landlord payment paid proof latest summarize",
                  lines: ["Rent receipt", "Received 950.00 from Sam Rivers", "For flat 12, Lake View"],
                  proof: 1, answer: "Your latest receipt is for 950.00 of rent for flat 12, Lake View."),
            Paper(id: "boarding", name: "Boarding pass.pdf", folder: "Downloads", category: "travel", kind: "pdf", daysAgo: 1,
                  related: "flight ticket trip plane goa seat",
                  lines: ["Boarding pass", "Sam Rivers to Goa", "Seat 14A", "The gate closes at 06:40."],
                  proof: 3, answer: "The gate closes at 06:40. Your seat is 14A."),
            Paper(id: "statement", name: "Bank statement.pdf", folder: "Documents/Money", category: "bank_doc", kind: "pdf", daysAgo: 20,
                  related: "money account finance proof",
                  lines: ["Harbour Bank", "Statement for Sam Rivers", "Rent 950.00, electricity 48.20", "Closing balance 3,412.75"],
                  proof: 3, answer: "Your closing balance was 3,412.75."),
            Paper(id: "notes", name: "Trip notes.txt", folder: "Documents/Goa trip", category: "other", kind: "doc", daysAgo: 3,
                  related: "goa travel plan packing",
                  lines: ["Goa trip", "Take the boarding pass and passport", "Beach house: check in after 14:00"], proof: 2,
                  answer: "You can check in to the beach house after 14:00."),
            Paper(id: "photo", name: "Router label.png", folder: "Pictures", category: "other", kind: "img", daysAgo: 8,
                  related: "wifi internet network photo",
                  lines: ["Wi-Fi name: LakeView5G", "Password: ask Sam"], proof: 0)
        ]
    }

    private static let collections: [(id: String, name: String, files: [String])] = [
        ("goa", "Goa trip", ["boarding", "passport", "notes"]),
        ("home", "Flat papers", ["lease", "power", "rent"])
    ]

    private static let skip = Set("a an the my is are was do does did when what where which who how much of on in for to it i need find show me this".split(separator: " ").map(String.init))

    private static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "wi-fi", with: "wifi")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Papers that hold every word, best first. `all: false` ranks by how many words match, for questions.
    static func find(_ query: String, kind: String = "all", all: Bool = true) -> [Paper] {
        let asked = words(query).filter { !skip.contains($0) }
        guard !asked.isEmpty else { return [] }
        return papers.compactMap { paper -> (Paper, Int)? in
            if kind != "all" && paper.kind != kind { return nil }
            let name = words(paper.name), body = words(paper.lines.joined(separator: " ")), related = words(paper.related)
            var score = 0
            for word in asked {
                let stem = word.count > 4 && word.hasSuffix("s") ? String(word.dropLast()) : word
                if name.contains(where: { $0.hasPrefix(stem) }) { score += 4 }
                else if body.contains(where: { $0.hasPrefix(stem) }) { score += 2 }
                else if related.contains(where: { $0.hasPrefix(stem) }) { score += 1 }
                else if all { return nil }
            }
            return score > 0 ? (paper, score) : nil
        }
        .sorted { ($0.1, -$0.0.daysAgo) > ($1.1, -$1.0.daysAgo) }
        .map(\.0)
    }

    /// The line that holds the searched word, or the most useful line.
    private static func snippet(_ paper: Paper, for query: String) -> String {
        let asked = words(query).filter { !skip.contains($0) }
        return paper.lines.dropFirst().first { line in words(line).contains { word in asked.contains { word.hasPrefix($0) } } } ?? paper.lines[paper.proof]
    }

    /// The reply a Mac would send for this request.
    static func reply(path: String, query: [URLQueryItem], body: Data?) throws -> Data {
        func value(_ name: String) -> String { query.first { $0.name == name }?.value ?? "" }
        func time(_ paper: Paper) -> Double { Date().timeIntervalSince1970 - paper.daysAgo * 86_400 }
        func file(_ paper: Paper) -> [String: Any] {
            ["fileID": paper.fileID, "fileName": paper.name, "path": paper.path, "ext": paper.ext,
             "byteSize": 20_000, "modifiedAt": time(paper), "category": paper.category, "isICloudOffloaded": false]
        }
        let object: [String: Any]
        switch path {
        case "/api/search":
            object = ["query": value("q"), "latencyMs": 8, "results": find(value("q"), kind: value("kind")).map { paper in
                file(paper).merging(["chunkID": paper.fileID, "snippet": snippet(paper, for: value("q")), "pageNumber": 1]) { $1 }
            }]
        case "/api/recent":
            let kind = value("kind")
            object = ["files": papers.filter { kind == "all" || $0.kind == kind }.sorted { $0.daysAgo < $1.daysAgo }.map(file)]
        case "/api/proactive":
            object = ["comingUp": papers.compactMap { paper -> [String: Any]? in
                guard let due = paper.due else { return nil }
                return ["id": paper.fileID, "fileID": paper.fileID, "fileName": paper.name, "kind": due.kind, "kindLabel": due.label,
                        "date": text(due.days, "yyyy-MM-dd"), "displayDate": text(due.days), "pageNumber": 1]
            }]
        case "/api/collections":
            object = ["collections": collections.map { ["id": $0.id, "name": $0.name, "fileCount": $0.files.count] }]
        case "/api/collections/items":
            let ids = collections.first { $0.id == value("id") }?.files ?? []
            object = ["items": papers.filter { ids.contains($0.id) }.map { file($0).merging(["isAvailable": true]) { $1 } }]
        case "/api/essentials":
            object = ["files": papers.filter { ["id_proof", "bank_doc", "travel", "contract"].contains($0.category) }.map(file)]
        case "/api/file/meta":
            object = ["category": papers.first { $0.fileID == value("id") }?.category ?? "other"]
        case "/api/ask":
            let question = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["question"] as? String ?? ""
            let found = find(question, all: false)
            if let best = found.first, let answer = best.answer {
                object = ["outcome": "answered", "latencyMs": 40, "sentences": [["text": answer, "citations": [1]]],
                          "sources": [["index": 1, "fileID": best.fileID, "fileName": best.name, "path": best.path, "pageNumber": 1, "passage": best.lines[best.proof]]]]
            } else {
                object = ["outcome": "abstained", "latencyMs": 40,
                          "closestFileItems": found.prefix(3).map { ["fileID": $0.fileID, "fileName": $0.name] }]
            }
        default:
            object = ["ok": true]
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// Draws the paper as a real file, so opening, sharing and saving to the Vault work as usual.
    static func writeFile(id: String) throws -> URL {
        guard let paper = papers.first(where: { $0.fileID == id }) else { throw CompanionClientError.serverError(404) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("samples", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(paper.name)
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        switch paper.ext {
        case "txt":
            try Data(paper.lines.joined(separator: "\n").utf8).write(to: url)
        case "png":
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let image = UIGraphicsImageRenderer(size: CGSize(width: 595, height: 380), format: format).image { context in
                UIColor.white.setFill()
                context.fill(page)
                draw(paper)
            }
            try image.pngData()?.write(to: url)
        default:
            try UIGraphicsPDFRenderer(bounds: page).pdfData { context in
                context.beginPage()
                draw(paper)
            }.write(to: url)
        }
        return url
    }

    private static func draw(_ paper: Paper) {
        for (index, line) in paper.lines.enumerated() {
            let font = index == 0 ? UIFont.systemFont(ofSize: 26, weight: .bold) : .systemFont(ofSize: 15)
            (line as NSString).draw(in: CGRect(x: 56, y: index == 0 ? 64 : 92 + CGFloat(index) * 32, width: 480, height: 60),
                                    withAttributes: [.font: font, .foregroundColor: UIColor.black])
        }
        ("Sample file. Everything in it is made up." as NSString).draw(
            at: CGPoint(x: 56, y: paper.ext == "png" ? 330 : 770),
            withAttributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.gray])
    }
}
