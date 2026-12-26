import Foundation
import Network
import FocusLockCore
import FocusLockXPC

/// Serves the local read-only block page on the loopback interface only.
///
/// It binds to 127.0.0.1:focusLockBlockPagePort, answers only `GET /` and
/// `GET /blocked?host=...`, adds a strict Content-Security-Policy and never
/// changes session or policy state. The HTML comes from
/// `BlockPageHTML` in the core (tested on Linux). The page says that a
/// temporary exception must be granted in the app, where the daemon applies
/// its normal checks.
final class LocalBlockPageServer {

    private let queue = DispatchQueue(label: "com.focuslock.daemon.blockpage")
    private let stateLock = NSLock()
    private var listener: NWListener?
    private var running = false
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private let info: (String) -> BlockedPageInfo?
    private let log: (String) -> Void

    init(info: @escaping (String) -> BlockedPageInfo?, log: @escaping (String) -> Void) {
        self.info = info
        self.log = log
    }

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    private func setRunning(_ value: Bool) {
        stateLock.lock()
        running = value
        stateLock.unlock()
    }

    func start() {
        guard let port = NWEndpoint.Port(rawValue: focusLockBlockPagePort) else {
            log("local block page: invalid port \(focusLockBlockPagePort)")
            return
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(focusLockBlockPageHost),
            port: port
        )
        do {
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.setRunning(true)
                    self?.log("local block page listening on http://\(focusLockBlockPageHost):\(focusLockBlockPagePort)/blocked")
                case .failed(let error):
                    self?.setRunning(false)
                    self?.log("local block page failed: \(error.localizedDescription)")
                case .cancelled:
                    self?.setRunning(false)
                default:
                    break
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            log("local block page could not start: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            guard let self = self else { return }
            for connection in self.connections.values {
                connection.cancel()
            }
            self.connections.removeAll()
        }
        setRunning(false)
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        // A local process could open many idle connections. Keep the server
        // bounded so it cannot use up the daemon's file descriptors.
        guard connections.count < 32 else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.close(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var request = buffer
            if let data = data { request.append(data) }
            if let end = request.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: request[..<end.lowerBound], as: UTF8.self)
                self.respond(to: connection, requestHead: head)
                return
            }
            if request.count > 16_384 || isComplete || error != nil {
                self.send(connection, response: Self.response(
                    status: "431 Request Header Fields Too Large",
                    body: "Bad request.",
                    contentType: "text/plain; charset=utf-8"
                ))
                return
            }
            self.receive(on: connection, buffer: request)
        }
    }

    private func respond(to connection: NWConnection, requestHead: String) {
        let lines = requestHead.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first?.split(separator: " "), requestLine.count >= 2 else {
            send(connection, response: Self.response(status: "400 Bad Request", body: "Bad request.", contentType: "text/plain; charset=utf-8"))
            return
        }
        let method = String(requestLine[0]).uppercased()
        let target = String(requestLine[1])
        guard method == "GET" else {
            send(connection, response: Self.response(status: "405 Method Not Allowed", body: "Only GET is supported.", contentType: "text/plain; charset=utf-8"))
            return
        }
        let pathTarget = target.hasPrefix("/") ? target : "/" + target
        let components = URLComponents(string: "http://\(focusLockBlockPageHost)\(pathTarget)")
        let path = components?.path ?? "/"
        guard path == "/" || path == "/blocked" else {
            send(connection, response: Self.response(status: "404 Not Found", body: "Not found.", contentType: "text/plain; charset=utf-8"))
            return
        }
        let host = (components?.queryItems?.first(where: { $0.name == "host" })?.value ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pageInfo = host.isEmpty ? nil : info(host)
        let html = BlockPageHTML.render(host: host, info: pageInfo)
        send(connection, response: Self.response(
            status: "200 OK",
            body: html,
            contentType: "text/html; charset=utf-8",
            extraHeaders: [
                "Content-Security-Policy": BlockPageHTML.contentSecurityPolicy,
                "Referrer-Policy": "no-referrer"
            ]
        ))
    }

    private static func response(
        status: String,
        body: String,
        contentType: String,
        extraHeaders: [String: String] = [:]
    ) -> Data {
        let bodyData = Data(body.utf8)
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(bodyData.count)\r\n"
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "X-Content-Type-Options: nosniff\r\n"
        for key in extraHeaders.keys.sorted() {
            if let value = extraHeaders[key] {
                header += "\(key): \(value)\r\n"
            }
        }
        header += "\r\n"
        return Data(header.utf8) + bodyData
    }

    private func send(_ connection: NWConnection, response: Data) {
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in
            self?.close(connection)
        })
    }

    private func close(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }
}
