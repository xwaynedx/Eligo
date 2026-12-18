import Foundation
import Network

struct LoopbackHTTPHeader: Equatable, Sendable {
    let name: String
    let value: String
}

struct LoopbackHTTPRequest: Equatable, Sendable {
    let method: String
    let target: String
    let headers: [LoopbackHTTPHeader]
    let rawHead: String

    func value(forHeader name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

final class LoopbackHTTPResponseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [DispatchSemaphore] = []

    func wait() {
        let semaphore = lock.withLock { () -> DispatchSemaphore? in
            guard !isOpen else { return nil }
            let semaphore = DispatchSemaphore(value: 0)
            waiters.append(semaphore)
            return semaphore
        }
        semaphore?.wait()
    }

    func open() {
        let waiting = lock.withLock { () -> [DispatchSemaphore] in
            isOpen = true
            let waiting = waiters
            waiters.removeAll()
            return waiting
        }
        waiting.forEach { $0.signal() }
    }
}

struct LoopbackHTTPResponse: Sendable {
    var statusCode: Int
    var reason: String
    var headers: [LoopbackHTTPHeader]
    var body: Data
    var closesWithoutResponse: Bool
    var gate: LoopbackHTTPResponseGate?

    init(
        statusCode: Int = 200,
        reason: String = "OK",
        headers: [LoopbackHTTPHeader] = [],
        body: Data = Data(),
        closesWithoutResponse: Bool = false,
        gate: LoopbackHTTPResponseGate? = nil
    ) {
        self.statusCode = statusCode
        self.reason = reason
        self.headers = headers
        self.body = body
        self.closesWithoutResponse = closesWithoutResponse
        self.gate = gate
    }
}

enum LoopbackHTTPTestServerError: Error {
    case alreadyStarted
    case startupFailed(String)
    case startupTimedOut
    case missingPort
}

/// A single-purpose HTTP/1.1 server bound only to the loopback interface.
/// The system assigns the port; each accepted connection receives one response
/// with Connection: close, so tests can count requests rather than connections.
final class LoopbackHTTPTestServer: @unchecked Sendable {
    typealias Handler = @Sendable (LoopbackHTTPRequest, Int) -> LoopbackHTTPResponse

    private let queue = DispatchQueue(label: "EligoTests.LoopbackHTTPTestServer")
    private let lock = NSLock()
    private let handler: Handler
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var storedRequests: [LoopbackHTTPRequest] = []
    private var storedPort: Int?

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    deinit {
        stop()
    }

    var port: Int {
        lock.withLock { storedPort ?? 0 }
    }

    var requests: [LoopbackHTTPRequest] {
        lock.withLock { storedRequests }
    }

    var requestCount: Int {
        lock.withLock { storedRequests.count }
    }

