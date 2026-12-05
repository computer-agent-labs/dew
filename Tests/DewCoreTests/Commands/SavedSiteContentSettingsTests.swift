import XCTest
@testable import DewCore

/// Saved site rows' Location and Notifications reach every persistent profile, whichever way the row arrived.
@MainActor
final class SavedSiteContentSettingsTests: XCTestCase {
  private var engine: MockBrowserEngine!
  private var rows: [PagePreference] = []
  private var saved: SavedSiteContentSettings!
  private let work = ProfileKind.isolated(id: "work")

  override func setUp() async throws {
    engine = MockBrowserEngine()
    rows = []
    saved = SavedSiteContentSettings(engine: engine, defaults: nil) { [unowned self] in self.rows }
  }

  private func row(_ host: String, location: PagePreference.Permission? = nil,
                   notifications: PagePreference.Permission? = nil) -> PagePreference {
    let row = PagePreference(host: host)
    row.location = location
    row.notifications = notifications
    return row
  }

  private func value(_ kind: ContentSettingKind, _ origin: String, in profile: ProfileKind) -> ContentSettingValue? {
    engine.profileContentSettings[profile]?["\(kind.rawValue)|\(origin)"]
  }

  /// An imported or synced row was never edited here: each profile gets its Allow / Never when it's first used,
  /// a separate-cookies workspace's profile too; Ask isn't written (a prompt answered here stays) nor private profiles.
  func testAProfileGetsEverySavedRowsChoiceWhenFirstUsed() {
    rows = [row("www.maps.example", location: .deny, notifications: .always), row("news.example", location: .ask)]
    saved.profileWillLoad(.shared)
    saved.profileWillLoad(work)
    saved.profileWillLoad(.incognito(id: "p"))
    for profile in [ProfileKind.shared, work] {
      XCTAssertEqual(value(.geolocation, "https://maps.example", in: profile), .block)
      XCTAssertEqual(value(.geolocation, "https://www.maps.example", in: profile), .block, "the row covers www. too")
      XCTAssertEqual(value(.notifications, "https://maps.example", in: profile), .allow)
      XCTAssertNil(value(.geolocation, "https://news.example", in: profile), "Ask is Chromium's own default")
    }
    XCTAssertNil(engine.profileContentSettings[.incognito(id: "p")], "private profiles start from private edits")
    XCTAssertNil(value(.camera, "https://maps.example", in: .shared), "camera and microphone are answered at request time")
  }

  /// A row that changes later (another Mac, an import, an edit) reaches every profile; one that goes back to the
  /// default, or away, is cleared only where Chromium still holds what it had: a prompt's answer given since stays.
  func testAChangedOrRemovedRowReachesEveryProfile() {
    let maps = row("maps.example", location: .always)
    rows = [maps]
    saved.profileWillLoad(.shared)
    saved.profileWillLoad(work)
    maps.location = .deny
    rows.append(row("shop.example", notifications: .deny))
    saved.refresh()
    for profile in [ProfileKind.shared, work] {
      XCTAssertEqual(value(.geolocation, "https://maps.example", in: profile), .block)
      XCTAssertEqual(value(.notifications, "https://shop.example", in: profile), .block)
    }
    // A prompt answered in the work profile since the shop's row went to it.
    engine.setContentSetting(.notifications, origin: URL(string: "https://shop.example")!, value: .allow, profile: work)
    maps.location = nil
    rows.removeAll { $0.host == "shop.example" }
    saved.refresh()
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: .shared), .default)
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: work), .default)
    XCTAssertEqual(value(.notifications, "https://shop.example", in: .shared), .default, "the removed row's Never goes")
    XCTAssertEqual(value(.notifications, "https://shop.example", in: work), .allow, "the prompt's answer stays")
  }

  /// Auto-Play has no prompt: every choice is written as the app maps it (Silent only is ASK on an engine that reads it),
  /// and a row going back to the default clears it.
  func testAutoPlayChoicesAreWrittenAsTheAppMapsThem() {
    let video = PagePreference(host: "video.example")
    video.autoPlay = .denyWithSound
    let news = PagePreference(host: "news.example")
    news.autoPlay = .deny
    rows = [video, news]
    saved.profileWillLoad(work)
    XCTAssertEqual(value(.autoplay, "https://video.example", in: work), PagePreference.Permission.denyWithSound.contentSettingValue)
    XCTAssertEqual(value(.autoplay, "https://news.example", in: work), .block)
    video.autoPlay = nil
    saved.refresh()
    XCTAssertEqual(value(.autoplay, "https://video.example", in: work), .default)
  }

  /// A profile first used after a change gets the rows as they are now; the profiles in use get it with the change.
  func testAProfileFirstUsedAfterAChangeGetsTheRowsAsTheyAre() {
    let maps = row("maps.example", location: .deny)
    rows = [maps]
    saved.profileWillLoad(.shared)
    maps.location = .always
    saved.profileWillLoad(work)
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: work), .allow)
    saved.refresh()
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: .shared), .allow)
  }

  /// A row equal to Chromium's default today is still written: the site keeps its choice when the default changes
  /// ("Notifications from webpages" None blocks every site, then goes back to All).
  func testARowEqualToTodaysDefaultIsWrittenAnyway() {
    engine.setDefaultContentSetting(.notifications, value: .block)
    rows = [row("shop.example", notifications: .deny)]
    saved.profileWillLoad(work)
    XCTAssertEqual(value(.notifications, "https://shop.example", in: work), .block, "the site's own Never")
    engine.setDefaultContentSetting(.notifications, value: .ask)
    XCTAssertEqual(engine.contentSetting(.notifications, origin: URL(string: "https://shop.example")!, profile: work), .block)
  }

  /// Across launches: a profile used in the first run, unused in the second while its row went back to Ask, has the
  /// first run's Allow cleared when it's used in the third; a prompt's answer given there since stays. And a launch
  /// with nothing changed writes nothing, only checks.
  func testAProfileUnusedWhileARowChangedIsClearedWhenUsedAgain() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "saved-sites-\(UUID())"))
    let maps = row("maps.example", location: .always)
    let shop = row("shop.example", notifications: .deny)
    rows = [maps, shop]
    @MainActor func run() -> SavedSiteContentSettings {
      SavedSiteContentSettings(engine: engine, defaults: defaults) { [unowned self] in self.rows }
    }
    // Run 1: both profiles used.
    var launch = run()
    launch.profileWillLoad(.shared)
    launch.profileWillLoad(work)
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: work), .allow)
    // Run 2: only the shared profile; the rows change.
    launch = run()
    launch.profileWillLoad(.shared)
    maps.location = .ask
    rows.removeAll { $0 === shop }
    launch.refresh()
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: .shared), .default)
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: work), .allow, "the work profile wasn't used")
    // Run 3: the work profile again, where a prompt was answered for the shop meanwhile.
    engine.setContentSetting(.notifications, origin: URL(string: "https://www.shop.example")!, value: .allow, profile: work)
    launch = run()
    launch.profileWillLoad(work)
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: work), .default, "run 1's Allow is cleared")
    XCTAssertEqual(value(.notifications, "https://shop.example", in: work), .default, "the removed row's Never goes")
    XCTAssertEqual(value(.notifications, "https://www.shop.example", in: work), .allow, "a prompt's answer stays")
    // Run 4: nothing changed: no writes.
    let before = engine.profileContentSettings
    launch = run()
    launch.profileWillLoad(.shared)
    launch.profileWillLoad(work)
    XCTAssertEqual(engine.profileContentSettings, before)
  }
}
