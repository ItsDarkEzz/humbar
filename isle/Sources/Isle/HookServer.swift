import Foundation
import Network

final class HookExchange {
    let respond: (Data) -> Void
    var onClose: (() -> Void)?

    init(respond: @escaping (Data) -> Void) {
        self.respond = respond
    }
}

final class HookServer {
    typealias Handler = (_ body: [String: Any], _ exchange: HookExchange) -> Void

    private let port: UInt16
    private let tokens: Set<String>
    private let handler: Handler
    private let queue = DispatchQueue(label: "isle.hooks")
    private var listener: NWListener?
    private let inFlight = DispatchGroup()

    init(port: UInt16, tokens: Set<String>, handler: @escaping Handler) {
        self.port = port
        self.tokens = tokens
        self.handler = handler
    }

    func start() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else { return retry() }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self, port] state in
            if case .failed(let error) = state {
                FileHandle.standardError.write(Data("isle: port \(port) unavailable (\(error)), retrying; quit Humbar to free it\n".utf8))
                listener.cancel()
                self?.retry()
            }
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func retry() {
        listener = nil
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.start() }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = HTTPRequest(buffer) {
                self.route(request, on: connection)
            } else if done || error != nil || buffer.count > 8 << 20 {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private func route(_ request: HTTPRequest, on connection: NWConnection) {
        let parts = request.path.split(separator: "?", maxSplits: 1).map(String.init)
        let path = parts.first ?? ""
        let query = parts.count > 1 ? parts[1] : ""
        let name = path == "/hook" ? "claude" : (path.hasPrefix("/hook/") ? String(path.dropFirst(6)) : "")
        guard request.method == "POST", let agent = AgentKind(rawValue: name)?.rawValue else {
            return send(connection, status: "404 Not Found", body: Data("{}".utf8))
        }
        if !tokens.contains(request.headers["x-humbar-token"] ?? "") {
            return send(connection, status: "401 Unauthorized", body: Data("{}".utf8))
        }
        guard var json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] else {
            return send(connection, status: "400 Bad Request", body: Data("{}".utf8))
        }
        json["_agent"] = agent
        if let event = query.split(separator: "&").first(where: { $0.hasPrefix("event=") })?.dropFirst(6) {
            json["_event"] = String(event)
        }
        if case .hostPort(_, let remote) = connection.endpoint, let session = json["session_id"] as? String,
           let host = HostResolver.host(session: "\(agent):\(session)", remotePort: remote.rawValue) {
            json["_host"] = host
        }
        var answered = false
        var closed = false
        let exchange = HookExchange { [weak self] body in
            self?.queue.async {
                guard !answered, !closed else { return }
                answered = true
                self?.send(connection, status: "200 OK", body: body)
            }
        }
        let close = { [weak exchange] in
            guard !answered, !closed else { return }
            closed = true
            FileHandle.standardError.write(Data("isle: client closed a held hook\n".utf8))
            connection.cancel()
            exchange?.onClose?()
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: close()
            default: break
            }
        }
        watchForClose(connection, close: close)
        handler(json, exchange)
    }

    private func watchForClose(_ connection: NWConnection, close: @escaping () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, error in
            if done || error != nil { close() } else { self?.watchForClose(connection, close: close) }
        }
    }

    func drain(timeout: TimeInterval) {
        queue.sync {}
        _ = inFlight.wait(timeout: .now() + timeout)
    }

    private func send(_ connection: NWConnection, status: String, body: Data) {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        head.makeContiguousUTF8()
        inFlight.enter()
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { [inFlight] _ in
            connection.cancel()
            inFlight.leave()
        })
    }
}

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    init?(_ data: Data) {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<split.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[split.upperBound...]
        guard body.count >= length else { return nil }
        self.method = String(start[0])
        self.path = String(start[1])
        self.headers = headers
        self.body = Data(body.prefix(length))
    }
}
