import XCTest
@testable import DewCore

/// Sites' notifications on WebKit pages: what a request gets and keeps (shared with Chromium's pages through its content
/// settings), and which page a banner's click reaches.
@MainActor
final class SiteNotificationsTests: XCTestCase {
  typealias Policy = SiteNotificationPolicy

  func testARequestIsAnsweredFromTheSitesSettingAndPrivatePagesNeverNotify() {
    let rows: [(ContentSettingValue, Bool, Policy.Request, Bool?)] = [
      // setting, private, request, Notification.permission (nil: "default")
      (.allow, false, .allow, true),
      (.block, false, .deny, false),  // the site's Never, or "From webpages: Never" (the default's block)
      (.ask, false, .ask, nil),
      (.default, false, .ask, nil),
      (.allow, true, .deny, nil),     // Chrome's incognito refuses without a prompt, and nothing of the site shows
      (.ask, true, .deny, nil),
    ]
    for (setting, isPrivate, request, state) in rows {
      XCTAssertEqual(Policy.request(setting: setting, isPrivate: isPrivate), request, "\(setting) private=\(isPrivate)")
      XCTAssertEqual(Policy.pageState(setting: setting, isPrivate: isPrivate), state, "\(setting) private=\(isPrivate)")
    }
  }

  func testAnAnswerKeepsWhatChromiumKeeps() {
    // Allow is kept with or without Remember (Chrome has no one-time notification grant).
    XCTAssertEqual(Policy.answer(.allow, remember: false), .init(keep: .allow, granted: true, forget: false))
    XCTAssertEqual(Policy.answer(.allow, remember: true), .init(keep: .allow, granted: true, forget: false))
    XCTAssertEqual(Policy.answer(.deny, remember: true), .init(keep: .block, granted: false, forget: false))
    // Without Remember nothing is kept: the page goes back to "default" and asks again next time.
    XCTAssertEqual(Policy.answer(.deny, remember: false), .init(keep: nil, granted: false, forget: true))
    XCTAssertEqual(Policy.answer(.dismiss, remember: false), .init(keep: nil, granted: false, forget: true))
  }

  func testOnlyAnAllowedNonPrivatePageShows() {
    XCTAssertTrue(Policy.mayShow(setting: .allow, isPrivate: false))
    XCTAssertFalse(Policy.mayShow(setting: .allow, isPrivate: true))
    // Checked again at the show: the page's own profile's answer, whatever WebKit's map told the page.
    XCTAssertFalse(Policy.mayShow(setting: .ask, isPrivate: false))
    XCTAssertFalse(Policy.mayShow(setting: .block, isPrivate: false))
  }

  private final class Note { let page: String; init(_ page: String) { self.page = page } }

  func testAClickReachesItsNotificationAndATagReplacesTheBanner() {
    let registry = SiteNotificationRegistry<Note>()
    let key = SiteNotificationRegistry<Note>.Key(profile: "shared", origin: "https://chat.example", tag: "room-1")
    let first = Note("a"), second = Note("a"), untagged = Note("b")
    let one = registry.add(first, key: key)
    XCTAssertNil(one.replaced)
    let other = registry.add(untagged, key: nil)
    XCTAssertNotEqual(one.identifier, other.identifier)
    // Same site, profile and tag: macOS replaces the banner (same identifier) and the old one is closed.
    let again = registry.add(second, key: key)
    XCTAssertEqual(again.identifier, one.identifier)
    XCTAssertTrue(again.replaced === first)
    // Another profile's same tag is its own banner.
    let isolated = registry.add(Note("c"), key: .init(profile: "isolated:w", origin: key.origin, tag: key.tag))
    XCTAssertNotEqual(isolated.identifier, one.identifier)

    // A click takes it: once.
    XCTAssertTrue(registry.remove(one.identifier) === second)
    XCTAssertNil(registry.remove(one.identifier))
    // The tag is free again: a new notification gets a new banner.
    XCTAssertNotEqual(registry.add(Note("a"), key: key).identifier, one.identifier)

    // A page going takes its banners.
    XCTAssertEqual(registry.removeAll { $0.page == "b" }, [other.identifier])
    XCTAssertNil(registry.payload(for: other.identifier))
  }

  func testOnlyOurBannersAreOurs() {
    let ours = SiteNotificationKeys.userInfoKey
    XCTAssertEqual(SiteNotificationRegistry<Note>.identifier(in: [ours: "dew.site.3"]), "dew.site.3")
    XCTAssertNil(SiteNotificationRegistry<Note>.identifier(in: ["notificationId": "p#https://x.example#1"]), "Chromium's")
    XCTAssertNil(SiteNotificationRegistry<Note>.identifier(in: ["tab": UUID().uuidString]), "a Dew Agent question's")
  }
}
