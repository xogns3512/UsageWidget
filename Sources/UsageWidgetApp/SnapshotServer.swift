import Foundation
import Network
import UsageCore

/// Serves the latest snapshot JSON to the widget on 127.0.0.1 only.
/// The payload holds usage percentages and reset times, never credentials or account IDs.
final class SnapshotServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "snapshot-server")
    private var listener: NWListener?
    private var body = Data("{}".utf8)
    private(set) var startError: String?
    private var widgetFetchedAt: Date?

    /// Last time the widget extension itself (not any other local client) read the snapshot.
    var lastWidgetFetch: Date? { queue.sync { widgetFetchedAt } }

    func start() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback),
                                                     port: NWEndpoint.Port(rawValue: SharedConfig.port)!)
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                if case let .failed(error) = state { self?.startError = "\(error)" }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            startError = "\(error)"
        }
    }

    func update(_ data: Data) {
        queue.async { self.body = data }
    }

    private var systemBody = Data("null".utf8)
    private var systemWidgetFetchedAt: Date?

    func updateSystem(_ data: Data) {
        queue.async { self.systemBody = data }
    }

    /// Called with the body of `POST /claude-statusline` (from scripts/claude-statusline.sh).
    var onBridgePost: (@Sendable (Data) -> Void)?

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { return connection.cancel() }
            let buffer = buffer + (data ?? Data())
            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || buffer.count > 16384 { return connection.cancel() }
                return self.read(connection, buffer: buffer)
            }
            let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
            let lines = head.components(separatedBy: "\r\n")
            let requestLine = lines.first ?? ""
            if requestLine.hasPrefix("POST /claude-statusline") {
                let length = lines.lazy.compactMap { line -> Int? in
                    let parts = line.split(separator: ":", maxSplits: 1)
                    guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                    return Int(parts[1].trimmingCharacters(in: .whitespaces))
                }.first ?? 0
                let body = buffer[headerEnd.upperBound...]
                guard length <= 8192 else { return connection.cancel() }
                if body.count < length && !isComplete { return self.read(connection, buffer: buffer) }
                self.onBridgePost?(Data(body.prefix(length)))
                self.respond(connection, status: "204 No Content", body: Data())
            } else if requestLine.hasPrefix("GET /widget-status") {
                let at = self.widgetFetchedAt.map { String($0.timeIntervalSince1970) } ?? "null"
                let systemAt = self.systemWidgetFetchedAt.map { String($0.timeIntervalSince1970) } ?? "null"
                self.respond(connection, status: "200 OK",
                             body: Data("{\"lastWidgetFetch\":\(at),\"lastSystemWidgetFetch\":\(systemAt)}".utf8))
            } else if requestLine.hasPrefix("GET /system.json") {
                if head.contains("UsageWidgetExtension") { self.systemWidgetFetchedAt = Date() }
                self.respond(connection, status: "200 OK", body: self.systemBody)
            } else if requestLine.hasPrefix("GET ") {
                if head.contains("UsageWidgetExtension") { self.widgetFetchedAt = Date() }
                self.respond(connection, status: "200 OK", body: self.body)
            } else {
                self.respond(connection, status: "405 Method Not Allowed", body: Data())
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
