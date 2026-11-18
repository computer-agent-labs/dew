import XCTest
@testable import DewCore

/// Websites › "Load page as" (set per main-frame navigation): the site's user agent
/// reaches the page before its request, follows the site preference, and a change reloads the page.
@MainActor
final class SiteUserAgentTests: XCTestCase {
  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let prefs = Preferences(defaults: UserDefaults(suiteName: "ua-\(UUID())")!)
    actions = BrowserActions(library: library, preferences: prefs)
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: prefs, history: nil)
  }

  private func site(_ host: String, userAgent: String?) {
    let preference = PagePreference(host: host)
    preference.userAgent = userAgent
    library.addPagePreference(preference)
  }

  private func open(_ url: String) throws -> MockBrowserHandle {
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    return try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
  }

  func testPresetsUseThisBuildsVersions() {
    XCTAssertNil(SiteUserAgent.value(for: nil), "Dew = the engine's own")
    XCTAssertEqual(SiteUserAgent.value(for: "Chrome", chromeMajorVersion: 154),
                   "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/154.0.0.0 Safari/537.36")
    XCTAssertTrue(SiteUserAgent.value(for: "Edge", chromeMajorVersion: 154)!.hasSuffix("Edg/154.0.0.0"))
    XCTAssertTrue(SiteUserAgent.value(for: "Safari", safariVersion: "26.0")!.contains("Version/26.0 Safari/605.1.15"))
    XCTAssertTrue(SiteUserAgent.value(for: "Mobile", safariVersion: "26.0")!.contains("iPhone"))
    XCTAssertEqual(SiteUserAgent.titles.compactMap { SiteUserAgent.value(for: $0) }.count, 4)
  }

  func testChromePresetsFollowTheEnginesChromiumVersion() {
    XCTAssertEqual(SiteUserAgent.chromeMajorVersion(in: "Chromium 158.0.8127.18 (CEF 158.0.3+g8c29be2+chromium-158.0.8127.18)"), 158)
    XCTAssertEqual(SiteUserAgent.chromeMajorVersion(in: "Chromium 156.0.8078.80 (CEF 156.0.15+gcf671c0+chromium-156.0.8078.80)"), 156)
    XCTAssertEqual(SiteUserAgent.chromeMajorVersion(in: "Chromium 154.0.8037.58 (CEF 154.0.28)"), 154)
    XCTAssertNil(SiteUserAgent.chromeMajorVersion(in: "Mock engine"))
    XCTAssertTrue(SiteUserAgent.value(for: "Chrome", chromeMajorVersion: 156)!.contains("Chrome/156.0.0.0 Safari/537.36"))
  }

  func testDefaultSitesKeepTheEnginesUserAgent() throws {
    let page = try open("https://example.com")
    XCTAssertNil(page.userAgentOverride)
    XCTAssertEqual(page.loadedURLs.map(\.absoluteString), ["https://example.com"])
  }

  func testSiteUserAgentIsSetBeforeItsFirstRequest() throws {
    site("teams.microsoft.com", userAgent: "Edge")
    let page = try open("https://teams.microsoft.com/v2")
    XCTAssertEqual(page.userAgentOverride, SiteUserAgent.value(for: "Edge"))
    XCTAssertEqual(page.loadedURLs.map(\.absoluteString), ["https://teams.microsoft.com/v2"], "loaded once, after the override")
  }

  func testNavigatingBetweenSitesSwitchesTheUserAgent() throws {
    site("m.example.org", userAgent: "Mobile")
    let page = try open("https://example.com")
    page.load(URL(string: "https://m.example.org/a")!)
    XCTAssertEqual(page.userAgentOverride, SiteUserAgent.value(for: "Mobile"))
    XCTAssertEqual(page.loadedURLs.map(\.absoluteString), ["https://example.com", "https://m.example.org/a"],
                   "held until the override applies, then loaded")
    page.load(URL(string: "https://example.com/b")!)
    XCTAssertNil(page.userAgentOverride, "back to the engine's own")
  }

  func testChangingTheSiteUserAgentReloadsItsPages() throws {
    let page = try open("https://www.github.com/dewbrowser")
    let preference = PagePreference(host: "github.com")
    library.addPagePreference(preference)
    preference.userAgent = "Safari"
    runtime.sitePreferenceDidChange(host: "github.com")
    XCTAssertEqual(page.userAgentOverride, SiteUserAgent.value(for: "Safari"))
    XCTAssertGreaterThanOrEqual(page.reloadCount, 1)
  }
}
