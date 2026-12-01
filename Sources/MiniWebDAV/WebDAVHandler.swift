import Foundation
import UniformTypeIdentifiers

/// Implements WebDAV methods on top of FileManager. Runs on connection queues, never on the main actor.
struct WebDAVHandler: Sendable {
    struct PutTarget {
        let temp: URL
        let destination: URL
    }

    private static let tempPrefix = ".miniwebdav-"
    private static let allowed = "OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, COPY, MOVE, PROPFIND, PROPPATCH, LOCK, UNLOCK"

    private static let collectionAllowed = "OPTIONS, DELETE, MKCOL, COPY, MOVE, PROPFIND, PROPPATCH, LOCK, UNLOCK"

    let root: URL
    private let resolvedRootPath: String
    private let expectedCredentials: [UInt8]

    init(root: URL, username: String, password: String) {
        self.root = root
        self.resolvedRootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        self.expectedCredentials = Array("\(username):\(password)".utf8)
    }

    // MARK: Authentication

    func isAuthorized(_ request: HTTPRequest) -> Bool {
        guard let header = request.header("authorization") else { return false }
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "basic",
              let decoded = Data(base64Encoded: String(parts[1]).trimmingCharacters(in: .whitespaces)) else {
            return false
        }
        return constantTimeEquals(Array(decoded), expectedCredentials)
    }

