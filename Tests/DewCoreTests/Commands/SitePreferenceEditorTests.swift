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
    XCTAssertEqual(engine.contentSettings["microphone|https://meet.google.com"], .default)
    XCTAssertTrue(editor.canReset)
    XCTAssertEqual(store.changes, ["meet.google.com"])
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
    site.setAdBlock(false)
    site.setUserAgent("Chrome")
    XCTAssertFalse(site.adBlockOn)
    XCTAssertEqual(site.userAgent, "Chrome")
    site.reset()
    XCTAssertTrue(store.sitePreferences.isEmpty)
    XCTAssertTrue(site.adBlockOn)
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
    XCTAssertEqual(engine.contentSettings["ads|https://a.com"], .default)
  }
}
