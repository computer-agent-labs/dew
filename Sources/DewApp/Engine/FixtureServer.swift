import CryptoKit
import Foundation
import Network

/// Minimal HTTP/1.1 server for engine fixtures (Tests/Fixtures/engine), bound to loopback.
/// `127.0.0.1:<port>` and `localhost:<port>` are different origins (cross-origin popup tests).
/// Dynamic endpoints: /download, /auth (Basic), /redirect?to=, /status?code=, /slow?ms=, /echo.
final class FixtureServer: @unchecked Sendable {
  let root: URL
  private(set) var port: UInt16 = 0
  private var listener: NWListener?
  private let queue = DispatchQueue(label: "dew.fixture-server")

  init(root: URL) { self.root = root }

  var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
  var altBaseURL: URL { URL(string: "http://localhost:\(port)")! }

  func start() throws {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
    params.acceptLocalOnly = true
    let l = try NWListener(using: params)
    let ready = DispatchSemaphore(value: 0)
    l.stateUpdateHandler = { state in
      if case .ready = state { ready.signal() }
      if case .failed = state { ready.signal() }
    }
    l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
    l.start(queue: queue)
    _ = ready.wait(timeout: .now() + 5)
    port = l.port?.rawValue ?? 0
    listener = l
    // localhost may resolve to ::1 first; also listen on IPv6 loopback with the same port.
    let p6 = NWParameters.tcp
    p6.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv6(.loopback), port: NWEndpoint.Port(rawValue: port)!)
    if let l6 = try? NWListener(using: p6) {
      l6.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
      l6.start(queue: queue)
      listener6 = l6
    }
  }
  private var listener6: NWListener?

  func stop() {
    listener?.cancel()
    listener6?.cancel()
  }

  private func handle(_ conn: NWConnection) {
    conn.start(queue: queue)
    receive(conn, buffer: Data())
  }

  private func receive(_ conn: NWConnection, buffer: Data) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
      guard let self else { return }
      var buf = buffer
      if let data { buf.append(data) }
      if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
        let head = String(decoding: buf[buf.startIndex..<range.lowerBound], as: UTF8.self)
        self.respond(conn, head: head)
        return
      }
      if done || error != nil { conn.cancel(); return }
      self.receive(conn, buffer: buf)
    }
  }

  private func respond(_ conn: NWConnection, head: String) {
    let lines = head.components(separatedBy: "\r\n")
    let parts = lines.first?.split(separator: " ") ?? []
    let target = parts.count > 1 ? String(parts[1]) : "/"
    var headers: [String: String] = [:]
    for l in lines.dropFirst() {
      if let i = l.firstIndex(of: ":") {
        headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
      }
    }
    let comps = URLComponents(string: "http://x" + target)
    let path = comps?.path ?? "/"
    let query = Dictionary((comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })

    func send(_ status: Int, _ reason: String, _ body: Data, _ type: String, extra: [String: String] = [:]) {
      var h = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
      for (k, v) in extra { h += "\(k): \(v)\r\n" }
      h += "\r\n"
      var out = Data(h.utf8)
      out.append(body)
      conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    if let file = served(path) {
      requestLog(path)
      send(200, "OK", file.data, file.type)
      return
    }
    switch path {
    case "/download":
      let name = query["name"] ?? "fixture-download.txt"
      let size = Int(query["size"] ?? "") ?? 2048
      let body = Self.downloadBody(size: size)
      let disposition = ["Content-Disposition": "attachment; filename=\"\(name)\""]
      guard let hold = Int(query["hold"] ?? ""), hold > 0 else {
        send(200, "OK", body, "application/octet-stream", extra: disposition)
        return
      }
      // `hold` ms between the first half of the body and the rest: the download is under way meanwhile.
      var head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
      for (k, v) in disposition { head += "\(k): \(v)\r\n" }
      var first = Data((head + "\r\n").utf8)
      first.append(body.prefix(body.count / 2))
      conn.send(content: first, completion: .contentProcessed { _ in })
      queue.asyncAfter(deadline: .now() + .milliseconds(hold)) {
        conn.send(content: body.suffix(from: body.count / 2), completion: .contentProcessed { _ in conn.cancel() })
      }
    case "/auth":
      if let auth = headers["authorization"], auth.hasPrefix("Basic "),
         let decoded = Data(base64Encoded: String(auth.dropFirst(6))).map({ String(decoding: $0, as: UTF8.self) }),
         decoded == "dew:secret" {
        send(200, "OK", Data("<title>auth ok</title><p id=r>authorized</p>".utf8), "text/html")
      } else {
        send(401, "Unauthorized", Data("<title>auth required</title>".utf8), "text/html", extra: ["WWW-Authenticate": "Basic realm=\"DewFixture\""])
      }
    case "/redirect":
      send(302, "Found", Data(), "text/plain", extra: ["Location": query["to"] ?? "/"])
    case "/status":
      let code = Int(query["code"] ?? "") ?? 500
      send(code, "Status", Data("<title>status \(code)</title>".utf8), "text/html")
    case "/slow":
      let ms = Int(query["ms"] ?? "") ?? 1000
      queue.asyncAfter(deadline: .now() + .milliseconds(ms)) {
        send(200, "OK", Data("<title>slow</title><p>slow</p>".utf8), "text/html")
      }
    case "/echo":
      send(200, "OK", Data(head.utf8), "text/plain")
    default:
      var rel = path.removingPercentEncoding ?? path
      if rel.hasSuffix("/") { rel += "index.html" }
      let file = root.appendingPathComponent(String(rel.drop(while: { $0 == "/" })))
      guard file.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path),
            let data = try? Data(contentsOf: file) else {
        send(404, "Not Found", Data("<title>404</title>not found".utf8), "text/html")
        return
      }
      send(200, "OK", data, Self.mime(file.pathExtension))
    }
  }

  // Files a test serves at a path of its own (an extension's update manifest and CRX), and the requests they got.
  private let servedLock = NSLock()
  private var servedFiles: [String: (data: Data, type: String)] = [:]
  private var servedRequests: [String: Int] = [:]

  func serve(_ path: String, data: Data, type: String) {
    servedLock.withLock { servedFiles[path] = (data, type) }
  }

  /// Times `path` (a `serve`d file) was requested.
  func requests(_ path: String) -> Int { servedLock.withLock { servedRequests[path] ?? 0 } }

  private func served(_ path: String) -> (data: Data, type: String)? { servedLock.withLock { servedFiles[path] } }
  private func requestLog(_ path: String) { servedLock.withLock { servedRequests[path, default: 0] += 1 } }

  /// `/download` body: `size` bytes of A…Z.
  static func downloadBody(size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: 65 + ($0 % 26)) }) }

  /// Size of the self-tests' flagged download: Safe Browsing treats a body of this size as dangerous (its SHA-256 is
  /// on Chromium's manual download blocklist in self-test runs, see EngineWiring).
  static let flaggedDownloadSize = 4242
  static var flaggedDownloadSHA256: String {
    SHA256.hash(data: downloadBody(size: flaggedDownloadSize)).map { String(format: "%02x", $0) }.joined()
  }

  static func mime(_ ext: String) -> String {
    switch ext.lowercased() {
    case "html", "htm": return "text/html; charset=utf-8"
    case "js", "mjs": return "text/javascript"
    case "css": return "text/css"
    case "json": return "application/json"
    case "png": return "image/png"
    case "ico": return "image/x-icon"
    case "svg": return "image/svg+xml"
    case "webm": return "video/webm"
    case "mp4": return "video/mp4"
    case "pdf": return "application/pdf"
    default: return "application/octet-stream"
    }
  }
}
