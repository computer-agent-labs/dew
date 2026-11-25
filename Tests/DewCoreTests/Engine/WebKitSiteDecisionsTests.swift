import XCTest
@testable import DewCore

/// A WebKit page's site prompts (`WebKitSiteDecisions`): they answer from, and keep their answers in, the site settings a
/// Chromium page's use (a mock engine stands in for Chromium), a private page's in memory.
@MainActor
final class WebKitSiteDecisionsTests: XCTestCase {
  private var chromium: MockBrowserEngine!
  private var decisions: WebKitSiteDecisions!
  private let site = URL(string: "https://tv.example.com")!
  private let privatePage = ProfileKind.incognito(id: "tab-1")

  override func setUp() async throws {
    chromium = MockBrowserEngine(loadDuration: .zero)
    decisions = WebKitSiteDecisions(shared: chromium)
  }

  func testAnswersAreSharedWithChromiumPages() {
    // Website settings (or a Chromium page's prompt) set it: the WebKit page reads it.
    chromium.setContentSetting(.geolocation, origin: site, value: .allow, profile: .shared)
    XCTAssertEqual(decisions.value(.geolocation, origin: URL(string: "https://tv.example.com/live?x=1")!, profile: .shared), .allow)
    // A WebKit page's remembered answer goes to Chromium's settings, in the page's profile only.
    decisions.record([.camera], origin: site, profile: .isolated(id: "w"), allowed: false, remember: true, canAllowOnce: true)
    XCTAssertEqual(chromium.contentSetting(.camera, origin: site, profile: .isolated(id: "w")), .block)
    XCTAssertEqual(chromium.contentSetting(.camera, origin: site, profile: .shared), .default)
  }

  func testWhatEachAnswerKeeps() {
    // (allowed, remember, canAllowOnce) → kept for the site, and allowed for this visit only.
    let rows: [(allowed: Bool, remember: Bool, once: Bool, kept: ContentSettingValue, visit: Bool, label: String)] = [
      (true, true, true, .allow, false, "Allow + remember: kept"),
      (true, false, true, .default, true, "Allow this time: for the visit"),
      (true, false, false, .allow, false, "a kind that can't be allowed once: Always allow"),
      (false, true, true, .block, false, "Don't allow + remember: Never"),
      (false, false, true, .default, false, "Don't allow: asked again"),
    ]
    for (i, row) in rows.enumerated() {
      let origin = URL(string: "https://site\(i).example.com")!
      decisions.record([.geolocation], origin: origin, profile: .shared, allowed: row.allowed, remember: row.remember, canAllowOnce: row.once)
      XCTAssertEqual(chromium.contentSetting(.geolocation, origin: origin, profile: .shared), row.kept, row.label)
      XCTAssertEqual(decisions.isAllowedOnce(.geolocation, origin: origin, profile: .shared), row.visit, row.label)
      XCTAssertEqual(decisions.value(.geolocation, origin: origin, profile: .shared),
                     row.visit || row.kept == .allow ? .allow : row.kept, row.label)
    }
  }

  func testAnAllowThisTimeEndsWithTheVisitOrALastingAnswer() {
    decisions.record([.camera, .microphone], origin: site, profile: .shared, allowed: true, remember: false, canAllowOnce: true)
    decisions.endVisits(showing: [(.shared, URL(string: "https://tv.example.com/watch")!)])
    XCTAssertEqual(decisions.value(.camera, origin: site, profile: .shared), .allow, "still on the site")
    decisions.endVisits(showing: [(.isolated(id: "w"), site)])
    XCTAssertEqual(decisions.value(.camera, origin: site, profile: .shared), .default, "no page of its profile shows the site")

    decisions.allowOnce(.camera, origin: site, profile: .shared)
    decisions.endOnce(.camera, origin: site, profile: .shared)  // Website settings wrote the site's camera
    XCTAssertFalse(decisions.isAllowedOnce(.camera, origin: site, profile: .shared))
    decisions.allowOnce(.camera, origin: site, profile: .shared)
    decisions.set(.camera, origin: site, value: .block, profile: .shared)
    XCTAssertEqual(decisions.value(.camera, origin: site, profile: .shared), .block, "a kept answer replaces the visit's Allow")
  }

  func testAPrivatePageKeepsItsOwnAndInheritsOnlyANever() {
    decisions.record([.geolocation], origin: site, profile: privatePage, allowed: true, remember: true, canAllowOnce: true)
    XCTAssertEqual(decisions.value(.geolocation, origin: site, profile: privatePage), .allow)
    XCTAssertEqual(chromium.contentSetting(.geolocation, origin: site, profile: privatePage), .default, "nothing written to Chromium")
    XCTAssertEqual(decisions.value(.geolocation, origin: site, profile: .incognito(id: "tab-2")), .default, "another private page's")

    chromium.setContentSetting(.camera, origin: site, value: .block, profile: .shared)
    chromium.setContentSetting(.microphone, origin: site, value: .allow, profile: .shared)
    XCTAssertEqual(decisions.value(.camera, origin: site, profile: privatePage), .block, "the workspace's Never")
    XCTAssertEqual(decisions.value(.microphone, origin: site, profile: privatePage), .default, "not its Allow")
    chromium.setContentSetting(.camera, origin: site, value: .block, profile: .isolated(id: "w"))
    XCTAssertEqual(decisions.value(.camera, origin: site, profile: .incognito(id: "t", parent: "w")), .block, "a separate profile's Never")

    decisions.allowCertificate(Data([1]), host: "tv.example.com", profile: privatePage)
    decisions.forget(privatePage)
    XCTAssertEqual(decisions.value(.geolocation, origin: site, profile: privatePage), .default, "gone with its pages")
    XCTAssertFalse(decisions.allowsCertificate(Data([1]), host: "tv.example.com", profile: privatePage))
  }

