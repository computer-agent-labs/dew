import XCTest
@testable import DewCore

@MainActor
final class SitePreferenceEditorTests: XCTestCase {
  private final class Store: SitePreferenceStore {
    var defaultPreference = PagePreference.makeBaseDefault()
    var sitePreferences: [PagePreference] = []
    var changes: [String?] = []
    func add(_ preference: PagePreference) { sitePreferences.append(preference) }
    func remove(_ preference: PagePreference) { sitePreferences.removeAll { $0 === preference } }
    func didChange(_ preference: PagePreference?) { changes.append(preference?.host) }
  }

  private var store: Store!
  private var engine: MockBrowserEngine!

  override func setUp() async throws {
    store = Store()
    engine = MockBrowserEngine()
  }

  func testEditingAHostCreatesARowAndAppliesContentSettings() {
    let editor = SitePreferenceEditor(host: "www.meet.google.com", store: store, engine: engine)
    XCTAssertEqual(editor.title, "Settings for meet.google.com")
    XCTAssertEqual(editor.permission(.camera), .ask, "inherits the default row")
    XCTAssertFalse(editor.canReset)
    editor.setPermission(.camera, .always)
    XCTAssertEqual(store.sitePreferences.map(\.host), ["meet.google.com"])
    XCTAssertEqual(store.sitePreferences[0].camera, .always)
    XCTAssertNil(store.sitePreferences[0].microphone, "other fields keep inheriting")
    XCTAssertEqual(engine.contentSettings["camera|https://meet.google.com"], .allow)
    XCTAssertEqual(engine.contentSettings["camera|https://www.meet.google.com"], .allow, "the row covers www. too")
    XCTAssertNil(engine.contentSettings["microphone|https://meet.google.com"], "only what the edit set is written")
    XCTAssertTrue(editor.canReset)
    XCTAssertEqual(store.changes, ["meet.google.com"])
  }

  func testWebsiteDataUsesThePagesSiteAndProfile() {
    let personal = SitePreferenceEditor(host: "www.meet.google.com", store: store)
    XCTAssertEqual(personal.websiteDataSite, "google.com", "a regular subdomain uses the site's inventory key")
    XCTAssertEqual(personal.websiteDataProfile, .shared)
    let work = ProfileKind.isolated(id: UUID().uuidString)
    let hosted = SitePreferenceEditor(host: "images.tenant.s3.amazonaws.com", store: store, pageProfile: work)
    XCTAssertEqual(hosted.websiteDataSite, "tenant.s3.amazonaws.com", "a private registry keeps the tenant boundary")
    XCTAssertEqual(hosted.websiteDataProfile, work, "a page in another profile clears its own data, not Personal's")
    let exception = SitePreferenceEditor(host: "www.ck", store: store, pageURL: URL(string: "https://www.ck:8443"))
    XCTAssertEqual(exception.websiteDataSite, "www.ck", "the actual page host preserves the public suffix exception")
    XCTAssertNil(SitePreferenceEditor(host: "github.com", store: store, profile: .incognito(id: "tab")).websiteDataProfile,
                 "a private page's data goes with the page: nothing to clear in Personal")
  }

  func testTheSelectedSiteStaysListedInItsPlaceWhenItsRowGoes() {
    // Websites: example.com selected, its ad blocker off then on again: the row matches the default and goes; the list
    // keeps it, lit, where it was (it used to give way to Default, and a third click turned the blocker off everywhere).
    let kept = (host: "example.com", index: 1)
    XCTAssertEqual(SitePreferencesListView.listedHosts(["a.com", "b.com"], kept: kept, selected: "example.com"), ["a.com", "example.com", "b.com"])
    XCTAssertEqual(SitePreferencesListView.listedHosts(["a.com", "b.com", "example.com"], kept: kept, selected: "example.com"),
                   ["a.com", "example.com", "b.com"], "edited away from the default again: back in the store at the end, still shown in its place")
    XCTAssertEqual(SitePreferencesListView.listedHosts(["a.com", "b.com"], kept: kept, selected: "a.com"), ["a.com", "b.com"],
                   "another site picked: it's gone")
    XCTAssertEqual(SitePreferencesListView.listedHosts([], kept: (host: "example.com", index: 5), selected: "example.com"), ["example.com"])
  }

  func testRowMatchingTheDefaultIsDeleted() {
    let editor = SitePreferenceEditor(host: "example.com", store: store, engine: engine)
    editor.setZoomPercent(150)
    XCTAssertEqual(store.sitePreferences.count, 1)
    editor.setZoomPercent(100)
    XCTAssertTrue(store.sitePreferences.isEmpty, "equal to the default → removed")
    XCTAssertTrue(editor.preference.isDefault)
    XCTAssertEqual(editor.zoomPercent, 100)
    // A site row's mini-window switch (nothing shows or reads it) doesn't keep the row.
    let leftOver = PagePreference(host: "example.org")
    leftOver.popOutSetting = .off
    XCTAssertTrue(SitePreferenceRules.matchesDefault(leftOver, defaultPreference: store.defaultPreference))
    let defaults = PagePreference.makeBaseDefault()
    defaults.popOutSetting = .off
    XCTAssertFalse(SitePreferenceRules.matchesDefault(defaults, defaultPreference: defaults), "the default row's follows link previews")
  }

