import XCTest
@testable import DewCore

/// A WebKit page's frames asking for their cookies (`WebKitStorageAccess`): what answers them, and what the person's
/// answers keep, as Chromium keeps a Chromium page's (30-day grants; three Not now's block a frame's site for 7 days).
@MainActor
final class WebKitStorageAccessTests: XCTestCase {
  private var t = Date(timeIntervalSince1970: 1_800_000_000)
  private var saved: [String: Data] = [:]
  private var expired: [WebKitStorageAccess.Forget] = []
  private let privatePage = ProfileKind.incognito(id: "tab-1")

  private func make() -> WebKitStorageAccess {
    WebKitStorageAccess(saved: saved, save: { [unowned self] in saved = $0 }, now: { [unowned self] in t },
                        expired: { [unowned self] in expired.append($0) })
  }

  func testTheSitesRowAGrantAndABlockAnswerBeforeThePersonIsAsked() {
    let access = make()
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: .shared, allowsSite: false), .ask)
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: .shared, allowsSite: true), .allow,
                   "the page's site has Third-party cookies: Allowed")

    access.answered(site: "accounts.Google.com.", topSite: "www.fancode.com", profile: .shared, allowed: true)
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: .shared, allowsSite: false), .allow,
                   "Always allow: kept for the frame's site on the page's site")
    XCTAssertEqual(access.answer(site: "google.com", topSite: "other.com", profile: .shared, allowsSite: false), .ask, "not on another site")
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: .isolated(id: "w"), allowsSite: false), .ask,
                   "not in another profile")
    XCTAssertEqual(access.grants(onTopSite: "fancode.com", profile: .shared),
                   [StorageAccessGrant(site: "google.com", expires: t.addingTimeInterval(30 * 86_400))])
    t += 30 * 86_400
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: .shared, allowsSite: false), .ask, "for 30 days")
    XCTAssertEqual(access.grants(onTopSite: "fancode.com", profile: .shared), [])

    access.answered(site: "google.com", topSite: "fancode.com", profile: .shared, allowed: true)
    XCTAssertTrue(access.revoke(site: "https://google.com", onTopSite: "fancode.com", profile: .shared), "the site's settings' Remove")
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: .shared, allowsSite: false), .ask)
  }

  /// WebKit keeps every yes Dew gives and answers the frame itself from then on: the row's yeses are taken back when the
  /// row goes back to Blocked, and a grant's when it runs out.
  func testWhatWebKitKeepsIsTakenBackWhenTheRowIsBlockedOrAGrantRunsOut() {
    let before = make()
    for frame in ["google.com", "disqus.com"] {
      XCTAssertEqual(before.answer(site: frame, topSite: "fancode.com", profile: .shared, allowsSite: true), .allow)
    }
    before.answered(site: "disqus.com", topSite: "fancode.com", profile: .shared, allowed: true)
    let access = make()  // the next launch: the row's yeses are kept
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: privatePage, allowsSite: true), .allow)
    XCTAssertEqual(access.privateProfiles(of: .shared), [privatePage])
    XCTAssertEqual(access.rowBlocked(topSite: "www.fancode.com", profiles: [.shared, privatePage]),
                   [.init(profile: .shared, site: "google.com"), .init(profile: privatePage, site: "google.com")],
                   "the row's yeses; not disqus.com's, which the person allowed there")
    XCTAssertEqual(access.rowBlocked(topSite: "fancode.com", profiles: [.shared, privatePage]), [], "taken back once")

    XCTAssertEqual(expired, [])
    t += 30 * 86_400
    access.sweep()
    XCTAssertEqual(expired, [.init(profile: .shared, site: "disqus.com")], "a grant that ran out: WebKit's yes goes too")
    XCTAssertEqual(access.answer(site: "disqus.com", topSite: "fancode.com", profile: .shared, allowsSite: false), .ask)
  }

  func testAThirdNotNowRefusesTheFramesSiteForSevenDays() {
    let access = make()
    for top in ["a.com", "b.com"] { access.answered(site: "google.com", topSite: top, profile: .shared, allowed: false) }
    XCTAssertEqual(access.answer(site: "google.com", topSite: "c.com", profile: .shared, allowsSite: false), .ask, "two: asked again")
    access.answered(site: "google.com", topSite: "c.com", profile: .shared, allowed: false)
    XCTAssertEqual(access.answer(site: "google.com", topSite: "a.com", profile: .shared, allowsSite: false), .refuse,
                   "the third blocks the frame's site, on every page's site")
    XCTAssertEqual(access.answer(site: "google.com", topSite: "a.com", profile: .shared, allowsSite: true), .allow, "the site's row still allows")
    XCTAssertEqual(access.answer(site: "other.com", topSite: "a.com", profile: .shared, allowsSite: false), .ask, "only that site")
    t += 7 * 86_400
    XCTAssertEqual(access.answer(site: "google.com", topSite: "a.com", profile: .shared, allowsSite: false), .ask, "for 7 days")

    // An Always allow between starts the count again.
    access.answered(site: "x.com", topSite: "a.com", profile: .shared, allowed: false)
    access.answered(site: "x.com", topSite: "a.com", profile: .shared, allowed: false)
    access.answered(site: "x.com", topSite: "b.com", profile: .shared, allowed: true)
    access.answered(site: "x.com", topSite: "c.com", profile: .shared, allowed: false)
    XCTAssertEqual(access.answer(site: "x.com", topSite: "d.com", profile: .shared, allowsSite: false), .ask)
  }

  func testPersistentProfilesAreSavedAndAPrivatePagesStayInMemory() {
    var access = make()
    access.answered(site: "google.com", topSite: "fancode.com", profile: .isolated(id: "w"), allowed: true)
    for _ in 0..<3 { access.answered(site: "ads.com", topSite: "fancode.com", profile: .shared, allowed: false) }
    access.answered(site: "google.com", topSite: "tv.com", profile: privatePage, allowed: true)
    access.setSiteAllowed(true, topSite: "tv.com", profile: privatePage)
    access.setSiteAllowed(true, topSite: "tv.com", profile: .shared)  // a persistent profile's row is Chromium's
    XCTAssertEqual(Set(saved.keys), ["shared", "isolated:w"])

    access = make()  // the next launch
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: .isolated(id: "w"), allowsSite: false), .allow)
    XCTAssertEqual(access.answer(site: "ads.com", topSite: "fancode.com", profile: .shared, allowsSite: false), .refuse)
    XCTAssertEqual(access.answer(site: "google.com", topSite: "tv.com", profile: privatePage, allowsSite: false), .ask, "a private page's: gone")
    XCTAssertFalse(access.isSiteAllowed(topSite: "tv.com", profile: .shared))

    access.forget(.isolated(id: "w"))  // the profile was deleted
    XCTAssertEqual(Set(saved.keys), ["shared"])
  }

  func testAPrivatePageInheritsItsWorkspacesBlocksButNotItsGrants() {
    let access = make()
    access.answered(site: "google.com", topSite: "fancode.com", profile: .shared, allowed: true)
    for _ in 0..<3 { access.answered(site: "ads.com", topSite: "fancode.com", profile: .isolated(id: "w"), allowed: false) }
    XCTAssertEqual(access.answer(site: "google.com", topSite: "fancode.com", profile: privatePage, allowsSite: false), .ask)
    XCTAssertEqual(access.answer(site: "ads.com", topSite: "fancode.com", profile: .incognito(id: "t", parent: "w"), allowsSite: false), .refuse)
    XCTAssertEqual(access.answer(site: "ads.com", topSite: "fancode.com", profile: privatePage, allowsSite: false), .ask, "another workspace's")

    access.setSiteAllowed(true, topSite: "www.tv.com", profile: privatePage)
    XCTAssertEqual(access.answer(site: "google.com", topSite: "tv.com", profile: privatePage, allowsSite: false), .allow, "its own row")
    access.answered(site: "google.com", topSite: "tv.com", profile: privatePage, allowed: true)
    access.forget(privatePage)
    XCTAssertFalse(access.isSiteAllowed(topSite: "tv.com", profile: privatePage), "gone with its pages")
    XCTAssertEqual(access.grants(onTopSite: "tv.com", profile: privatePage), [])
  }

  /// The routing engine: a private page's row reaches the WebKit engine (Chromium has no context for it), and the site's
  /// settings list both engines' grants, one line per embedded site.
  func testTheRoutingEngineAsksBothEnginesForASitesCookies() {
    let chromium = MockBrowserEngine(loadDuration: .zero), webKit = MockBrowserEngine(loadDuration: .zero)
    let routing = RoutingEngine(primary: chromium, defaults: UserDefaults(suiteName: TestDefaults.name("webkit-storage-"))!) { webKit }
    let site = URL(string: "https://fancode.com/live")!
    _ = routing.webKitEngine()
    routing.setThirdPartyCookies(true, onSite: site, profile: privatePage)
    routing.setThirdPartyCookies(true, onSite: site, profile: .shared)
    XCTAssertTrue(webKit.areThirdPartyCookiesAllowed(onSite: site, profile: privatePage))
    XCTAssertFalse(webKit.areThirdPartyCookiesAllowed(onSite: site, profile: .shared), "a persistent profile's is Chromium's alone")
    chromium.thirdPartyCookieHosts = [:]
    XCTAssertTrue(routing.areThirdPartyCookiesAllowed(onSite: site, profile: privatePage), "a private WebKit page's own")
    webKit.thirdPartyCookieHosts[.shared] = ["fancode.com"]
    routing.setThirdPartyCookies(false, onSite: site, profile: .shared)
    XCTAssertEqual(webKit.thirdPartyCookieHosts[.shared], [], "Blocked reaches WebKit too, to take back the yeses it kept")

    let later = Date(timeIntervalSince1970: 1_900_000_000)
    chromium.storageAccessGrantsByHost[.shared] = ["fancode.com": [StorageAccessGrant(site: "https://google.com", expires: later)]]
    webKit.storageAccessGrantsByHost[.shared] = ["fancode.com": [StorageAccessGrant(site: "google.com", expires: nil),
                                                                 StorageAccessGrant(site: "disqus.com", expires: later)]]
    XCTAssertEqual(routing.storageAccessGrants(onSite: site, profile: .shared).map(\.site), ["https://google.com", "disqus.com"])
    XCTAssertTrue(routing.revokeStorageAccess(for: "disqus.com", onSite: site, profile: .shared))
    XCTAssertEqual(routing.storageAccessGrants(onSite: site, profile: .shared).map(\.site), ["https://google.com"])
  }
}
