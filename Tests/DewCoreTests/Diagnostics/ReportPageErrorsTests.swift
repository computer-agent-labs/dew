import XCTest
@testable import DewCore

/// A problem report's `page-errors.txt`: only the page's errors, each its message and where it happened, every address
/// a site, and nothing personal the error text carried.
final class ReportPageErrorsTests: XCTestCase {
  private func frame(_ url: String, _ function: String = "", line: Int = 0, column: Int = 0) -> [String: Any] {
    ["functionName": function, "url": url, "lineNumber": line, "columnNumber": column]
  }

  private func console(_ type: String, _ args: [[String: Any]], at top: [String: Any]? = nil) -> (String, [String: Any]) {
    var params: [String: Any] = ["type": type, "args": args, "timestamp": 1.0]
    if let top { params["stackTrace"] = ["callFrames": [top]] }
    return ("Runtime.consoleAPICalled", params)
  }

  private func exception(_ description: String, at top: [String: Any]) -> (String, [String: Any]) {
    ("Runtime.exceptionThrown", ["timestamp": 1.0, "exceptionDetails": [
      "text": "Uncaught", "exception": ["type": "object", "subtype": "error", "description": description],
      "stackTrace": ["callFrames": [top, frame("https://www.example.com/app.js", "caller", line: 9)]],
    ] as [String: Any]])
  }

  private func log(_ level: String, _ source: String, _ text: String, url: String? = nil) -> (String, [String: Any]) {
    var entry: [String: Any] = ["level": level, "source": source, "text": text, "timestamp": 1.0]
    if let url { entry["url"] = url }
    return ("Log.entryAdded", ["entry": entry])
  }

  private func entries(_ events: [(String, [String: Any])]) -> [ReportPageErrors.Entry] {
    events.compactMap { ReportPageErrors.entry(method: $0.0, params: $0.1) }
  }

  /// Which events count, and what each keeps: the top frame only, its address a site; console.error's objects dropped.
  func testOnlyErrorsCountEachWithItsTopFrameAndSite() throws {
    let script = "https://cdn.example.com/_next/static/chunks/page-3f2a.js?v=12#x"
    let events = [
      exception("TypeError: Cannot read properties of undefined (reading 'map')\n    at Gallery (…)",
                at: frame(script, "Gallery", line: 0, column: 48210)),
      console("error", [["type": "string", "value": "Order failed"],
                        ["type": "object", "preview": ["properties": [["name": "email", "value": "jane@example.com"]]]],
                        ["type": "number", "value": 500]], at: frame(script, "submit", line: 6, column: 9920)),
      console("assert", [["type": "string", "value": "cart is empty"]], at: frame("chrome-extension://abcdefghijklmnop/content.js", "check")),
      console("error", [["type": "string", "value": "%cstyled %cwords"], ["type": "string", "value": "color: red"],
                        ["type": "string", "value": "font-weight: bold"]]),
      console("log", [["type": "string", "value": "hello from the page"]]),
      console("warning", [["type": "string", "value": "deprecated"]]),
      console("info", [["type": "string", "value": "loaded"]]),
      log("error", "network", "Failed to load resource: net::ERR_BLOCKED_BY_CLIENT", url: "https://www.googletagmanager.com/gtm.js?id=GTM-1"),
      log("error", "javascript", "Uncaught TypeError: a duplicate of the exception"),
      log("warning", "violation", "Forced reflow"),
    ]
    let found = entries(events)
    XCTAssertEqual(found.map(\.message), [
      "Uncaught TypeError: Cannot read properties of undefined (reading 'map')",
      "console.error: Order failed [object] 500",
      "Assertion failed: cart is empty",
      "console.error: styled words",
      "Failed to load resource: net::ERR_BLOCKED_BY_CLIENT",
    ])
    XCTAssertEqual(found[4].request, "googletagmanager.com", "a request's site, apart from its words")
    XCTAssertEqual(found[0], .init(message: found[0].message, function: "Gallery", site: "example.com", line: 1, column: 48211),
                   "the top frame alone, 1-based, its address the site")
    XCTAssertEqual(found[2].site, "<extension>", "an extension says it's one, never which")
    XCTAssertNil(found[3].site, "no frame, no place")

    let text = try XCTUnwrap(ReportPageErrors.attachment(site: "example.com", entries: found)?.text)
    for left in ["page-3f2a", "_next", "v=12", "#x", "jane", "hello from the page", "deprecated", "loaded", "GTM-1", "abcdefghijklmnop",
                 "caller", "color: red", "Forced reflow"] {
      XCTAssertFalse(text.contains(left), "\(left) stays on the Mac:\n\(text)")
    }
    XCTAssertTrue(text.contains("1. Uncaught TypeError: Cannot read properties of undefined (reading 'map')\n   at Gallery (example.com, line 1, column 48211)"),
                  text)
    XCTAssertTrue(text.contains("5. Failed to load resource: net::ERR_BLOCKED_BY_CLIENT (googletagmanager.com)"), text)
  }

