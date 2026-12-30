import XCTest
@testable import DewCore

/// A site's cookies in both page engines' stores (`WebKitCookieJars`): which store changed since the mark, and the writes
/// that bring the other level.
final class WebKitCookieJarsTests: XCTestCase {
  private func cookie(_ name: String, _ value: String = "v", domain: String = ".example.org", sameSite: CookieRecord.SameSite = .lax,
                      expires: Date? = Date(timeIntervalSince1970: 2_000_000_000), partition: String? = nil,
                      httpOnly: Bool = false) -> CookieRecord {
    CookieRecord(domain: domain, name: name, path: "/", value: value, isSecure: true, isHTTPOnly: httpOnly, sameSite: sameSite,
                 expiresDate: expires, partitionKey: partition)
  }

  private func step(_ chromium: [CookieRecord], _ webKit: [CookieRecord], mark: WebKitCookieJars.Mark, live: Set<PageEngine> = [],
                    opensIn: PageEngine = .webkit) -> WebKitCookieJars.Step {
    WebKitCookieJars.step(chromium: chromium, webKit: webKit, mark: mark, livePages: live, opensIn: opensIn)
  }

  func testTheStoreThatChangedSinceTheMarkLeads() {
    let a = [cookie("sid", "1")], b = [cookie("sid", "2")]
    let mark = WebKitCookieJars.mark(chromium: a, webKit: a, lead: .webkit, loaded: .webkit)
    XCTAssertEqual(step(a, a, mark: mark), .level)
    XCTAssertEqual(step(b, a, mark: mark), .copy(from: .chromium), "a sign-in in Chromium")
    XCTAssertEqual(step(a, b, mark: mark), .copy(from: .webkit), "a sign-in in WebKit")
    XCTAssertEqual(step(a, [], mark: mark), .copy(from: .webkit), "a sign-out in WebKit")
    // Both changed: the engine that alone has a page of the site open leads, else its latest load's; with pages in both,
    // nothing yet.
    let c = [cookie("sid", "3")]
    XCTAssertEqual(step(b, c, mark: mark), .copy(from: .webkit))
    XCTAssertEqual(step(b, c, mark: mark, live: [.chromium]), .copy(from: .chromium), "only a Chromium page of it is open")
    XCTAssertEqual(step(b, c, mark: mark, live: [.webkit]), .copy(from: .webkit))
    XCTAssertEqual(step(b, c, mark: mark, live: [.chromium, .webkit]), .wait(lead: .webkit), "pages in both: nothing yet")
    var noLoad = mark
    noLoad.loaded = nil
    XCTAssertEqual(step(b, c, mark: noLoad, opensIn: .chromium), .copy(from: .chromium), "no load seen: where the site opens")
    // A site that joined before marks: both count as changed.
    XCTAssertEqual(step(b, c, mark: WebKitCookieJars.Mark(lead: .webkit, loaded: .chromium)), .copy(from: .chromium))
    XCTAssertEqual(step(b, b, mark: WebKitCookieJars.Mark(lead: .webkit)), .level, "the same: nothing to do")

    // Both changed: an engine whose protected (HttpOnly) cookies changed leads whatever pages are open, its set of them
    // first (one set, changed or deleted), then their values; with both or neither, the rule above. A protected cookie's
    // expiry alone isn't a change here. A sign-in or sign-out comes from the site's server in its protected cookies; a
    // page's script changes the others.
    let renewed = Date(timeIntervalSince1970: 2_000_000_000 + 3 * 86_400)
    let anon = cookie("sid", "anon", httpOnly: true), tracker = cookie("_ga", "1")
    let start = [anon, tracker]
    let base = WebKitCookieJars.mark(chromium: start, webKit: start, lead: .webkit, loaded: .webkit)
    let signedIn = start + [cookie("auth", "user", httpOnly: true)], tracked = [anon, cookie("_ga", "2")]
    let rows: [(chromium: [CookieRecord], webKit: [CookieRecord], live: Set<PageEngine>, mark: WebKitCookieJars.Mark?,
                step: WebKitCookieJars.Step, why: String)] = [
      (signedIn, tracked, [.webkit], nil, .copy(from: .chromium), "a Chromium sign-in against the open WebKit page's tracker"),
      (signedIn, tracked, [], nil, .copy(from: .chromium), "the same with no page open, WebKit loaded last"),
      (signedIn, tracked, [.chromium, .webkit], nil, .copy(from: .chromium), "pages in both: no wait"),
      (tracked, signedIn, [.chromium], nil, .copy(from: .webkit), "a WebKit sign-in against the open Chromium page's tracker"),
      ([cookie("sid", "user", httpOnly: true), tracker], tracked, [.webkit], nil, .copy(from: .chromium),
       "a sign-in that only changes the session cookie's value"),
      (signedIn, [cookie("sid", "anon-2", httpOnly: true), tracker], [.webkit], nil, .copy(from: .chromium),
       "a sign-in adding a cookie while the WebKit page's own session cookie was renewed"),
      ([tracker], tracked, [.webkit], nil, .copy(from: .chromium), "a sign-out (the protected cookie gone) against a tracker"),
      (tracked, [tracker], [.chromium], nil, .copy(from: .webkit), "a sign-out in WebKit against a tracker"),
      ([cookie("sid", "user", httpOnly: true), tracker], [cookie("sid", "anon", expires: renewed, httpOnly: true), cookie("_ga", "2")],
       [.webkit], nil, .copy(from: .chromium), "a protected cookie whose expiry alone was renewed isn't a change"),
      (signedIn, [anon, tracker, cookie("bot", "x", httpOnly: true)], [.webkit], nil, .copy(from: .webkit),
       "both sets of protected cookies changed: the rule above"),
      ([cookie("sid", "user", httpOnly: true), tracker], [anon, tracker, cookie("bot", "x", httpOnly: true)], [.chromium], nil,
       .copy(from: .webkit), "a known limit: a protected cookie gained on one side beats a sign-in that only changed a value, open page or not"),
      (signedIn, [anon, tracker, cookie("bot", "x", httpOnly: true)], [.chromium, .webkit], nil, .wait(lead: .webkit),
       "and its wait"),
      ([anon, cookie("_ga", "3")], tracked, [.chromium], nil, .copy(from: .chromium), "neither's protected cookies: the rule above"),
      ([anon, cookie("_ga", "3")], tracked, [], nil, .copy(from: .webkit), "and its latest load"),
      (signedIn, tracked, [.webkit], WebKitCookieJars.Mark(lead: .webkit, persistent: base.persistent, loaded: .webkit), .copy(from: .webkit),
       "a mark without protected hashes: the rule above"),
    ]
    for row in rows {
      XCTAssertEqual(step(row.chromium, row.webKit, mark: row.mark ?? base, live: row.live), row.step, row.why)
    }
  }

