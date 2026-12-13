import XCTest
@testable import DewCore

/// `dew console`, `dew network` and `dew ui state` in DewCore: reading DevTools events, redaction, the HAR, `--since`,
/// and the UI state's encoding.
@MainActor
final class DewLogsTests: XCTestCase {
  // MARK: Console

  func testConsoleCallFormatsItsArguments() throws {
    let entry = try XCTUnwrap(DewConsoleEvents.entry(method: "Runtime.consoleAPICalled", params: [
      "type": "log", "timestamp": 1_700_000_000_000.0,
      "args": [
        ["type": "string", "value": "%s has %d items %c(styled)"], ["type": "string", "value": "cart"], ["type": "number", "value": 3.0],
        ["type": "string", "value": "color: red"],
        ["type": "object", "preview": ["description": "Object", "overflow": false, "properties": [
          ["name": "a", "type": "number", "value": "1"], ["name": "b", "type": "string", "value": "x"]]]],
        ["type": "object", "subtype": "array", "preview": ["subtype": "array", "overflow": true, "properties": [["name": "0", "type": "number", "value": "1"]]]],
        ["type": "undefined"], ["type": "object", "subtype": "null"],
      ] as [[String: Any]],
      "stackTrace": ["callFrames": [["functionName": "f", "url": "https://a.test/app.js", "lineNumber": 9, "columnNumber": 4]]],
    ]))
    XCTAssertEqual(entry.text, "cart has 3 items (styled) {a: 1, b: \"x\"} [1, …] undefined null")
    XCTAssertEqual(entry.level, .info)
    XCTAssertEqual(entry.time, Date(timeIntervalSince1970: 1_700_000_000))
    XCTAssertEqual(entry.url, "https://a.test/app.js", "a plain log says where it came from")
    XCTAssertEqual(entry.line, 10, "lines are counted from 1")
    XCTAssertEqual(entry.stack, [])
    XCTAssertTrue(entry.logText.hasSuffix("(https://a.test/app.js:10:5)"))
  }

  /// A page's numbers past what an `Int` holds are written as the console would, never converted (which traps).
  func testNumbersPastAnIntDontTakeDewDown() throws {
    let entry = try XCTUnwrap(DewConsoleEvents.entry(method: "Runtime.consoleAPICalled", params: [
      "type": "log", "timestamp": 1_700_000_000_000.0,
      "args": [["type": "string", "value": "%d %i %d"], ["type": "number", "value": 1e19], ["type": "number", "value": -1e300],
               ["type": "number", "value": 42.9]] as [[String: Any]],
    ]))
    XCTAssertEqual(entry.text, "1e+19 -1e+300 42")
    let line = DewNetworkEntry(id: "1", method: "GET", url: "https://a.test/", type: "Fetch", started: Date(), duration: 1e300, status: 200)
    XCTAssertFalse(line.logText(redacting: false).contains(" ms "), "a duration no Int holds isn't printed")
    XCTAssertNil(DewLogFormat.whole(.nan))
    XCTAssertNil(DewLogFormat.whole(1e19))
    XCTAssertEqual(DewLogFormat.whole(-3), -3)
  }

  func testOnlyDewsOwnLogsAreReplaced() {
    XCTAssertTrue(DewLogFormat.isDewLog(name: "console.log", head: Data("14:02:03.120 info    hello\n".utf8)))
    XCTAssertTrue(DewLogFormat.isDewLog(name: "requests.jsonl", head: Data("{\"url\":\"https://a.test/\"}\n".utf8)))
    XCTAssertTrue(DewLogFormat.isDewLog(name: "page.har", head: Data("{\n  \"log\"".utf8)))
    XCTAssertTrue(DewLogFormat.isDewLog(name: "empty.log", head: Data()), "a listing with nothing in it")
    XCTAssertFalse(DewLogFormat.isDewLog(name: ".zshrc", head: Data("export PATH=…\n".utf8)))
    XCTAssertFalse(DewLogFormat.isDewLog(name: "notes.txt", head: Data("Meeting notes\n".utf8)))
    XCTAssertFalse(DewLogFormat.isDewLog(name: "package.json", head: Data("{\n".utf8)), "JSON that isn't a log's")
  }

  func testConsoleErrorKeepsItsStack() throws {
    let entry = try XCTUnwrap(DewConsoleEvents.entry(method: "Runtime.consoleAPICalled", params: [
      "type": "error", "args": [["type": "string", "value": "boom"]],
      "stackTrace": ["callFrames": [["functionName": "", "url": "https://a.test/x.js", "lineNumber": 0, "columnNumber": 0],
                                    ["functionName": "load", "url": "https://a.test/x.js", "lineNumber": 4, "columnNumber": 2]]],
    ]))
    XCTAssertEqual(entry.level, .error)
    XCTAssertEqual(entry.stack, ["at https://a.test/x.js:1:1", "at load (https://a.test/x.js:5:3)"])
    let lines = entry.logText.components(separatedBy: "\n")
    XCTAssertTrue(lines[0].contains("error   boom"), lines[0])
    XCTAssertEqual(lines[1], "    at https://a.test/x.js:1:1")
  }

