import Foundation

/// Parsed HTTP request head (request line + headers).
struct HTTPRequest {
    enum BodyMode: Equatable {
        case none
        case length(Int64)
        case chunked
    }

    let method: String
    let target: String
    let version: String
    private let headers: [String: String]

    init?(head: Data) {
        guard let text = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3 else { return nil }
        method = parts[0].uppercased()
        target = String(parts[1])
        version = String(parts[2]).uppercased()
        var map: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let existing = map[name] { map[name] = existing + ", " + value } else { map[name] = value }
        }
        headers = map
    }

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    var keepAlive: Bool {
        let connection = header("connection")?.lowercased() ?? ""
        if version == "HTTP/1.0" { return connection.contains("keep-alive") }
        return !connection.contains("close")
    }

    var expectsContinue: Bool { header("expect")?.lowercased() == "100-continue" }

    /// `nil` means the framing headers are invalid.
    var bodyMode: BodyMode? {
        if let te = header("transfer-encoding")?.lowercased(), te.contains("chunked") { return .chunked }
        if let cl = header("content-length") {
            guard let n = Int64(cl), n >= 0 else { return nil }
            return n == 0 ? BodyMode.none : .length(n)
        }
        return BodyMode.none
    }
}

/// Response produced by the WebDAV handler and written by `HTTPConnection`.
struct HTTPResponse {
    enum Body {
        case empty
        case data(Data)
        case file(URL, offset: UInt64, length: UInt64)
    }

    var status: Int
    var headers: [(String, String)] = []
    var body: Body = .empty
    /// Close the connection after sending (e.g. when a request body was left unread).
    var closeConnection = false

    init(status: Int, headers: [(String, String)] = [], body: Body = .empty) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    static func text(_ status: Int, _ message: String? = nil) -> HTTPResponse {
        let msg = message ?? "\(status) \(HTTPResponse.reason(status))\n"
        return HTTPResponse(status: status,
                            headers: [("Content-Type", "text/plain; charset=utf-8")],
                            body: .data(Data(msg.utf8)))
    }

    static func xml(_ status: Int, _ xml: String, extraHeaders: [(String, String)] = []) -> HTTPResponse {
        HTTPResponse(status: status,
                     headers: [("Content-Type", "application/xml; charset=utf-8")] + extraHeaders,
                     body: .data(Data(xml.utf8)))
    }

    var contentLength: UInt64 {
        switch body {
        case .empty: 0
        case .data(let d): UInt64(d.count)
        case .file(_, _, let length): length
        }
    }

    func serializedHead(keepAlive: Bool) -> Data {
        var out = "HTTP/1.1 \(status) \(HTTPResponse.reason(status))\r\n"
        out += "Date: \(HTTPDate.rfc1123(Date()))\r\n"
        out += "Server: MiniWebDAV\r\n"
        for (name, value) in headers { out += "\(name): \(value)\r\n" }
        if status != 204 && status != 304 { out += "Content-Length: \(contentLength)\r\n" }
        out += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        return Data(out.utf8)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 100: "Continue"
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 206: "Partial Content"
        case 207: "Multi-Status"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 412: "Precondition Failed"
        case 413: "Payload Too Large"
        case 415: "Unsupported Media Type"
        case 416: "Range Not Satisfiable"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 507: "Insufficient Storage"
        default: "Status"
        }
    }
}

enum HTTPDate {
    private static let rfc1123Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f
    }()

    static func rfc1123(_ date: Date) -> String { rfc1123Formatter.string(from: date) }

    static func iso8601(_ date: Date) -> String {
        date.formatted(.iso8601) // RFC 3339 in UTC, e.g. 2025-11-22T08:17:57Z
    }
}