  /// WebKit loses its session cookies at quit and Chromium keeps them: that's no change by WebKit, so nothing is
  /// deleted from Chromium. Within a run (a mark with session hashes) a session cookie's change is one.
  func testWebKitLosingSessionCookiesAtQuitIsNoChange() {
    let session = cookie("s", expires: nil), persistent = cookie("p")
    var lastRun = WebKitCookieJars.mark(chromium: [session, persistent], webKit: [session, persistent], lead: .webkit, loaded: .webkit)
    let saved = try? JSONDecoder().decode(WebKitCookieJars.Mark.self, from: JSONEncoder().encode(lastRun))
    XCTAssertNil(saved?.session, "session hashes aren't kept across launches")
    XCTAssertEqual(saved?.persistent, lastRun.persistent)
    XCTAssertEqual(step([session, persistent], [persistent], mark: saved ?? lastRun), .level)
    XCTAssertEqual(step([session, persistent], [persistent], mark: lastRun), .copy(from: .webkit), "within the run: a sign-out")
    lastRun.session = nil
    XCTAssertEqual(step([persistent], [persistent, cookie("s", "new", expires: nil)], mark: lastRun), .level,
                   "a session cookie's change shows within a run only")
  }

  /// The two stores never read back the same bytes: no SameSite is Lax, an expiry is the same day.
  func testTheStoresAreComparedInTheFormBothKeep() {
    let chromium = cookie("sid", sameSite: .unspecified, expires: Date(timeIntervalSince1970: 2_000_000_000))
    let webKit = cookie("sid", sameSite: .lax, expires: Date(timeIntervalSince1970: 2_000_000_000 + 3_600))
    let mark = WebKitCookieJars.Mark(lead: .webkit)
    XCTAssertEqual(step([chromium], [webKit], mark: mark), .level)
    XCTAssertEqual(WebKitCookieJars.hash([chromium], session: false), WebKitCookieJars.hash([webKit], session: false))
    XCTAssertEqual(WebKitCookieJars.hash([cookie("a"), cookie("b")], session: false), WebKitCookieJars.hash([cookie("b"), cookie("a")], session: false))
    XCTAssertNotEqual(WebKitCookieJars.hash([cookie("a", "1")], session: false), WebKitCookieJars.hash([cookie("a", "2")], session: false))
    XCTAssertFalse(WebKitCookieJars.hash([cookie("a", "secret-value")], session: false).contains("secret"), "no cookie in a mark")
  }