  func testUncaughtExceptionTakesTheFirstLineOfItsDescription() throws {
    let entry = try XCTUnwrap(DewConsoleEvents.entry(method: "Runtime.exceptionThrown", params: [
      "timestamp": 1_700_000_000_000.0,
      "exceptionDetails": [
        "text": "Uncaught", "url": "https://a.test/x.js", "lineNumber": 2, "columnNumber": 7,
        "exception": ["type": "object", "subtype": "error", "description": "TypeError: x is not a function\n    at f (https://a.test/x.js:3:8)"],
        "stackTrace": ["callFrames": [["functionName": "f", "url": "https://a.test/x.js", "lineNumber": 2, "columnNumber": 7]]],
      ] as [String: Any],
    ]))
    XCTAssertEqual(entry.text, "Uncaught TypeError: x is not a function")
    XCTAssertEqual(entry.kind, "exception")
    XCTAssertEqual(entry.level, .error)
    XCTAssertEqual(entry.stack, ["at f (https://a.test/x.js:3:8)"])
    XCTAssertTrue(entry.logText.contains("[exception] Uncaught TypeError"))
  }

  func testBrowserLogEntriesAndLevels() throws {
    let entry = try XCTUnwrap(DewConsoleEvents.entry(method: "Log.entryAdded", params: [
      "entry": ["source": "network", "level": "error", "text": "Failed to load resource: the server responded with a status of 404 ()",
                "url": "https://a.test/missing.png", "timestamp": 1_700_000_000_000.0],
    ]))
    XCTAssertEqual(entry.kind, "network")
    XCTAssertEqual(entry.level, .error)
    XCTAssertNil(DewConsoleEvents.entry(method: "Runtime.consoleAPICalled", params: ["type": "endGroup", "args": [[String: Any]]()]))
    XCTAssertEqual(DewConsoleLevel(name: "warn"), .warning)
    XCTAssertEqual(DewConsoleLevel(name: "log"), .info)
    XCTAssertNil(DewConsoleLevel(name: "loud"))
    XCTAssertTrue(DewConsoleLevel.warning < .error)
  }

  func testLongMessagesAreCut() throws {
    let entry = try XCTUnwrap(DewConsoleEvents.entry(method: "Runtime.consoleAPICalled", params: [
      "type": "log", "args": [["type": "string", "value": String(repeating: "x", count: DewConsoleEvents.maxText + 10)]],
    ]))
    XCTAssertTrue(entry.text.hasSuffix("… (10 more characters)"))
  }

  // MARK: Network

  func testARequestFromStartToFinish() throws {
    var log = DewNetworkLog()
    log.mainFrameID = "F"
    log.apply(method: "Network.requestWillBeSent", params: [
      "requestId": "1", "timestamp": 100.0, "wallTime": 1_700_000_000.0, "type": "Document", "frameId": "F",
      "request": ["url": "https://a.test/", "method": "GET", "headers": ["Accept": "text/html"]],
    ])
    log.apply(method: "Network.responseReceived", params: [
      "requestId": "1", "timestamp": 100.05, "type": "Document",
      "response": ["status": 200.0, "statusText": "OK", "mimeType": "text/html", "protocol": "h2", "remoteIPAddress": "1.2.3.4",
                   "remotePort": 443.0, "headers": ["Content-Type": "text/html"]],
    ])
    XCTAssertFalse(try XCTUnwrap(log.entries.first).isDone)
    let done = log.apply(method: "Network.loadingFinished", params: ["requestId": "1", "timestamp": 100.25, "encodedDataLength": 2048.0])
    let entry = try XCTUnwrap(done.first)
    XCTAssertEqual(entry.status, 200)
    XCTAssertEqual(entry.encodedSize, 2048)
    XCTAssertEqual(try XCTUnwrap(entry.duration), 250, accuracy: 0.5)
    XCTAssertEqual(entry.started, Date(timeIntervalSince1970: 1_700_000_000))
    XCTAssertEqual(entry.remoteAddress, "1.2.3.4:443")
    XCTAssertTrue(entry.mainDocument)
    XCTAssertFalse(entry.failed)
    let line = entry.logText(redacting: true)
    XCTAssertTrue(line.contains("GET    200    Document    2.0 KB    250 ms    https://a.test/"), line)
  }