  func testResetOfASiteAndOfTheDefault() {
    let site = SitePreferenceEditor(host: "example.com", store: store, engine: engine)
    site.setPopOut(false)
    site.setUserAgent("Chrome")
    XCTAssertFalse(site.popOutOn)
    XCTAssertEqual(site.userAgent, "Chrome")
    site.reset()
    XCTAssertTrue(store.sitePreferences.isEmpty)
    XCTAssertTrue(site.popOutOn)
    XCTAssertNil(site.userAgent)

    let defaults = SitePreferenceEditor(host: nil, store: store, engine: engine)
    XCTAssertEqual(defaults.title, "Default settings")
    defaults.setPermission(.notifications, .deny)
    XCTAssertEqual(store.defaultPreference.notifications, .deny)
    XCTAssertTrue(store.sitePreferences.isEmpty, "the default row is edited in place")
    XCTAssertTrue(defaults.canReset)
    XCTAssertEqual(SitePreferenceEditor(host: "other.com", store: store).permission(.notifications), .deny, "sites inherit it")
    defaults.reset()
    XCTAssertEqual(store.defaultPreference.notifications, .ask)
    XCTAssertFalse(defaults.canReset)
  }

  func testMappingsAndCopy() {
    XCTAssertEqual(SitePermissionKind.autoPlay.options.map(\.text), ["Allow", "Never", "Silent only"])
    XCTAssertEqual(SitePermissionKind.camera.options.map(\.text), ["Allow", "Ask me first", "Never"])
    XCTAssertEqual(PagePreference.Permission.denyWithSound.contentSettingValue, .block)
    let editor = SitePreferenceEditor(host: "a.com", store: store, engine: engine)
    editor.setOpenIn(.workspace(workspaceId: "W"))
    editor.setPopOut(false)
    XCTAssertEqual(editor.openIn, .workspace(workspaceId: "W"))
    XCTAssertFalse(editor.popOutOn)
    XCTAssertNil(engine.contentSettings["ads|https://a.com"], "unchanged settings aren't rewritten")
  }

  func testAnEditKeepsWhatThePagesPromptsWereAnswered() {
    // Allowed in the page's camera / microphone prompt: kept by the engine only. Editing another setting of the site
    // must not reset it (that would also stop the call); the editor shows it, so it can be changed or reset.
    let camera = "camera|https://meet.google.com", microphone = "microphone|https://meet.google.com"
    let site = URL(string: "https://meet.google.com")!
    engine.setContentSetting(.camera, origin: site, value: .allow, profile: .shared)
    engine.setContentSetting(.microphone, origin: site, value: .allow, profile: .shared)
    let editor = SitePreferenceEditor(host: "meet.google.com", store: store, engine: engine)
    XCTAssertEqual(editor.permission(.camera), .always, "the prompt's answer is shown")
    XCTAssertTrue(editor.canReset, "and can be reset although the site has no row")
    editor.setZoomPercent(150)
    editor.setPopOut(false)
    editor.setUserAgent("Chrome")
    editor.setPermission(.microphone, .deny)
    XCTAssertEqual(engine.contentSettings[camera], .allow)
    XCTAssertEqual(engine.contentSettings[microphone], .block)
    XCTAssertEqual(editor.permission(.microphone), .deny)

    // The row goes when it matches the default again: that removal decides nothing about the camera.
    editor.setZoomPercent(100)
    editor.setPopOut(true)
    editor.setUserAgent(nil)
    editor.setPermission(.microphone, .ask)
    XCTAssertTrue(store.sitePreferences.isEmpty)
    XCTAssertEqual(engine.contentSettings[camera], .allow)
    XCTAssertEqual(engine.contentSettings[microphone], .default, "Ask me first: back to asking")

    // "Reset" forgets the prompts' answers too, and touches only the site (not the default row).
    let defaultsBefore = store.defaultPreference.camera
    editor.reset()
    XCTAssertEqual(engine.contentSettings[camera], .default)
    XCTAssertEqual(engine.contentSettings["camera|https://www.meet.google.com"], .default)
    XCTAssertEqual(store.defaultPreference.camera, defaultsBefore)
    XCTAssertTrue(store.sitePreferences.isEmpty)
    XCTAssertFalse(editor.canReset)
  }

  func testRowRemovalKeepsAnAnsweredCamera() {
    // A row with an explicit "Ask me first" camera and a zoom; the page's prompt then allowed the camera.
    let editor = SitePreferenceEditor(host: "meet.example", store: store, engine: engine)
    editor.setPermission(.camera, .ask)
    editor.setZoomPercent(150)
    engine.setContentSetting(.camera, origin: URL(string: "https://meet.example")!, value: .allow, profile: .shared)
    editor.setZoomPercent(100)  // the row now matches the default and goes
    XCTAssertTrue(store.sitePreferences.isEmpty)
    XCTAssertEqual(engine.contentSettings["camera|https://meet.example"], .allow)
  }

