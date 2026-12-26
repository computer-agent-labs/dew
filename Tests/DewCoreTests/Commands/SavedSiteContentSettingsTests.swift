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
    XCTAssertNil(value(.camera, "https://maps.example", in: .shared), "no camera on the row: nothing written")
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
    let defaults = try XCTUnwrap(UserDefaults(suiteName: TestDefaults.name("saved-sites-")))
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
    // The app quits before that profile is open: nothing was cleared, so nothing is noted as cleared.
    engine.defersProfileReady = true
    launch = run()
    launch.profileWillLoad(work)
    launch.refresh()
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: work), .allow, "still opening")
    launch = run()
    launch.profileWillLoad(work)
    engine.makeProfileReady(work)
    engine.defersProfileReady = false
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

  /// A row's Allow sent to a profile still opening, and taken away before it's open: gone once it is.
  func testAChoiceTakenAwayWhileTheProfileOpensIsCleared() {
    engine.defersProfileReady = true
    rows = [row("maps.example", location: .always)]
    saved.profileWillLoad(work)
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: work), .allow, "sent before its first page")
    rows = []
    saved.refresh()
    engine.makeProfileReady(work)
    XCTAssertEqual(value(.geolocation, "https://maps.example", in: work), .default)
  }

  // MARK: Camera and microphone, shared by every profile

  /// Rows in a store (`SitePreferenceRules.keepMediaAnswer` edits them), as the app's library holds them.
  private final class Rows: SitePreferenceStore {
    var defaultPreference = PagePreference.makeBaseDefault()
    var sitePreferences: [PagePreference] = []
    func add(_ preference: PagePreference) { sitePreferences.append(preference) }
    func remove(_ preference: PagePreference) { sitePreferences.removeAll { $0 === preference } }
    func didChange(_ preference: PagePreference?) {}
  }

  /// A site's Never is shared: a profile that still holds an Always allow of its own (granted by Chromium before any row
  /// is read) gets the Never when it's first used, and a change reaches the profiles already used.
  func testASharedNeverOverridesAStaleAllowKeptInAnotherProfile() {
    engine.setContentSetting(.camera, origin: URL(string: "https://meet.example")!, value: .allow, profile: work)
    let meet = PagePreference(host: "meet.example")
    meet.camera = .deny
    rows = [meet]
    saved.profileWillLoad(.shared)
    saved.profileWillLoad(work)
    XCTAssertEqual(value(.camera, "https://meet.example", in: work), .block, "the stale Allow is gone")
    XCTAssertEqual(value(.camera, "https://meet.example", in: .shared), .block)
    meet.camera = .always
    saved.refresh()
    XCTAssertEqual(value(.camera, "https://meet.example", in: work), .allow)
    meet.camera = .ask
    saved.refresh()
    XCTAssertEqual(value(.camera, "https://meet.example", in: work), .ask, "Ask me first is written for camera and microphone")
  }

  /// Answers kept in profiles before they were rows become rows once per profile, the first time it's used: they fill
  /// rows with no value of their own, a Never among them wins, "Allow this time" isn't kept, a row's own value decides;
  /// then every profile used gets the rows.
  func testKeptAnswersMergeIntoRowsOnceAndNeverWinsAmongThem() {
    let store = Rows()
    let merging = SavedSiteContentSettings(engine: engine, defaults: nil, rows: { store.sitePreferences }, mergeMedia: { answers, filled in
      SitePreferenceRules.mergeMediaAnswers(answers, store: store, filled: &filled)
    })
    let extensionID = String(repeating: "k", count: 32)
    engine.setContentSetting(.microphone, origin: URL(string: "http://127.0.0.1:8080")!, value: .allow, profile: .shared)
    engine.setContentSetting(.camera, origin: URL(string: "https://meet.example")!, value: .allow, profile: .shared)
    engine.setContentSetting(.microphone, origin: URL(string: "chrome-extension://\(extensionID)/")!, value: .allow, profile: .shared)
    engine.simulateAllowOnce(.camera, origin: URL(string: "https://once.example")!, profile: .shared)
    // A row's own Allow (made in Settings): an old Never elsewhere doesn't change it.
    let own = PagePreference(host: "own.example")
    own.camera = .always
    store.sitePreferences.append(own)
    engine.setContentSetting(.camera, origin: URL(string: "https://own.example")!, value: .block, profile: work)
    engine.setContentSetting(.camera, origin: URL(string: "https://www.meet.example")!, value: .block, profile: work)
    merging.profileWillLoad(.shared)
    func row(_ host: String) -> PagePreference? { store.sitePreferences.first { $0.host == host } }
    XCTAssertEqual(row("meet.example")?.camera, .always)
    XCTAssertEqual(row("127.0.0.1")?.microphone, .always, "a page's own origin (http, a port) is its host's row")
    XCTAssertEqual(row(extensionID)?.microphone, .always, "an extension's, keyed by its id")
    XCTAssertNil(row("once.example"), "Allow this time isn't kept")
    merging.profileWillLoad(work)
    XCTAssertEqual(row("meet.example")?.camera, .deny, "a Never among the old answers wins")
    XCTAssertEqual(row("own.example")?.camera, .always, "a row's own value decides")
    XCTAssertEqual(value(.camera, "https://meet.example", in: .shared), .block, "the profile used before gets it")
    XCTAssertEqual(value(.microphone, "chrome-extension://\(extensionID)/", in: work), .allow, "the extension's answer in every profile")
    // Merged once: a profile used again (another run) doesn't merge again over the rows.
    engine.setContentSetting(.camera, origin: URL(string: "https://meet.example")!, value: .allow, profile: .shared)
    merging.profileDeleted(.shared)
    merging.profileWillLoad(.shared)
    XCTAssertEqual(row("meet.example")?.camera, .deny, "not merged again")
  }

  /// With the Default row's camera at Never, Chromium reads every origin with nothing of its own as blocked: those
  /// aren't answers. A zoom-only row gets no Never, and a row that lets its site ask stays asking.
  func testTheDefaultsNeverIsNoKeptAnswer() {
    let store = Rows()
    store.defaultPreference.camera = .deny
    engine.setDefaultContentSetting(.camera, value: .block)
    let zoomed = PagePreference(host: "zoomed.example")
    zoomed.zoomFactor = 1.25
    let asks = PagePreference(host: "asks.example")
    asks.camera = .ask
    store.sitePreferences = [zoomed, asks]
    // Origins the profile noted (they asked once), with nothing of their own now.
    for host in ["zoomed.example", "asks.example"] {
      engine.setContentSetting(.camera, origin: URL(string: "https://\(host)")!, value: .default, profile: .shared)
    }
    let merging = SavedSiteContentSettings(engine: engine, defaults: nil, rows: { store.sitePreferences }, mergeMedia: { answers, filled in
      SitePreferenceRules.mergeMediaAnswers(answers, store: store, filled: &filled)
    })
    merging.profileWillLoad(.shared)
    XCTAssertNil(zoomed.camera)
    XCTAssertEqual(asks.camera, .ask)
    XCTAssertEqual(store.sitePreferences.count, 2)
  }

  private func mergingSettings(_ store: Rows) -> SavedSiteContentSettings {
    SavedSiteContentSettings(engine: engine, defaults: nil, rows: { store.sitePreferences }, mergeMedia: { answers, filled in
      SitePreferenceRules.mergeMediaAnswers(answers, store: store, filled: &filled)
    })
  }

  /// A profile whose merge waits for it to load gets no camera / microphone from the rows until the merge has read it:
  /// written first, the rows' Allow (another profile's old answer) would be read back as its own, over its Never.
  func testCameraAndMicrophoneWaitForAProfilesMergeBeforeTheyreWritten() {
    engine.defersProfileReady = true
    let store = Rows()
    let merging = mergingSettings(store)
    let meet = URL(string: "https://meet.example")!
    engine.setContentSetting(.camera, origin: meet, value: .allow, profile: .shared)
    engine.setContentSetting(.camera, origin: meet, value: .block, profile: work)
    merging.profileWillLoad(.shared)
    XCTAssertTrue(store.sitePreferences.isEmpty, "not read before it loads")
    engine.makeProfileReady(.shared)
    XCTAssertEqual(store.sitePreferences.first?.camera, .always, "the shared profile's old Allow fills the row")
    merging.profileWillLoad(work)
    XCTAssertEqual(value(.camera, "https://meet.example", in: work), .block, "the rows' Allow isn't written before its merge reads it")
    merging.refresh()
    XCTAssertEqual(value(.camera, "https://meet.example", in: work), .block, "nor by a refresh meanwhile")
    engine.makeProfileReady(work)
    XCTAssertEqual(store.sitePreferences.first?.camera, .deny, "its old Never wins")
    XCTAssertEqual(value(.camera, "https://meet.example", in: work), .block)
    XCTAssertEqual(value(.camera, "https://meet.example", in: .shared), .block, "every profile gets it")
  }

  /// What a merge filled becomes the person's own once they choose it (the same value, on a card or in Settings): a
  /// later profile's old Never no longer replaces it.
  func testAPersonsOwnChoiceIsntReplacedByALaterOldNever() {
    let store = Rows()
    let merging = mergingSettings(store)
    let meet = URL(string: "https://meet.example")!
    engine.setContentSetting(.camera, origin: meet, value: .allow, profile: .shared)
    engine.setContentSetting(.camera, origin: meet, value: .block, profile: work)
    merging.profileWillLoad(.shared)
    XCTAssertEqual(store.sitePreferences.first?.camera, .always)
    merging.mediaChosen(host: "meet.example", kinds: [.camera])
    merging.profileWillLoad(work)
    XCTAssertEqual(store.sitePreferences.first?.camera, .always, "the person's own Allow stays")
  }
}
