import XCTest
@testable import DewCore

/// Developer mode's console read, extension report and page report (`DeveloperConsole`, `DeveloperExtensionReport`,
/// `DeveloperPageReport`).
@MainActor
final class DeveloperToolsTests: XCTestCase {
  private var clock = Date(timeIntervalSince1970: 1_800_000_000)

  /// The protocol's console messages as the page report reads them when it's made (`DeveloperConsole`): console
  /// errors, warnings and failed asserts, uncaught errors with their script and 1-based line, the engine's own error and
  /// warning entries; logs and info skipped; the same message from both domains kept once.
  func testConsoleReadParsesTheProtocolsMessages() throws {
    let ms = clock.timeIntervalSince1970 * 1000
    let stack: [String: Any] = ["callFrames": [["url": "https://cdn.example.com/app.js", "lineNumber": 41, "columnNumber": 3]]]
    let error = try XCTUnwrap(DeveloperConsole.message(from: ["method": "Runtime.consoleAPICalled", "params": [
      "type": "error", "timestamp": ms, "stackTrace": stack,
      "args": [["type": "string", "value": "failed:"], ["type": "number", "value": 3], ["type": "object", "description": "TypeError: x is null"]]]]))
    XCTAssertEqual(error, .init(date: clock, isError: true, message: "failed: 3 TypeError: x is null", source: "https://cdn.example.com/app.js", line: 42))
    let warning = try XCTUnwrap(DeveloperConsole.message(from: ["method": "Runtime.consoleAPICalled", "params": [
      "type": "warning", "timestamp": ms, "args": [["type": "string", "value": "slow"]]]]))
    XCTAssertFalse(warning.isError)
    XCTAssertEqual(DeveloperConsole.message(from: ["method": "Runtime.consoleAPICalled", "params": [
      "type": "assert", "timestamp": ms, "args": [["type": "string", "value": "ok"]]]])?.message, "Assertion failed: ok")
    XCTAssertNil(DeveloperConsole.message(from: ["method": "Runtime.consoleAPICalled", "params": ["type": "log", "args": [["type": "string", "value": "hi"]]]]))
    let thrown = try XCTUnwrap(DeveloperConsole.message(from: ["method": "Runtime.exceptionThrown", "params": [
      "timestamp": ms, "exceptionDetails": ["text": "Uncaught", "url": "https://a.example.com/x.js", "lineNumber": 9,
                                            "exception": ["description": "ReferenceError: foo is not defined"]]]]))
    XCTAssertEqual(thrown, .init(date: clock, isError: true, message: "ReferenceError: foo is not defined", source: "https://a.example.com/x.js", line: 10))
    let failed = try XCTUnwrap(DeveloperConsole.message(from: ["method": "Log.entryAdded", "params": ["entry": [
      "source": "network", "level": "error", "text": "Failed to load resource: 404", "timestamp": ms, "url": "https://a.example.com/missing.png"]]]))
    XCTAssertEqual(failed.source, "https://a.example.com/missing.png")
    XCTAssertNil(DeveloperConsole.message(from: ["method": "Log.entryAdded", "params": ["entry": ["level": "info", "text": "x"]]]))
    XCTAssertNil(DeveloperConsole.message(from: ["method": "Runtime.executionContextCreated", "params": [:]]))
    XCTAssertEqual(DeveloperConsole.deduplicated([thrown, error, thrown]), [thrown, error], "once each, in the order they came at the same time")
  }

