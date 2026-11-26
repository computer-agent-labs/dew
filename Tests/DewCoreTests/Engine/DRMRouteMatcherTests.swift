import XCTest
@testable import DewCore

/// The DRM list's lookup (`DRMRouteMatcher`): the shipped table's cases, then the matcher's own rules on
/// a made-up list.
final class DRMRouteMatcherTests: XCTestCase {
  private func shipped(_ url: String) -> String? { DRMRouteMatcher.shipped.match(URL(string: url)!)?.service }

  /// Real addresses and the service the shipped list gives each (nil: none).
  func testTheShippedListsCases() {
    let cases: [(String, String?)] = [
      ("https://www.amazon.com/gp/video/detail/X", "Amazon Prime Video (including former Freevee)"),
      ("https://www.amazon.com/dp/X", nil),                        // shopping: the prefix fails
      ("https://www.amazon.de/gp/video/storefront", "Amazon Prime Video (including former Freevee)"),
      ("https://www.primevideo.com/detail/X", "Amazon Prime Video (including former Freevee)"),
      ("https://www.itv.com/watch/X", "ITVX"),
      ("https://www.itv.com/news/X", nil),
      ("https://open.spotify.com/track/X", "Spotify"),
      ("https://developer.spotify.com/documentation", nil),        // spotify.com is only a session hint
      ("https://www.spotify.com/account", nil),
      ("https://app.plex.tv/desktop/#!/provider/x", nil),          // not routable: manual only
      ("https://notnetflix.com/", nil),
      ("https://netflix.com.evil.example/", nil),
      ("https://www.netflix.com/watch/81", "Netflix"),
      ("https://netflix.com", "Netflix"),
      ("https://www.netflix.com./browse", "Netflix"),              // a trailing dot
      ("https://WWW.NETFLIX.COM/browse", "Netflix"),
      ("http://www.netflix.com/", "Netflix"),
      ("https://www.netflix.com:8443/", nil),                      // a non-default port never matches
      ("https://www.netflix.com:443/", "Netflix"),
      ("ftp://www.netflix.com/", nil),
      ("https://www.rakuten.tv/", nil),                            // `never`
      ("https://www.youtube.com/movies", nil),                     // detect-only
      ("https://accounts.google.com/", nil),
    ]
    for (url, service) in cases {
      XCTAssertEqual(shipped(url), service, url)
    }
    XCTAssertEqual(DRMRouteList.rules.count, DRMRouteList.ruleCount)
    XCTAssertGreaterThan(DRMRouteList.rowCount, 0)
  }

  func testExactSuffixPrefixAndIDN() {
    let m = DRMRouteMatcher(rules: [
      DRMRouteRule(host: "tv.example", match: .exact, pathPrefix: nil, service: "exact"),
      DRMRouteRule(host: "shop.example", match: .suffix, pathPrefix: "/video/", service: "video"),
      DRMRouteRule(host: "shop.example", match: .suffix, pathPrefix: "/music/", service: "music"),
      DRMRouteRule(host: "xn--bcher-kva.example", match: .suffix, pathPrefix: nil, service: "idn"),
    ])
    func hit(_ s: String) -> String? { m.match(URL(string: s)!)?.service }
    XCTAssertEqual(hit("https://tv.example/x"), "exact")
    XCTAssertNil(hit("https://www.tv.example/x"), "exact matches the host only")
    XCTAssertEqual(hit("https://a.b.shop.example/video/1"), "video")
    XCTAssertEqual(hit("https://shop.example/music/1"), "music")
    XCTAssertNil(hit("https://shop.example/Video/1"), "prefixes are case-sensitive")
    XCTAssertNil(hit("https://shop.example/"), "no prefix matches the root")
    XCTAssertNil(hit("https://shop.example/x?p=/video/"), "the query is never the path")
    XCTAssertEqual(hit("https://xn--bcher-kva.example/"), "idn")
    // However Foundation keeps a Unicode host (as typed, or already IDNA), it's compared as IDNA ASCII.
    if let unicode = URL(string: "https://bücher.example/"), let host = unicode.host, host.contains("ü") || host.hasPrefix("xn--") {
      XCTAssertEqual(m.match(unicode)?.service, "idn", "a Unicode host is compared as IDNA ASCII")
    }
  }

  /// An E2E run's fixture hosts: any port, any path, http too (`--e2e-drm-routes`).
  func testFixtureHostsMatchAnyPort() {
    let m = DRMRouteMatcher(rules: [], testHosts: ["127.0.0.1"])
    XCTAssertEqual(m.match(URL(string: "http://127.0.0.1:53411/drm/webkit-fails.html")!)?.service, "E2E fixture")
    XCTAssertNil(m.match(URL(string: "http://localhost:53411/drm/webkit-fails.html")!))
    XCTAssertNil(DRMRouteMatcher(rules: []).match(URL(string: "http://127.0.0.1:53411/")!))
    let one = DRMRouteMatcher(rules: [], testHosts: ["127.0.0.1:53411"])
    XCTAssertNotNil(one.match(URL(string: "http://127.0.0.1:53411/x")!), "host:port: that port")
    XCTAssertNil(one.match(URL(string: "http://127.0.0.1:53412/x")!), "not the other origin's")
  }
}