  func testAnAllowForThisVisitOnlyIsntShownAsKept() {
    // The page's prompt allowed the camera for this visit only (Chrome's "Allow this time"): Chrome reads it as allowed,
    // but nothing keeps it, so the site menu shows what stays (Ask me first), and choosing Allow keeps one.
    let site = URL(string: "https://meet.example")!
    engine.simulateAllowOnce(.camera, origin: site, profile: .shared)
    let editor = SitePreferenceEditor(host: "meet.example", store: store, engine: engine)
    XCTAssertEqual(editor.permission(.camera), .ask, "not shown as the site's Allow")
    XCTAssertFalse(editor.canReset, "nothing kept to reset")
    editor.setPermission(.camera, .always)
    XCTAssertEqual(editor.permission(.camera), .always)
    XCTAssertEqual(engine.contentSettings["camera|https://meet.example"], .allow)
    XCTAssertFalse(engine.contentSettingIsAllowedOnce(.camera, origin: site, profile: .shared), "kept now")
  }

  func testARemovedRowTakesItsOwnNeverAlong() {
    // Camera Never + zoom; the default becomes Never; the zoom back to 100 % removes the row (it matches the default).
    // Its block must go with it, or the site stays blocked when the default changes back with nothing saying so.
    let editor = SitePreferenceEditor(host: "a.example", store: store, engine: engine)
    editor.setPermission(.camera, .deny)
    editor.setZoomPercent(150)
    store.defaultPreference.camera = .deny
    editor.setZoomPercent(100)
    XCTAssertTrue(store.sitePreferences.isEmpty)
    XCTAssertEqual(engine.contentSettings["camera|https://a.example"], .default)
    XCTAssertEqual(engine.contentSettings["camera|https://www.a.example"], .default)
  }

  func testThePagesOwnOriginIsWrittenAndRead() {
    // A call on http://localhost:8443: its prompt's answer is kept for that origin, not https://localhost.
    let page = URL(string: "http://localhost:8443/call")!
    engine.setContentSetting(.camera, origin: URL(string: "http://localhost:8443")!, value: .allow, profile: .shared)
    engine.setContentSetting(.camera, origin: URL(string: "https://www.localhost")!, value: .block, profile: .shared)
    let editor = SitePreferenceEditor(host: "localhost", store: store, engine: engine, pageURL: page)
    XCTAssertEqual(editor.permission(.camera), .always, "the page's own origin, not another variant's")
    editor.setPermission(.camera, .deny)
    XCTAssertEqual(engine.contentSettings["camera|http://localhost:8443"], .block)
    XCTAssertEqual(engine.contentSettings["camera|https://localhost"], .block)
    XCTAssertEqual(engine.contentSettings["camera|https://www.localhost"], .block)
    XCTAssertNil(SitePreferenceEditor(host: "other.example", store: store, pageURL: page).pageOrigin, "another site's page")
  }

  func testAPrivatePagesAskOverASavedNeverIsExplicit() {
    // Chrome gives an off-the-record profile the regular profile's block when it has no setting of its own. The only
    // block the app writes there is Website settings' Never, which comes with a saved row: a private page's "Ask me
    // first" over it keeps its own row (`PrivateSitePreferenceStore.remove`), so it is written as ask, not dropped.
    let library = BrowserLibrary()
    let saved = PagePreference(host: "meet.example")
    saved.camera = .deny
    library.addPagePreference(saved)
    let profile = ProfileKind.incognito(id: "P")
    let editor = SitePreferenceEditor(host: "meet.example", store: PrivateSitePreferenceStore(library: library), engine: engine,
                                      profile: profile)
    XCTAssertEqual(editor.permission(.camera), .deny, "the saved row")
    editor.setPermission(.camera, .ask)
    XCTAssertEqual(engine.profileContentSettings[profile]?["camera|https://meet.example"], .ask)
    editor.reset()
    XCTAssertEqual(engine.profileContentSettings[profile]?["camera|https://meet.example"], .ask)
    XCTAssertEqual(saved.camera, .deny, "the saved row is untouched")
  }

  func testAPageInASeparateCookiesWorkspaceGetsTheSiteSettingsToo() {
    let workspace = ProfileKind.isolated(id: "W")
    engine.setContentSetting(.camera, origin: URL(string: "https://meet.example")!, value: .allow, profile: workspace)
    let editor = SitePreferenceEditor(host: "meet.example", store: store, engine: engine, pageProfile: workspace)
    XCTAssertEqual(editor.permission(.camera), .always, "what the page's own profile holds")
    editor.setPermission(.camera, .deny)
    XCTAssertEqual(engine.profileContentSettings[workspace]?["camera|https://meet.example"], .block)
    XCTAssertEqual(engine.profileContentSettings[.shared]?["camera|https://meet.example"], .block)
  }
}
