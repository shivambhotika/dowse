import Foundation

/// Incremental HTTP/1.1 request parser with header/body size limits and safe UTF-8 handling.
public struct HTTPRequestParser: Sendable {
    public struct Request: Equatable, Sendable {
        public let method: String
        public let target: String
        public let headers: [String: String]
        public let body: Data
    }

    public enum ParseState: Equatable, Sendable {
        case incomplete
        case complete(Request)
        case error(status: Int, message: String)
    }

    public static let maxHeaderBytes = 32 * 1024
    public static let maxJSONBodyBytes = 1 * 1024 * 1024
    public static let maxUploadBodyBytes = 1024 * 1024 * 1024 // 1 GB

    private static let headerEndMarker = Data("\r\n\r\n".utf8)

    private var buffer = Data()
    private var maxBodyBytes: Int

    public init(maxBodyBytes: Int = maxJSONBodyBytes) {
        self.maxBodyBytes = maxBodyBytes
    }

    public mutating func append(_ chunk: Data) -> ParseState {
        buffer.append(chunk)
        guard let headerRange = buffer.range(of: Self.headerEndMarker) else {
            if buffer.count > Self.maxHeaderBytes {
                return .error(status: 431, message: "Headers too large")
            }
            return .incomplete
        }

        if headerRange.lowerBound > Self.maxHeaderBytes {
            return .error(status: 431, message: "Headers too large")
        }

        let headerData = buffer[..<headerRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return .error(status: 400, message: "Invalid header encoding")
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .error(status: 400, message: "Empty request line")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .error(status: 400, message: "Malformed request line")
        }
        let method = String(parts[0])
        let target = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else {
                return .error(status: 400, message: "Malformed header line")
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let contentLength: Int
        if let rawLen = headers["content-length"] {
            guard let parsed = Int(rawLen), parsed >= 0 else {
                return .error(status: 400, message: "Invalid Content-Length")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let allowedBody = target.hasPrefix("/api/upload") ? Self.maxUploadBodyBytes : maxBodyBytes
        if contentLength > allowedBody {
            return .error(status: 413, message: "Request body too large")
        }

        let bodyStart = headerRange.upperBound
        let available = buffer.count - bodyStart
        if available < contentLength {
            return .incomplete
        }

        let bodyData = buffer.subdata(in: bodyStart..<(bodyStart + contentLength))
        return .complete(Request(method: method, target: target, headers: headers, body: bodyData))
    }
}