  func testASitesCookiesAreItsOwnAndNeverPartitioned() {
    let store = [cookie("a"), cookie("b", domain: "www.example.org"), cookie("c", domain: ".other.org"),
                 cookie("d", partition: "https://example.com"), cookie("e", domain: ".notexample.org"),
                 cookie("f", domain: "..WWW.Example.ORG"), cookie("g", domain: "org")]
    XCTAssertEqual(WebKitCookieJars.cookies(of: "example.org", in: store).map(\.name), ["a", "b", "f"])
    // The quick test before the exact one (`domain(_:mayBeIn:)`), which the engines' narrowed reads use: never one of
    // the sites' cookies left out.
    let rows: [(String, Set<String>, Bool)] = [
      (".example.org", ["example.org"], true), ("a.b.example.org", ["example.org", "other.org"], true),
      ("EXAMPLE.org", ["example.org"], true), ("notexample.org", ["example.org"], false), ("org", ["example.org"], false),
      ("127.0.0.1", ["127.0.0.1"], true), ("", ["example.org"], false), (".example.org", [], false),
    ]
    for (domain, sites, expected) in rows {
      XCTAssertEqual(WebKitCookieJars.domain(domain, mayBeIn: sites), expected, "\(domain) in \(sites)")
    }
  }

  func testTheWritesForEachKindOfCopy() {
    let same = cookie("same"), changed = cookie("changed", "new"), missing = cookie("missing"), session = cookie("session", expires: nil)
    let source = [same, changed, missing, session]
    let target = [same, cookie("changed", "old"), cookie("extra")]
    func names(_ copy: WebKitCookieJars.Copy, into engine: PageEngine = .webkit) -> [String: String] {
      Dictionary(uniqueKeysWithValues: WebKitCookieJars.writes(from: source, into: target, targetEngine: engine, copy: copy).map {
        ($0.name, $0.expiresDate == Date(timeIntervalSince1970: 1) ? "deleted" : $0.value)
      })
    }
    XCTAssertEqual(names(.mirror), ["changed": "new", "missing": "v", "session": "v", "extra": "deleted"])
    XCTAssertEqual(names(.mirror, into: .chromium), ["changed": "new", "missing": "v", "session": "v", "extra": "deleted"])
    XCTAssertEqual(names(.merge), ["changed": "new", "missing": "v", "session": "v"], "nothing deleted")
    XCTAssertEqual(names(.missing(sessionOnly: false)), ["missing": "v", "session": "v"], "what the target has stays")
    XCTAssertEqual(names(.missing(sessionOnly: true)), ["session": "v"], "the top-up: session cookies only")
    let lax = WebKitCookieJars.writes(from: [cookie("u", sameSite: .unspecified)], into: [], targetEngine: .webkit, copy: .mirror)
    XCTAssertEqual(lax.first?.sameSite, .lax, "WebKit's write rules: no SameSite is Lax, never WebKit's none")
  }

  func testWhatChangedBetweenTwoReads() {
    let read = [cookie("kept"), cookie("changed", "1"), cookie("gone")]
    let now = [cookie("kept"), cookie("changed", "2"), cookie("new")]
    XCTAssertEqual(Set(WebKitCookieJars.changedSince(read: read, now: now).map(\.name)), ["changed", "gone", "new"])
  }
}