  func testRedirectsFailuresAndCancellations() {
    var log = DewNetworkLog()
    log.apply(method: "Network.requestWillBeSent", params: ["requestId": "1", "timestamp": 1.0, "wallTime": 1000.0,
                                                           "request": ["url": "http://a.test/", "method": "GET"]])
    let hop = log.apply(method: "Network.requestWillBeSent", params: [
      "requestId": "1", "timestamp": 1.1, "wallTime": 1000.1, "request": ["url": "https://a.test/", "method": "GET"],
      "redirectResponse": ["status": 301.0, "headers": ["Location": "https://a.test/"]],
    ])
    XCTAssertEqual(hop.map(\.redirectedTo), ["https://a.test/"])
    XCTAssertEqual(hop.map(\.status), [301])
    log.apply(method: "Network.loadingFinished", params: ["requestId": "1", "timestamp": 1.2])
    log.apply(method: "Network.requestWillBeSent", params: ["requestId": "2", "timestamp": 1.3, "request": ["url": "https://nope.test/x.js", "method": "GET"]])
    let failed = log.apply(method: "Network.loadingFailed", params: ["requestId": "2", "timestamp": 1.4, "errorText": "net::ERR_NAME_NOT_RESOLVED", "type": "Script"])
    log.apply(method: "Network.requestWillBeSent", params: ["requestId": "3", "timestamp": 1.5, "request": ["url": "https://a.test/api", "method": "POST"]])
    log.apply(method: "Network.loadingFailed", params: ["requestId": "3", "timestamp": 1.6, "errorText": "net::ERR_ABORTED", "canceled": true])
    XCTAssertEqual(log.entries.map(\.url), ["http://a.test/", "https://a.test/", "https://nope.test/x.js", "https://a.test/api"], "in the order they began")
    XCTAssertEqual(failed.first?.failed, true)
    XCTAssertTrue(failed.first?.logText(redacting: true).contains("ERR    Script") == true)
    XCTAssertEqual(log.entries.filter(\.failed).map(\.url), ["https://nope.test/x.js"], "a cancellation isn't a failure")
  }

  func testTheLogKeepsItsLimit() {
    var log = DewNetworkLog(limit: 3)
    for i in 0..<5 { log.apply(method: "Network.requestWillBeSent", params: ["requestId": "\(i)", "request": ["url": "https://a.test/\(i)"]]) }
    XCTAssertEqual(log.entries.map(\.id), ["2", "3", "4"])
    XCTAssertEqual(log.byID.count, 3)
  }

  func testRequestsFromBeforeGoFirstOnce() {
    var log = DewNetworkLog()
    log.apply(method: "Network.requestWillBeSent", params: ["requestId": "9", "request": ["url": "https://a.test/late"]])
    log.addBeforeWatching([DewNetworkEntry(id: "before-0", method: nil, url: "https://a.test/", type: "Document", started: Date(), beforeWatching: true),
                           DewNetworkEntry(id: "before-1", method: nil, url: "https://a.test/late", type: "Fetch", started: Date(), beforeWatching: true)])
    XCTAssertEqual(log.entries.map(\.id), ["before-0", "9"], "one already seen isn't listed twice")
    XCTAssertTrue(log.entries[0].isDone)
  }

  // MARK: Redaction

  func testHeadersLoseSecretsByName() {
    let out = DewRedaction.headers(["Cookie": "a=1", "Authorization": "Bearer x", "X-CSRF-Token": "t", "x-goog-api-key": "k",
                                    "Set-Cookie": "s=2", "Accept": "*/*", "Content-Type": "text/html"])
    XCTAssertEqual(out["Accept"], "*/*")
    XCTAssertEqual(out["Content-Type"], "text/html")
    for name in ["Cookie", "Authorization", "X-CSRF-Token", "x-goog-api-key", "Set-Cookie"] { XCTAssertEqual(out[name], DewRedaction.placeholder, name) }
  }

  func testURLsLoseSecretQueryValuesAndPasswords() {
    XCTAssertEqual(DewRedaction.url("https://a.test/p?q=shoes&access_token=abc&key=k1&page=2"),
                   "https://a.test/p?q=shoes&access_token=[redacted]&key=[redacted]&page=2")
    XCTAssertEqual(DewRedaction.url("https://bob:hunter2@a.test/"), "https://[redacted]@a.test/")
    XCTAssertEqual(DewRedaction.url("https://a.test/cb#access_token=abc&state=s"), "https://a.test/cb#access_token=[redacted]&state=s")
    XCTAssertEqual(DewRedaction.url("https://a.test/?q=1"), "https://a.test/?q=1", "nothing secret: as it was")
    XCTAssertEqual(DewRedaction.url("not a url at all %%"), "not a url at all %%")
    // A "://" after the query or fragment is a value, and these must never take Dew down (any page can fetch a data:
    // URL).
    XCTAssertEqual(DewRedaction.url("data:text/plain;a?b=https://x.com/"), "data:text/plain;a?b=https://x.com/")
    XCTAssertEqual(DewRedaction.url("about:blank#https://x.com"), "about:blank#https://x.com")
    XCTAssertEqual(DewRedaction.url("foo?next=https://x"), "foo?next=https://x")
    XCTAssertEqual(DewRedaction.url("data:,?token=t&u=https://bob:pw@x/"), "data:,?token=[redacted]&u=https://bob:pw@x/", "its query is still redacted")
    XCTAssertEqual(DewRedaction.url("data:,?x://"), "data:,?x://")
    XCTAssertEqual(DewRedaction.queryItems("about:blank#https://x?a=1").count, 0)
    // A page's router keeps a query in the fragment.
    XCTAssertEqual(DewRedaction.url("https://a.test/#/cb?code=X&state=s"), "https://a.test/#/cb?code=[redacted]&state=s")
  }

