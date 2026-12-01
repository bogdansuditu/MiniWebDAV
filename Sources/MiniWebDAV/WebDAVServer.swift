import Foundation
import Network

/// Owns the `NWListener` and all live connections.
actor WebDAVServer {
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    private let queue = DispatchQueue(label: "MiniWebDAV.listener")

    func start(port: UInt16, handler: WebDAVHandler) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw ServerError.invalidPort }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: nwPort)
        listener.service = NWListener.Service(name: nil, type: "_webdav._tcp")
        listener.newConnectionHandler = { [weak self] nw in
            let connection = HTTPConnection(connection: nw, handler: handler)
            Task { await self?.add(connection) }
        }

        let once = Once()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { cont.resume() }
                case .failed(let error), .waiting(let error):
                    once.run { cont.resume(throwing: error) }
                    listener.cancel()
                case .cancelled:
                    once.run { cont.resume(throwing: ServerError.cancelled) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
    }

    private func add(_ connection: HTTPConnection) {
        guard listener != nil else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.onClose = { [weak self] in
            Task { await self?.remove(id) }
        }
        connection.start()
    }

    private func remove(_ id: ObjectIdentifier) {
        connections[id] = nil
    }
}

enum ServerError: LocalizedError {
    case invalidPort
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidPort: "Invalid port."
        case .cancelled: "The listener was cancelled."
        }
    }
}

/// Runs a closure at most once, from any thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}

/// One HTTP/1.1 connection. All mutable state is confined to `queue`.
final class HTTPConnection: @unchecked Sendable {
    private enum BodyState {
        case length(Int64)
        case chunkSize
        case chunkData(Int64)
        case chunkCRLF
        case trailer
        case done
    }

    private struct BodyError: Error {}

    private static let maxHeaderSize = 64 * 1024
    private static let maxInMemoryBody = 8 * 1024 * 1024
    private static let chunkSize = 64 * 1024

    private let nw: NWConnection
    private let handler: WebDAVHandler
    private let queue = DispatchQueue(label: "MiniWebDAV.connection")
    private var buffer = Data()
    private var closed = false

    private var bodyState: BodyState = .done
    private var bodySink: ((Data) throws -> Void)?
    private var bodyDone: ((Error?) -> Void)?

    /// Set before `start()`; called once when the connection ends.
    var onClose: (@Sendable () -> Void)?

    init(connection: NWConnection, handler: WebDAVHandler) {
        self.nw = connection
        self.handler = handler
    }

    func start() {
        nw.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        nw.start(queue: queue)
        queue.async { self.readRequest() }
    }

    func cancel() {
        nw.cancel()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        nw.stateUpdateHandler = nil
        nw.cancel()
        if let done = bodyDone {
            bodyDone = nil
            bodySink = nil
            done(BodyError())
        }
        onClose?()
        onClose = nil
    }

    // MARK: Reading

