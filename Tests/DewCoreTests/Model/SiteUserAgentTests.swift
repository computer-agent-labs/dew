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

  /// Chrome / Edge send the client hints a real one on this Mac would, at the engine's Chromium version; Safari's
  /// shapes and Dew send none of their own.
  func testClientHintsPerChoice() throws {
    let host = UserAgentHost(macOSVersion: "26.1.0", architecture: "arm")
    let engine = "Chromium 158.0.8127.18 (CEF 158.0.3+g8c29be2+chromium-158.0.8127.18)"
    XCTAssertEqual(SiteUserAgent.chromiumFullVersion(in: engine), "158.0.8127.18")
    XCTAssertNil(SiteUserAgent.chromiumFullVersion(in: "Mock engine"))
    typealias B = UserAgentMetadata.Brand
    // Full versions: the latest real builds of the engine's major (`SiteUserAgentVersions`). Chrome reports one build for
    // "Chromium" and itself; Edge its own beside the engine's Chromium build.
    let chrome = try XCTUnwrap(SiteUserAgentVersions.chromeMac(major: 158)), edge = try XCTUnwrap(SiteUserAgentVersions.edgeMac(major: 158))
    for (title, brand, chromium, product) in [("Chrome", "Google Chrome", chrome, chrome), ("Edge", "Microsoft Edge", "158.0.8127.18", edge)] {
      let o = try XCTUnwrap(SiteUserAgent.override(for: title, engineVersion: engine, host: host), title)
      XCTAssertEqual(o.userAgent, SiteUserAgent.value(for: title, chromeMajorVersion: 158), title)
      let m = try XCTUnwrap(o.metadata, title)
      XCTAssertEqual(m.brands, [B("Chromium", "158"), B("Not.A/Brand", "24"), B(brand, "158")], title)
      XCTAssertEqual(m.fullVersionList, [B("Chromium", chromium), B("Not.A/Brand", "24.0.0.0"), B(brand, product)], title)
      XCTAssertEqual(m.fullVersion, product, title)
      XCTAssertEqual([m.platform, m.platformVersion, m.architecture, m.model, m.bitness], ["macOS", "26.1.0", "arm", "", "64"], title)
      XCTAssertFalse(m.mobile, title)
      XCTAssertFalse(m.wow64, title)
      XCTAssertEqual(m.formFactors, ["Desktop"], title)
      let cdp = m.cdpParameter
      XCTAssertEqual((cdp["brands"] as? [[String: String]])?.last, ["brand": brand, "version": "158"], title)
      XCTAssertEqual(cdp["platform"] as? String, "macOS", title)
      XCTAssertNotNil(try? JSONSerialization.data(withJSONObject: ["userAgentMetadata": cdp]), "CDP params encode")
    }
    for title in ["Safari", "Mobile"] {
      let o = try XCTUnwrap(SiteUserAgent.override(for: title, engineVersion: engine, host: host), title)
      XCTAssertNil(o.metadata, "\(title): no client hints, as Safari sends none")
    }
    XCTAssertNil(SiteUserAgent.override(for: nil, engineVersion: engine), "Dew = the engine's own")
    // A major the table lacks reports the engine's own build, for Chrome and Edge alike; never another major's.
    let older = "Chromium 157.0.8103.14 (CEF 157.0.2+gabcdef0+chromium-157.0.8103.14)"
    for title in ["Chrome", "Edge"] {
      let m = try XCTUnwrap(SiteUserAgent.override(for: title, engineVersion: older, host: host)?.metadata, title)
      XCTAssertEqual(m.fullVersion, "157.0.8103.14", title)
      XCTAssertTrue(m.fullVersionList.allSatisfy { $0.version.hasPrefix("157.") || $0.brand.hasPrefix("Not") }, title)
    }
  }

  /// The version table: every build is a full four-part version of its own major (a major never borrows another's).
  func testVersionTableHoldsEachMajorsOwnBuilds() {
    XCTAssertFalse(SiteUserAgentVersions.byMajor.isEmpty)
    for (major, builds) in SiteUserAgentVersions.byMajor {
      for build in [builds.edgeMac, builds.chromeMac, builds.chromeAndroid].compactMap({ $0 }) {
        XCTAssertEqual(build.split(separator: ".").count, 4, "\(major): \(build)")
        XCTAssertTrue(build.hasPrefix("\(major).0."), "\(major): \(build) is of its own major")
      }
    }
    XCTAssertNil(SiteUserAgentVersions.of(158, "159.0.8154.59"), "another major's build is refused")
    XCTAssertNil(SiteUserAgentVersions.edgeMac(major: 1), "a major the table lacks")
  }

  /// Chromium's brand list against what released Chrome sent (120: `"Not_A Brand";v="8", "Chromium";v="120",
  /// "Google Chrome";v="120"`; 131: `"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"`).
  func testBrandListMatchesReleasedChrome() {
    typealias B = UserAgentMetadata.Brand
    XCTAssertEqual(UserAgentMetadata.chromiumBrands(major: 120, brand: "Google Chrome", version: "120", fullVersions: false),
                   [B("Not_A Brand", "8"), B("Chromium", "120"), B("Google Chrome", "120")])
    XCTAssertEqual(UserAgentMetadata.chromiumBrands(major: 131, brand: "Google Chrome", version: "131", fullVersions: false),
                   [B("Google Chrome", "131"), B("Chromium", "131"), B("Not_A Brand", "24")])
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
    XCTAssertEqual(page.userAgentMetadataOverride?.brands.last?.brand, "Microsoft Edge", "the client hints go with it")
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

  /// Back and Forward past a preset site take the same history step once the override applies: the page's history
  /// stays as it was, and Back gets past it.
  func testBackAndForwardPastAPresetSiteKeepTheHistory() async throws {
    site("teams.microsoft.com", userAgent: "Edge")
    let page = try open("https://example.com/a")
    page.load(URL(string: "https://teams.microsoft.com/v2")!)
    XCTAssertEqual(page.userAgentOverride, SiteUserAgent.value(for: "Edge"))
    func history() async -> [String] { await page.navigationHistory().map { "\($0.offset) \($0.url?.absoluteString ?? "")" } }
    func drain() async { for _ in 0..<5 { await Task.yield() } }

    page.goBack()
    await drain()
    XCTAssertNil(page.userAgentOverride, "back on the unset site: the engine's own")
    let afterBack = await history()
    XCTAssertEqual(afterBack, ["0 https://example.com/a", "1 https://teams.microsoft.com/v2"], "the same step, no new entry")
    page.goForward()
    await drain()
    XCTAssertEqual(page.userAgentOverride, SiteUserAgent.value(for: "Edge"))
    let afterForward = await history()
    XCTAssertEqual(afterForward, ["-1 https://example.com/a", "0 https://teams.microsoft.com/v2"], "forward again, still two entries")
  }

  /// A held navigation goes on only while it's the page's latest: one started meanwhile wins, and nothing flips back.
  func testANewerNavigationWinsOverAHeldOne() async throws {
    site("teams.microsoft.com", userAgent: "Edge")
    let page = try open("https://example.com/a")
    page.load(URL(string: "https://teams.microsoft.com/v2")!)
    page.goBack()                                          // held: the step waits for the history read
    page.load(URL(string: "https://teams.microsoft.com/other")!)   // the person goes elsewhere meanwhile
    for _ in 0..<5 { await Task.yield() }
    let entries = await page.navigationHistory()
    XCTAssertEqual(entries.first { $0.offset == 0 }?.url?.absoluteString, "https://teams.microsoft.com/other",
                   "the older hold didn't take its step back")
    XCTAssertEqual(page.userAgentOverride, SiteUserAgent.value(for: "Edge"))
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
