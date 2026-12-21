import XCTest
@testable import DewCore

/// What of Chromium's cookies goes into WebKit (`WebKitCookiePort`) and the WebKit pages' user agent (`SafariShapedUserAgent`).
final class WebKitCookiePortTests: XCTestCase {
  private let hosts = ["netflix.com", "www.netflix.com"]

  private func cookie(_ domain: String, _ name: String, path: String = "/", sameSite: CookieRecord.SameSite = .unspecified,
                      partition: String? = nil, expires: Date? = nil) -> CookieRecord {
    CookieRecord(domain: domain, name: name, path: path, value: "v", isSecure: true, sameSite: sameSite, expiresDate: expires,
                 partitionKey: partition)
  }

  func testOnlyWhatBothReadsAgreeOnGoes() {
    let chromium = [cookie(".netflix.com", "NetflixId"), cookie("www.netflix.com", "SecureNetflixId", sameSite: .strict),
                    cookie(".other.com", "x"), cookie(".netflix.com", "part")]
    let tab: [WebKitCookiePort.TabCookie] = [
      // DevTools' record goes (the read that says it's unpartitioned): CEF's value may be a partitioned replacement's.
      .init(domain: ".netflix.com", path: "/", name: "NetflixId",
            record: .init(value: "devtools", isSecure: true, isHTTPOnly: true, sameSite: .unspecified, expiresDate: nil)),
      .init(domain: "www.netflix.com", path: "/", name: "SecureNetflixId"),
      .init(domain: ".netflix.com", path: "/", name: "part", partitioned: true),
      .init(domain: ".netflix.com", path: "/", name: "opaque", opaque: true),
      .init(domain: ".other.com", path: "/", name: "x"),
    ]
    let plan = WebKitCookiePort.verified(chromium: chromium, tab: tab, site: "netflix.com")
    XCTAssertNil(plan.skipped)
    XCTAssertEqual(Set(plan.cookies.map(\.name)), ["NetflixId", "SecureNetflixId"], "never another site's, a partitioned or an opaque one")
    XCTAssertEqual(plan.partitioned, 1)
    XCTAssertEqual(plan.opaque, 1)
    let netflixID = plan.cookies.first { $0.name == "NetflixId" }
    XCTAssertEqual(netflixID?.domain, ".netflix.com")
    XCTAssertEqual(netflixID?.value, "devtools", "the verified unpartitioned record's value, not CEF's")
    XCTAssertEqual(netflixID?.isHTTPOnly, true)
    XCTAssertEqual(WebKitCookieRules.prepare(plan.cookies).cookies.first { $0.name == "NetflixId" }?.sameSite, .lax,
                   "written into WebKit, no SameSite becomes Chromium's Lax, never WebKit's none")
    let secure = plan.cookies.first { $0.name == "SecureNetflixId" }
    XCTAssertEqual(secure?.domain, "www.netflix.com", "host-only stays host-only")
    XCTAssertEqual(secure?.sameSite, .strict)
  }

  func testAMismatchOrNoReadSkipsTheCopy() {
    let chromium = [cookie(".netflix.com", "NetflixId"), cookie(".netflix.com", "OnlyInCEF")]
    let tab: [WebKitCookiePort.TabCookie] = [.init(domain: ".netflix.com", path: "/", name: "NetflixId")]
    XCTAssertEqual(WebKitCookiePort.verified(chromium: chromium, tab: tab, site: "netflix.com").skipped, .identityMismatch)
    XCTAssertEqual(WebKitCookiePort.verified(chromium: chromium, tab: nil, site: "netflix.com").skipped, .noDevToolsRead)
    let tabOnly: [WebKitCookiePort.TabCookie] = [.init(domain: ".netflix.com", path: "/", name: "NetflixId"),
                                                 .init(domain: ".netflix.com", path: "/", name: "OnlyInTab")]
    XCTAssertEqual(WebKitCookiePort.verified(chromium: [chromium[0]], tab: tabOnly, site: "netflix.com").skipped, .identityMismatch,
                   "a cookie only the page's own read has: another jar")
    XCTAssertNil(WebKitCookiePort.verified(chromium: chromium, tab: tab, site: "other.com").skipped, "another site's mismatch isn't this one's")
    let cefPartitioned = [cookie(".netflix.com", "NetflixId", partition: "https://netflix.com")]
    let p = WebKitCookiePort.verified(chromium: cefPartitioned, tab: [.init(domain: ".netflix.com", path: "/", name: "NetflixId")], site: "netflix.com")
    XCTAssertEqual(p.partitioned, 1)
    XCTAssertNil(p.skipped, "nothing to copy is no skip")
    XCTAssertTrue(p.cookies.isEmpty)
  }