  func testContinuingPastACertificateErrorIsForThatHostsCertificateInThatProfile() {
    let cert = Data([0xA1, 0xB2])
    XCTAssertFalse(decisions.hasCertificateException(host: "self-signed.test", profile: .shared))
    decisions.allowCertificate(cert, host: "Self-Signed.test", profile: .shared)
    XCTAssertTrue(decisions.allowsCertificate(cert, host: "self-signed.test", profile: .shared))
    XCTAssertFalse(decisions.allowsCertificate(Data([0xFF]), host: "self-signed.test", profile: .shared), "another certificate")
    XCTAssertFalse(decisions.allowsCertificate(cert, host: "other.test", profile: .shared), "another host")
    XCTAssertFalse(decisions.allowsCertificate(cert, host: "self-signed.test", profile: privatePage), "another profile")
  }

  func testOriginsKeyBySchemeHostAndPort() {
    XCTAssertEqual(WebKitSiteDecisions.origin(of: URL(string: "HTTPS://TV.Example.com:443/a?b"))?.absoluteString, "https://tv.example.com")
    XCTAssertEqual(WebKitSiteDecisions.origin(of: URL(string: "http://127.0.0.1:8123/x"))?.absoluteString, "http://127.0.0.1:8123")
    XCTAssertNil(WebKitSiteDecisions.origin(of: URL(string: "about:blank")))
    XCTAssertNil(WebKitSiteDecisions.origin(of: URL(string: "data:text/html,hi")))
    decisions.record([.geolocation], origin: URL(string: "http://127.0.0.1:8123/page")!, profile: privatePage, allowed: true, remember: true,
                     canAllowOnce: true)
    XCTAssertEqual(decisions.value(.geolocation, origin: URL(string: "http://127.0.0.1:8123")!, profile: privatePage), .allow)
    XCTAssertEqual(decisions.value(.geolocation, origin: URL(string: "http://127.0.0.1:9000")!, profile: privatePage), .default)
  }

  func testOtherAppsLinksAreAskedAbout() {
    for link in ["mailto:a@example.com", "spotify:track:1", "zoommtg://zoom.us/join?confno=1", "msteams:/l/meetup", "tel:+15551234",
                 "facetime:+15551234", "itms-apps://apps.apple.com/app/id1", "music://x"] {
      XCTAssertTrue(WebKitLinkSchemes.opensAnotherApp(URL(string: link)!), link)
    }
    for page in ["https://a.test", "http://a.test", "about:blank", "data:text/html,x", "blob:https://a.test/1", "file:///tmp/a.html"] {
      XCTAssertFalse(WebKitLinkSchemes.opensAnotherApp(URL(string: page)!), page)
    }
  }

  /// `RoutingEngine`: writes reach the WebKit engine too (a private page's settings, the end of a visit's Allow), and a
  /// private profile's value is read from it when Chromium has none.
  func testTheRoutingEngineSendsSettingsToBothEngines() {
    let webKit = MockBrowserEngine(loadDuration: .zero)
    let routing = RoutingEngine(primary: chromium, defaults: UserDefaults(suiteName: "webkit-site-\(UUID())")!) { webKit }
    routing.setContentSetting(.geolocation, origin: site, value: .block, profile: privatePage)  // before a WebKit page: dropped
    XCTAssertEqual(webKit.contentSetting(.geolocation, origin: site, profile: privatePage), .default)
    _ = routing.webKitEngine()
    routing.setContentSetting(.geolocation, origin: site, value: .block, profile: privatePage)
    routing.reconcileContentSetting(.camera, origin: site, value: .allow, profile: .shared)
    XCTAssertEqual(webKit.contentSetting(.geolocation, origin: site, profile: privatePage), .block)
    XCTAssertEqual(webKit.contentSetting(.camera, origin: site, profile: .shared), .allow)
    XCTAssertEqual(chromium.contentSetting(.camera, origin: site, profile: .shared), .allow, "Chromium's as before")
    // The notifications default ("From webpages: Never") too: WebKit's notifications read every known site again.
    routing.setDefaultContentSetting(.notifications, value: .block)
    routing.setDefaultContentSetting(.camera, value: .block)
    XCTAssertEqual(webKit.defaultContentSettings[.notifications], .block)
    XCTAssertNil(webKit.defaultContentSettings[.camera], "only notifications' default is the WebKit engine's business")

    let other = ProfileKind.incognito(id: "tab-9")
    webKit.setContentSetting(.microphone, origin: site, value: .allow, profile: other)
    XCTAssertEqual(routing.contentSetting(.microphone, origin: site, profile: other), .allow, "a WebKit private page's")
    chromium.setContentSetting(.microphone, origin: site, value: .block, profile: other)
    XCTAssertEqual(routing.contentSetting(.microphone, origin: site, profile: other), .block, "Chromium's first")
  }
}