  /// The bundle names hosts only: no path, query or page content, and a console message is cut short.
  func testPageReportHasNoAddressesPastTheHost() {
    let console = DeveloperConsole.Message(date: clock, isError: true, message: String(repeating: "x", count: 900),
                                                    source: "https://cdn.example.com/lib/app.js?v=2", line: 12)
    let cors = DeveloperConsole.Message(
      date: clock, isError: true,
      message: "Access to fetch at 'https://api.example.net/v1/me?token=secret' from origin 'https://a.example.com' has been blocked by CORS policy",
      source: "", line: 0)
    let failed = DeveloperConsole.Message(date: clock, isError: true, message: "Failed to load resource: 403",
                                          source: "https://a.example.com/u/someone/inbox?token=secret#frag", line: 0)
    let extensionError = DeveloperExtensionReport.Extension.Problem(
      isError: true, message: "Cannot access contents of url \"https://bank.example.org/account/123?session=secret\".", source: "", occurrences: 1,
      fromWorker: true, stack: [])
    let ext = DeveloperExtensionReport.Extension(id: "x", name: "X", version: "1", state: "ENABLED", location: "", worker: nil, hasWorker: true,
                                                 problems: [extensionError], privateErrors: 2, hasAllHosts: true, hosts: [], incognito: false, errorCollection: true)
    let text = DeveloperPageReport.text(.init(app: "Dew 1.0 (1)", engine: "158", macOS: "27", site: "a.example.com", pageEngine: "Chromium",
                                               runsWithoutDew: true, pageSees: ["Engine: Chromium 158"], console: [console, cors, failed],
                                               extensions: [ext], now: clock))
    XCTAssertTrue(text.contains("'https://api.example.net' from origin 'https://a.example.com'"), "a console message's addresses: hosts")
    XCTAssertTrue(text.contains("Cannot access contents of url \"another site\""), "another tab's site isn't named")
    XCTAssertTrue(text.contains("2 errors in private pages, not shown"), "errors from private pages: a count only")
    for leak in ["bank.example.org", "/v1/me", "/account/"] { XCTAssertFalse(text.contains(leak), leak) }
    XCTAssertTrue(text.contains("a.example.com:0 Failed to load resource: 403"), "a failed load's page: its host")
    XCTAssertTrue(text.contains("cdn.example.com:12"))
    XCTAssertTrue(text.contains("running without Dew"))
    for leak in ["someone", "inbox", "token", "secret", "frag", "/lib/", "v=2"] { XCTAssertFalse(text.contains(leak), leak) }
    XCTAssertFalse(text.contains(String(repeating: "x", count: DeveloperPageReport.messageLimit + 1)))
  }

  /// A private page's report names no site and has nothing of its console (Dew's logging rule); a console that
  /// couldn't be read says so rather than "none".
  func testPageReportOfAPrivatePage() {
    let console = DeveloperConsole.Message(date: clock, isError: true, message: "boom at https://private.example.com/x", source: "", line: 0)
    let text = DeveloperPageReport.text(.init(app: "Dew", engine: "158", macOS: "27", site: nil, isPrivate: true, pageEngine: "Chromium",
                                              runsWithoutDew: false, pageSees: nil, console: [console], extensions: [], now: clock))
    XCTAssertTrue(text.contains("Page: a private page"))
    XCTAssertTrue(text.contains(DeveloperPageReport.privateNote), "the console section says so")
    XCTAssertFalse(text.contains("private.example.com"))
    let unread = DeveloperPageReport.text(.init(app: "Dew", engine: "158", macOS: "27", site: "a.example.com", pageEngine: "Chromium",
                                                runsWithoutDew: false, pageSees: nil, console: nil, extensions: [], now: clock))
    XCTAssertTrue(unread.contains("## Console errors and warnings (0, since the page loaded)\ncouldn't be read"))
  }

  /// What the page sees, as the bundle says it: the user agent and the client hints agree or say where they don't, the
  /// automation mark, the native passkey gate, the functions a script replaced.
  func testWhatThePageSees() {
    func probe(ua: String, brand: String = "Chromium", version: String = "158", platform: String = "macOS", mobile: Bool = false,
               webdriver: Bool = false, notNative: [String] = []) -> String {
      let o: [String: Any] = ["userAgent": ua, "webdriver": webdriver, "plugins": 5, "dewGlobals": [String](), "notNative": notNative,
                              "clientHints": ["brands": [["brand": "Not.A/Brand", "version": "24"], ["brand": brand, "version": version]],
                                              "mobile": mobile, "platform": platform, "high": ["platformVersion": "15.0.0", "architecture": "arm", "bitness": "64"]]]
      return String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!
    }
    let mac = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36"
    let good = DeveloperFingerprint.summary(fromProbe: probe(ua: mac), engine: "Chromium 158", nativePasskeyGate: true)
    XCTAssertTrue(good.contains("User agent and client hints: match"), good.joined(separator: "\n"))
    XCTAssertTrue(good.contains("navigator.webdriver: false"))
    XCTAssertTrue(good.contains { $0.hasPrefix("Native passkey gate: on") })
    XCTAssertTrue(good.contains("Not native (0): none"))
    XCTAssertTrue(good.contains("Client hints: Not.A/Brand 24, Chromium 158 · macOS 15.0.0 · arm 64-bit"))

    let off = DeveloperFingerprint.summary(fromProbe: probe(ua: mac, version: "157", platform: "Windows", webdriver: true,
                                                            notNative: ["AudioNode.prototype.connect"]),
                                           engine: "Chromium 158", nativePasskeyGate: false)
    let mismatch = off.first { $0.hasPrefix("User agent and client hints: don't match") } ?? ""
    XCTAssertTrue(mismatch.contains("Chrome 158 in the user agent, 157 in the hints") && mismatch.contains("macOS in the user agent, Windows in the hints"), mismatch)
    XCTAssertTrue(off.contains("navigator.webdriver: true"))
    XCTAssertTrue(off.contains("Native passkey gate: off"))
    XCTAssertTrue(off.contains("Not native (1): AudioNode.prototype.connect"))
    let privatePage = DeveloperFingerprint.summary(fromProbe: probe(ua: mac, notNative: ["ShopCart.prototype.add"]), engine: "Chromium 158",
                                                   nativePasskeyGate: true, isPrivate: true)
    XCTAssertTrue(privatePage.contains("Not native: 1 (a private page: not named)"))
    XCTAssertFalse(privatePage.joined().contains("ShopCart"), "a private page's replaced functions aren't named")
    XCTAssertTrue(DeveloperFingerprint.summary(fromProbe: nil, engine: "x", nativePasskeyGate: true).contains { $0.hasPrefix("The page couldn't be read") })
  }