  func testExpiredOnesDontGo() {
    let chromium = [cookie(".netflix.com", "NetflixId"), cookie(".netflix.com", "old", expires: Date(timeIntervalSince1970: 1))]
    let tab: [WebKitCookiePort.TabCookie] = [.init(domain: ".netflix.com", path: "/", name: "NetflixId"),
                                             .init(domain: ".netflix.com", path: "/", name: "old")]
    let plan = WebKitCookiePort.verified(chromium: chromium, tab: tab, site: "netflix.com")
    XCTAssertEqual(plan.cookies.map(\.name), ["NetflixId"])
    XCTAssertEqual(plan.expired, 1)
  }

  func testDevToolsReadParses() throws {
    let json = #"{"cookies":[{"name":"a","domain":".netflix.com","path":"/","value":"1","secure":true,"httpOnly":true,"sameSite":"Strict","expires":2000000000,"session":false},{"name":"b","domain":"netflix.com","path":"/","partitionKey":{"topLevelSite":"https://x.com"}},{"name":"c","domain":"netflix.com","path":"/","partitionKeyOpaque":true}]}"#
    let cookies = try XCTUnwrap(WebKitCookiePort.tabCookies(fromDevTools: json))
    XCTAssertEqual(cookies.map(\.partitioned), [false, true, false])
    XCTAssertEqual(cookies.map(\.opaque), [false, false, true])
    XCTAssertEqual(cookies[0].record, .init(value: "1", isSecure: true, isHTTPOnly: true, sameSite: .strict,
                                            expiresDate: Date(timeIntervalSince1970: 2_000_000_000)))
    XCTAssertTrue(cookies[0].identity.isSent(to: "www.netflix.com"))
    XCTAssertFalse(cookies[1].identity.isSent(to: "www.netflix.com"), "host-only")
    XCTAssertNil(WebKitCookiePort.tabCookies(fromDevTools: "{}"))
  }

  // MARK: The user agent

  func testSafariShapedUserAgent() {
    XCTAssertEqual(SafariShapedUserAgent.applicationName(safariVersion: "26.1"), "Version/26.1 Safari/605.1.15")
    XCTAssertEqual(SafariShapedUserAgent.applicationName(safariVersion: "18.6.1", webKitToken: "605.1.15"), "Version/18.6.1 Safari/605.1.15")
    for bad in [nil, "", "26", "26.x", "1.2", "26.1.2.3", "26.1 beta", "100.0"] as [String?] {
      XCTAssertNil(SafariShapedUserAgent.applicationName(safariVersion: bad), "\(bad ?? "nil"): the stock user agent")
    }
    let stock = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"
    XCTAssertEqual(SafariShapedUserAgent.webKitToken(inUserAgent: stock), "605.1.15")
    XCTAssertNil(SafariShapedUserAgent.webKitToken(inUserAgent: "Mozilla/5.0"))
    XCTAssertFalse((SafariShapedUserAgent.applicationName(safariVersion: "26.1") ?? "").contains("Dew"), "no Dew token")
  }
}