    private func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        let length = max(a.count, b.count)
        var diff = UInt8(a.count == b.count ? 0 : 1)
        for i in 0..<length {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            diff |= x ^ y
        }
        return diff == 0
    }

    func unauthorized() -> HTTPResponse {
        var response = HTTPResponse.text(401)
        response.headers.append(("WWW-Authenticate", "Basic realm=\"MiniWebDAV\""))
        return response
    }

    // MARK: Paths

    /// Decoded path components relative to the share root, with "." removed and ".." applied.
    /// Returns nil if the path tries to climb above the root.
    private func components(of target: String) -> [String]? {
        var raw = target
        if let schemeRange = raw.range(of: "://"),
           let slash = raw[schemeRange.upperBound...].firstIndex(of: "/") {
            raw = String(raw[slash...])
        }
        if let q = raw.firstIndex(where: { $0 == "?" || $0 == "#" }) { raw = String(raw[..<q]) }
        guard let decoded = raw.removingPercentEncoding else { return nil }
        var result: [String] = []
        for part in decoded.split(separator: "/") {
            switch part {
            case "", ".": continue
            case "..":
                guard !result.isEmpty else { return nil }
                result.removeLast()
            default:
                result.append(String(part))
            }
        }
        return result
    }

    /// Resolves a request target to a file URL inside the root, following symlinks.
    private func resolve(_ comps: [String]) -> URL? {
        var url = root
        for c in comps { url.appendPathComponent(c) }
        url = url.standardizedFileURL
        let resolved: URL
        if FileManager.default.fileExists(atPath: url.path) || comps.isEmpty {
            resolved = url.resolvingSymlinksInPath()
        } else {
            resolved = url.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(url.lastPathComponent)
        }
        let path = resolved.path
        guard path == resolvedRootPath || path.hasPrefix(resolvedRootPath + "/") else { return nil }
        return resolved
    }

    private func href(_ comps: [String], isDirectory: Bool) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = comps.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
        var h = "/" + encoded.joined(separator: "/")
        if isDirectory && !comps.isEmpty { h += "/" }
        return h
    }

    private enum Lookup {
        case ok([String], URL)
        case failure(HTTPResponse)
    }

    private func lookup(_ target: String) -> Lookup {
        guard let comps = components(of: target), let url = resolve(comps) else {
            return .failure(.text(403))
        }
        return .ok(comps, url)
    }

    private func isDirectory(_ url: URL) -> Bool? {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { return nil }
        return dir.boolValue
    }

    // MARK: Dispatch

    func handle(_ request: HTTPRequest, body: Data) -> HTTPResponse {
        switch request.method {
        case "OPTIONS": return options()
        case "GET", "HEAD": return get(request)
        case "PROPFIND": return propfind(request)
        case "PROPPATCH": return proppatch(request, body: body)
        case "DELETE": return delete(request)
        case "MKCOL": return mkcol(request, body: body)
        case "COPY": return copyOrMove(request, move: false)
        case "MOVE": return copyOrMove(request, move: true)
        case "LOCK": return lock(request, body: body)
        case "UNLOCK": return HTTPResponse(status: 204)
        default:
            return HTTPResponse(status: 405, headers: [("Allow", Self.allowed)])
        }
    }

    private func options() -> HTTPResponse {
        HTTPResponse(status: 200, headers: [
            ("DAV", "1, 2"),
            ("Allow", Self.allowed),
            ("MS-Author-Via", "DAV"),
        ])
    }

    // MARK: GET / HEAD

    private func get(_ request: HTTPRequest) -> HTTPResponse {
        guard case .ok(_, let url) = lookup(request.target) else { return .text(403) }
        guard let dir = isDirectory(url) else { return .text(404) }
        // No HTML listing: folders are only browsable with PROPFIND (WebDAV clients), not in a web browser.
        if dir { return HTTPResponse(status: 405, headers: [("Allow", Self.collectionAllowed)]) }

        guard let info = FileInfo(url: url) else { return .text(404) }
        var headers: [(String, String)] = [
            ("Content-Type", info.contentType),
            ("ETag", info.etag),
            ("Last-Modified", HTTPDate.rfc1123(info.modified)),
            ("Accept-Ranges", "bytes"),
        ]
        let size = info.size
        if let rangeHeader = request.header("range") {
            guard let (start, end) = parseRange(rangeHeader, size: size) else {
                return HTTPResponse(status: 416, headers: [("Content-Range", "bytes */\(size)")])
            }
            headers.append(("Content-Range", "bytes \(start)-\(end)/\(size)"))
            return HTTPResponse(status: 206, headers: headers,
                                body: .file(url, offset: start, length: end - start + 1))
        }
        return HTTPResponse(status: 200, headers: headers, body: .file(url, offset: 0, length: size))
    }

    /// Parses a single `bytes=` range. Returns inclusive bounds.
    private func parseRange(_ header: String, size: UInt64) -> (UInt64, UInt64)? {
        let value = header.trimmingCharacters(in: .whitespaces)
        guard value.lowercased().hasPrefix("bytes="), size > 0 else { return nil }
        let spec = value.dropFirst(6)
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return nil }
        let startText = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let endText = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        if startText.isEmpty {
            guard let suffix = UInt64(endText), suffix > 0 else { return nil }
            return (size - min(suffix, size), size - 1)
        }
        guard let start = UInt64(startText), start < size else { return nil }
        if endText.isEmpty { return (start, size - 1) }
        guard let end = UInt64(endText), end >= start else { return nil }
        return (start, min(end, size - 1))
    }

    private func isListed(_ name: String) -> Bool {
        name != ".DS_Store" && !name.hasPrefix(Self.tempPrefix)
    }

    // MARK: PROPFIND / PROPPATCH

    private func propfind(_ request: HTTPRequest) -> HTTPResponse {
        guard case .ok(let comps, let url) = lookup(request.target) else { return .text(403) }
        guard let info = FileInfo(url: url) else { return .text(404) }
        let depth = request.header("depth")?.lowercased() ?? "infinity"

        var entries = [PropfindXML.Entry(href: href(comps, isDirectory: info.isDirectory),
                                         name: comps.last ?? root.lastPathComponent, info: info)]
        if info.isDirectory && depth != "0" {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter(isListed)
            for name in names {
                guard let childInfo = FileInfo(url: url.appendingPathComponent(name)) else { continue }
                entries.append(.init(href: href(comps + [name], isDirectory: childInfo.isDirectory),
                                     name: name, info: childInfo))
            }
        }
        return .xml(207, PropfindXML.multistatus(entries))
    }

    private func proppatch(_ request: HTTPRequest, body: Data) -> HTTPResponse {
        guard case .ok(let comps, let url) = lookup(request.target) else { return .text(403) }
        guard let dir = isDirectory(url) else { return .text(404) }
        return .xml(207, PropfindXML.proppatchResponse(href: href(comps, isDirectory: dir), body: body))
    }

    // MARK: PUT

    func preparePut(_ request: HTTPRequest) -> Result<PutTarget, HTTPResponseError> {
        guard case .ok(let comps, let url) = lookup(request.target), !comps.isEmpty else {
            return .failure(HTTPResponseError(.text(403)))
        }
        if isDirectory(url) == true { return .failure(HTTPResponseError(.text(405))) }
        let parent = url.deletingLastPathComponent()
        guard isDirectory(parent) == true else { return .failure(HTTPResponseError(.text(409))) }
        let temp = parent.appendingPathComponent(Self.tempPrefix + UUID().uuidString)
        return .success(PutTarget(temp: temp, destination: url))
    }

    func finishPut(_ target: PutTarget) -> HTTPResponse {
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: target.destination.path)
        do {
            if existed {
                _ = try fm.replaceItemAt(target.destination, withItemAt: target.temp)
            } else {
                try fm.moveItem(at: target.temp, to: target.destination)
            }
        } catch {
            try? fm.removeItem(at: target.temp)
            return .text(500)
        }
        return HTTPResponse(status: existed ? 204 : 201)
    }

    // MARK: DELETE / MKCOL

    private func delete(_ request: HTTPRequest) -> HTTPResponse {
        guard case .ok(let comps, let url) = lookup(request.target), !comps.isEmpty else { return .text(403) }
        guard isDirectory(url) != nil else { return .text(404) }
        do { try FileManager.default.removeItem(at: url) } catch { return .text(500) }
        return HTTPResponse(status: 204)
    }

    private func mkcol(_ request: HTTPRequest, body: Data) -> HTTPResponse {
        guard body.isEmpty else { return .text(415) }
        guard case .ok(let comps, let url) = lookup(request.target), !comps.isEmpty else { return .text(403) }
        if isDirectory(url) != nil { return .text(405) }
        guard isDirectory(url.deletingLastPathComponent()) == true else { return .text(409) }
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) } catch {
            return .text(500)
        }
        return HTTPResponse(status: 201)
    }

    // MARK: COPY / MOVE

    private func copyOrMove(_ request: HTTPRequest, move: Bool) -> HTTPResponse {
        guard case .ok(let srcComps, let src) = lookup(request.target), !srcComps.isEmpty else { return .text(403) }
        guard isDirectory(src) != nil else { return .text(404) }
        guard let destination = request.header("destination") else { return .text(400) }
        guard case .ok(let dstComps, let dst) = lookup(destination), !dstComps.isEmpty else { return .text(403) }
        if dst.path == src.path { return .text(403) }
        if dst.path.hasPrefix(src.path + "/") { return .text(409) }
        guard isDirectory(dst.deletingLastPathComponent()) == true else { return .text(409) }

        let overwrite = (request.header("overwrite")?.uppercased() ?? "T") != "F"
        let fm = FileManager.default
        let existed = isDirectory(dst) != nil
        if existed {
            guard overwrite else { return .text(412) }
            do { try fm.removeItem(at: dst) } catch { return .text(500) }
        }
        do {
            if move { try fm.moveItem(at: src, to: dst) } else { try fm.copyItem(at: src, to: dst) }
        } catch {
            return .text(500)
        }
        return HTTPResponse(status: existed ? 204 : 201)
    }

    // MARK: LOCK (fake)

    private func lock(_ request: HTTPRequest, body: Data) -> HTTPResponse {
        guard case .ok(let comps, let url) = lookup(request.target) else { return .text(403) }
        // Reuse the token on lock refresh (If: (<opaquelocktoken:...>)).
        var token = "opaquelocktoken:\(UUID().uuidString.lowercased())"
        if let ifHeader = request.header("if"),
           let start = ifHeader.range(of: "<opaquelocktoken:"),
           let end = ifHeader[start.upperBound...].firstIndex(of: ">") {
            token = "opaquelocktoken:" + ifHeader[start.upperBound..<end]
        }
        let dir = isDirectory(url) ?? false
        let xml = PropfindXML.lockResponse(token: token, href: href(comps, isDirectory: dir),
                                           timeout: request.header("timeout"), body: body)
        return .xml(200, xml, extraHeaders: [("Lock-Token", "<\(token)>")])
    }
}

/// Wraps an early response (e.g. for PUT) as a Result failure.
struct HTTPResponseError: Error {
    let response: HTTPResponse
    init(_ response: HTTPResponse) { self.response = response }
}

/// File metadata used by GET and PROPFIND.
struct FileInfo {
    let isDirectory: Bool
    let size: UInt64
    let modified: Date
    let created: Date
    let contentType: String

    init?(url: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        isDirectory = (attrs[.type] as? FileAttributeType) == .typeDirectory
        size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        modified = (attrs[.modificationDate] as? Date) ?? Date()
        created = (attrs[.creationDate] as? Date) ?? modified
        if isDirectory {
            contentType = "httpd/unix-directory"
        } else {
            contentType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }

    var etag: String {
        "\"\(String(size, radix: 16))-\(String(Int64(modified.timeIntervalSince1970 * 1000), radix: 16))\""
    }
}