    func start() throws {
        guard lock.withLock({ self.listener == nil }) else { throw LoopbackHTTPTestServerError.alreadyStarted }

        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: 0)!)
        let startup = LoopbackHTTPListenerStartup()
        let semaphore = DispatchSemaphore(value: 0)

        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if let port = listener.port {
                    startup.finish(.success(port))
                } else {
                    startup.finish(.failure(LoopbackHTTPTestServerError.missingPort))
                }
                semaphore.signal()
            case .failed(let error):
                startup.finish(.failure(LoopbackHTTPTestServerError.startupFailed(String(describing: error))))
                semaphore.signal()
            case .cancelled:
                startup.finish(.failure(LoopbackHTTPTestServerError.startupFailed("listener cancelled")))
                semaphore.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)

        if semaphore.wait(timeout: .now() + 5) == .timedOut {
            listener.cancel()
            throw LoopbackHTTPTestServerError.startupTimedOut
        }
        let port = try startup.result().get()
        lock.withLock {
            self.listener = listener
            storedPort = Int(port.rawValue)
        }
    }

    func stop() {
        let (listener, connections) = lock.withLock { () -> (NWListener?, [NWConnection]) in
            let listener = self.listener
            let connections = Array(self.connections.values)
            self.listener = nil
            self.connections.removeAll()
            storedPort = nil
            return (listener, connections)
        }
        connections.forEach { $0.cancel() }
        guard let listener else { return }

        let semaphore = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .cancelled = state { semaphore.signal() }
        }
        listener.cancel()
        _ = semaphore.wait(timeout: .now() + 2)
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        lock.withLock { connections[id] = connection }
        connection.start(queue: queue)
        receiveHead(on: connection, id: id, accumulated: Data())
    }

    private func receiveHead(on connection: NWConnection, id: UUID, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var accumulated = accumulated
            if let data { accumulated.append(data) }

            if let range = accumulated.range(of: Data([13, 10, 13, 10])) {
                let headData = accumulated.subdata(in: 0..<range.upperBound)
                handleRequestHead(headData, connection: connection, id: id)
                return
            }
            guard error == nil, !isComplete, accumulated.count < 65_536 else {
                closeConnection(id)
                return
            }
            receiveHead(on: connection, id: id, accumulated: accumulated)
        }
    }

    private func handleRequestHead(_ data: Data, connection: NWConnection, id: UUID) {
        guard let request = Self.parseRequestHead(data) else {
            closeConnection(id)
            return
        }
        let (handler, ordinal): (Handler, Int) = lock.withLock {
            storedRequests.append(request)
            return (self.handler, storedRequests.count)
        }
        send(handler(request, ordinal), on: connection, id: id)
    }

    private func send(_ response: LoopbackHTTPResponse, on connection: NWConnection, id: UUID) {
        guard !response.closesWithoutResponse else {
            closeConnection(id)
            return
        }

        var lines = ["HTTP/1.1 \(response.statusCode) \(response.reason)"]
        lines.append("Content-Length: \(response.body.count)")
        lines.append("Connection: close")
        for header in response.headers where !["content-length", "connection"].contains(header.name.lowercased()) {
            lines.append("\(header.name): \(header.value)")
        }
        var responseBytes = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        responseBytes.append(response.body)
        let bytes = responseBytes

        if let gate = response.gate {
            DispatchQueue.global().async { [weak self] in
                gate.wait()
                guard let self else { return }
                self.queue.async {
                    self.writeResponse(bytes, on: connection, id: id)
                }
            }
        } else {
            writeResponse(bytes, on: connection, id: id)
        }
    }

    private func writeResponse(_ bytes: Data, on connection: NWConnection, id: UUID) {
        connection.send(
            content: bytes,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] _ in
                self?.closeConnection(id)
            }
        )
    }

    private func closeConnection(_ id: UUID) {
        let connection = lock.withLock { connections.removeValue(forKey: id) }
        connection?.cancel()
    }

    private static func parseRequestHead(_ data: Data) -> LoopbackHTTPRequest? {
        guard let rawHead = String(data: data, encoding: .utf8) else { return nil }
        var lines = rawHead.components(separatedBy: "\r\n")
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard let requestLine = lines.first else { return nil }
        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard requestParts.count == 3 else { return nil }

        let headers = lines.dropFirst().compactMap { line -> LoopbackHTTPHeader? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = String(line[..<colon])
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .init(charactersIn: " \t"))
            return LoopbackHTTPHeader(name: name, value: value)
        }
        return LoopbackHTTPRequest(
            method: String(requestParts[0]),
            target: String(requestParts[1]),
            headers: headers,
            rawHead: rawHead
        )
    }
}

private final class LoopbackHTTPListenerStartup: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: Result<NWEndpoint.Port, Error>?

    func finish(_ result: Result<NWEndpoint.Port, Error>) {
        lock.withLock {
            if storedResult == nil { storedResult = result }
        }
    }

    func result() -> Result<NWEndpoint.Port, Error> {
        lock.withLock {
            storedResult ?? .failure(LoopbackHTTPTestServerError.missingPort)
        }
    }
}
