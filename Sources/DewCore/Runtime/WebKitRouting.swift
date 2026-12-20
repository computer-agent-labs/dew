import AppKit
import Foundation

/// A browser on this Mac to open a page in, as "Open in <name>": another browser that plays protected video, beside
/// Safari in a DRM-list page's menu (`WebKitRouting.otherBrowser()`), and the Mac's default browser on the
/// protected-video bar (`WebKitRouting.outsideBrowser()`).
public struct ProtectedVideoBrowser: Equatable, Sendable {
  public let bundleID: String
  /// Short, for the label: "Edge", not "Microsoft Edge".
  public let name: String
  public init(bundleID: String, name: String) { self.bundleID = bundleID; self.name = name }
}

/// The bar over a page whose protected video can't play (the funnel's last step): "This video can't play in Dew" with two
/// buttons at most, `firstButton` (Report, or Try in WebKit or Chromium as the funnel offers) and Open in
/// <`outsideBrowser`>.
public struct ProtectedVideoBar: Equatable, Sendable {
  public enum Reason: Sendable, Equatable {
    /// An explicit error (`ProtectedPlaybackClassifier`).
    case failed
    /// No key for a while, no error ("This video isn't playing"): a Chromium page, or a WebKit page that stays.
    case stalled
    /// The switch was turned off while this WebKit page held something a reload would lose (typed, or a form post's).
    case routingOff
    /// Both engines failed this visit ("It didn't play in Chromium or WebKit"): the bar offers Report.
    case bothFailed
  }
  public var offer: ProtectedVideoFunnel.BarOffer
  public var reason: Reason
  /// Open in <this browser> (`WebKitRouting.outsideBrowser()`, when the bar came up): the Mac's default, or Safari.
  public var outsideBrowser: ProtectedVideoBrowser
  /// Bumped for each bar: one shown again after it was dismissed is a new one. Its actions act only while it's up.
  public var serial: Int
  /// What Report puts in Dew's report form (`offer.report`): the site and what failed in each engine, nothing else
  /// (`WebKitRouting.reportText`).
  public var reportText: String?
  public init(offer: ProtectedVideoFunnel.BarOffer, reason: Reason = .failed, outsideBrowser: ProtectedVideoBrowser, serial: Int,
              reportText: String? = nil) {
    self.offer = offer; self.reason = reason; self.outsideBrowser = outsideBrowser; self.serial = serial; self.reportText = reportText
  }

  /// The button before Open in <`outsideBrowser`>.
  public enum FirstButton: Equatable, Sendable {
    /// Dew's report form, with the site and what failed in each engine written in (`reportText`).
    case report
    /// Try in WebKit / Try in Chromium: the page loaded again in that engine.
    case tryIn(PageEngine)
  }

  /// Report once both engines failed (over an engine to try), else the engine the funnel offers; nil: Open in
  /// <`outsideBrowser`> alone.
  public var firstButton: FirstButton? {
    if offer.report, reportText != nil { return .report }
    if offer.tryWebKit { return .tryIn(.webkit) }
    if offer.tryChromium { return .tryIn(.chromium) }
    return nil
  }
}

/// WebKit routing in the running app (Settings › Websites › Default settings › "Engine", `DefaultEngineChoice`): which
/// engine a page opens in and when it switches (`EngineRouter`, `EngineSwitchLock`, `DRMRouteMatcher`),
/// protected playback's failures (`ProtectedPlaybackClassifier`) through the visit's funnel (`ProtectedVideoFunnel`):
/// WebKit fails → Chromium by itself; Chromium fails → the bar. The page menu's manual exits are saved per site
/// (`PagePreference.engine`). The sign-in carry-over (`WebKitCookiePort`) runs before a service's first WebKit page in a
/// profile, and the one-time sign-in note on its first sign-in page there. The switch off (`isOn` false), nothing routes
/// or switches by itself, but failures are still watched (`watches`): a Chromium failure shows the bar with Try in WebKit.
/// An engine without WebKit (`RoutingEngine`): nothing here runs.
@MainActor
public final class WebKitRouting {
  private unowned let runtime: TabRuntime
  public let failures: WebKitPlaybackFailures
  private let defaults: UserDefaults
  /// Live sync's marks of this Mac's two cookie stores (`LiveCookies.marks`), in the account's settings.
  public private(set) lazy var syncMarks = AccountCookieMarks(defaults: defaults)
  /// Whether each profile's WebKit store may hold a cookie change live sync hasn't sent (`LiveCookies.note`), in the
  /// account's settings: noted at each WebKit document (`documentCommitted`) and each change WebKit's store reports.
  public private(set) lazy var syncNote = WebKitCookieNote(defaults: defaults)
  /// One job at a time reads or writes a profile's cookie stores (`CookieTurns`): live sync's.
  public let cookieTurns = CookieTurns()
  private var pages: [UUID: Page] = [:]
  /// Pages another page opened (popups, `target=_blank`): they keep their opener's engine for their whole life. Gone
  /// with the page (`browserClosed`).
  private var children: Set<BrowserID> = []
  private var barSerial = 0
  /// The cookie ports under way, per service, profile and account: a second page entering the service waits for the
  /// first's (one import at a time, never two racing for the same store).
  private var portsInFlight: [String: Task<Bool, Never>] = [:]

  private struct Page {
    var lock = EngineSwitchLock()
    var funnel = ProtectedVideoFunnel()
    /// In WebKit because the list put it there (not the person's choice): a failure there goes to Chromium by itself.
    var automaticWebKit = false
    /// The site (`site(of:)`) whose page the default (WebKit for everything) or the site's Engine put in WebKit: once the
    /// page leaves that site and nothing decides, it goes back to Chromium, rather than staying where it is as a page with
    /// nothing deciding does. Within the site it stays (another host, a redirect: its WebKit cookies stay with it).
    var byChoiceSite: String?
    /// The committed document came from a GET without a body: it can be loaded again by its address.
    var replayable = true
    /// The navigation under way: whether its latest request (a redirect's too) is one; the document's once it commits.
    var pendingReplayable = true
    /// Something was typed into the committed document (a reload would lose it).
    var edited = false
    /// Counts the page's main-frame navigations: a deferred load or switch goes only if none began since.
    var serial = 0
    /// The services (`WebKitPlaybackFailures.key`) whose cookie port this page tried: once per page (one that couldn't
    /// run is tried again by the next page entering the service).
    var portTried: Set<String> = []
    /// The bar's Try in WebKit / Try in Chromium for this visit (its site): it wins over the site's saved choice until
    /// the visit ends, and isn't saved.
    var barChoice: (site: String, engine: PageEngine)?
  }

