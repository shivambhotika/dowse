import Foundation
import Engine

/// Local, read-only stdio MCP server for Dowse (`dowse-mcp`).
/// All reads and proposals go exclusively through `AgentDataReader`.
@main
struct DowseMCPMain {
    static func main() async {
        let dbPath = resolveDatabasePath(arguments: CommandLine.arguments)
        guard FileManager.default.fileExists(atPath: dbPath),
              let database = try? BrainDatabase(path: dbPath) else {
            fputs("dowse-mcp: database not found at \(dbPath)\n", stderr)
            exit(1)
        }

        let reader = AgentDataReader(database: database)

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let id = request["id"]
            let method = request["method"] as? String ?? ""
            let params = request["params"] as? [String: Any] ?? [:]
            guard let id else { continue }

            switch method {
            case "initialize":
                writeResponse(id: id, result: [
                    "protocolVersion": "2024-11-05",
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": [
                        "name": "dowse-mcp",
                        "version": "1.1.2"
                    ]
                ])

            case "tools/list":
                writeResponse(id: id, result: ["tools": toolDefinitions()])

            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let text = await dispatch(
                    name: name,
                    query: args["query"] as? String,
                    question: args["question"] as? String,
                    limit: args["limit"] as? Int,
                    path: args["path"] as? String,
                    fileID: args["file_id"] as? String,
                    project: (args["project"] as? String) ?? (args["query"] as? String) ?? (args["path"] as? String),
                    destination: args["destination"] as? String,
                    reason: args["reason"] as? String,
                    reader: reader
                )
                writeResponse(id: id, result: [
                    "content": [["type": "text", "text": text]]
                ])

            default:
                writeError(id: id, code: -32601, message: "Method not found: \(method)")
            }
        }
    }

    private static func dispatch(
        name: String,
        query: String?,
        question: String?,
        limit: Int?,
        path: String?,
        fileID: String?,
        project: String?,
        destination: String?,
        reason: String?,
        reader: AgentDataReader
    ) async -> String {
        switch name {
        case "search":
            return await reader.search(query: query ?? "", limit: limit ?? 10)
        case "ask":
            return await reader.ask(question: question ?? "")
        case "get_file_text":
            return await reader.getFileText(path: path, fileID: fileID)
        case "list_recent":
            return await reader.listRecent(limit: limit ?? 20)
        case "get_project_context":
            return await reader.getProjectContext(project: project)
        case "propose_move":
            return reader.proposeMove(path: path, destination: destination, reason: reason)
        case "propose_trash":
            return reader.proposeTrash(path: path, reason: reason)
        default:
            return "Unknown tool: \(name)"
        }
    }

    private static func resolveDatabasePath(arguments: [String]) -> String {
        if let idx = arguments.firstIndex(of: "--db"), idx + 1 < arguments.count {
            return arguments[idx + 1]
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Dowse/dowse.sqlite").path
    }

    private static func toolDefinitions() -> [[String: Any]] {
        let note = AgentDataReader.privacyDescriptionNote
        return [
            [
                "name": "search",
                "description": "Search the user's locally indexed Mac files using hybrid keyword + on-device semantic search. Read-only. \(note)",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search query (supports kind:pdf, in:Downloads, last week)"],
                        "limit": ["type": "integer", "description": "Max results (default 10, max 30)"]
                    ],
                    "required": ["query"]
                ]
            ],
            [
                "name": "ask",
                "description": "Ask a question across indexed files and receive a citation-verified answer or honest abstention. Read-only. \(note)",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "question": ["type": "string", "description": "Question to answer from indexed files"]
                    ],
                    "required": ["question"]
                ]
            ],
            [
                "name": "get_file_text",
                "description": "Retrieve extracted text chunks for an indexed file by file_id or path. Only serves non-deleted files inside Dowse's index. \(note)",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Absolute file path inside Dowse's index"],
                        "file_id": ["type": "string", "description": "Dowse file_id"]
                    ]
                ]
            ],
            [
                "name": "list_recent",
                "description": "List the most recently modified files in Dowse's local index. Read-only. \(note)",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "description": "Max files (default 20, max 50)"]
                    ]
                ]
            ],
            [
                "name": "get_project_context",
                "description": "Retrieve key agent-onboarding files (README.md, AGENTS.md, CLAUDE.md, PRODUCT.md, SPEC.md, PRD.md) from Dowse's local index. \(note)",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "project": ["type": "string", "description": "Optional folder/project name filter"]
                    ]
                ]
            ],
            [
                "name": "propose_move",
                "description": "Propose moving an indexed file to a new destination. NEVER moves the file directly — queues a proposal for the user to approve inside Dowse.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Current absolute file path"],
                        "destination": ["type": "string", "description": "Proposed destination path"],
                        "reason": ["type": "string", "description": "Short explanation for the user"]
                    ],
                    "required": ["path", "destination", "reason"]
                ]
            ],
            [
                "name": "propose_trash",
                "description": "Propose moving an indexed file to Trash. NEVER trashes the file directly — queues a proposal for the user to approve inside Dowse.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Absolute file path"],
                        "reason": ["type": "string", "description": "Short explanation for the user"]
                    ],
                    "required": ["path", "reason"]
                ]
            ]
        ]
    }

    private static func writeResponse(id: Any, result: [String: Any]) {
        writeJSON(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func writeError(id: Any, code: Int, message: String) {
        writeJSON(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private static func writeJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let line = String(data: data, encoding: .utf8) else {
            return
        }
        print(line)
        fflush(stdout)
    }
}