  func testBodiesLoseSecretKeys() throws {
    let json = DewRedaction.body(#"{"user":"bob","password":"hunter2","nested":{"refresh_token":"r","n":1},"list":[{"apiKey":"k"}]}"#, mimeType: "application/json")
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    XCTAssertEqual(object["user"] as? String, "bob")
    XCTAssertEqual(object["password"] as? String, DewRedaction.placeholder)
    XCTAssertEqual((object["nested"] as? [String: Any])?["refresh_token"] as? String, DewRedaction.placeholder)
    XCTAssertEqual((object["nested"] as? [String: Any])?["n"] as? Int, 1)
    XCTAssertEqual(((object["list"] as? [[String: Any]])?.first)?["apiKey"] as? String, DewRedaction.placeholder)
    XCTAssertEqual(DewRedaction.body("user=bob&pass=hunter2&csrf_token=t", mimeType: "application/x-www-form-urlencoded"),
                   "user=bob&pass=[redacted]&csrf_token=[redacted]")
    XCTAssertEqual(DewRedaction.body("<p>password: shown as the page wrote it</p>", mimeType: "text/html"), "<p>password: shown as the page wrote it</p>")
  }

  func testJSONThatDoesntParseStillLosesItsSecrets() {
    // Cut short by --body-limit: no longer JSON.
    let cut = DewRedaction.body(#"{"user":{"name":"x","access_token":"SECRET123"},"list":[1,2"#, mimeType: "application/json")
    XCTAssertFalse(cut.contains("SECRET123"), cut)
    XCTAssertTrue(cut.contains(#""access_token":"[redacted]""#), cut)
    // Cut inside the secret itself.
    XCTAssertFalse(DewRedaction.body(#"{"password":"hunter"#, mimeType: "application/json").contains("hunter"))
    // One object per line.
    let lines = DewRedaction.body("{\"token\":\"t1\",\"n\":1}\n{\"token\":\"t2\",\"n\":2}", mimeType: "application/x-ndjson")
    XCTAssertFalse(lines.contains("t1") || lines.contains("t2"), lines)
    XCTAssertTrue(lines.contains(#""n":2"#), lines)
    // A secret holding an object: what follows can't be told from it, so it all goes.
    let nested = DewRedaction.body(#"{"a":1,"credentials":{"id":"abc","key":"k"},"b":"#, mimeType: "application/json")
    XCTAssertFalse(nested.contains("abc"), nested)
    XCTAssertTrue(nested.hasPrefix(#"{"a":1,"credentials":"[redacted]""#), nested)
    XCTAssertEqual(DewRedaction.body(#"{"q":"shoes","#, mimeType: "application/json"), #"{"q":"shoes","#, "nothing secret: as it was")
  }

  func testConsoleEntriesLoseSecretsFromTheirAddresses() {
    let entry = DewConsoleEntry(time: Date(), level: .error, kind: "javascript",
                                text: "Access to fetch at 'https://a.test/api?token=abc&q=1' from origin 'https://b.test' has been blocked",
                                url: "https://a.test/cb#access_token=xyz&state=s", stack: ["at f (https://a.test/x.js?sig=s1:3:8)"])
    let shown = entry.redacted()
    XCTAssertEqual(shown.text, "Access to fetch at 'https://a.test/api?token=[redacted]&q=1' from origin 'https://b.test' has been blocked")
    XCTAssertEqual(shown.url, "https://a.test/cb#access_token=[redacted]&state=s")
    XCTAssertEqual(shown.stack, ["at f (https://a.test/x.js?sig=[redacted]:3:8)"], "the frame keeps its place")
    let navigation = DewConsoleEntry(time: Date(), level: .info, kind: "navigation", text: "page: https://a.test/callback?code=c0de&state=s")
    XCTAssertEqual(navigation.redacted().text, "page: https://a.test/callback?code=[redacted]&state=s")
    XCTAssertEqual(DewRedaction.urls(in: "no addresses here"), "no addresses here")
    // Brackets in a query are the query's; around an address, the text's.
    XCTAssertEqual(DewRedaction.urls(in: "GET https://x.com/api?filter[a]=1&access_token=SECRET failed"),
                   "GET https://x.com/api?filter[a]=1&access_token=[redacted] failed")
    XCTAssertEqual(DewRedaction.urls(in: "see (https://x.com/s?q=(1)&token=T3)."), "see (https://x.com/s?q=(1)&token=[redacted]).")
    XCTAssertEqual(DewRedaction.urls(in: "at f (https://x.com/a.js?token=T1:10:5)"), "at f (https://x.com/a.js?token=[redacted]:10:5)")
    XCTAssertEqual(DewRedaction.urls(in: "loaded https://x.com/a?key=k, then"), "loaded https://x.com/a?key=[redacted], then")
    XCTAssertEqual(DewRedaction.urls(in: "at g (https://x.com/a.js:10:5)"), "at g (https://x.com/a.js:10:5)", "nothing secret: as it was")
  }

  func testRedactedEntriesKeepTheRest() {
    let entry = DewNetworkEntry(id: "1", method: "GET", url: "https://a.test/?token=t", type: "XHR", started: Date(),
                                requestHeaders: ["Cookie": "c", "Accept": "a"], responseHeaders: ["set-cookie": "s"])
    let shown = entry.redacted()
    XCTAssertEqual(shown.url, "https://a.test/?token=[redacted]")
    XCTAssertEqual(shown.requestHeaders, ["Cookie": DewRedaction.placeholder, "Accept": "a"])
    XCTAssertEqual(shown.responseHeaders, ["set-cookie": DewRedaction.placeholder])
    XCTAssertTrue(entry.logText(redacting: true).contains("token=[redacted]"))
  }

  // MARK: HAR

  func testHARShape() throws {
    let started = Date(timeIntervalSince1970: 1_700_000_000)
    let ok = DewNetworkEntry(id: "1", method: "POST", url: "https://a.test/api?x=1", type: "Fetch", started: started, duration: 120, status: 201,
                             statusText: "Created", mimeType: "application/json", httpVersion: "h2", remoteAddress: "1.2.3.4:443",
                             requestHeaders: ["Content-Type": "application/json"], responseHeaders: ["B": "2", "a": "1"], encodedSize: 300,
                             mainDocument: true,
                             timing: ["requestTime": 1, "dnsStart": 1, "dnsEnd": 6, "connectStart": 6, "connectEnd": 20, "sslStart": 10,
                                      "sslEnd": 20, "sendStart": 21, "sendEnd": 22, "receiveHeadersEnd": 100])
    let failed = DewNetworkEntry(id: "2", method: "GET", url: "https://nope.test/", type: "Script", started: started, duration: 5, error: "net::ERR_NAME_NOT_RESOLVED")
    let before = DewNetworkEntry(id: "before-0", method: nil, url: "https://a.test/", type: "Document", started: started, beforeWatching: true)
    let har = DewHAR.document([ok, failed, before], bodies: ["1": DewNetworkBody(request: #"{"a":1}"#, response: "eyJ9", responseIsBase64: true)],
                              pageURL: "https://a.test/", version: "1.0")
    let log = try XCTUnwrap(har["log"] as? [String: Any])
    XCTAssertEqual(log["version"] as? String, "1.2")
    XCTAssertEqual((log["creator"] as? [String: Any])?["name"] as? String, "Dew")
    let entries = try XCTUnwrap(log["entries"] as? [[String: Any]])
    XCTAssertEqual(entries.count, 2, "what was only seen in resource timing isn't a HAR entry")
    let first = entries[0]
    XCTAssertEqual(first["startedDateTime"] as? String, "2023-11-14T22:13:20.000Z")
    XCTAssertEqual(first["pageref"] as? String, "page_1")
    XCTAssertEqual(first["serverIPAddress"] as? String, "1.2.3.4:443")
    let request = try XCTUnwrap(first["request"] as? [String: Any])
    XCTAssertEqual(request["method"] as? String, "POST")
    XCTAssertEqual((request["queryString"] as? [[String: String]])?.first, ["name": "x", "value": "1"])
    XCTAssertEqual((request["postData"] as? [String: Any])?["text"] as? String, #"{"a":1}"#)
    let response = try XCTUnwrap(first["response"] as? [String: Any])
    XCTAssertEqual(response["status"] as? Int, 201)
    XCTAssertEqual((response["headers"] as? [[String: String]])?.map { $0["name"] ?? "" }, ["a", "B"], "headers sorted by name")
    XCTAssertEqual((response["content"] as? [String: Any])?["encoding"] as? String, "base64")
    let timings = try XCTUnwrap(first["timings"] as? [String: Double])
    XCTAssertEqual(timings["dns"], 5)
    XCTAssertEqual(timings["connect"], 14)
    XCTAssertEqual(timings["ssl"], 10)
    XCTAssertEqual(timings["send"], 1)
    XCTAssertEqual(timings["wait"], 78)
    XCTAssertEqual(timings["receive"], 20)
    XCTAssertEqual(entries[1]["_error"] as? String, "net::ERR_NAME_NOT_RESOLVED")
    XCTAssertEqual((entries[1]["timings"] as? [String: Double])?["wait"], 5)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(har))
  }

  // MARK: --since

  func testSinceReadsDurationsTimesAndWords() throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    XCTAssertEqual(DewSince.parse("30s", now: now), .date(now.addingTimeInterval(-30)))
    XCTAssertEqual(DewSince.parse("5m", now: now), .date(now.addingTimeInterval(-300)))
    XCTAssertEqual(DewSince.parse("2h", now: now), .date(now.addingTimeInterval(-7200)))
    XCTAssertEqual(DewSince.parse("90", now: now), .date(now.addingTimeInterval(-90)))
    XCTAssertEqual(DewSince.parse("last"), .last)
    XCTAssertEqual(DewSince.parse("load"), .load)
    // 22:13:20 UTC is "now": a time of day means the last time it was that.
    guard case .date(let earlier) = try XCTUnwrap(DewSince.parse("22:13:19.500", now: now, calendar: calendar)) else { return XCTFail() }
    XCTAssertEqual(earlier.timeIntervalSince(now), -0.5, accuracy: 0.001)
    guard case .date(let yesterday) = try XCTUnwrap(DewSince.parse("23:00", now: now, calendar: calendar)) else { return XCTFail() }
    XCTAssertEqual(now.timeIntervalSince(yesterday), 86_400 - 2_800, accuracy: 0.001)
    XCTAssertEqual(DewSince.parse("2023-11-14T22:00:00Z"), .date(now.addingTimeInterval(-800)))
    for bad in ["soon", "-5m", "25:00", "nan", "1e300s"] { XCTAssertNil(DewSince.parse(bad, now: now), bad) }
  }

  func testLogFormat() {
    XCTAssertEqual(DewLogFormat.bytes(512), "512 B")
    XCTAssertEqual(DewLogFormat.bytes(1536), "1.5 KB")
    XCTAssertEqual(DewLogFormat.bytes(3 * 1024 * 1024), "3.0 MB")
    XCTAssertEqual(DewLogFormat.iso(Date(timeIntervalSince1970: 1_700_000_000.25)), "2023-11-14T22:13:20.250Z")
    let line = DewLogFormat.jsonLine(DewConsoleEntry(time: Date(timeIntervalSince1970: 1_700_000_000), level: .warning, kind: "warning", text: "w"))
    XCTAssertFalse(line.contains("\n"))
    XCTAssertTrue(line.contains(#""time":"2023-11-14T22:13:20.000Z""#), line)
  }

  // MARK: UI state

  func testUIStateEncodesWhatAnAgentNeeds() throws {
    let state = DewUIState(
      appActive: false,
      windows: [DewUIState.Window(number: 1, kind: "main", workspace: "Work", width: 1200, height: 800, active: true)],
      scale: 2, workspace: "Work", page: DewUIState.Page(id: "A", title: "Docs", url: "https://a.test/"),
      sidebar: DewUIState.sidebar(showing: true, floating: true), rightPanel: "Dew Agent",
      commandBar: DewUIState.CommandBar(text: "git", placeholder: "Search or type a URL", completion: "github.com", selected: 2, rowCount: 3, rows: [
        DewUIState.Row(index: 1, section: "Top Hits", title: "GitHub", url: "https://github.com/"),
        DewUIState.Row(index: 2, section: "Top Hits", title: "GitLab", url: "https://gitlab.com/", selected: true),
        DewUIState.Row(index: 3, section: "Commands", title: "Open Git", shortcut: "⌘ G", disabled: true),
      ]),
      modal: DewUIState.Modal(name: "command bar"),
      questions: ["a.test asks for camera"],
      menus: [DewUIState.Menu(title: "", items: [DewUIState.MenuItem(title: "Copy", highlighted: true), DewUIState.MenuItem(title: "Paste", enabled: false)])],
      focus: DewUIState.Focus(kind: "command bar", area: "app", label: "Search or type a URL", value: "git"))
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(state.json.utf8)) as? [String: Any])
    XCTAssertEqual(object["sidebar"] as? String, "floating")
    XCTAssertEqual(object["rightPanel"] as? String, "Dew Agent")
    let bar = try XCTUnwrap(object["commandBar"] as? [String: Any])
    XCTAssertEqual(bar["text"] as? String, "git")
    XCTAssertEqual(bar["selected"] as? Int, 2)
    XCTAssertEqual((bar["rows"] as? [[String: Any]])?.map { $0["title"] as? String }, ["GitHub", "GitLab", "Open Git"])
    XCTAssertEqual((object["focus"] as? [String: Any])?["kind"] as? String, "command bar")
    XCTAssertNil(object["sidePage"], "what isn't there is left out")
    XCTAssertEqual(try JSONDecoder().decode(DewUIState.self, from: Data(state.json.utf8)), state, "the JSON reads back the same")

    let text = state.text
    XCTAssertTrue(text.contains("sidebar     floating"), text)
    XCTAssertTrue(text.contains("command bar \"git\" (completes to \"github.com\"), 3 rows"), text)
    XCTAssertTrue(text.contains("> 2   GitLab  https://gitlab.com/"), text)
    XCTAssertTrue(text.contains("Open Git  [⌘ G]  (unavailable)"), text)
    XCTAssertTrue(text.contains("asking      a.test asks for camera"), text)
    XCTAssertTrue(text.contains("> Copy"), text)
    XCTAssertTrue(text.contains("Paste  (disabled)"), text)
    XCTAssertTrue(text.contains("focus       command bar \"Search or type a URL\" = \"git\""), text)
  }

  func testUnlistedRowsAreCountedNotShown() {
    let bar = DewUIState.CommandBar(text: "hydration", rowCount: 3, rows: [DewUIState.Row(index: 2, section: "History", title: "Bread basics")],
                                    unlisted: 2, unlistedWhy: "what Hindsight kept of pages the person read")
    let state = DewUIState(appActive: true, windows: [], scale: 2, sidebar: "hidden", commandBar: bar, focus: DewUIState.Focus(kind: "command bar", area: "app"))
    XCTAssertTrue(state.text.contains("(2 rows not listed: what Hindsight kept of pages the person read)"), state.text)
    XCTAssertFalse(state.text.contains("more"), "not counted twice")
  }

  func testSecureFocusShowsNoText() {
    let state = DewUIState(appActive: true, windows: [], scale: 2, sidebar: "hidden",
                           focus: DewUIState.Focus(kind: "field", area: "app", label: "Password", secure: true))
    XCTAssertTrue(state.text.contains("focus       field \"Password\" (secure: its text isn't shown)"), state.text)
    XCTAssertFalse(state.json.contains("\"value\""))
    XCTAssertEqual(DewUIState.sidebar(showing: true, floating: false), "shown")
    XCTAssertEqual(DewUIState.sidebar(showing: false, floating: true), "hidden")
  }

  // MARK: UI state's layout (frames for a runner outside the app)

  private func geometry(docked: Bool, visible: Bool, rightPanel: CGFloat = 0) -> ShellGeometry {
    ShellGeometry(.init(windowSize: CGSize(width: 1200, height: 800), sidebarWidth: 315, sidebarDocked: docked, sidebarVisible: visible,
                        rightPanelWidth: rightPanel))
  }

  func testLayoutGivesTheShellsFramesAndNoText() throws {
    let geo = geometry(docked: true, visible: true, rightPanel: 400)
    let layout = DewUIState.Layout(geo)
    XCTAssertEqual(layout.window, DewUIState.Rect(x: 0, y: 0, width: 1200, height: 800))
    XCTAssertEqual(layout.sidebar, DewUIState.Rect(geo.sidebar))
    XCTAssertEqual(layout.sidebar?.width, 315, "the sidebar's width, which a drag of its edge changes")
    XCTAssertNil(layout.sidebarPanel, "docked: no panel")
    XCTAssertEqual(layout.mainCard, DewUIState.Rect(geo.mainCard))
    XCTAssertEqual(layout.sideCard, geo.sideCard.map(DewUIState.Rect.init))
    XCTAssertEqual(layout.topBar, DewUIState.Rect(x: 0, y: 0, width: 1200, height: Double(ShellGeometry.topBarHeight)))
    XCTAssertNil(layout.modalCard)

    let state = DewUIState(appActive: true, windows: [], scale: 2, sidebar: "shown", focus: DewUIState.Focus(kind: "none", area: "app"),
                           layout: layout)
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(state.json.utf8)) as? [String: Any])
    let json = try XCTUnwrap(object["layout"] as? [String: Any])
    XCTAssertEqual(Set(json.keys), ["window", "sidebar", "mainCard", "sideCard", "topBar", "sidebarPosition"], "what isn't there is left out")
    XCTAssertEqual(json["sidebarPosition"] as? String, "left")
    let sidebar = try XCTUnwrap(json["sidebar"] as? [String: Any])
    XCTAssertEqual(Set(sidebar.keys), ["x", "y", "width", "height"], "frames only")
    XCTAssertEqual(sidebar["width"] as? Double, 315)
    XCTAssertEqual(sidebar["y"] as? Double, Double(ShellGeometry.topBarHeight), "under the top bar")
    XCTAssertEqual(try JSONDecoder().decode(DewUIState.self, from: Data(state.json.utf8)), state, "the JSON reads back the same")
    let bar = Int(ShellGeometry.topBarHeight)
    XCTAssertTrue(state.text.contains("layout      sidebar (left) 0,\(bar) 315×\(800 - bar); top bar 0,0 1200×\(bar); page card "), state.text)
    // On the right: the column at the window's right edge, and it says so.
    let right = DewUIState.Layout(ShellGeometry(.init(windowSize: CGSize(width: 1200, height: 800), sidebarWidth: 315, sidebarDocked: true,
                                                      sidebarVisible: true, sidebarOnRight: true)))
    XCTAssertEqual(right.sidebarPosition, "right")
    XCTAssertEqual(right.sidebar?.x, 1200 - 315)
    // At the top: the strip and the rail, not the column laid out unused.
    let top = DewUIState.Layout(ShellGeometry(.init(windowSize: CGSize(width: 1440, height: 900), sidebarWidth: 315, sidebarDocked: true,
                                                    sidebarVisible: true, stripAtTop: true, stripRail: true)))
    XCTAssertEqual(top.sidebarPosition, "top")
    XCTAssertNil(top.sidebar)
    XCTAssertEqual(top.strip, DewUIState.Rect(x: 0, y: 0, width: 1440, height: Double(ShellGeometry.stripHeight)))
    XCTAssertEqual(top.rail?.width, Double(ShellGeometry.railWidth))
    XCTAssertTrue(state.text.contains("; side card "), state.text)
  }

  func testLayoutLeavesOutAHiddenSidebar() {
    for docked in [true, false] {
      let layout = DewUIState.Layout(geometry(docked: docked, visible: false))
      XCTAssertNil(layout.sidebar, "laid out past the window's edge, not shown")
      XCTAssertNil(layout.sidebarPanel)
    }
    let floating = DewUIState.Layout(geometry(docked: false, visible: true))
    let geo = geometry(docked: false, visible: true)
    XCTAssertEqual(floating.sidebarPanel, geo.sidebarPanel.map(DewUIState.Rect.init))
    XCTAssertEqual(floating.sidebar, DewUIState.Rect(geo.floatingSidebarColumn))
    XCTAssertEqual(floating.mainCard.x, Double(ShellGeometry.margin), "the panel lies over the page card")
  }

  func testModalCardIsWhereTheCommandLayerPutsIt() {
    let size = CGSize(width: 1200, height: 800)
    // The command bar: 822 wide, centered, 26 % down, under the top bar; it sizes its own height.
    let bar = DewUIState.Layout.modalCard(for: .lazySearch(LazySearchRequest()), windowSize: size, topBarBottom: 48)
    XCTAssertEqual(bar, DewUIState.ModalCard(x: 189, y: 800 * 0.26 + 48, width: 822, height: nil))
    // Clamped to a narrower window.
    let narrow = DewUIState.Layout.modalCard(for: .lazySearch(LazySearchRequest()), windowSize: CGSize(width: 700, height: 800), topBarBottom: 48)
    XCTAssertEqual(narrow.x, 0)
    XCTAssertEqual(narrow.width, 700)
    // A set size both ways.
    let name = DewUIState.Layout.modalCard(for: .askForName, windowSize: size, topBarBottom: 48)
    XCTAssertEqual(name, DewUIState.ModalCard(x: 425, y: 800 * 0.30 + 48, width: 350, height: 350))
    // The spinner: at the very top, not under the top bar, its own size.
    let spinner = DewUIState.Layout.modalCard(for: .spinner(.syncing), windowSize: size, topBarBottom: 48)
    XCTAssertEqual(spinner, DewUIState.ModalCard(y: 0))
  }

  /// A page's text field having the keyboard shows without reading the page (the engine reports it).
  func testPageFocusSaysWhenATextFieldHasIt() {
    let inField = DewUIState(appActive: true, windows: [], scale: 2, sidebar: "hidden",
                             focus: DewUIState.Focus(kind: "page", area: "primary", editable: true))
    XCTAssertTrue(inField.text.contains("focus       page (primary), in a text field"), inField.text)
    XCTAssertTrue(inField.json.contains("\"editable\" : true"), inField.json)
    let onBody = DewUIState(appActive: true, windows: [], scale: 2, sidebar: "hidden",
                            focus: DewUIState.Focus(kind: "page", area: "primary", editable: false))
    XCTAssertTrue(onBody.text.contains("focus       page (primary)"), onBody.text)
    XCTAssertFalse(onBody.text.contains("text field"), onBody.text)
    XCTAssertTrue(onBody.json.contains("\"editable\" : false"), onBody.json)
    let field = DewUIState(appActive: true, windows: [], scale: 2, sidebar: "hidden", focus: DewUIState.Focus(kind: "field", area: "app"))
    XCTAssertFalse(field.json.contains("\"editable\""), "only a page says it")
  }
}
