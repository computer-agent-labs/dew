import DewCore
import UserNotifications
import XCTest

/// A click on a site's notification lets one page of that site come forward and take the person to its desktop, for as
/// long as Chromium lets the site's worker bring a page forward.
final class SiteNotificationClicksTests: XCTestCase {
  private var clock: TimeInterval = 100

  private func clicks() -> SiteNotificationClicks { SiteNotificationClicks(now: { [unowned self] in clock }) }

  private func info(_ origin: String, incognito: Bool? = nil) -> [AnyHashable: Any] {
    var info: [AnyHashable: Any] = ["notificationId": "n#\(origin)#1", "notificationOrigin": origin]
    if let incognito { info["notificationIncognito"] = incognito }
    return info
  }

  func testOnePageOfTheClickedSiteClaimsTheClickWhileItCounts() {
    let rows: [(clicked: [AnyHashable: Any], page: String, after: TimeInterval, claims: Bool, label: String)] = [
      (info("https://mail.example.com"), "https://mail.example.com/inbox?x=1", 0.05, true, "the site's page"),
      (info("https://mail.example.com/"), "https://MAIL.example.com:443/", 2, true, "Chromium's origin spec, default port"),
      (info("https://mail.example.com"), "https://mail.example.com/", SiteNotificationClicks.lifetime, true, "at the limit"),
      (info("https://mail.example.com"), "https://mail.example.com/", SiteNotificationClicks.lifetime + 0.1, false, "too late"),
      (info("https://mail.example.com"), "https://example.com/", 1, false, "another host"),
      (info("https://mail.example.com"), "http://mail.example.com/", 1, false, "another scheme"),
      (info("http://localhost:8080"), "http://localhost:8080/app", 1, true, "a port of its own"),
      (info("http://localhost:8080"), "http://localhost:8081/app", 1, false, "another port"),
      (info("https://mail.example.com", incognito: true), "https://mail.example.com/", 1, false, "a private profile's"),
      (["notificationId": "n#x#1"], "https://mail.example.com/", 1, false, "no origin"),
      (info("chrome-extension://abcdefgh"), "https://mail.example.com/", 1, true, "an extension's: the page it shows"),
      (info("chrome-extension://abcdefgh"), "https://mail.example.com/", SiteNotificationClicks.lifetime + 0.1, false,
       "an extension's, too late"),
    ]
    for row in rows {
      let sut = clicks()
      clock = 100
      sut.clicked(userInfo: row.clicked)
      clock += row.after
      XCTAssertEqual(sut.claim(pageURL: URL(string: row.page)), row.claims, row.label)
    }
  }

  func testTheClickCountsOnceAndAnotherSitesPageLeavesItForTheSite() {
    let sut = clicks()
    sut.clicked(userInfo: info("https://a.example"))
    XCTAssertFalse(sut.claim(pageURL: URL(string: "https://b.example/")), "another site's page")
    XCTAssertTrue(sut.claim(pageURL: URL(string: "https://a.example/")), "the site's own, after")
    XCTAssertFalse(sut.claim(pageURL: URL(string: "https://a.example/")), "only once")
  }

  /// A page Chrome opened for the click (a worker's `clients.openWindow()`, the site's tab for a page that's gone): any
  /// site's, once, while the click counts; a page's focus after it finds the click used.
  func testAPageOpenedForTheClickClaimsItWhateverItsSite() {
    let sut = clicks()
    XCTAssertFalse(sut.claimOpenedPage(), "no click")
    sut.clicked(userInfo: info("https://mail.example.com"))
    clock += 2
    XCTAssertTrue(sut.claimOpenedPage(), "opened while it counts")
    XCTAssertFalse(sut.claimOpenedPage(), "once")
    XCTAssertFalse(sut.claim(pageURL: URL(string: "https://mail.example.com/")), "used")
    sut.clicked(userInfo: info("https://mail.example.com"))
    clock += SiteNotificationClicks.lifetime + 0.1
    XCTAssertFalse(sut.claimOpenedPage(), "too late")
  }

  /// What Chromium takes as a click: the banner and its two action buttons, not Close, the dismissal or Settings.
  func testTheBannerAndItsActionButtonsAreClicks() {
    let rows: [(String, Bool)] = [(UNNotificationDefaultActionIdentifier, true), ("buttonOne", true), ("buttonTwo", true),
                                  (UNNotificationDismissActionIdentifier, false), ("closeButton", false), ("settingsButton", false)]
    for (action, click) in rows { XCTAssertEqual(SiteNotificationClicks.clickActions.contains(action), click, action) }
  }

  func testANewerClickReplacesTheOlderOne() {
    let sut = clicks()
    sut.clicked(userInfo: info("https://a.example"))
    clock += 5
    sut.clicked(userInfo: info("https://b.example"))
    XCTAssertFalse(sut.claim(pageURL: URL(string: "https://a.example/")))
    clock += 9
    XCTAssertTrue(sut.claim(pageURL: URL(string: "https://b.example/")), "counted from the newer click")
  }
}
