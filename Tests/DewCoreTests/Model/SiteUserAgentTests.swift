import JavaScriptCore
import XCTest
@testable import DewCore

/// Websites › "User agent" (set per main-frame navigation): the site's user agent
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
    let prefs = Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("ua-"))!)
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
    XCTAssertEqual(SiteUserAgent.value(for: "Mobile", chromeMajorVersion: 154),
                   "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/154.0.0.0 Mobile Safari/537.36",
                   "Chrome's reduced Android user agent")
    XCTAssertEqual(SiteUserAgent.titles.compactMap { SiteUserAgent.value(for: $0) }.count, 4)
    // A WebKit page: its own user agent for Dew and Safari, Chromium's strings for Chrome and Edge, Safari on an iPhone.
    XCTAssertNil(SiteUserAgent.webKitValue(for: nil))
    XCTAssertNil(SiteUserAgent.webKitValue(for: "Safari"), "WebKit's own is Safari's shape")
    XCTAssertEqual(SiteUserAgent.webKitValue(for: "Edge", chromeMajorVersion: 154), SiteUserAgent.value(for: "Edge", chromeMajorVersion: 154))
    XCTAssertEqual(SiteUserAgent.webKitValue(for: "Mobile", safariVersion: "26.2.1"),
                   "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.2 Mobile/15E148 Safari/604.1")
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
    // Full versions: Chrome reports the engine's own build for "Chromium" and itself; Edge its own build of the engine's
    // major (`SiteUserAgentVersions`) beside the engine's Chromium build.
    let chrome = "158.0.8127.18", edge = try XCTUnwrap(SiteUserAgentVersions.edgeMac(major: 158))
    XCTAssertNotEqual(edge, chrome, "Edge is numbered in its own series")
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
    // Mobile: Chrome on an Android phone, whatever this Mac is.
    let mobile = try XCTUnwrap(SiteUserAgent.override(for: "Mobile", engineVersion: engine, host: host)?.metadata)
    XCTAssertEqual(mobile.brands, [B("Chromium", "158"), B("Not.A/Brand", "24"), B("Google Chrome", "158")])
    XCTAssertEqual(mobile.fullVersionList,
                   [B("Chromium", "158.0.8127.18"), B("Not.A/Brand", "24.0.0.0"), B("Google Chrome", "158.0.8127.18")],
                   "the engine's own build, as Chrome for Mac")
    XCTAssertEqual(mobile.fullVersion, "158.0.8127.18")
    XCTAssertTrue(mobile.mobile)
    XCTAssertEqual([mobile.platform, mobile.platformVersion, mobile.model, mobile.architecture, mobile.bitness],
                   ["Android", SiteUserAgent.mobileAndroidVersion, SiteUserAgent.mobileModel, "", ""],
                   "Android's version and the phone's model; no architecture or bitness, as Chrome on a phone")
    XCTAssertEqual(mobile.formFactors, ["Mobile"])
    XCTAssertEqual(SiteUserAgent.override(for: "Mobile", engineVersion: engine, host: host)?.platform, "Linux armv81",
                   "navigator.platform: Chrome on Android's")
    for title in ["Chrome", "Edge", "Safari"] {
      XCTAssertNil(SiteUserAgent.override(for: title, engineVersion: engine, host: host)?.platform, "\(title): the Mac's own")
    }
    let safari = try XCTUnwrap(SiteUserAgent.override(for: "Safari", engineVersion: engine, host: host))
    XCTAssertNil(safari.metadata, "Safari: no client hints, as Safari sends none")
    XCTAssertNil(SiteUserAgent.override(for: nil, engineVersion: engine), "Dew = the engine's own")
    // A major the table lacks reports the engine's own build, for Chrome and Edge alike; never another major's.
    let older = "Chromium 157.0.8103.14 (CEF 157.0.2+gabcdef0+chromium-157.0.8103.14)"
    for title in ["Chrome", "Edge"] {
      let m = try XCTUnwrap(SiteUserAgent.override(for: title, engineVersion: older, host: host)?.metadata, title)
      XCTAssertEqual(m.fullVersion, "157.0.8103.14", title)
      XCTAssertTrue(m.fullVersionList.allSatisfy { $0.version.hasPrefix("157.") || $0.brand.hasPrefix("Not") }, title)
    }
  }

  /// The Edge table: every build is a full four-part version of its own major (a major never borrows another's).
  func testVersionTableHoldsEachMajorsOwnBuilds() {
    XCTAssertFalse(SiteUserAgentVersions.edgeMacByMajor.isEmpty)
    for (major, build) in SiteUserAgentVersions.edgeMacByMajor {
      XCTAssertEqual(build.split(separator: ".").count, 4, "\(major): \(build)")
      XCTAssertTrue(build.hasPrefix("\(major).0."), "\(major): \(build) is of its own major")
    }
    XCTAssertNil(SiteUserAgentVersions.of(158, "159.0.4402.43"), "another major's build is refused")
    XCTAssertNil(SiteUserAgentVersions.edgeMac(major: 1), "a major the table lacks")
  }

  /// Safari: real Safari has no `navigator.userAgentData`. The page script that removes it is installed only while
  /// a site, a private page's own row or the default row loads as Safari, and acts only in a frame whose user agent
  /// is Safari's shape (a frame that kept the engine's own keeps it).
  func testSafariHasNoUserAgentData() throws {
    XCTAssertFalse(SafariUserAgentData.needed(in: library, engineHides: false))
    site("example.com", userAgent: "Edge")
    XCTAssertFalse(SafariUserAgentData.needed(in: library, engineHides: false), "not for other choices")
    site("apple.example", userAgent: "Safari")
    XCTAssertTrue(SafariUserAgentData.needed(in: library, engineHides: false))
    let fresh = BrowserLibrary()
    fresh.defaultPagePreference.userAgent = "Safari"
    XCTAssertTrue(SafariUserAgentData.needed(in: fresh, engineHides: false), "the default row")
    let privateOnly = BrowserLibrary()
    let own = PagePreference(host: "a.example")
    own.userAgent = "Safari"
    privateOnly.addPrivatePagePreference(own)
    XCTAssertTrue(SafariUserAgentData.needed(in: privateOnly, engineHides: false), "a private page's own row")
    XCTAssertFalse(SafariUserAgentData.needed(in: library, engineHides: true), "an engine with patch 0076 hides it itself")

    // The script, in a frame with Chromium's navigator: gone under Safari's shape, kept under the engine's own.
    func run(userAgent: String) -> (data: Bool, interface: Bool) {
      let js = JSContext()!
      js.evaluateScript("""
        globalThis.NavigatorUAData = function() {};
        function Navigator() {}
        Object.defineProperty(Navigator.prototype, 'userAgentData', { get() { return { brands: [] }; }, configurable: true });
        globalThis.navigator = new Navigator();
        Object.defineProperty(navigator, 'userAgent', { value: \(String(reflecting: userAgent)) });
        """)
      js.evaluateScript(SafariUserAgentData.source)
      return (js.evaluateScript("navigator.userAgentData !== undefined && 'userAgentData' in navigator").toBool(),
              js.evaluateScript("typeof NavigatorUAData !== 'undefined'").toBool())
    }
    let safariUA = try XCTUnwrap(SiteUserAgent.value(for: "Safari", safariVersion: "26.0"))
    XCTAssertFalse(run(userAgent: safariUA).data, "Safari's shape: no navigator.userAgentData")
    XCTAssertFalse(run(userAgent: safariUA).interface, "nor NavigatorUAData")
    for other in ["Chrome", "Edge", "Mobile"] {
      let ua = try XCTUnwrap(SiteUserAgent.value(for: other))
      XCTAssertTrue(run(userAgent: ua).data, "\(other): kept")
    }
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

  /// Service and shared workers (patch 0076): the engine gets each site's user agent with its client hints, the
  /// default row's for the rest, private pages' own rows first, before the first page and again on a change only.
  func testWorkersGetTheSitesUserAgents() throws {
    engine.supportsWorkerUserAgents = true
    site("teams.microsoft.com", userAgent: "Edge")
    site("www.example.org", userAgent: "Safari")
    library.defaultPagePreference.userAgent = "Chrome"
    _ = try open("https://teams.microsoft.com")
    let first = engine.workerUserAgentTables
    XCTAssertEqual(first.map(\.offTheRecord), [false, true], "both kinds of profile, before the first page")
    let onDisk = try XCTUnwrap(first.first?.table)
    XCTAssertEqual(onDisk.hosts["teams.microsoft.com"], SiteUserAgent.override(for: "Edge", engineVersion: engine.versionDescription))
    XCTAssertEqual(onDisk.hosts["example.org"]?.userAgent, SiteUserAgent.value(for: "Safari"), "hosts without www.")
    XCTAssertNil(onDisk.hosts["example.org"]?.metadata, "Safari's shape: no client hints")
    XCTAssertEqual(onDisk.everySite?.metadata?.brands.last?.brand, "Google Chrome", "the default row's for the rest")
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(onDisk.json.utf8)) as? [String: Any])
    let edge = try XCTUnwrap((json["hosts"] as? [String: Any])?["teams.microsoft.com"] as? [String: Any])
    XCTAssertEqual((edge["metadata"] as? [String: Any])?["platform"] as? String, "macOS")
    XCTAssertNil(((json["hosts"] as? [String: Any])?["example.org"] as? [String: Any])?["metadata"])

    _ = try open("https://example.com")
    runtime.sitePreferenceDidChange(host: nil)
    XCTAssertEqual(engine.workerUserAgentTables.count, 2, "nothing new to send")

    let own = PagePreference(host: "teams.microsoft.com")
    own.userAgent = "Mobile"
    library.addPrivatePagePreference(own)
    runtime.sitePreferenceDidChange(host: "teams.microsoft.com")
    XCTAssertEqual(engine.workerUserAgentTables.count, 3, "only the private table changed")
    let last = try XCTUnwrap(engine.workerUserAgentTables.last)
    XCTAssertTrue(last.offTheRecord)
    XCTAssertEqual(last.table.hosts["teams.microsoft.com"]?.userAgent, SiteUserAgent.value(for: "Mobile"), "a private row first")
  }

  /// A redirect hop to a site with another user agent (a short link to Teams, Teams to its sign-in) is loaded again
  /// with that site's; a POST's redirect only changes it for what follows.
  func testRedirectsTakeTheirSitesUserAgent() throws {
    site("teams.microsoft.com", userAgent: "Edge")
    let page = try open("https://example.com")
    page.simulateNavigation(to: URL(string: "https://teams.microsoft.com/v2")!)
    XCTAssertEqual(page.userAgentOverride, SiteUserAgent.value(for: "Edge"), "a short link's redirect into a preset site")
    XCTAssertEqual(page.loadedURLs.last?.absoluteString, "https://teams.microsoft.com/v2")
    page.simulateNavigation(to: URL(string: "https://login.example.com/sign-in")!)
    XCTAssertNil(page.userAgentOverride, "out of it again: the engine's own")
    page.load(URL(string: "https://example.com/next")!)   // a new chain (that one held its two site switches)
    page.simulateNavigation(to: URL(string: "https://teams.microsoft.com/post")!, method: "POST", hasBody: true)
    XCTAssertEqual(page.userAgentOverride, SiteUserAgent.value(for: "Edge"), "a POST's redirect isn't sent again, but follows")
  }

  /// A desktop site set to Mobile and its own m. site (no setting) that sends desktop user agents back: held redirect
  /// hops are capped per chain, so the pair settles (the chain keeps Mobile) in a bounded number of loads.
  func testARedirectPairBetweenTwoSitesSettles() throws {
    site("example.com", userAgent: "Mobile")
    let page = try open("https://example.com/")
    let mobile = SiteUserAgent.value(for: "Mobile")
    var steps = 0
    // The two servers: example.com sends Mobile to m.example.com; m.example.com sends anything else back.
    while steps < 20 {
      let host = page.state.url?.host() ?? ""
      if host == "m.example.com" {
        guard page.userAgentOverride != mobile else { break }
        page.simulateNavigation(to: URL(string: "https://www.example.com/")!)
      } else if page.userAgentOverride == mobile {
        page.simulateNavigation(to: URL(string: "https://m.example.com/")!)
      } else {
        XCTFail("example.com without Mobile")
        break
      }
      steps += 1
    }
    XCTAssertEqual(page.state.url?.host(), "m.example.com", "settled on the mobile site")
    XCTAssertEqual(page.userAgentOverride, mobile, "with Mobile kept for the rest of the chain")
    XCTAssertEqual(steps, 5, "four held site switches, then the chain keeps Mobile: a few hops, not forever")
    XCTAssertEqual(page.loadedURLs.count, 6)
  }

  /// Pop-ups and Peeks aren't pages of their own, and take their site's user agent all the same.
  func testPopupsTakeTheirSitesUserAgent() async throws {
    site("m.example.org", userAgent: "Mobile")
    let page = try open("https://example.com")
    let before = Set(engine.browsers.keys)
    page.simulateWindowOpen(url: URL(string: "https://m.example.org/login")!, disposition: .newPopup)
    await Task.yield()
    await Task.yield()
    let child = try XCTUnwrap(engine.browsers.first { !before.contains($0.key) }?.value, "the pop-up")
    XCTAssertEqual(child.userAgentOverride, SiteUserAgent.value(for: "Mobile"))
    XCTAssertEqual(child.loadedURLs.last?.absoluteString, "https://m.example.org/login", "its first page loads with it")
  }

  /// An engine that decides pages' user agents itself (patch 0076): the app sets no DevTools override and holds no
  /// navigation for it (the engine takes the site's as the navigation starts), but still loads a redirect hop to another
  /// user agent again, as a navigation of its own, and keeps the engine's table current.
  func testAnEngineThatDecidesUserAgentsGetsNoOverrideOrHold() throws {
    engine.decidesSiteUserAgents = true
    engine.supportsWorkerUserAgents = true
    site("teams.microsoft.com", userAgent: "Edge")
    let page = try open("https://teams.microsoft.com/v2")
    XCTAssertNil(page.userAgentOverrideValue, "no DevTools override: the engine has it")
    XCTAssertEqual(page.loadedURLs.map(\.absoluteString), ["https://teams.microsoft.com/v2"])
    XCTAssertEqual(engine.workerUserAgentTables.first?.table.hosts["teams.microsoft.com"]?.userAgent,
                   SiteUserAgent.value(for: "Edge"), "the engine's table names the site")
    page.load(URL(string: "https://example.com/")!)
    page.goBack()
    XCTAssertEqual(page.state.url?.host(), "teams.microsoft.com", "Back goes straight there, not held")
    XCTAssertNil(page.userAgentOverrideValue)
    let before = page.loadedURLs.count
    page.simulateNavigation(to: URL(string: "https://login.example.com/")!)   // a redirect out of the preset site
    XCTAssertEqual(page.loadedURLs.count, before + 1, "loaded again as its own navigation")
    XCTAssertEqual(page.state.url?.host(), "login.example.com")
    XCTAssertNil(page.userAgentOverrideValue, "still no DevTools override")
  }

  /// A WebKit page takes its site's "User agent" and "Auto-Play" in each main-frame navigation
  /// (`browser(_:siteSettingsFor:)`), a private page's own row first: no DevTools override and no hold. A change of the
  /// site's user agent reloads it once; the Auto-Play choice maps onto WebKit's per-page policy.
  func testWebKitPagesTakeTheirSitesSettingsAsTheyNavigate() throws {
    site("teams.microsoft.com", userAgent: "Mobile")
    library.defaultPagePreference.autoPlay = .deny
    let teams = URL(string: "https://teams.microsoft.com/v2")!
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: teams, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    runtime.switchEngine(tab, to: .webkit, url: teams)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    XCTAssertEqual(page.pageEngine, .webkit)
    let delegate = try XCTUnwrap(page.delegate)
    XCTAssertEqual(delegate.browser(page, siteSettingsFor: URL(string: "https://example.com/")!), PageSiteSettings(autoPlay: .deny),
                   "the default row's: WebKit's own user agent, Never")
    XCTAssertEqual(delegate.browser(page, siteSettingsFor: teams), PageSiteSettings(userAgent: SiteUserAgent.webKitValue(for: "Mobile"), autoPlay: .deny))
    XCTAssertNil(page.userAgentOverrideValue, "no DevTools override on a WebKit page")

    let reloads = page.reloadCount
    library.pagePreference(for: teams)?.userAgent = "Chrome"
    runtime.sitePreferenceDidChange(host: "teams.microsoft.com")
    XCTAssertEqual(page.reloadCount, reloads + 1, "reloaded to take the new one")
    runtime.sitePreferenceDidChange(host: "teams.microsoft.com")
    XCTAssertEqual(page.reloadCount, reloads + 1, "the one it has: no reload")
    XCTAssertNil(page.userAgentOverrideValue)

    XCTAssertEqual([PagePreference.Permission?.none, .always, .denyWithSound, .deny].map { PageSiteSettings(autoPlay: $0).webKitAutoplayPolicy },
                   [nil, 1, 2, 3], "WebKit's default, Allow, AllowWithoutSound, Deny")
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