  /// Chromium's answer as the report reads it: errors first, the worker's state; which pages an extension
  /// can name and read (a private page only when allowed in incognito, an address only with access to its site).
  func testExtensionReportParsesAndSaysWhatItSees() throws {
    let json = """
    {"extensions": [
      {"id": "b", "name": "Zeta", "version": "2", "state": "ENABLED", "location": "FROM_STORE", "hasWorker": true, "worker": null,
       "problems": [], "privateErrors": 1, "hasAllHosts": false, "hosts": ["*://*.dashlane.com/*"], "incognito": false, "errorCollection": true},
      {"id": "a", "name": "Alpha", "version": "1.2", "state": "ENABLED", "location": "UNPACKED", "hasWorker": true,
       "worker": {"running": true, "renderProcessId": 7, "renderViewId": -1, "incognito": false},
       "problems": [{"isError": false, "message": "warn", "occurrences": 9}, {"isError": true, "message": "Receiving end does not exist", "occurrences": 2}],
       "hasAllHosts": true, "hosts": [], "incognito": true, "errorCollection": true}
    ]}
    """
    let report = try XCTUnwrap(DeveloperExtensionReport.parse(json))
    XCTAssertEqual(report.extensions.map(\.name), ["Alpha", "Zeta"])
    let alpha = report.extensions[0], zeta = report.extensions[1]
    XCTAssertEqual(alpha.problems.map(\.isError), [true, false], "errors first")
    XCTAssertEqual(alpha.worker?.running, true)
    XCTAssertNil(zeta.worker)
    XCTAssertEqual(zeta.privateErrors, 1, "private pages' errors counted, not listed")

    let dashlane = DeveloperExtensionReport.Page(tabID: 42, host: "check.dashlane.com", isPrivate: false)
    let other = DeveloperExtensionReport.Page(tabID: 43, host: "example.com", isPrivate: false)
    let privatePage = DeveloperExtensionReport.Page(tabID: 44, host: "dashlane.com", isPrivate: true)
    XCTAssertTrue(DeveloperExtensionReport.sees(dashlane, zeta) == (true, true))
    XCTAssertTrue(DeveloperExtensionReport.sees(other, zeta) == (true, false))
    XCTAssertTrue(DeveloperExtensionReport.sees(privatePage, zeta) == (false, false))
    XCTAssertTrue(DeveloperExtensionReport.sees(privatePage, alpha) == (true, true))
    XCTAssertTrue(DeveloperExtensionReport.sees(.init(tabID: nil, host: "example.com", isPrivate: false), alpha) == (false, false))
  }

  /// Slow motion reaches a WebKit page by script (it has no DevTools session for it): at the rate set, at each new rate, and
  /// back to its own at Normal.
  func testSlowMotionSlowsAWebKitPageByScript() {
    let engine = MockBrowserEngine()
    let page = engine.createBrowser(BrowserConfig(initialURL: nil, engine: .webkit)) as! MockBrowserHandle
    let slowMotion = DeveloperSlowMotion()
    slowMotion.slow(page)
    XCTAssertEqual(page.animationRate, 1, "Normal: not slowed")
    slowMotion.setRate(0.25)
    slowMotion.slow(page)
    XCTAssertEqual(page.animationRate, 0.25)
    XCTAssertEqual(slowMotion.count, 1)
    slowMotion.setRate(2)
    XCTAssertEqual(page.animationRate, 2, "a new rate")
    slowMotion.setRate(1)
    XCTAssertEqual(page.animationRate, 1, "Normal: its own rate again")
    XCTAssertEqual(slowMotion.count, 0)
  }
}
