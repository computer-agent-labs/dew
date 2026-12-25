import XCTest
@testable import DewCore

/// A site's zoom set from Website settings comes off when the setting goes back to 100 % while none of its pages is
/// open (Chromium remembers a zoom per host); a person's own zoom stays.
@MainActor
final class SiteZoomsFromSettingsTests: XCTestCase {
  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var defaults: UserDefaults!
  private let level150 = Foundation.log(1.5) / Foundation.log(1.2)

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    defaults = UserDefaults(suiteName: TestDefaults.name("zoom-"))!
    let prefs = Preferences(defaults: defaults)
    actions = BrowserActions(library: library, preferences: prefs)
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: prefs, history: nil)
  }

  private func open(_ url: String, in workspace: Workspace? = nil) throws -> MockBrowserHandle {
    let tab = try XCTUnwrap(actions.createTab(in: workspace ?? ws, url: URL(string: url)!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    return try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
  }

  func testAResetSitesZoomComesOffOnItsNextVisitAndAPersonsZoomStays() throws {
    let row = PagePreference(host: "example.com")
    row.zoomFactor = 1.5
    library.addPagePreference(row)
    let page = try open("https://www.example.com/a")
    XCTAssertEqual(page.state.zoomLevel, level150, accuracy: 0.0001)
    XCTAssertEqual(try XCTUnwrap(runtime.siteZoomsFromSettings.level(for: "www.example.com", profile: .shared)), level150, accuracy: 0.0001,
                   "recorded for the exact host Chromium keeps it under")
    XCTAssertEqual(SiteZoomsFromSettings(defaults: defaults).level(for: "WWW.example.com", profile: .shared) ?? 0, level150, accuracy: 0.0001,
                   "saved, for after a relaunch")

    // Reset while the page is on another site, then back: Chromium gives the page the level it remembers for the host
    // as it loads (the mock's setZoomLevel stands in for that report).
    library.removePagePreference(row)
    page.load(URL(string: "https://other.org/")!)
    page.setZoomLevel(0)
    page.load(URL(string: "https://www.example.com/b")!)
    page.setZoomLevel(level150)
    XCTAssertEqual(page.state.zoomLevel, 0, accuracy: 0.0001, "the level Dew set is taken back")
    XCTAssertNil(runtime.siteZoomsFromSettings.level(for: "www.example.com", profile: .shared), "once")
    page.setZoomLevel(level150)
    XCTAssertEqual(page.state.zoomLevel, level150, accuracy: 0.0001, "a later level there isn't Dew's to take back")

    // Another level than the one Dew set (the last site's, before the new one is read; a person's): left alone.
    runtime.siteZoomsFromSettings.record(level150, host: "news.example.org", profile: .shared)
    page.load(URL(string: "https://news.example.org/")!)
    page.setZoomLevel(1)
    XCTAssertEqual(page.state.zoomLevel, 1, accuracy: 0.0001)
    XCTAssertNotNil(runtime.siteZoomsFromSettings.level(for: "news.example.org", profile: .shared), "kept until the page shows Dew's level")
    // The person zoomed it themselves (⌘+ drops the host): Dew's level is never taken back after that.
    runtime.siteZoomsFromSettings.drop(host: "news.example.org", profile: .shared)
    page.setZoomLevel(level150)
    XCTAssertEqual(page.state.zoomLevel, level150, accuracy: 0.0001, "a site the person zoomed keeps its level")
  }

  /// Chromium keeps a zoom per profile: one profile's take-back or ⌘+ leaves another's record; private pages aren't
  /// kept; the record is bounded and saved only when it changes.
  func testTheRecordIsPerProfileBoundedAndSavedOnlyOnChange() {
    let zooms = SiteZoomsFromSettings(defaults: defaults)
    let work = ProfileKind.isolated(id: "work")
    zooms.record(level150, host: "example.com", profile: .shared)
    zooms.record(1, host: "example.com", profile: work)
    zooms.record(1, host: "example.com", profile: .incognito(id: "tab"))
    XCTAssertNil(zooms.level(for: "example.com", profile: .incognito(id: "tab")), "a private page's level isn't kept")
    XCTAssertTrue(zooms.takeBack(host: "example.com", profile: .shared))
    XCTAssertEqual(zooms.level(for: "example.com", profile: work), 1, "another profile's entry stays")
    zooms.drop(host: "example.com", profile: .shared)
    XCTAssertEqual(zooms.level(for: "example.com", profile: work), 1, "a ⌘+ in one profile leaves the other's")

    for i in 0...SiteZoomsFromSettings.limit { zooms.record(level150, host: "site\(i).test", profile: .shared) }
    XCTAssertNil(zooms.level(for: "example.com", profile: work), "the oldest go past the limit")
    XCTAssertNil(zooms.level(for: "site0.test", profile: .shared))
    XCTAssertEqual(zooms.level(for: "site\(SiteZoomsFromSettings.limit).test", profile: .shared), level150)
    XCTAssertEqual((defaults.array(forKey: SiteZoomsFromSettings.defaultsKey) ?? []).count, SiteZoomsFromSettings.limit)

    defaults.set("unchanged", forKey: SiteZoomsFromSettings.defaultsKey)
    zooms.record(level150, host: "site\(SiteZoomsFromSettings.limit).test", profile: .shared)
    zooms.drop(host: "never-recorded.test", profile: .shared)
    XCTAssertEqual(defaults.string(forKey: SiteZoomsFromSettings.defaultsKey), "unchanged", "nothing changed: nothing written")
  }

  func testChangingDefaultZoomUpdatesEveryOpenPage() throws {
    let first = try open("https://first.example/")
    let second = try open("https://second.example/")
    let level120 = Foundation.log(1.2) / Foundation.log(1.2)
    runtime.setVisibleTabs(ws.tabs)

    library.defaultPagePreference.zoomFactor = 1.2
    runtime.sitePreferenceDidChange(host: nil)

    XCTAssertEqual(first.state.zoomLevel, level120, accuracy: 0.0001)
    XCTAssertEqual(second.state.zoomLevel, level120, accuracy: 0.0001)
  }

  func testSettingsZoomIsAppliedWhenABackgroundPageBecomesActive() throws {
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://background.example/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    runtime.setVisibleTabs([])
    library.defaultPagePreference.zoomFactor = 1.2
    runtime.sitePreferenceDidChange(host: nil)

    XCTAssertEqual(page.state.zoomLevel, 0, accuracy: 0.0001, "hidden pages wait for visibility")
    runtime.setVisibleTabs([tab])

    XCTAssertEqual(page.state.zoomLevel, 1, accuracy: 0.0001)
  }

  func testResetZoomIsAppliedWhenAHiddenPageBecomesActive() throws {
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://reset.example/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    runtime.setVisibleTabs([])
    library.defaultPagePreference.zoomFactor = 1.2
    runtime.sitePreferenceDidChange(host: nil)
    runtime.setVisibleTabs([tab])
    XCTAssertEqual(page.state.zoomLevel, 1, accuracy: 0.0001)

    runtime.setVisibleTabs([])
    library.defaultPagePreference.zoomFactor = nil
    runtime.sitePreferenceDidChange(host: nil)
    XCTAssertEqual(page.state.zoomLevel, 1, accuracy: 0.0001, "a hidden reset waits for visibility")
    runtime.setVisibleTabs([tab])

    XCTAssertEqual(page.state.zoomLevel, 0, accuracy: 0.0001)
  }

  func testManualZoomSurvivesAHiddenDefaultZoomChange() throws {
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://manual.example/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    page.setZoomLevel(level150)
    runtime.personDidZoom(tab)
    runtime.setVisibleTabs([])
    library.defaultPagePreference.zoomFactor = 1.2
    runtime.sitePreferenceDidChange(host: nil)
    runtime.setVisibleTabs([tab])

    XCTAssertEqual(page.state.zoomLevel, level150, accuracy: 0.0001)
  }

  func testManualZoomSurvivesAHiddenDefaultZoomChangeOnAnotherTabOfTheSameSite() throws {
    let first = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://manual.example/first")!, switchToTab: true))
    let second = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://manual.example/second")!, switchToTab: false))
    runtime.ensureBrowser(for: first)
    runtime.ensureBrowser(for: second)
    let firstPage = try XCTUnwrap(runtime.browser(for: first) as? MockBrowserHandle)
    let secondPage = try XCTUnwrap(runtime.browser(for: second) as? MockBrowserHandle)
    runtime.setVisibleTabs([first])
    library.defaultPagePreference.zoomFactor = 1.2
    runtime.sitePreferenceDidChange(host: nil)
    firstPage.setZoomLevel(level150)
    runtime.personDidZoom(first)
    runtime.setVisibleTabs([second])

    XCTAssertEqual(firstPage.state.zoomLevel, level150, accuracy: 0.0001)
    XCTAssertEqual(secondPage.state.zoomLevel, 0, accuracy: 0.0001)
  }

  func testSettingsZoomAppliesAfterAHiddenSinglePageRouteChange() throws {
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://spa.example/first")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    runtime.setVisibleTabs([])
    page.simulateSPARouteChange(to: URL(string: "https://spa.example/second")!)

    library.defaultPagePreference.zoomFactor = 1.2
    runtime.sitePreferenceDidChange(host: nil)
    runtime.setVisibleTabs([tab])

    XCTAssertEqual(page.state.zoomLevel, 1, accuracy: 0.0001)
  }

  func testARecordedPreviousHostDoesNotOverwriteAHandZoomedDestination() throws {
    library.defaultPagePreference.zoomFactor = 1.2
    let row = PagePreference(host: "source.example")
    row.zoomFactor = 1.5
    library.addPagePreference(row)
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://source.example/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    runtime.setVisibleTabs([tab])
    XCTAssertEqual(page.state.zoomLevel, level150, accuracy: 0.0001)

    page.load(URL(string: "https://destination.example/first")!)
    page.setZoomLevel(level150)
    runtime.personDidZoom(tab)

    page.load(URL(string: "https://source.example/again")!)
    engine.holdsLoads = true
    page.load(URL(string: "https://destination.example/second")!)
    page.setZoomLevel(level150)
    page.simulateLateLoadingEndNotification()

    XCTAssertEqual(page.state.zoomLevel, level150, accuracy: 0.0001)
  }

  func testAHostlessPageKeepsItsOwnZoomWhileASettingsUpdateIsPending() throws {
    library.defaultPagePreference.zoomFactor = 1.2
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "file:///tmp/first.html")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    engine.holdsLoads = true
    page.load(URL(string: "file:///tmp/second.html")!)
    runtime.personDidZoom(tab)
    page.setZoomLevel(0)

    XCTAssertEqual(page.state.zoomLevel, 0, accuracy: 0.0001)
  }

  func testAHiddenCommittedDocumentWaitsUntilVisibleBeforeApplyingDefault() throws {
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://first.example/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    runtime.setVisibleTabs([tab])

    library.defaultPagePreference.zoomFactor = 1.2
    engine.holdsLoads = true
    page.load(URL(string: "https://hidden.example/")!)
    runtime.setVisibleTabs([])
    page.simulateLateLoadingEndNotification()

    XCTAssertEqual(page.state.zoomLevel, 0, accuracy: 0.0001, "a hidden committed document waits")
    runtime.setVisibleTabs([tab])
    XCTAssertEqual(page.state.zoomLevel, 1, accuracy: 0.0001)
  }

  func testARecordedMismatchDoesNotForceSettingsZoomOnAHiddenPageLater() throws {
    library.defaultPagePreference.zoomFactor = 1.2
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://mismatch.example/first")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    runtime.setVisibleTabs([tab])
    engine.holdsLoads = true
    page.load(URL(string: "https://default.example/next")!)
    page.simulateLateLoadingEndNotification()
    XCTAssertEqual(page.state.zoomLevel, 1, accuracy: 0.0001, "a new page gets the default without a zoom event")

    page.load(URL(string: "https://manual.example/second")!)
    page.setZoomLevel(level150)
    page.simulateLateLoadingEndNotification()

    runtime.setVisibleTabs([])
    runtime.setVisibleTabs([tab])
    XCTAssertEqual(page.state.zoomLevel, level150, accuracy: 0.0001)
  }

  func testPrivateBackgroundPageUsesTheDefaultZoomWithoutSavingAHostRecord() throws {
    let privateWorkspace = actions.createWorkspace(title: "Private", icon: "p", isPrivate: true)
    let tab = try XCTUnwrap(actions.createTab(in: privateWorkspace, url: URL(string: "https://private.example/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    runtime.setVisibleTabs([])
    library.defaultPagePreference.zoomFactor = 1.2
    runtime.sitePreferenceDidChange(host: nil)
    runtime.setVisibleTabs([tab])

    XCTAssertEqual(page.state.zoomLevel, 1, accuracy: 0.0001)
    XCTAssertNil(runtime.siteZoomsFromSettings.level(for: "private.example", profile: page.profile))
  }
}
