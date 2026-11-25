import Foundation
import Network

/// Minimal HTTP/1.1 file server. Serves only:
///   /<token>/catalog.json, /<token>/g/<n>, /<token>/c/<n>
/// plus, while QR pairing is armed:
///   /morph-library/q_<pairing token>
/// Every response is a plain 200 with Content-Length and no range support,
/// matching what the TV client was observed to request (single full GET).
final class LibraryServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "library.server")
    private(set) var token = LibraryServer.makeToken()
    private var games: [ScannedGame] = []
    private var catalog = Data()
    private var pairingToken: String?
    private var pairingExpiry = Date.distantPast
    var onLog: ((String) -> Void)?

    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The configured port. (listener?.port is nil until the listener is ready, which showed as :0 in the address.)
    private(set) var port: UInt16 = 8787

    /// token: a previously generated token to keep serving the same catalog address
    /// across restarts. An invalid value is ignored and a fresh token is made.
    func start(port: UInt16 = 8787, games: [ScannedGame], baseHost: String, token: String? = nil) throws {
        stop()
        self.token = token.flatMap { QRPair.isToken($0) ? $0 : nil } ?? LibraryServer.makeToken()
        pairingToken = nil
        pairingExpiry = .distantPast
        self.games = games
        self.port = port
        // Build the catalog first: if it fails, no listener is left running.
        let base = "http://\(baseHost):\(port)/\(self.token)"
        catalog = try LibraryScanner.catalogJSON(games: games, base: base)
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true   // lets a refresh rebind the port right after cancel()
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        l.stateUpdateHandler = { [weak self] state in
            if case .failed(let e) = state { self?.onLog?("listener failed: \(e)") }
        }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: queue)
        listener = l
    }

    func stop() { listener?.cancel(); listener = nil }

    /// Lets the TV's QR flow find us: the scanned token is answered on
    /// /morph-library/q_<token> for a short window, then pairing closes by itself.
    /// No-op while the server is not running.
    func armPairing(token: String, lifetime: TimeInterval = 240) {
        queue.async {
            guard self.listener != nil, QRPair.isToken(token) else { return }
            self.pairingToken = token
            self.pairingExpiry = Date().addingTimeInterval(lifetime)
        }
    }

    func catalogURL(host: String) -> String { "http://\(host):\(port)/\(token)/catalog.json" }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let text = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            let first = text.components(separatedBy: "\r\n").first ?? ""
            let parts = first.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET" else { return self.send(conn, status: "405 Method Not Allowed", body: Data()) }
            self.route(String(parts[1]), conn)
        }
    }

    private func route(_ rawPath: String, _ conn: NWConnection) {
        let path = rawPath.split(separator: "?").first.map(String.init) ?? rawPath
        let seg = path.split(separator: "/").map(String.init)

        // TV "Connect with QR" probe: /morph-library/q_<pairing token>
        if seg.count == 2, seg[0] == "morph-library", seg[1].hasPrefix("q_") {
            let asked = String(seg[1].dropFirst(2))
            guard let armed = pairingToken, Date() < pairingExpiry, asked == armed else {
                return send(conn, status: "404 Not Found", body: Data())
            }
            return send(conn, status: "200 OK", type: "application/json",
                        body: QRPair.pairPayload(token: armed, catalogToken: token))
        }

        guard seg.count >= 2, seg[0] == token else { return send(conn, status: "404 Not Found", body: Data()) }
import Network

/// Minimal HTTP/1.1 file server. Serves only:
///   /<token>/catalog.json, /<token>/g/<n>, /<token>/c/<n>
/// plus, while QR pairing is armed:
///   /morph-library/q_<pairing token>
/// Every response is a plain 200 with Content-Length and no range support,
/// matching what the TV client was observed to request (single full GET).
final class LibraryServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "library.server")
    private(set) var token = LibraryServer.makeToken()
    private var games: [ScannedGame] = []
    private var catalog = Data()
    private var pairingToken: String?
    private var pairingExpiry = Date.distantPast
    var onLog: ((String) -> Void)?

    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The configured port. (listener?.port is nil until the listener is ready, which showed as :0 in the address.)
    private(set) var port: UInt16 = 8787

    /// token: a previously generated token to keep serving the same catalog address
    /// across restarts. An invalid value is ignored and a fresh token is made.
    func start(port: UInt16 = 8787, games: [ScannedGame], baseHost: String, token: String? = nil) throws {
        stop()
        self.token = token.flatMap { QRPair.isToken($0) ? $0 : nil } ?? LibraryServer.makeToken()
        pairingToken = nil
        pairingExpiry = .distantPast
        self.games = games
        self.port = port
        // Build the catalog first: if it fails, no listener is left running.
        let base = "http://\(baseHost):\(port)/\(self.token)"
        catalog = try LibraryScanner.catalogJSON(games: games, base: base)
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true   // lets a refresh rebind the port right after cancel()
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        l.stateUpdateHandler = { [weak self] state in
            if case .failed(let e) = state { self?.onLog?("listener failed: \(e)") }
        }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: queue)
        listener = l
    }

    func stop() { listener?.cancel(); listener = nil }

    /// Lets the TV's QR flow find us: the scanned token is answered on
    /// /morph-library/q_<token> for a short window, then pairing closes by itself.
    /// No-op while the server is not running.
    func armPairing(token: String, lifetime: TimeInterval = 240) {
        queue.async {
            guard self.listener != nil, QRPair.isToken(token) else { return }
            self.pairingToken = token
            self.pairingExpiry = Date().addingTimeInterval(lifetime)
        }
    }

    func catalogURL(host: String) -> String { "http://\(host):\(port)/\(token)/catalog.json" }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let text = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            let first = text.components(separatedBy: "\r\n").first ?? ""
            let parts = first.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET" else { return self.send(conn, status: "405 Method Not Allowed", body: Data()) }
            self.route(String(parts[1]), conn)
        }
    }

    private func route(_ rawPath: String, _ conn: NWConnection) {
        let path = rawPath.split(separator: "?").first.map(String.init) ?? rawPath
        let seg = path.split(separator: "/").map(String.init)

        // TV "Connect with QR" probe: /morph-library/q_<pairing token>
        if seg.count == 2, seg[0] == "morph-library", seg[1].hasPrefix("q_") {
            let asked = String(seg[1].dropFirst(2))
            guard let armed = pairingToken, Date() < pairingExpiry, asked == armed else {
                return send(conn, status: "404 Not Found", body: Data())
            }
            return send(conn, status: "200 OK", type: "application/json",
                        body: QRPair.pairPayload(token: armed, catalogToken: token))
        }

        guard seg.count >= 2, seg[0] == token else { return send(conn, status: "404 Not Found", body: Data()) }
        if seg.count == 2, seg[1] == "catalog.json" {
            return send(conn, status: "200 OK", type: "application/json", body: catalog)
        }
        guard seg.count == 3, let n = Int(seg[2]), games.indices.contains(n) else {
            return send(conn, status: "404 Not Found", body: Data())
        }
        let game = games[n]
        if seg[1] == "g" {
            sendFile(conn, url: game.fileURL, length: game.size, type: "application/octet-stream")
        } else if seg[1] == "c", let cover = game.coverURL {
            let len = (try? cover.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            sendFile(conn, url: cover, length: len, type: "image/webp")
        } else {
            send(conn, status: "404 Not Found", body: Data())
        }
    }

    private func header(_ status: String, type: String, length: Int) -> Data {
        Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
    }

    private func send(_ conn: NWConnection, status: String, type: String = "text/plain", body: Data) {
        conn.send(content: header(status, type: type, length: body.count) + body,
                  contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { _ in conn.cancel() })
    }

    /// Streams the file in 256 KiB chunks so a 512 MiB game never sits in memory.
    private func sendFile(_ conn: NWConnection, url: URL, length: Int, type: String) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return send(conn, status: "404 Not Found", body: Data())
        }
        conn.send(content: header("200 OK", type: type, length: length), completion: .contentProcessed { [weak self] _ in
            self?.pump(conn, handle)
        })
    }

    private func pump(_ conn: NWConnection, _ handle: FileHandle) {
        let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
        if chunk.isEmpty {
            try? handle.close()
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true,
                      completion: .contentProcessed { _ in conn.cancel() })
            return
        }
        conn.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil { try? handle.close(); conn.cancel(); return }
            self?.pump(conn, handle)
        })
    }
}