  /// Error text keeps its words and loses what's personal: emails, tokens, secret values, ids, long numbers, paths and
  /// queries, and a tenant's name on a shared host; Dew's own line and column numbers, short codes and the page's own
  /// site stay.
  func testPersonalTextInAnErrorIsMasked() throws {
    // Joined at run time, so secret scanners don't read the made-up key as a real one.
    let key = "sk_" + "live_51HxQ2abcdefghijklmnopqrstuvwxyz0123"
    let found = [
      ReportPageErrors.Entry(message: "console.error: Order 4111 1111 1111 1111 for jane.doe@example.com failed (status 500)",
                             function: "submit", site: "example.com", line: 7, column: 9921),
      ReportPageErrors.Entry(message: "Session 8f14e45f-ceea-467a-a0a5-1234567890ab expired, call +1 415-555-0100 or ref 1796322063052"),
      ReportPageErrors.Entry(message: "Bad token \(key) at https://api.example.com/v1/users/42?key=s3cret"),
      ReportPageErrors.Entry(message: "Minified React error #418; HTTP 404 in chunk 4a3f2b1"),
      ReportPageErrors.Entry(message: "Failed to fetch /api/users/jane-doe/orders?session=ab12cd34ef56&email=jane.doe%40example.com"),
      ReportPageErrors.Entry(message: "User 64b7f0c2e4b0a1d2c3e4f5a6 not found"),
      ReportPageErrors.Entry(message: "no profile for user_12345678 (acct_1NqXyZ2eZvKYlo2C)"),
      ReportPageErrors.Entry(message: "Firebase: no document for uid kX9mP2qR7sT4vW8yZ1aB3cD5eF6g"),
      ReportPageErrors.Entry(message: "token=a1b2c3d4e5f6g7h8i9j0 rejected; mode=dark kept"),
      ReportPageErrors.Entry(message: "CORS: https://acme-corp.atlassian.net/rest/api/2/issue blocked; also https://jane-doe.github.io/x"),
      ReportPageErrors.Entry(message: "Script from jane-doe.github.io/app.js and https://www.example.com/a/b failed"),
      ReportPageErrors.Entry(message: "Call 415.555.0100 or (415) 555-0199"),
      ReportPageErrors.Entry(message: "Load failed", request: "jane-doe.github.io"),
      ReportPageErrors.Entry(message: "Your IP 73.12.34.56 is blocked; dev server 127.0.0.1 and 192.168.1.20 fine"),
      ReportPageErrors.Entry(message: "http://73.12.34.56:8080/x refused"),
      ReportPageErrors.Entry(message: #"Bad body {"session":"q9w8e7r6t5y4","mode":"dark"}"#),
      ReportPageErrors.Entry(message: "could not reach jane-doe.github.io; see www.example.com"),
      ReportPageErrors.Entry(message: "(error: https://example.com/a/b) then https://www.example.com/x."),
      ReportPageErrors.Entry(message: "Failed to execute 'drawImage' on 'CanvasRenderingContext2D': not a WebGL2RenderingContext"),
      ReportPageErrors.Entry(message: "Uint8ClampedArray too short for OffscreenCanvasRenderingContext2D"),
      ReportPageErrors.Entry(message: "Bad session Qwertyuiop2Asdfghjkl-Zx9_Vb8Nm7Lp4K and sess_Mozilla5Firefox2Chrome-x9Q_7 refused",
                             function: "OffscreenCanvasRenderingContext2D.drawImage"),
      ReportPageErrors.Entry(message: "Chrome/120.0.0.0 unsupported"),
    ]
    // A file keeps 20 errors: ten rows to a file, so none is cut from the middle.
    let text = try stride(from: 0, to: found.count, by: 10).map {
      try XCTUnwrap(ReportPageErrors.attachment(site: "example.com", entries: Array(found[$0..<min($0 + 10, found.count)]))?.text)
    }.joined(separator: "\n")
    for gone in ["4111", "jane", "8f14e45f", "415-555", "1796322063052", "sk_live", "/v1/users", "s3cret", "/api", "ab12cd34ef56",
                 "64b7f0c2", "12345678", "1NqXyZ2e", "kX9mP2qR", "a1b2c3d4", "acme-corp", "/rest", "415.555", "555-0199", "73.12", "q9w8e7r6", "Qwertyuiop", "Zx9", "Mozilla5", "x9Q"] {
      XCTAssertFalse(text.contains(gone), "\(gone) masked:\n\(text)")
    }
    for kept in ["Order <number> for <email> failed (status 500)", "at submit (example.com, line 7, column 9921)", "Session <id> expired",
                 "Bad token <token> at https://example.com", "React error #418", "HTTP 404", "chunk 4a3f2b1",
                 "Failed to fetch /…?…", "User <id> not found", "no profile for user_<number> (acct_<token>)", "uid <token>",
                 "token=<token> rejected; mode=dark kept", "CORS: https://atlassian.net blocked; also https://<name>.github.io",
                 "Script from <name>.github.io and https://example.com failed", "Call <number> or <number>",
                 "Load failed (<name>.github.io)", "Your IP <ip> is blocked; dev server 127.0.0.1 and 192.168.1.20 fine",
                 "http://<ip> refused", #"Bad body {"session":"<token>","mode":"dark"}"#,
                 "could not reach <name>.github.io; see www.example.com",
                 "(error: https://example.com) then https://example.com.",
                 "Failed to execute 'drawImage' on 'CanvasRenderingContext2D': not a WebGL2RenderingContext",
                 "Uint8ClampedArray too short for OffscreenCanvasRenderingContext2D",
                 "Bad session <token> and <token> refused\n   at OffscreenCanvasRenderingContext2D.drawImage",
                 "Chrome/120.0.0.0 unsupported"] {
      XCTAssertTrue(text.contains(kept), "\(kept) kept:\n\(text)")
    }
    let own = try XCTUnwrap(ReportPageErrors.attachment(site: "jane-doe.github.io", entries: [
      .init(message: "Failed at https://jane-doe.github.io/blog/post", site: "jane-doe.github.io", line: 3),
    ])?.text)
    XCTAssertTrue(own.contains("Failed at https://jane-doe.github.io\n   at jane-doe.github.io, line 3"), "the page's own site, as the row names it:\n\(own)")
  }

  /// Repeats are counted once; past 20 errors the first 10 and the last 10 go, with the middle counted; a long message
  /// is cut, and the file never passes its cap.
  func testRepeatsCollapseAndTheFileStaysWithinItsCaps() throws {
    XCTAssertNil(ReportPageErrors.attachment(site: "example.com", entries: []), "no errors, no file")

    let same = ReportPageErrors.Entry(message: "Uncaught Error: hydration failed", site: "example.com", line: 1, column: 5)
    let twice = try XCTUnwrap(ReportPageErrors.attachment(site: "example.com", entries: [same, same])?.text)
    XCTAssertTrue(twice.contains("1. Uncaught Error: hydration failed (2 times)"), twice)
    XCTAssertFalse(twice.contains("2. "), twice)

    let many = (1...34).map { ReportPageErrors.Entry(message: "Error: number \(String(repeating: "x", count: $0)) went wrong") }
    let text = try XCTUnwrap(ReportPageErrors.attachment(site: "example.com", entries: many)?.text)
    XCTAssertTrue(text.contains("10. Error: number \(String(repeating: "x", count: 10)) went"), text)
    XCTAssertTrue(text.contains("14 more errors in between, not sent."), text)
    XCTAssertTrue(text.contains("25. Error: number \(String(repeating: "x", count: 25)) went"), text)
    XCTAssertFalse(text.contains("11. "), text)
    XCTAssertFalse(text.contains("24. "), text)

    let long = (1...40).map { (n: Int) in ReportPageErrors.Entry(message: "Error \(n) " + String(repeating: "word ", count: 200), site: "example.com", line: n) }
    let file = try XCTUnwrap(ReportPageErrors.attachment(site: "example.com", entries: long))
    XCTAssertLessThanOrEqual(file.bytes, ReportPageErrors.byteLimit)
    let text2 = try XCTUnwrap(file.text)
    XCTAssertFalse(text2.contains("word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word"),
                   "each message cut at its limit")
    XCTAssertTrue(text2.hasPrefix("Errors on example.com"), text2)
    XCTAssertTrue(text2.contains("1. Error 1 "), "the first stays:\n\(text2)")
    XCTAssertTrue(text2.contains("40. Error 40 "), "the last stays:\n\(text2)")
    XCTAssertEqual(file.kind, .log)
    XCTAssertEqual(file.name, ReportPageErrors.fileName)
  }
}
