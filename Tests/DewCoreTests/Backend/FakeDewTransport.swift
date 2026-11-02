import Foundation
@testable import DewCore

/// Canned backend for unit tests: answers by method + path, records every request (body included).
final class FakeDewTransport: DewHTTPTransport, @unchecked Sendable {
  struct Response {
    var status: Int
    var body: Data
    var headers: [String: String] = [:]
    static func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> Response {
      Response(status: status, body: (try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])) ?? Data(), headers: headers)
    }
    static func text(_ text: String, status: Int = 200) -> Response { Response(status: status, body: Data(text.utf8)) }
    static func data(_ data: Data, status: Int = 200) -> Response { Response(status: status, body: data) }
  }

  private let lock = NSLock()
  private var routes: [String: Response] = [:]
  private var _requests: [URLRequest] = []
  /// Lines served by `lines(_:)` (SSE).
  var sseLines: [String] = []
  var sseStatus = 200
  /// Awaited before answering (`"POST /v1/…"`): holds a request open while a test does something else.
  var gate: (@Sendable (String) async -> Void)?
  /// No connection: every request fails before reaching a server.
  var offline = false

  var requests: [URLRequest] { lock.withLock { _requests } }

  func set(_ method: String, _ path: String, _ response: Response) {
    lock.withLock { routes["\(method) \(path)"] = response }
  }

  func requests(_ method: String, _ path: String) -> [URLRequest] {
    requests.filter { $0.httpMethod == method && $0.url?.path == path }
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let key = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
    let response = lock.withLock { () -> Response? in
      _requests.append(request)
      return routes[key]
    }
    await gate?(key)
    if lock.withLock({ offline }) { throw URLError(.notConnectedToInternet) }
    guard let response else {
      return (Data(#"{"error":{"code":"not_found","message":"no route"}}"#.utf8),
              HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
    }
    return (response.body, HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: nil, headerFields: response.headers)!)
  }

  func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
    let (lines, status) = lock.withLock { () -> ([String], Int) in
      _requests.append(request)
      return (sseLines, sseStatus)
    }
    let stream = AsyncThrowingStream<String, any Error> { continuation in
      for line in lines { continuation.yield(line) }
      continuation.finish()
    }
    return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, stream)
  }
}

extension URLRequest {
  var jsonBody: [String: Any]? {
    httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
  }
  var bodyText: String { httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "" }
}

enum DewTestConfig {
  static let config = DewBackendConfig(apiBase: URL(string: "https://api.example.test")!, appVersion: "0.0.0", deviceID: "device-A",
                                         deviceName: "Test Mac · Dew")

  /// A `user` object as the server sends it.
  static func user(id: String = "u_1", email: String = "a@b.com", name: String = "Ann", providers: [String] = ["email"],
                   picture: String? = nil, marks: [String: Bool] = [:]) -> [String: Any] {
    var u: [String: Any] = ["id": id, "email": email, "name": name, "createdAt": 1_790_000_000_000.0, "providers": providers]
    for (key, value) in marks { u[key] = value }
    u["pictureUrl"] = picture ?? NSNull()
    return u
  }

  /// A sync head as the server sends it.
  static func head(id: String = "s1", version: Int = 1, deviceId: String = "device-B", deviceName: String = "Other Mac · Dew",
                   clientTime: Double = 1_790_706_821.5, format: String = "dew-session", formatVersion: Int = 1, encoding: String = "deflate",
                   sha256: String = String(repeating: "a", count: 64), size: Int = 10, cookies: Bool = true) -> [String: Any] {
    ["id": id, "version": version, "sha256": sha256, "size": size, "encoding": encoding, "format": format, "formatVersion": formatVersion,
     "appVersion": "0.0.0", "deviceId": deviceId, "deviceName": deviceName, "includesCookies": cookies, "includesPrivate": false,
     "clientTime": clientTime, "createdAt": 1_790_706_822_000.0]
  }

  /// `GET /v1/me`.
  static func me(user: [String: Any] = user(), head: [String: Any]? = nil, used: Double = 0) -> [String: Any] {
    ["user": user, "sync": ["head": head.map { $0 as Any } ?? NSNull()], "ai": ["requests": 0, "used": used]]
  }
}
