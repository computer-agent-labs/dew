#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation

/// Client for scripts/fixture-server.mjs (URLs + out-of-band assertions via /__report and /__hits).
@MainActor
final class E2EFixtures {
  let baseURL: URL
  private(set) var altOrigin: URL?
  private(set) var refusedOrigin: URL?
  /// A server that's down until `setComeback(up: true)` (the same pages as the alt origin).
  private(set) var comebackOrigin: URL?
  private(set) var invalidHostURL: URL?
  /// The alt pages over TLS with a self-signed certificate (`https://localhost:<port>`): a certificate warning with no
  /// internet. Nil when the server couldn't make one.
  private(set) var badCertOrigin: URL?
  /// The bad-certificate pages from a server that also asks for a client certificate nobody has. Nil without it.
  private(set) var certificateAskingOrigin: URL?
  /// The bad-certificate server behind one still starting (`https://localhost:<port>`): while `setStarting(ms:)` runs,
  /// every handshake is refused (ERR_SSL_VERSION_OR_CIPHER_MISMATCH); after it, the certificate warning. Nil without it.
  private(set) var startingOrigin: URL?
  private let session: URLSession

  init(baseURL: URL) {
    self.baseURL = baseURL
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 10
    cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
    session = URLSession(configuration: cfg)
  }

  func url(_ path: String, _ query: [String: String] = [:], alt: Bool = false) -> URL {
    let base = alt ? (altOrigin ?? baseURL) : baseURL
    var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
    let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
    comps.path = parts[0].hasPrefix("/") ? parts[0] : "/" + parts[0]
    var items = parts.count > 1 ? (URLComponents(string: "?" + parts[1])?.queryItems ?? []) : []
    items += query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    comps.queryItems = items.isEmpty ? nil : items
    // URLComponents leaves a value's "+" as is, which the page's URLSearchParams reads as a space ("meta+l" → "meta l").
    comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return comps.url!
  }

  /// Loads /__config.js (alt/refused origins). Returns false when the server is unreachable.
  @discardableResult
  func loadConfig() async -> Bool {
    guard let (data, _) = try? await session.data(from: url("/__config.js")), let text = String(data: data, encoding: .utf8),
          let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else { return false }
    let cfg = JSONValue.parse(String(text[start...end]))
    altOrigin = cfg["altOrigin"].string.flatMap(URL.init(string:))
    refusedOrigin = cfg["refusedOrigin"].string.flatMap(URL.init(string:))
    comebackOrigin = cfg["comebackOrigin"].string.flatMap(URL.init(string:))
    invalidHostURL = cfg["invalidHostURL"].string.flatMap(URL.init(string:))
    badCertOrigin = cfg["badCertOrigin"].string.flatMap { $0.isEmpty ? nil : URL(string: $0 + "/") }
    certificateAskingOrigin = cfg["certificateAskingOrigin"].string.flatMap { $0.isEmpty ? nil : URL(string: $0 + "/") }
    startingOrigin = cfg["startingOrigin"].string.flatMap { $0.isEmpty ? nil : URL(string: $0 + "/") }
    return true
  }

  func get(_ path: String, _ query: [String: String] = [:]) async -> JSONValue {
    guard let (data, _) = try? await session.data(from: url(path, query)) else { return .null }
    return JSONValue.parse(data)
  }

  private func send(_ method: String, _ path: String, _ query: [String: String] = [:]) async {
    var req = URLRequest(url: url(path, query))
    req.httpMethod = method
    _ = try? await session.data(for: req)
  }

  /// Value a page posted with F.post(key) (key is "<page>.<key>", e.g. "popup.provider.hasOpener"); .null if none.
  func report(_ key: String) async -> JSONValue { await get("/__report", ["key": key])["value"] }
  func clearReport(_ key: String) async { await send("DELETE", "/__report", ["key": key]) }
  func clearReports() async { await send("DELETE", "/__reports") }
  /// Number of HTTP requests the server saw for `path` (pathname only).
  func hits(_ path: String) async -> Int { await get("/__hits", ["path": path])["count"].int ?? 0 }
  func resetHits() async { await send("DELETE", "/__hits") }
  /// Closes or opens a gate (`/gate?key=K`: a script held while it's closed); true when it is closed now.
  @discardableResult
  func setGate(_ key: String, closed: Bool) async -> Bool { await get("/__gate", ["key": key, "state": closed ? "closed" : "open"])["closed"].bool ?? false }
  /// Starts or stops the comeback server; true when it is up now.
  @discardableResult
  func setComeback(up: Bool) async -> Bool { await get("/__comeback", ["state": up ? "up" : "down"])["up"].bool ?? false }
  /// `startingOrigin` refuses every handshake for the next `ms` (0: none, from now), and its count of refused ones starts
  /// over; true when it's refusing now.
  @discardableResult
  func setStarting(ms: Int) async -> Bool { await get("/__starting", ["ms": String(ms)])["refusing"].bool ?? false }
  /// The handshakes `startingOrigin` refused since the last `setStarting`.
  func startingRefused() async -> Int { await get("/__startingCount")["refused"].int ?? 0 }
  func healthy() async -> Bool {
    guard let (data, _) = try? await session.data(from: url("/__health")) else { return false }
    return String(data: data, encoding: .utf8) == "ok"
  }
}
