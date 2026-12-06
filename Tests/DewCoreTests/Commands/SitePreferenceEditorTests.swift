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
    // The default row's mirrors the link preview mode, a Pages & Links setting kept on that row: not a website
    // setting, so it doesn't light the default row's Reset either.
    XCTAssertTrue(SitePreferenceRules.matchesDefault(defaults, defaultPreference: defaults), "the default row's isn't counted")
  }

  /// A site's own Engine keeps its row (it's a site setting, page menu "Open in WebKit" included), and its Reset takes it;
  /// the default row's (half of Default settings' Engine picker) is neither counted nor reset there.
  func testASitesEngineKeepsItsRowAndResetTakesIt() {
    let editor = SitePreferenceEditor(host: "example.com", store: store, engine: engine)
    XCTAssertNil(editor.siteEngine)
    editor.setSiteEngine(.webkit)
    editor.setZoomPercent(150)
    editor.setZoomPercent(100)
    XCTAssertEqual(store.sitePreferences.first?.engine, .webkit, "a row with only its Engine stays")
    XCTAssertTrue(editor.canReset)
    editor.reset()
    XCTAssertTrue(store.sitePreferences.isEmpty, "Reset takes the Engine with the rest")
    XCTAssertNil(editor.siteEngine)
    store.defaultPreference.engine = .webkit
    XCTAssertNil(SitePreferenceEditor(host: "example.org", store: store, engine: engine).siteEngine,
                 "a site with no row has no Engine of its own, whatever the default row's")
    let defaults = SitePreferenceEditor(host: nil, store: store, engine: engine)
    XCTAssertFalse(defaults.canReset, "the default row's Engine doesn't light its Reset")
    defaults.setZoomPercent(150)
    defaults.reset()
    XCTAssertEqual(store.defaultPreference.engine, .webkit, "nor goes with it")
  }

  func testResetOfASiteAndOfTheDefault() {
    let site = SitePreferenceEditor(host: "example.com", store: store, engine: engine)
    site.setZoomPercent(150)
    site.setUserAgent("Chrome")
    XCTAssertEqual(site.zoomPercent, 150)
    XCTAssertEqual(site.userAgent, "Chrome")
    site.reset()
    XCTAssertTrue(store.sitePreferences.isEmpty)
    XCTAssertEqual(site.zoomPercent, 100)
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

    // Where links from other apps open (Waypoints) and the link preview mode's mirror live on the default row but
    // aren't website settings: they don't light Reset, and Reset leaves them.
    defaults.setOpenIn(.workspace(workspaceId: "W"))
    store.defaultPreference.popOutSetting = .off
    XCTAssertFalse(SitePreferenceEditor(host: nil, store: store, engine: engine).canReset, "nothing in Website settings to reset")
    defaults.setPermission(.notifications, .deny)
    XCTAssertTrue(defaults.canReset)
    defaults.reset()
    XCTAssertEqual(store.defaultPreference.notifications, .ask)
    XCTAssertEqual(store.defaultPreference.openInWorkspace, .workspace(workspaceId: "W"), "Reset keeps Other links open in")
    XCTAssertEqual(store.defaultPreference.popOutSetting, .off, "and the link preview mode's mirror")
    XCTAssertFalse(defaults.canReset)
  }

  func testTheDefaultRowNeverAllowsCameraOrMicrophone() {
    let defaults = SitePreferenceEditor(host: nil, store: store, engine: engine)
    let site = SitePreferenceEditor(host: "meet.google.com", store: store, engine: engine)
    for kind in [SitePermissionKind.camera, .microphone] {
      XCTAssertEqual(defaults.options(kind), [.ask, .deny], "\(kind): the default row offers Ask and Never")
      XCTAssertEqual(site.options(kind), [.always, .ask, .deny], "\(kind): a site can be allowed")
    }
    XCTAssertEqual(defaults.options(.location), [.always, .ask, .deny], "other permissions keep Allow on the default row")
    // An older build stored Allow on the default row: it shows and counts as the Ask it acts as, and stays stored.
    store.defaultPreference.camera = .always
    let older = SitePreferenceEditor(host: nil, store: store, engine: engine)
    XCTAssertEqual(older.permission(.camera), .ask)
    XCTAssertFalse(older.canReset, "nothing visible to reset")
    XCTAssertEqual(store.defaultPreference.camera, .always, "the stored value isn't rewritten")
    // A site under it inherits the Ask it acts as: shown so, and a site set to Ask has nothing to reset.
    let inheriting = SitePreferenceEditor(host: "zoom.us", store: store, engine: engine)
    XCTAssertEqual(inheriting.permission(.camera), .ask)
    XCTAssertFalse(inheriting.canReset)
    inheriting.setPermission(.camera, .ask)
    XCTAssertFalse(inheriting.canReset, "Ask is what it inherits")
    XCTAssertEqual(SitePreferenceEditor(host: "zoom.us", store: store, engine: engine).permission(.camera), .ask)
    // Reset on a site with settings of its own takes the default as it acts: never a real Allow for the site.
    store.defaultPreference.microphone = .always
    let call = SitePreferenceEditor(host: "call.example", store: store, engine: engine)
    call.setPermission(.camera, .deny)
    call.setZoomPercent(150)
    call.reset()
    for kind in [SitePermissionKind.camera, .microphone] {
      XCTAssertNotEqual(store.sitePreferences.first { $0.host == "call.example" }.flatMap { SitePreferenceRules.permission(kind, of: $0) },
                        .always, "\(kind): no Allow kept on the site's row")
      XCTAssertNotEqual(engine.contentSetting(kind.contentSetting, origin: URL(string: "https://call.example")!, profile: .shared), .allow,
                        "\(kind): Chromium doesn't allow it")
      XCTAssertEqual(SitePreferenceEditor(host: "call.example", store: store, engine: engine).permission(kind), .ask)
    }
  }

  func testMappings() {
    XCTAssertEqual(SitePermissionKind.autoPlay.options, [.always, .deny, .denyWithSound], "autoplay offers silent only, not ask")
    XCTAssertEqual(SitePermissionKind.camera.options, [.always, .ask, .deny])
    let editor = SitePreferenceEditor(host: "a.com", store: store, engine: engine)
    // Auto-Play reaches the engine as AUTOPLAY: Never BLOCK, Silent only ASK (muted autoplay only, Chromium patch 0073),
    // for a site and for the default row (the engine's default).
    editor.setPermission(.autoPlay, .denyWithSound)
    XCTAssertEqual(engine.contentSettings["autoplay|https://a.com"], .ask, "Silent only")
    editor.setPermission(.autoPlay, .deny)
    XCTAssertEqual(engine.contentSettings["autoplay|https://a.com"], .block, "Never")
    let silentDefault = PagePreference.makeBaseDefault()
    silentDefault.autoPlay = .denyWithSound
    XCTAssertTrue(EnginePreferences.defaultContentSettings(silentDefault, notifications: .all)
      .contains { $0.0 == .autoplay && $0.1 == .ask }, "the default row's Silent only is the engine default")
    editor.setOpenIn(.workspace(workspaceId: "W"))
    XCTAssertEqual(editor.openIn, .workspace(workspaceId: "W"))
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
    editor.setUserAgent("Chrome")
    editor.setPermission(.microphone, .deny)
    XCTAssertEqual(engine.contentSettings[camera], .allow)
    XCTAssertEqual(engine.contentSettings[microphone], .block)
    XCTAssertEqual(editor.permission(.microphone), .deny)

    // The row goes when it matches the default again: that removal decides nothing about the camera.
    editor.setZoomPercent(100)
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

  // MARK: An extension's camera and microphone (its row, keyed by its id; its origin chrome-extension://<id>/)

  private func extensionInfo(_ id: String, _ name: String) -> ExtensionInfo {
    ExtensionInfo(id: id, name: name, version: "1", description: "", isEnabled: true, iconPNG: nil, hasPopup: false, optionsURL: nil,
                  homepageURL: nil, isUnpacked: false, permissions: [])
  }

  /// Chrome's ids are 32 letters a to p.
  private func id(_ letter: Character) -> String { String(repeating: letter, count: 32) }

  func testExtensionsWithAKeptCameraOrMicrophoneAreListedByName() {
    let origin = { (id: String) in URL(string: "chrome-extension://\(id)/")! }
    let installed = [extensionInfo(id("a"), "Zed Recorder"), extensionInfo(id("b"), "Nothing kept"), extensionInfo(id("c"), "a meeting notes"),
                     extensionInfo(id("d"), "Allowed once")]
    // Its row (a card's Always allow), one kept by the engine alone (before the merge), one allowed this time only.
    let zed = PagePreference(host: id("a"))
    zed.microphone = .always
    store.sitePreferences.append(zed)
    engine.setContentSetting(.camera, origin: origin(id("c")), value: .block, profile: .shared)
    engine.simulateAllowOnce(.microphone, origin: origin(id("d")), profile: .shared)
    // One not installed here (another Mac's row): it can't ask, so it isn't listed.
    let elsewhere = PagePreference(host: id("e"))
    elsewhere.microphone = .always
    store.sitePreferences.append(elsewhere)
    XCTAssertEqual(ExtensionMediaEditor.listed(installed, store: store, engine: engine).map(\.id), [id("c"), id("a")],
                   "kept answers only (not Allow this time), by name")
    XCTAssertEqual(ExtensionMediaEditor.extensionID(ofListKey: ExtensionMediaEditor.listKey(id("a").uppercased())), id("a"))
    XCTAssertNil(ExtensionMediaEditor.extensionID(ofListKey: "meet.example"), "a site's host is never an extension's key")
    XCTAssertEqual(SitePreferencesHost(store: store, engine: engine).listedHosts(thirdPartyCookiesBlockedEverywhere: false), [],
                   "an extension's row is never listed as a site")
    // The Default row's Never blocks every site and extension: an extension's own Never is no different then.
    store.defaultPreference.camera = .deny
    engine.setDefaultContentSetting(.camera, value: .block)  // as the app gives Chromium the Default row (`EnginePreferences`)
    XCTAssertEqual(ExtensionMediaEditor.listed(installed, store: store, engine: engine).map(\.id), [id("a")])
  }

  func testAnExtensionsEditsAreItsRowAndGoToItsOwnOrigin() {
    let recorder = id("k"), origin = "chrome-extension://\(id("k"))/"
    let editor = ExtensionMediaEditor(extensionID: recorder.uppercased(), name: "Meeting Recorder", store: store, engine: engine)
    XCTAssertEqual(editor.title, "Settings for Meeting Recorder")
    XCTAssertEqual(editor.permission(.microphone), .ask)
    XCTAssertFalse(editor.canReset)
    editor.setPermission(.microphone, .always)
    editor.setPermission(.camera, .deny)
    XCTAssertEqual(store.sitePreferences.map(\.host), [recorder], "its row, keyed by its id")
    XCTAssertEqual(store.sitePreferences.first?.microphone, .always)
    XCTAssertEqual(engine.contentSettings["microphone|\(origin)"], .allow, "written for its own origin")
    XCTAssertEqual(engine.contentSettings["camera|\(origin)"], .block)
    XCTAssertFalse(engine.contentSettings.keys.contains { $0.contains("https://") }, "never a site's https origin")
    XCTAssertTrue(editor.canReset)
    editor.reset()
    XCTAssertTrue(store.sitePreferences.isEmpty, "Reset: its row goes")
    XCTAssertEqual(engine.contentSettings["microphone|\(origin)"], .default)
    XCTAssertFalse(editor.canReset)
    // Uninstalled while its settings are open: an edit makes no row, so installed again it asks again.
    let gone = ExtensionMediaEditor(extensionID: recorder, name: "Meeting Recorder", store: store, engine: engine, isInstalled: { false })
    let before = engine.contentSettings
    gone.setPermission(.camera, .always)
    gone.reset()
    XCTAssertTrue(store.sitePreferences.isEmpty)
    XCTAssertEqual(engine.contentSettings, before, "nothing written for an extension no longer installed")
  }

  // MARK: Camera and microphone answers as rows (shared by every profile)

  /// A card's Always allow / Never allow is its site's row (an extension's by its id); nothing for what the Default row
  /// gives anyway, and a row left matching the default goes.
  func testACardsLastingAnswerIsItsSitesRow() {
    XCTAssertTrue(SitePreferenceRules.keepMediaAnswer(.always, kind: .camera, host: "meet.example", store: store))
    XCTAssertEqual(store.sitePreferences.map(\.host), ["meet.example"])
    XCTAssertEqual(store.sitePreferences[0].camera, .always)
    XCTAssertTrue(SitePreferenceRules.keepMediaAnswer(.deny, kind: .camera, host: "meet.example", store: store), "the answer now replaces it")
    XCTAssertEqual(store.sitePreferences[0].camera, .deny)
    XCTAssertTrue(SitePreferenceRules.keepMediaAnswer(.ask, kind: .camera, host: "meet.example", store: store))
    XCTAssertTrue(store.sitePreferences.isEmpty, "back to the default: the row goes")
    XCTAssertFalse(SitePreferenceRules.keepMediaAnswer(.ask, kind: .microphone, host: "quiet.example", store: store), "no row for the default")
    XCTAssertFalse(SitePreferenceRules.keepMediaAnswer(.always, kind: .location, host: "maps.example", store: store), "camera and microphone only")
    XCTAssertEqual(SitePreferenceRules.mediaRowHost(of: URL(string: "http://www.Meet.example:8443/")), "meet.example")
    XCTAssertEqual(SitePreferenceRules.mediaRowHost(of: URL(string: "chrome-extension://\(id("k"))/")), id("k"))
    XCTAssertEqual(SitePreferenceRules.origins(host: id("k"), pageURL: nil), [URL(string: "chrome-extension://\(id("k"))/")!])
    XCTAssertFalse(SitePreferenceRules.isExtensionHost("meet.example"))
  }

  /// The one-time merge of answers kept in profiles fills only a row with no value of its own; among the old answers,
  /// Never wins (over one an earlier merge filled); a row's own value always decides; an answer that's the Default's
  /// is none.
  func testMergedAnswersFillOnlyEmptyRowsAndNeverWinsAmongThem() {
    typealias Answer = SavedSiteContentSettings.MediaAnswer
    var filled: [String: PagePreference.Permission] = [:]
    @discardableResult func merge(_ answers: [Answer]) -> Bool { SitePreferenceRules.mergeMediaAnswers(answers, store: store, filled: &filled) }
    func camera(_ host: String) -> PagePreference.Permission? { store.sitePreferences.first { $0.host == host }?.camera }
    // A first profile's Allow fills; another's Never (an older answer too) wins over it; an Allow never undoes a Never.
    XCTAssertTrue(merge([Answer(host: "meet.example", kind: .camera, value: .always)]))
    XCTAssertEqual(camera("meet.example"), .always)
    merge([Answer(host: "meet.example", kind: .camera, value: .deny)])
    XCTAssertEqual(camera("meet.example"), .deny, "Never wins among the old answers")
    merge([Answer(host: "meet.example", kind: .camera, value: .always)])
    XCTAssertEqual(camera("meet.example"), .deny)
    // In one profile, both: Never.
    merge([Answer(host: "both.example", kind: .camera, value: .always), Answer(host: "both.example", kind: .camera, value: .deny)])
    XCTAssertEqual(camera("both.example"), .deny)
    // A row's own value (Settings, a card, another Mac) decides, even against an old Never.
    let own = PagePreference(host: "own.example")
    own.camera = .always
    store.sitePreferences.append(own)
    XCTAssertFalse(merge([Answer(host: "own.example", kind: .camera, value: .deny)]))
    XCTAssertEqual(own.camera, .always, "the row's own Allow stays")
    // Under a Default Never, every origin reads Never: no answer. A zoom-only row and an "Ask me first" row are left alone.
    store.defaultPreference.camera = .deny
    let zoomed = PagePreference(host: "zoomed.example")
    zoomed.zoomFactor = 1.25
    let asks = PagePreference(host: "asks.example")
    asks.camera = .ask
    store.sitePreferences += [zoomed, asks]
    XCTAssertFalse(merge([Answer(host: "zoomed.example", kind: .camera, value: .deny), Answer(host: "asks.example", kind: .camera, value: .deny),
                          Answer(host: "new.example", kind: .camera, value: .deny)]))
    XCTAssertNil(zoomed.camera, "the Default's block isn't the site's Never")
    XCTAssertEqual(asks.camera, .ask, "a site let to ask under Default Never still asks")
    XCTAssertNil(camera("new.example"), "no row made for the Default's value")
  }

  /// A private page keeps apart: a saved row's camera / microphone Never applies there, its Allow doesn't; a private
  /// page's own row applies whole.
  func testAPrivatePageTakesASavedNeverButNotASavedAllow() {
    let row = PagePreference(host: "meet.example")
    row.camera = .always
    row.microphone = .deny
    XCTAssertNil(SitePreferenceRules.mediaAnswer(.camera, of: row, savedRowOnPrivatePage: true))
    XCTAssertEqual(SitePreferenceRules.mediaAnswer(.microphone, of: row, savedRowOnPrivatePage: true), .deny)
    XCTAssertEqual(SitePreferenceRules.mediaAnswer(.camera, of: row, savedRowOnPrivatePage: false), .always)
  }
}