  /// An app with this bundle id is on this Mac (`otherBrowser()`). Tests set it.
  public var isInstalled: @MainActor (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
  /// An app's name for "Open in <name>", by its bundle id, or nil when it isn't on this Mac. Tests set it.
  public var appName: @MainActor (String) -> String? = { bundleID in
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
    let info = Bundle(url: url)
    let name = (info?.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? info?.object(forInfoDictionaryKey: "CFBundleName")) as? String
    return name ?? url.deletingPathExtension().lastPathComponent
  }
  /// The bundle id of the app that opens web links (the person's default browser), or nil. Tests set it.
  public var defaultBrowser: @MainActor () -> String? = {
    guard let url = URL(string: "https://example.com"), let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
    return Bundle(url: app)?.bundleIdentifier
  }
  /// Opens `url` in the app with that bundle id; false when it isn't there. Tests record instead.
  public var openInApp: @MainActor (URL, String) -> Bool = { url, bundleID in
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
    NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    return true
  }
  /// The one-time sign-in note ("Sign in once here with your password; Dew keeps it."): the app shows it.
  public var onSignInNote: (@MainActor (BrowserTab) -> Void)?
  /// Log lines (counts, engines, reasons; never a URL's path or query).
  public var log: (@MainActor (String) -> Void)?

  public static let safariBundleID = "com.apple.Safari"
  /// The browsers "Open in <name>" can offer beside Safari, in order after the person's default: each plays protected
  /// video (Widevine). Plain Chromium has none, so it isn't here; neither is Dew.
  public static let otherBrowsers: [ProtectedVideoBrowser] = [
    .init(bundleID: "com.google.Chrome", name: "Chrome"),
    .init(bundleID: "com.microsoft.edgemac", name: "Edge"),
    .init(bundleID: "com.brave.Browser", name: "Brave"),
    .init(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi"),
    .init(bundleID: "com.operasoftware.Opera", name: "Opera"),
    .init(bundleID: "company.thebrowser.Browser", name: "Arc"),
    .init(bundleID: "company.thebrowser.dia", name: "Dia"),
    .init(bundleID: "org.mozilla.firefox", name: "Firefox"),
  ]
  public static let signInNote = "Sign in once here with your password; Dew keeps it."
  /// The services and profiles whose cookies were carried over (`willLoad`), and whose sign-in note showed.
  public static let portedKey = "webKitCookiePorted"
  public static let notedKey = "webKitSignInNoted"

  /// The browser to offer beside Safari: the person's default when it's on `otherBrowsers` and installed, else the first
  /// installed one in the list's order; nil when none is. Read each time (a menu, a bar), so an install shows at once.
  public func otherBrowser() -> ProtectedVideoBrowser? { Self.otherBrowser(default: defaultBrowser(), installed: isInstalled) }

  static func otherBrowser(default defaultID: String?, installed: @MainActor (String) -> Bool) -> ProtectedVideoBrowser? {
    if let defaultID, let browser = otherBrowsers.first(where: { $0.bundleID.caseInsensitiveCompare(defaultID) == .orderedSame }),
       installed(browser.bundleID) { return browser }
    return otherBrowsers.first { installed($0.bundleID) }
  }

  public static let safari = ProtectedVideoBrowser(bundleID: safariBundleID, name: "Safari")

  /// The protected-video bar's Open in <name>: the Mac's default browser (by its short name when `otherBrowsers` has
  /// it), or Safari when the default is Dew (any build) or can't be found. Read when a bar comes up.
  public func outsideBrowser() -> ProtectedVideoBrowser { Self.outsideBrowser(default: defaultBrowser(), name: appName) }

  static func outsideBrowser(default defaultID: String?, name: @MainActor (String) -> String?) -> ProtectedVideoBrowser {
    guard let defaultID, !isDew(defaultID) else { return safari }
    if let listed = (otherBrowsers + [safari]).first(where: { $0.bundleID.caseInsensitiveCompare(defaultID) == .orderedSame }) { return listed }
    guard let name = name(defaultID), !name.isEmpty else { return safari }
    return ProtectedVideoBrowser(bundleID: defaultID, name: name)
  }

  /// A build of Dew: its own bundle id or any of Dew's (`com.dewbrowser.…`: release, dev and test copies).
  static func isDew(_ bundleID: String) -> Bool {
    let id = bundleID.lowercased()
    return id == "com.dewbrowser" || id.hasPrefix("com.dewbrowser.") || id == Bundle.main.bundleIdentifier?.lowercased()
  }

  init(runtime: TabRuntime, defaults: UserDefaults = .standard) {
    self.runtime = runtime
    self.defaults = defaults
    failures = WebKitPlaybackFailures(defaults: defaults)
    // A change WebKit's store reports is noted too: one can come with no WebKit page open (a late response, a
    // keepalive request or a service worker after the last page closed), after a check cleared the note.
    runtime.engine.routing?.onWebKitCookiesReported = { [weak self] in self?.syncNote.note($0) }
  }

  /// The switch is on and the engine makes WebKit pages.
  public var isOn: Bool { defaultChoice.routes && runtime.engine.routing != nil }

  /// The engine makes WebKit pages: protected playback's failures are watched and the bar offers WebKit, whatever the
  /// switch says (it's only the automatic switch).
  public var watches: Bool { runtime.engine.routing != nil }

  /// Settings › Websites › Default settings › "Engine".
  public var defaultChoice: DefaultEngineChoice {
    DefaultEngineChoice(protectedVideoInWebKit: runtime.preferences.playProtectedVideoWithWebKit,
                        defaultRowEngine: runtime.library.defaultPagePreference.engine)
  }

  /// WebKit pages beyond protected video (a site's Engine, "WebKit for everything") need macOS 15.4, where extensions
  /// run on them: before it every page opens in Chromium whatever the synced choices say, and the DRM list's streaming
  /// sites still play in WebKit as they did. Tests set it.
  public var webKitPagesEverywhere: Bool = {
    if #available(macOS 15.4, *) { return true }
    return false
  }()

  /// A site's saved engine as this Mac follows it: a WebKit one only where `webKitPagesEverywhere`.
  private func savedEngine(for url: URL, isPrivate: Bool) -> PageEngine? {
    let saved = runtime.library.pagePreference(for: url, isPrivate: isPrivate)?.engine
    return saved == .webkit && !webKitPagesEverywhere ? nil : saved
  }

  /// Where a page goes when nothing else says, on this Mac.
  private var defaultEngineHere: PageEngine { webKitPagesEverywhere ? defaultChoice.defaultEngine : .chromium }

  /// Picks it (Settings, `dew settings`): both of its stores, then what a change does (`settingChanged`).
  public func setDefaultChoice(_ choice: DefaultEngineChoice) {
    guard choice != defaultChoice else { return }
    runtime.preferences.playProtectedVideoWithWebKit = choice.protectedVideoInWebKit
    runtime.library.defaultPagePreference.engine = choice.defaultRowEngine
    settingChanged()
  }

  private func site(of url: URL?) -> String? { SiteMatching.host(of: url).map(SiteMatching.site(of:)) }

  /// The web address the page's exits (the menu, the bar, the error card) load elsewhere: the failed load's when the page
  /// shows an error (a WebKit page that failed its first load is still at about:blank), else the document's, else the
  /// tab's. nil when none is http(s).
  func pageAddress(_ tab: BrowserTab, browser: (any BrowserHandle)?) -> URL? {
    [browser?.state.lastError?.failedURL, browser?.state.url, tab.url].lazy.compactMap { $0 }.first(where: EngineRouter.isWeb)
  }

  /// A WebKit page that failed to load offers "Open in Chromium" on Dew's error card (button and right-click), as its
  /// page menu does when it shows: the card is drawn in place of the page, so that menu can't open over it. Not for no
  /// internet or a host that doesn't resolve (`notOfferedOn`): Chromium fails the same way, and the choice it saves for
  /// the site would keep the site out of WebKit (its protected video) after the network is back. Not on a certificate
  /// warning either: Chromium shows the same warning, and refuses outright on an HSTS host.
  public func offersChromium(onErrorOf tab: BrowserTab) -> Bool {
    guard isOn, let browser = runtime.browser(for: tab), browser.pageEngine == .webkit, let error = browser.state.lastError,
          !Self.notOfferedOn.contains(error.code), !ErrorPageContent.NetError.certErrors.contains(error.code),
          !error.httpsFirst else {
      return false
    }
    return pageAddress(tab, browser: browser) != nil
  }

  /// The failures whose card doesn't offer Chromium: no internet, a host that doesn't resolve.
  static let notOfferedOn: Set<Int> = [ErrorPageContent.NetError.internetDisconnected, ErrorPageContent.NetError.nameNotResolved]

  // MARK: Deciding

  /// `fallsBack`: a page in WebKit by choice goes back to Chromium when nothing decides; nil: once it left the site that
  /// put it there (`Page.byChoiceSite`).
  private func decision(url: URL, request: NavigationRequest?, tab: BrowserTab, current: PageEngine, popup: Bool, lockHeld: Bool,
                        fallsBack: Bool? = nil) -> EngineRouter.Decision {
    let profile = runtime.expectedProfile(for: tab)
    let saved = savedEngine(for: url, isPrivate: runtime.isPrivate(tab))
    // The list is looked up only for a request that could switch (a main-frame bodyless GET of http(s)).
    let replayable = EngineRouter.isWeb(url)
      && EngineRouter.isReplayable(isMainFrame: request?.isMainFrame ?? true, method: request?.method ?? "GET", hasBody: request?.hasBody ?? false)
    let listed = replayable && !popup && !lockHeld && saved == nil && DRMRouteMatcher.shipped.match(url) != nil
    let failed = listed && site(of: url).map { failures.failed(site: $0, profile: profile) } == true
    return EngineRouter.decide(.init(url: url, isMainFrame: request?.isMainFrame ?? true, method: request?.method ?? "GET",
                                     hasBody: request?.hasBody ?? false, current: current, isPopup: popup, lockHeld: lockHeld,
                                     savedChoice: saved, savedWebKitFailure: failed, listMatched: listed,
                                     defaultEngine: defaultEngineHere, agentPage: AgentHub.isAgentPage(tab)))
      .fallingBack(from: current, byChoice: fallsBack ?? pages[tab.id]?.byChoiceSite.map { $0 != site(of: url) } ?? false)
  }

  /// Notes why the page is in the engine `d` gave for `url` (`Page.byChoiceSite`).
  private func noteChoice(_ d: EngineRouter.Decision, for url: URL, in tab: BrowserTab) {
    if d.engine == .chromium || d.reason == .list {
      pages[tab.id]?.byChoiceSite = nil
    } else if d.reason == .defaultEngine || d.reason == .savedChoice {
      pages[tab.id]?.byChoiceSite = site(of: url)
    }
  }

  /// The engine a new page for `tab` opens `url` in (`TabRuntime.ensureBrowser`). The lock sees it first: a new page
  /// on a sign-in or payment page opens in Chromium, whatever the list or a saved choice says.
  func initialEngine(for tab: BrowserTab, url: URL) -> PageEngine {
    guard isOn else { return .chromium }
    var page = pages[tab.id] ?? Page()
    let locked = page.lock.navigationStarts(to: url, method: "GET", hasBody: false, isRedirect: false)
    let d = decision(url: url, request: nil, tab: tab, current: .chromium, popup: false, lockHeld: locked)
    page.automaticWebKit = d.engine == .webkit && d.reason == .list
    page.byChoiceSite = d.engine == .webkit && (d.reason == .defaultEngine || d.reason == .savedChoice) ? site(of: url) : nil
    page.replayable = true
    page.pendingReplayable = true
    pages[tab.id] = page
    if d.engine == .webkit { log?("webkit routing: new page in WebKit (\(d.reason.rawValue))") }
    return d.engine
  }

  /// The engine a page opened by its address from `source`, with no tab of its own (a Peek of a link a WebKit page left
  /// to Dew, `TabRuntime.openLinkInNewPage`), opens `url` in: a new page's decision (`initialEngine`), for `source`'s
  /// profile, with the lock seeing only `url` (a sign-in or payment page opens in Chromium).
  func engine(forPageOpening url: URL, from source: BrowserTab) -> PageEngine {
    guard isOn else { return .chromium }
    return decision(url: url, request: nil, tab: source, current: .chromium, popup: false, lockHeld: EngineSwitchLock.isLockPage(url)).engine
  }

  /// The engine Lazy Search's spare page is made in, before its address is known: WebKit when new pages default to it
  /// ("WebKit for everything"), else Chromium. A page that routes elsewhere doesn't take it.
  func spareEngine(for profile: ProfileKind) -> PageEngine {
    isOn && !profile.isIncognito ? defaultEngineHere : .chromium
  }

  /// Whether a WebKit page of `profile` is open, a popup or Peek included (live sync's note stays set while one is:
  /// `LiveCookies.webKitPageOpen`).
  public func hasWebKitPage(profile: ProfileKind) -> Bool {
    let pages = runtime.tabIDsWithBrowsers.compactMap { runtime.browser(forTabID: $0) } + runtime.popupBrowsers
    return pages.contains { $0.pageEngine == .webkit && $0.profile == profile }
  }

  /// The engine a new non-private page of `site` (a registrable domain) opens in, on this Mac: where live sync writes
  /// another Mac's cookies of the site (`LiveCookies.opensIn`). WebKit when its address or its `www.` one would.
  public func engine(forSite site: String, profile: ProfileKind) -> PageEngine {
    let urls = ["https://\(site)/", "https://www.\(site)/"].compactMap(URL.init(string:))
    return urls.contains { wouldRouteToWebKit(url: $0, profile: profile) } ? .webkit : .chromium
  }

  /// True when a new non-private page for `url` in `profile` would open in WebKit instead of Chromium (used to avoid
  /// wasting a Chromium spare preload on DRM/streaming sites that `ensureBrowser` routes to WebKit).
  func wouldRouteToWebKit(url: URL, profile: ProfileKind) -> Bool {
    guard isOn, !profile.isIncognito else { return false }
    let saved = savedEngine(for: url, isPrivate: false)
    let lockHeld = EngineSwitchLock.isLockPage(url)
    let replayable = EngineRouter.isWeb(url)
    let listed = replayable && !lockHeld && saved == nil && DRMRouteMatcher.shipped.match(url) != nil
    let failed = listed && site(of: url).map { failures.failed(site: $0, profile: profile) } == true
    return EngineRouter.decide(.init(url: url, isMainFrame: true, method: "GET", hasBody: false,
                                     current: .chromium, isPopup: false, lockHeld: lockHeld,
                                     savedChoice: saved, savedWebKitFailure: failed, listMatched: listed,
                                     defaultEngine: defaultEngineHere)).engine == .webkit
  }

  /// A main-frame navigation of `browser` (the tab's page) is about to start: the engine it should run in when that's
  /// the other one, else nil (it goes on where it is). The lock sees every one.
  func switchTarget(for request: NavigationRequest, in tab: BrowserTab, browser: any BrowserHandle) -> PageEngine? {
    guard request.isMainFrame else { return nil }
    // An extension's own page as a WebKit page's document (its options page, say) is its Chromium copy's, as in Chrome:
    // the page goes to Chromium. Its frames inside a WebKit page stay (WebKit's copy serves them at the same address).
    if browser.pageEngine == .webkit, request.url.scheme?.lowercased() == "chrome-extension" { return .chromium }
    var page = pages[tab.id] ?? Page()
    page.serial &+= 1
    page.pendingReplayable = EngineRouter.isReplayable(isMainFrame: true, method: request.method, hasBody: request.hasBody)
    let locked = page.lock.navigationStarts(to: request.url, method: request.method, hasBody: request.hasBody, isRedirect: request.isRedirect)
    pages[tab.id] = page
    let d = decision(url: request.url, request: request, tab: tab, current: browser.pageEngine,
                     popup: children.contains(browser.id), lockHeld: locked)
    guard d.switches(from: browser.pageEngine) else {
      noteChoice(d, for: request.url, in: tab)
      return nil
    }
    // The visit's switches hold within the visit (the site the page is on), never for the next site in the tab:
    // - never back to WebKit by itself once it went to Chromium (a failure, the bar's Try in Chromium); a failure is
    //   also saved, so the next visit goes to Chromium too;
    // - the bar's Try in WebKit holds against the saved failure: only a saved choice (the menu) moves it.
    let visit = page.funnel
    let sameVisit = visit.site != nil && visit.site == site(of: request.url)
    if sameVisit, d.engine == .webkit, d.reason == .list || d.reason == .defaultEngine, visit.switchedToChromium { return nil }
    if sameVisit, d.engine == .chromium, d.reason == .savedWebKitFailure, visit.switchedToWebKit { return nil }
    // - the bar's engine holds against the site's saved choice for the rest of the visit.
    if d.reason == .savedChoice || d.reason == .defaultEngine, let bar = page.barChoice, bar.engine == browser.pageEngine, bar.site == site(of: request.url) { return nil }
    pages[tab.id]?.automaticWebKit = d.engine == .webkit && d.reason == .list
    noteChoice(d, for: request.url, in: tab)
    log?("webkit routing: \(browser.pageEngine.rawValue) → \(d.engine.rawValue) (\(d.reason.rawValue))")
    return d.engine
  }

  /// The tab's main-frame navigations so far (`switchTarget`): a deferred load or switch checks nothing began since.
  func navigationSerial(of tab: BrowserTab) -> Int { pages[tab.id]?.serial ?? 0 }

  /// A main-frame navigation in a WebKit page enters a listed service whose cookies weren't carried over yet in the
  /// profile (another service than the one the page opened on): it's held, the port runs, then it loads. True: held.
  func portsFirst(for request: NavigationRequest, in tab: BrowserTab, browser: any BrowserHandle) -> Bool {
    guard isOn, browser.pageEngine == .webkit, request.isMainFrame, !request.isRedirect,
          EngineRouter.isReplayable(isMainFrame: true, method: request.method, hasBody: request.hasBody),
          pages[tab.id]?.lock.isHeld != true, portKey(for: request.url, profile: browser.profile, tab: tab) != nil else { return false }
    willLoad(browser, in: tab, url: request.url)
    return true
  }

  /// The engine Back to `url` (the page an engine switch left, in `was`; `TabRuntime.goBack`) loads it in: Chromium
  /// with the switch off, else the routing decision for it now (a saved choice or failure since), `was` where nothing
  /// says otherwise. The lock sees the page Back goes to too (a sign-in or payment page keeps `was`); and, as
  /// `switchTarget`, never back to WebKit by itself once the visit went to Chromium. The visit's bar choice (its site)
  /// wins over all but the lock, as it does for the visit's next pages.
  func backEngine(for tab: BrowserTab, url: URL, was: PageEngine, browser: any BrowserHandle) -> PageEngine {
    guard isOn else { return .chromium }
    let page = pages[tab.id]
    let lockHeld = page?.lock.isHeld == true || EngineSwitchLock.isLockPage(url)
    if !lockHeld, let bar = page?.barChoice, bar.site == site(of: url) { return bar.engine }
    let d = decision(url: url, request: nil, tab: tab, current: was, popup: children.contains(browser.id), lockHeld: lockHeld)
    if d.engine == .webkit, d.reason == .list || d.reason == .current, let visit = page?.funnel, visit.switchedToChromium,
       visit.site != nil, visit.site == site(of: url) { return .chromium }
    return d.engine
  }

  /// Off, a page's main-frame navigation starts: as `switchTarget` does on, it's counted (a deferred switch checks nothing
  /// began since) and its document's flag noted, for a WebKit page kept for what a reload would lose (`settingChanged`)
  /// and for the funnel's unsaved-input check.
  /// The lock sees it too: `locked`, a sign-in or payment under way, keeps the page where it is.
  func navigationStartsWhileOff(_ request: NavigationRequest, in tab: BrowserTab) -> (serial: Int, locked: Bool) {
    var page = pages[tab.id] ?? Page()
    page.serial &+= 1
    page.pendingReplayable = EngineRouter.isReplayable(isMainFrame: true, method: request.method, hasBody: request.hasBody)
    let locked = page.lock.navigationStarts(to: request.url, method: request.method, hasBody: request.hasBody, isRedirect: request.isRedirect)
    pages[tab.id] = page
    return (page.serial, locked)
  }

  /// Off, a WebKit page the bar's Try in WebKit put there keeps WebKit for the rest of its visit: a navigation within its
  /// site stays (`TabRuntime`'s off path sends any other WebKit page's next page to Chromium).
  func keepsWhileOff(_ request: NavigationRequest, in tab: BrowserTab) -> Bool {
    guard let bar = pages[tab.id]?.barChoice, bar.engine == .webkit else { return false }
    return bar.site == site(of: request.url)
  }

  /// Something was typed into the tab's committed document (the funnel's unsaved-input check).
  func noteEdit(_ tab: BrowserTab) { pages[tab.id, default: Page()].edited = true }

  /// A popup or Peek kept as the page `tab` (`TabRuntime.adoptPopup`): its document's safety comes with it, typed into
  /// or reached by a form post; and the navigation under way's, for when it commits; and its sign-in or payment chain.
  func pageAdopted(_ tab: BrowserTab, edited: Bool, replayable: Bool, pendingReplayable: Bool, lock: EngineSwitchLock = EngineSwitchLock()) {
    var page = pages[tab.id] ?? Page()
    page.lock = lock
    page.edited = edited
    page.replayable = replayable
    page.pendingReplayable = pendingReplayable
    pages[tab.id] = page
  }

  /// A page another page opened: it keeps the opener's engine for its whole life.
  func noteChild(_ child: any BrowserHandle) { children.insert(child.id) }

  /// A page closed (a tab's, a popup's, a Peek's).
  func browserClosed(_ browser: any BrowserHandle) { children.remove(browser.id) }

  func forget(_ tab: BrowserTab, browser: (any BrowserHandle)?) {
    pages[tab.id] = nil
    if let browser { children.remove(browser.id) }
    tab.liveState.protectedVideoBar = nil
  }

  /// The switch changed (or the app started with it on). Off: every WebKit page loads its address again in Chromium (one holding what a reload would lose, typed, a
  /// form post's document or one under way, or a sign-in or payment under way, shows the bar with Try in Chromium
  /// instead, and goes at its next navigation once the sign-in or payment ended), WebKit pop-ups and Peeks close, and
  /// the bars and deferred loads and switches go.
  public func settingChanged() {
    runtime.engine.setProtectedPlaybackWatch(watches)
    guard !isOn else { return }
    let kept = pages
    // What a navigation left waiting (a cookie port's held load, a deferred switch) goes: every page's count moves on.
    pages = kept.mapValues { var fresh = Page(); fresh.serial = $0.serial &+ 1; return fresh }
    runtime.closeWebKitPopups()
    for id in runtime.tabIDsWithBrowsers {
      guard let browser = runtime.browser(forTabID: id), let tab = runtime.tab(for: browser) else { continue }
      tab.liveState.protectedVideoBar = nil
      guard browser.pageEngine == .webkit, let url = pageAddress(tab, browser: browser) else { continue }
      if let page = kept[tab.id], page.edited || !page.replayable || !page.pendingReplayable || page.lock.isHeld {
        // Its document's safety flags and lock stay until it's replaced or closed (turned on and off again, it's kept again).
        var safe = Page()
        safe.lock = page.lock
        safe.edited = page.edited
        safe.replayable = page.replayable
        safe.pendingReplayable = page.pendingReplayable
        safe.serial = page.serial &+ 1
        pages[tab.id] = safe
        barSerial += 1
        tab.liveState.protectedVideoBar = ProtectedVideoBar(offer: .init(tryChromium: true), reason: .routingOff,
                                                            outsideBrowser: outsideBrowser(), serial: barSerial)
        continue
      }
      runtime.switchEngine(tab, to: .chromium, url: url)
    }
  }

  // MARK: The page's life

  /// The tab's main document committed in `browser`.
  func documentCommitted(_ tab: BrowserTab, browser: any BrowserHandle) {
    let url = browser.state.documentURL ?? browser.state.url
    var page = pages[tab.id] ?? Page()
    // The document's own: how it was reached, and nothing typed into it yet.
    page.replayable = page.pendingReplayable
    page.edited = false
    if let bar = page.barChoice, SiteMatching.host(of: url) != nil, bar.site != site(of: url) { page.barChoice = nil }
    // A page's first, empty document (about:blank) is no visit of a site: the funnel keeps what it knows.
    let returned = SiteMatching.host(of: url) != nil ? page.funnel.documentCommitted(url, engine: browser.pageEngine) : nil
    pages[tab.id] = page
    tab.liveState.pageEngine = browser.pageEngine
    // Noted before the document's scripts run: from here the page can change WebKit's cookies.
    if browser.pageEngine == .webkit, SiteMatching.host(of: url) != nil { syncNote.note(browser.profile) }
    // Each document its own bar (the old one's actions were for its address), an empty one's too; the page put back in
    // the engine its visit started in (both failed) shows the bar with Report.
    tab.liveState.protectedVideoBar = nil
    if let returned { showBar(returned, reason: .bothFailed, on: tab) }
    guard browser.pageEngine == .webkit, let url, SiteMatching.host(of: url) != nil else { return }
    noteSignIn(tab, url: url, profile: browser.profile)
    // A service's first document here that no port ran before (a redirect, Back, a page Dew didn't load): its port now,
    // for what loads next.
    if isOn, let port = portKey(for: url, profile: browser.profile, tab: tab) { runPort(port, for: browser, in: tab, then: nil) }
  }

  /// A popup's or Peek's main document committed: a WebKit one notes live sync's note, as a page's does (sign-ins often
  /// happen in popups).
  func popupDocumentCommitted(_ browser: any BrowserHandle) {
    if browser.pageEngine == .webkit, SiteMatching.host(of: browser.state.documentURL ?? browser.state.url) != nil {
      syncNote.note(browser.profile)
    }
  }

  func loadFinished(_ tab: BrowserTab, url: URL?) {
    pages[tab.id]?.lock.loadFinished(at: url)
  }

  /// The one-time note on the first sign-in page in a WebKit page of a service and profile (never a private one).
  private func noteSignIn(_ tab: BrowserTab, url: URL, profile: ProfileKind) {
    guard IdentityProviders.isSignInRequest(url) || LeftoverPages.isSignInPage(url) || LeftoverPages.isSignInStep(url),
          let key = serviceKey(for: tab, url: url, profile: profile) else { return }
    var noted = Set(defaults.stringArray(forKey: Self.notedKey) ?? [])
    guard noted.insert(key).inserted else { return }
    defaults.set(noted.sorted(), forKey: Self.notedKey)
    onSignInNote?(tab)
  }

  /// A service and profile's key: the list's service (else the site) and the profile; nil for a private page.
  private func serviceKey(for tab: BrowserTab, url: URL, profile: ProfileKind) -> String? {
    let service = DRMRouteMatcher.shipped.match(url)?.service ?? tab.url.flatMap { DRMRouteMatcher.shipped.match($0)?.service } ?? site(of: url)
    guard let service, let key = WebKitPlaybackFailures.key(site: service, profile: profile) else { return nil }
    return key
  }

  // MARK: Protected playback's failures

  /// A watcher's report (`ProtectedPlaybackReport.messageName`) from `browser`'s frame at `origin`.
  func playbackReport(_ body: String, origin: URL?, isMainFrame: Bool, browser: any BrowserHandle, tab: BrowserTab) {
    guard watches, let report = ProtectedPlaybackReport.decode(body) else { return }
    let engine = browser.pageEngine
    if report.kind == .licenseAnswered {
      // The license came after all (a player that asks only once the person presses play, a slow server): the bar the
      // wait showed goes.
      guard ProtectedPlaybackClassifier.isThePages(report, frameURL: origin, isMainFrame: isMainFrame, pageURL: browser.state.url),
            var page = pages[tab.id], page.funnel.licenseAnswered(in: engine) else { return }
      pages[tab.id] = page
      tab.liveState.protectedVideoBar = nil
      log?("webkit routing: the unanswered license came in \(engine.rawValue)")
      return
    }
    guard let failure = ProtectedPlaybackClassifier.classify(report, engine: engine, frameURL: origin, isMainFrame: isMainFrame,
                                                             pageURL: browser.state.url) else { return }
    var page = pages[tab.id] ?? Page()
    // Loading it again by itself only when nothing is lost: nothing typed, no sign-in or payment under way, and a
    // document a bodyless GET reached (a form post's isn't loaded again as a GET).
    let held = page.edited || page.lock.isHeld || !page.replayable
    // A license nobody answered may be a player waiting for the person to press play: the bar only, never a move (the
    // license coming after all takes the bar away; the funnel knows).
    let action = page.funnel.failed(in: engine, failure: failure, automaticWebKit: page.automaticWebKit, hasUnsavedInput: held,
                                    automatic: isOn)
    if failure != .licenseUnanswered, page.funnel.bothFailed, let start = page.funnel.startEngine {
      // Both failed: the visit's choice is the engine it started in, the switch on or off (Back and its next pages keep
      // it, as the bar's). That ends a Try in WebKit's hold (`keepsWhileOff`): a page kept for what a reload would lose
      // loads its next page on the site, a reload too, there. Not for an unanswered license: it may still come (the
      // funnel then drops it), and the visit's choice would be left on the engine that failed.
      page.automaticWebKit = false
      page.byChoiceSite = nil
      page.barChoice = page.funnel.site.map { (site: $0, engine: start) }
    }
    pages[tab.id] = page
    log?("webkit routing: protected playback failed in \(engine.rawValue) (\(failure.rawValue)): \(action)")
    switch action {
    case .none: break
    case .reloadInChromium:
      guard let url = browser.state.url else { return }
      // A stall (no key for `webKitKeyWaitSeconds`) may have been a slow license: Chromium this visit, WebKit next time;
      // the site's second this run is saved (no 15 s wait on every visit).
      if let site = site(of: url) {
        if failure == .stall { failures.stalled(site: site, profile: browser.profile) } else { failures.save(site: site, profile: browser.profile) }
      }
      runtime.switchEngine(tab, to: .chromium, url: url)
    case .showBar(let offer):
      let unanswered = failure == .stall || failure == .licenseUnanswered
      showBar(offer, reason: offer.report ? .bothFailed : unanswered ? .stalled : .failed, on: tab)
    case .returnTo(let start):
      guard let url = pageAddress(tab, browser: browser) else { return }
      runtime.switchEngine(tab, to: start, url: url)
    }
  }

  private func showBar(_ offer: ProtectedVideoFunnel.BarOffer, reason: ProtectedVideoBar.Reason, on tab: BrowserTab) {
    barSerial += 1
    tab.liveState.protectedVideoBar = ProtectedVideoBar(offer: offer, reason: reason, outsideBrowser: outsideBrowser(), serial: barSerial,
                                                        reportText: offer.report ? reportText(for: tab) : nil)
  }

  /// What the bar's Report puts in Dew's report form: the visit's site and what failed in each engine. No address
  /// beyond the site, nothing from the page.
  func reportText(for tab: BrowserTab) -> String {
    let funnel = pages[tab.id]?.funnel
    let failed = PageEngine.allCases.compactMap { engine in
      funnel?.failures[engine].map { "\(engine == .webkit ? "WebKit" : "Chromium"): \($0.words)" }
    }
    return "Protected video on \(funnel?.site ?? "this site") doesn't play in Dew. \(failed.joined(separator: ". "))."
  }

  // MARK: The person's exits (the page menu, the bar)

  /// "Open in WebKit" / "Open in Chromium" from the page menu: saved for the site (it wins over the list and a saved
  /// failure) and the page loads again there. A private page's choice stays with its own row (never saved).
  public func open(_ tab: BrowserTab, in engine: PageEngine) {
    guard isOn, let browser = runtime.browser(for: tab), let url = pageAddress(tab, browser: browser),
          engine == .chromium || !EngineRouter.isExtensionStore(url) else { return }
    saveChoice(engine, for: url, tab: tab)
    if let site = site(of: url) { failures.forget(site: site, profile: browser.profile) }
    tryIn(tab, engine)
    pages[tab.id]?.byChoiceSite = engine == .webkit ? site(of: url) : nil  // the site's Engine now
  }

  /// The site's Engine changed in its site menu (`SitePreferenceEditor.setSiteEngine`, saved already): the page goes to
  /// where its site now routes, as the page menu's choice does. A page another page opened keeps its engine.
  public func siteEngineChanged(_ tab: BrowserTab) {
    guard isOn, let browser = runtime.browser(for: tab), !children.contains(browser.id),
          let url = pageAddress(tab, browser: browser) else { return }
    // The person changed the site's Engine: a page it had put in WebKit goes where the site routes now, on the spot.
    let d = decision(url: url, request: nil, tab: tab, current: browser.pageEngine, popup: false,
                     lockHeld: pages[tab.id]?.lock.isHeld ?? false, fallsBack: pages[tab.id]?.byChoiceSite != nil)
    guard d.switches(from: browser.pageEngine) else { return }
    if let site = site(of: url) { failures.forget(site: site, profile: browser.profile) }
    tab.liveState.protectedVideoBar = nil
    var page = pages[tab.id] ?? Page()
    page.funnel.switched(to: d.engine)
    page.automaticWebKit = false
    page.barChoice = nil
    pages[tab.id] = page
    noteChoice(d, for: url, in: tab)
    runtime.switchEngine(tab, to: d.engine, url: url)
  }

  /// The bar's "Try in WebKit" / "Try in Chromium": once, not saved. Both work with the switch off too (it's only the
  /// automatic switch): the page stays in that engine for the rest of the visit (`keepsWhileOff`), until both engines
  /// have failed (`playbackReport`).
  public func tryIn(_ tab: BrowserTab, _ engine: PageEngine) {
    guard watches || engine == .chromium, let browser = runtime.browser(for: tab), let url = pageAddress(tab, browser: browser) else { return }
    // The Chrome Web Store stays in Chromium (`EngineRouter.isExtensionStore`).
    if engine == .webkit, EngineRouter.isExtensionStore(url) { return }
    tab.liveState.protectedVideoBar = nil
    if watches {
      var page = pages[tab.id] ?? Page()
      page.funnel.switched(to: engine)
      page.automaticWebKit = false
      page.byChoiceSite = nil  // the bar's, for this visit (`barChoice`)
      if let site = site(of: url) { page.barChoice = (site: site, engine: engine) } else { page.barChoice = nil }
      pages[tab.id] = page
    }
    guard browser.pageEngine != engine else { browser.reload(ignoringCache: false); return }
    runtime.switchEngine(tab, to: engine, url: url)
  }

  /// Open in Safari / Open in <another browser> / the bar's Open in <default browser>: the page's address in that app.
  @discardableResult
  public func openOutside(_ tab: BrowserTab, bundleID: String) -> Bool {
    guard let url = pageAddress(tab, browser: runtime.browser(for: tab)) else { return false }
    tab.liveState.protectedVideoBar = nil
    return openInApp(url, bundleID)
  }

  private func saveChoice(_ engine: PageEngine, for url: URL, tab: BrowserTab) {
    guard let host = PagePreference.normalizedHost(url.host())?.lowercased() else { return }
    let library = runtime.library
    if runtime.isPrivate(tab) {
      if let own = library.privatePagePreferences.first(where: { PagePreference.normalizedHost($0.host) == host }) {
        own.engine = engine
      } else {
        let row = (library.pagePreference(for: url)?.copy(host: host)) ?? PagePreference(host: host)
        row.engine = engine
        library.addPrivatePagePreference(row)
      }
      return
    }
    if let row = library.pagePreference(for: url) { row.engine = engine } else {
      let row = PagePreference(host: host)
      row.engine = engine
      library.addPagePreference(row)
    }
  }

  // MARK: Loading a WebKit page

  /// The service of `url` whose cookies `profile` hasn't had carried into WebKit (nor tried to, in `tab`'s page).
  private func portKey(for url: URL, profile: ProfileKind, tab: BrowserTab) -> (key: String, match: DRMRouteMatch)? {
    guard !profile.isIncognito, runtime.engine.routing != nil, let match = DRMRouteMatcher.shipped.match(url),
          let key = WebKitPlaybackFailures.key(site: match.service, profile: profile), pages[tab.id]?.portTried.contains(key) != true,
          !(defaults.stringArray(forKey: Self.portedKey) ?? []).contains(key) else { return nil }
    return (key, match)
  }

  /// `handle` is about to load `url` in `tab`: a WebKit page of a service the profile hasn't had in WebKit first gets
  /// the service's cookies from Chromium (`WebKitCookiePort`), then loads, unless the page navigated meanwhile or isn't
  /// the tab's any more. `source`: the Chromium page an engine switch is leaving (no longer the tab's, still live);
  /// `sourceDone` runs once the port no longer reads through it.
  func willLoad(_ handle: any BrowserHandle, in tab: BrowserTab, url: URL, source: (any BrowserHandle)? = nil,
                sourceDone: (@MainActor () -> Void)? = nil) {
    guard handle.pageEngine == .webkit, let port = portKey(for: url, profile: handle.profile, tab: tab) else {
      handle.load(url)
      sourceDone?()
      return
    }
    runPort(port, for: handle, in: tab, then: url, source: source, sourceDone: sourceDone)
  }

  /// Runs the cookie port for `port`'s service into `handle`'s store, then loads `url` there (nil: nothing to load),
  /// unless the page navigated meanwhile or isn't the tab's any more.
  private func runPort(_ port: (key: String, match: DRMRouteMatch), for handle: any BrowserHandle, in tab: BrowserTab, then url: URL?,
                       source: (any BrowserHandle)? = nil, sourceDone: (@MainActor () -> Void)? = nil) {
    guard let routing = runtime.engine.routing else { sourceDone?(); return }
    let key = port.key
    pages[tab.id, default: Page()].portTried.insert(key)
    let hosts = DRMRouteList.cookieHosts[port.match.service] ?? [port.match.ruleHost]
    let profile = handle.profile
    let serial = navigationSerial(of: tab), account = routing.accountGeneration
    let flight = "\(key)#\(account)"
    let port: Task<Bool, Never>
    let joined = portsInFlight[flight]
    if let joined {
      port = joined
    } else {
      port = Task { @MainActor [weak self, weak source] in
        guard let self else { return false }
        let ran = await self.portCookies(hosts: hosts, profile: profile, routing: routing, account: account, source: source)
        if ran { self.markPorted(key) }
        self.portsInFlight[flight] = nil
        return ran
      }
      portsInFlight[flight] = port
    }
    Task { @MainActor [weak self, weak handle, weak tab, weak source] in
      defer { sourceDone?() }
      let ran = await port.value
      guard let self else { return }
      // The port this page joined couldn't read Chromium (its page had no DevTools answer): once more, with the
      // Chromium page this page's own switch is leaving, before it loads without the service's cookies.
      if !ran, joined != nil, let source, routing.accountGeneration == account,
         await self.portCookies(hosts: hosts, profile: profile, routing: routing, account: account, source: source) {
        self.markPorted(key)
      }
      guard let url else { return }
      guard let handle, let tab, self.runtime.browser(for: tab) === handle, self.navigationSerial(of: tab) == serial else {
        self.log?("webkit routing: the page moved on during the cookie port: its load was dropped")
        return
      }
      handle.load(url)
    }
  }

  private func markPorted(_ key: String) {
    var ported = Set(defaults.stringArray(forKey: Self.portedKey) ?? [])
    ported.insert(key)
    defaults.set(ported.sorted(), forKey: Self.portedKey)
  }

  /// Copies what both of Chromium's reads agree on into the WebKit store of the account the port began in; false when
  /// the check couldn't run (no live Chromium page of the profile to ask, or the account changed meanwhile).
  private func portCookies(hosts: [String], profile: ProfileKind, routing: RoutingEngine, account: Int,
                           source: (any BrowserHandle)?) async -> Bool {
    let pages = [source].compactMap { $0 } + runtime.tabIDsWithBrowsers.compactMap { runtime.browser(forTabID: $0) }
    let live = pages
      .first { $0.pageEngine == .chromium && $0.capabilities.hasDevTools && $0.profile.isSameJar(as: profile) && !$0.state.isCrashed }
    let tabRead: [WebKitCookiePort.TabCookie]?
    if let live, let json = try? await live.devToolsMethod("Network.getAllCookies", params: [:]) {
      tabRead = WebKitCookiePort.tabCookies(fromDevTools: json)
    } else {
      tabRead = nil
    }
    let chromium = await routing.primary.allCookies(profile: profile)
    let webKit = routing.webKitEngine()
    let existing = await webKit.allCookies(profile: profile)
    guard routing.accountGeneration == account else {
      log?("webkit routing: cookie port dropped (the account changed)")
      return false
    }
    let plan = WebKitCookiePort.plan(chromium: chromium, tab: tabRead, hosts: hosts, webKit: existing)
    if let skipped = plan.skipped {
      log?("webkit routing: cookie port skipped (\(skipped.rawValue); partitioned \(plan.partitioned), opaque \(plan.opaque), ambiguous \(plan.ambiguous))")
      return skipped != .noDevToolsRead
    }
    // At each cookie's write: one WebKit's store got or changed since its read (a page there signed in meanwhile, the
    // batch's earlier writes awaiting) stays. Read again just before that cookie's write, never once for the batch.
    var stored = 0, changed = 0
    for cookie in plan.cookies {
      let now = await webKit.allCookies(profile: profile)
      guard routing.accountGeneration == account else {
        log?("webkit routing: cookie port dropped (the account changed)")
        return false
      }
      guard !WebKitCookiePort.unchangedSinceRead([cookie], read: existing, now: now).isEmpty else { changed += 1; continue }
      stored += await webKit.importCookies([cookie], profile: profile)
    }
    // A store that lost the writes has none of them: the port isn't done, and the service's next WebKit page runs it
    // again. A store can lose them when it isn't ready for cookies yet (macOS 15 and 26, before its first page). Only
    // cookies it wrote count: one WebKit can't take (no name) is never written, and its port is done.
    if stored > 0 {
      let after = await webKit.allCookies(profile: profile)
      if !plan.cookies.contains(where: { cookie in after.contains { $0.key == cookie.key && $0.value == cookie.value } }) {
        log?("webkit routing: cookie port wrote \(stored) and WebKit has none of them: not done")
        return false
      }
    }
    log?("webkit routing: cookie port copied \(stored) of \(plan.cookies.count) (partitioned \(plan.partitioned), opaque \(plan.opaque), kept \(plan.alreadyInWebKit), changed since the read \(changed))")
    return true
  }
}

// MARK: The page's context menu: the manual exits

/// "Open in WebKit" / "Open in Chromium" (saved for the site) on any web page, and "Open in Safari" / "Open in <another
/// browser that plays protected video>" (`WebKitRouting.otherBrowser()`, when one is installed) on a page the DRM list
/// matches (`DRMRouteMatcher`), in a page's context menu while WebKit routing is on: for what the failure watcher misses
/// (a "browser not supported" page). A Chromium page's menu is Chromium's (`contextMenuActionsFor`); a WebKit page's is
/// WebKit's, with the same items (`WebKitBrowserHandle`). On a right-click in the page itself (not a link, an image, a
/// field or a selection, which have their own items).
extension TabRuntime {
  static let webKitRoutingMenuKey = "webkit-routing"
  enum WebKitRoutingMenu: String {
    case openWebKit = "webkit.openWebKit", openChromium = "webkit.openChromium", openSafari = "webkit.openSafari", openOtherBrowser = "webkit.openOtherBrowser"
  }

  func webKitRoutingMenuItems(_ tab: BrowserTab, _ context: ContextMenuContext) -> [ContextMenuAction] {
    guard webKitRouting.isOn, context.linkURL == nil, context.imageURL == nil, !context.isEditable,
          context.selectionText?.isEmpty ?? true, let browser = browser(for: tab),
          let url = webKitRouting.pageAddress(tab, browser: browser) else { return [] }
    // The Chrome Web Store has no Open in WebKit: it installs only in Chromium (`EngineRouter.isExtensionStore`). Nor
    // has an agent's page (agents' pages stay in Chromium, `EngineRouter.Reason.agentPage`), nor, before macOS 15.4, a
    // page off the DRM list (`webKitPagesEverywhere`).
    if browser.pageEngine == .chromium, EngineRouter.isExtensionStore(url) || AgentHub.isAgentPage(tab)
      || (!webKitRouting.webKitPagesEverywhere && DRMRouteMatcher.shipped.match(url) == nil) { return [] }
    var items = [browser.pageEngine == .chromium ? ContextMenuAction(id: WebKitRoutingMenu.openWebKit.rawValue, title: "Open in WebKit")
                                                 : ContextMenuAction(id: WebKitRoutingMenu.openChromium.rawValue, title: "Open in Chromium")]
    // Another browser only where protected video is the point: a page the DRM list matches.
    guard DRMRouteMatcher.shipped.match(url) != nil else { return items }
    items.append(ContextMenuAction(id: WebKitRoutingMenu.openSafari.rawValue, title: "Open in Safari"))
    if let other = webKitRouting.otherBrowser() {
      items.append(ContextMenuAction(id: WebKitRoutingMenu.openOtherBrowser.rawValue, title: "Open in \(other.name)"))
    }
    return items
  }

  func installWebKitRoutingMenu() {
    // Pointer action: page-right-click
    contextMenuProviders[Self.webKitRoutingMenuKey] = PageContextMenuProvider(
      items: { [weak self] tab, context in self?.webKitRoutingMenuItems(tab, context) ?? [] },
      perform: { [weak self] id, tab, _ in
        guard let self, let item = WebKitRoutingMenu(rawValue: id) else { return }
        switch item {
        case .openWebKit: self.webKitRouting.open(tab, in: .webkit)
        case .openChromium: self.webKitRouting.open(tab, in: .chromium)
        case .openSafari: self.webKitRouting.openOutside(tab, bundleID: WebKitRouting.safariBundleID)
        case .openOtherBrowser:
          if let other = self.webKitRouting.otherBrowser() { self.webKitRouting.openOutside(tab, bundleID: other.bundleID) }
        }
      })
  }
}