    private func receiveMore(_ next: @escaping @Sendable () -> Void) {
        guard !closed else { return }
        nw.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let gotData = !(data?.isEmpty ?? true)
            if let data, gotData { self.buffer.append(data) }
            if error != nil || (isComplete && !gotData) {
                self.finish()
                return
            }
            next()
        }
    }

    private func consume(_ count: Int) -> Data {
        let prefix = buffer.subdata(in: 0..<count)
        buffer = buffer.subdata(in: count..<buffer.count)
        return prefix
    }

    private func takeLine() -> String? {
        guard let range = buffer.range(of: Data("\r\n".utf8)) else { return nil }
        let line = consume(range.lowerBound)
        _ = consume(2)
        return String(decoding: line, as: UTF8.self)
    }

    private func readRequest() {
        guard !closed else { return }
        if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let head = consume(range.lowerBound)
            _ = consume(4)
            guard let request = HTTPRequest(head: head) else {
                respond(.text(400), method: "GET", keepAlive: false)
                return
            }
            process(request)
        } else if buffer.count > Self.maxHeaderSize {
            respond(.text(431), method: "GET", keepAlive: false)
        } else {
            receiveMore { [weak self] in self?.readRequest() }
        }
    }

    private func process(_ request: HTTPRequest) {
        guard let mode = request.bodyMode else {
            respond(.text(400), method: request.method, keepAlive: false)
            return
        }
        let keepAlive = request.keepAlive

        if request.method != "OPTIONS" && !handler.isAuthorized(request) {
            respond(handler.unauthorized(), method: request.method, keepAlive: keepAlive && mode == .none)
            return
        }

        if request.method == "PUT" {
            switch handler.preparePut(request) {
            case .failure(let failure):
                respond(failure.response, method: request.method, keepAlive: keepAlive && mode == .none)
            case .success(let target):
                sendContinue(request, mode)
                guard FileManager.default.createFile(atPath: target.temp.path, contents: nil),
                      let fh = try? FileHandle(forWritingTo: target.temp) else {
                    respond(.text(500), method: request.method, keepAlive: false)
                    return
                }
                readBody(mode, sink: { try fh.write(contentsOf: $0) }) { [weak self] error in
                    try? fh.close()
                    guard let self else { return }
                    if error != nil {
                        try? FileManager.default.removeItem(at: target.temp)
                        if !self.closed { self.respond(.text(400), method: request.method, keepAlive: false) }
                        return
                    }
                    self.respond(self.handler.finishPut(target), method: request.method, keepAlive: keepAlive)
                }
            }
            return
        }

        sendContinue(request, mode)
        var body = Data()
        readBody(mode, sink: { chunk in
            body.append(chunk)
            if body.count > Self.maxInMemoryBody { throw BodyError() }
        }) { [weak self] error in
            guard let self, !self.closed else { return }
            if error != nil {
                self.respond(.text(413), method: request.method, keepAlive: false)
                return
            }
            self.respond(self.handler.handle(request, body: body), method: request.method, keepAlive: keepAlive)
        }
    }

    private func sendContinue(_ request: HTTPRequest, _ mode: HTTPRequest.BodyMode) {
        guard request.expectsContinue, mode != .none else { return }
        nw.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
    }

    private func readBody(_ mode: HTTPRequest.BodyMode,
                          sink: @escaping (Data) throws -> Void,
                          done: @escaping (Error?) -> Void) {
        switch mode {
        case .none: bodyState = .done
        case .length(let n): bodyState = .length(n)
        case .chunked: bodyState = .chunkSize
        }
        bodySink = sink
        bodyDone = done
        pumpBody()
    }

    private func pumpBody() {
        guard !closed else { return }
        do {
            while true {
                switch bodyState {
                case .done:
                    let done = bodyDone
                    bodyDone = nil
                    bodySink = nil
                    done?(nil)
                    return
                case .length(let remaining):
                    if remaining == 0 { bodyState = .done; continue }
                    guard !buffer.isEmpty else { return waitForBody() }
                    let take = Int(min(Int64(buffer.count), remaining))
                    try bodySink?(consume(take))
                    bodyState = .length(remaining - Int64(take))
                case .chunkSize:
                    guard let line = takeLine() else { return waitForBody() }
                    let hex = line.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                    guard let size = Int64(hex, radix: 16), size >= 0 else { throw BodyError() }
                    bodyState = size == 0 ? .trailer : .chunkData(size)
                case .chunkData(let remaining):
                    guard !buffer.isEmpty else { return waitForBody() }
                    let take = Int(min(Int64(buffer.count), remaining))
                    try bodySink?(consume(take))
                    let left = remaining - Int64(take)
                    bodyState = left == 0 ? .chunkCRLF : .chunkData(left)
                case .chunkCRLF:
                    guard buffer.count >= 2 else { return waitForBody() }
                    _ = consume(2)
                    bodyState = .chunkSize
                case .trailer:
                    guard let line = takeLine() else { return waitForBody() }
                    if line.isEmpty { bodyState = .done }
                }
            }
        } catch {
            let done = bodyDone
            bodyDone = nil
            bodySink = nil
            done?(error)
        }
    }

    private func waitForBody() {
        receiveMore { [weak self] in self?.pumpBody() }
    }

    // MARK: Writing

    private func respond(_ response: HTTPResponse, method: String, keepAlive: Bool) {
        guard !closed else { return }
        let keep = keepAlive && !response.closeConnection
        let head = response.serializedHead(keepAlive: keep)
        let isHead = method == "HEAD"

        switch response.body {
        case .empty:
            send(head) { [weak self] in self?.afterResponse(keep) }
        case .data(let data):
            send(isHead ? head : head + data) { [weak self] in self?.afterResponse(keep) }
        case .file(let url, let offset, let length):
            if isHead || length == 0 {
                send(head) { [weak self] in self?.afterResponse(keep) }
                return
            }
            guard let fh = try? FileHandle(forReadingFrom: url) else {
                send(head) { [weak self] in self?.finish() }
                return
            }
            do { try fh.seek(toOffset: offset) } catch {
                try? fh.close()
                finish()
                return
            }
            send(head) { [weak self] in
                self?.streamFile(fh, remaining: length, keep: keep)
            }
        }
    }

    private func streamFile(_ fh: FileHandle, remaining: UInt64, keep: Bool) {
        guard !closed else { try? fh.close(); return }
        if remaining == 0 {
            try? fh.close()
            afterResponse(keep)
            return
        }
        let want = Int(min(UInt64(Self.chunkSize), remaining))
        guard let chunk = try? fh.read(upToCount: want), !chunk.isEmpty else {
            try? fh.close()
            finish()
            return
        }
        send(chunk) { [weak self] in
            self?.streamFile(fh, remaining: remaining - UInt64(chunk.count), keep: keep)
        }
    }

    private func send(_ data: Data, then next: @escaping @Sendable () -> Void) {
        nw.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.finish(); return }
            next()
        })
    }

    private func afterResponse(_ keep: Bool) {
        if keep {
            readRequest()
        } else {
            nw.send(content: nil, contentContext: .finalMessage, isComplete: true,
                    completion: .contentProcessed { [weak self] _ in self?.finish() })
        }
    }
}
