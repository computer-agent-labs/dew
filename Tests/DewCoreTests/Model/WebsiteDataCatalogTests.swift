import XCTest
@testable import DewCore

/// Preferences › Websites › Data: sites listed from a profile's cookies, one row per site; clearing a site removes the
/// cookies of its subdomains too.
@MainActor
final class WebsiteDataCatalogTests: XCTestCase {
  private func cookie(_ domain: String, _ name: String = "a") -> CookieRecord {
    CookieRecord(domain: domain, name: name, path: "/", value: "v", isSecure: true, sameSite: .lax)
  }

  func testOneRowPerSiteSorted() {
    let records = WebsiteDataCatalog.records(from: [
      cookie(".github.com"), cookie("api.github.com"), cookie("github.com", "b"), cookie("www.bbc.co.uk"), cookie(".linear.app"),
    ])
    XCTAssertEqual(records.map(\.domain), ["bbc.co.uk", "github.com", "linear.app"])
    XCTAssertEqual(records.first?.kinds, ["Cookies"])
    let merged = WebsiteDataCatalog.merged(records + [
      WebsiteDataRecord(domain: "github.com", kinds: ["Local Storage", "Cookies"]),
      WebsiteDataRecord(domain: "storage.example", kinds: ["Site storage"]),
    ])
    XCTAssertEqual(merged.first { $0.domain == "github.com" }?.kinds, ["Cookies", "Local Storage"])
    XCTAssertEqual(merged.last, WebsiteDataRecord(domain: "storage.example", kinds: ["Site storage"]))
  }

  func testClearingSitesDeletesTheirCookiesOnlyInThatProfile() async {
    let engine = MockBrowserEngine()
    _ = await engine.importCookies([cookie(".github.com"), cookie("gist.github.com", "g"), cookie(".linear.app")], profile: .shared)
    _ = await engine.importCookies([cookie(".github.com")], profile: .isolated(id: "w"))
    await engine.deleteWebsiteData(sites: ["github.com"], profile: .shared)
    let shared = await engine.allCookies(profile: .shared)
    XCTAssertEqual(WebsiteDataCatalog.records(from: shared).map(\.domain), ["linear.app"])
    let isolated = await engine.allCookies(profile: .isolated(id: "w"))
    XCTAssertEqual(isolated.count, 1, "another profile keeps its data")
    XCTAssertEqual(WebsiteDataCatalog.origins(of: "github.com"),
                   ["https://github.com", "https://www.github.com", "http://github.com", "http://www.github.com"])
  }
}
