import AppKit
import Foundation

/// Dew's engine with a second one beside it: Chromium (`primary`, CEF) for every page, and a system
/// WebKit engine for the pages WebKit routing sends there (`BrowserConfig.engine`, `WebKitRouting`). The WebKit engine
/// is made on the first WebKit page, never at launch and never warmed: with the feature off, or before its first
/// page, nothing of WebKit loads. Extensions, content settings and cookie imports stay Chromium's (a WebKit page's site
/// prompts read and keep their answers there, a private page's in the WebKit engine); profile data calls
/// (clearing browsing data, a site's data, a deleted profile's) reach both engines: WebKit's stores are cleared even when
/// no WebKit page was made in this run, once a store was ever made (`webKitStoresUsed`).
@MainActor
public final class RoutingEngine: BrowserEngine {
  public let primary: any BrowserEngine
  private let makeWebKit: @MainActor () -> any BrowserEngine
  private let defaults: UserDefaults
  /// The WebKit engine, once made.
  public private(set) var webKit: (any BrowserEngine)?
  private var colorScheme: BrowserColorScheme?
  /// The latest page scripts: both engines get them, WebKit when it's made too (each takes the ones it runs).
  private var userScripts: [UserScript]?
  /// Dew's passkey store, for WebKit pages too (`setWebKitPasskeyStore`).
  private var passkeyStore: (any PasskeyStoreHost)?
  private var thirdPartyCookiesAllowed: Bool?
  private var account: String?
  /// Bumped when the open account's profiles close or another account's open: work begun for one account (the cookie
  /// port) checks it before writing, so nothing of one account lands in another's store.
  public private(set) var accountGeneration = 0
  /// A WebKit store of a profile reported a cookie change (`observeCookieChanges`): live sync's note of what WebKit's
  /// store may hold unsent (`WebKitCookieNote`). With the site whose cookies a look saw changed, where one did.
  public var onWebKitCookiesReported: (@MainActor (ProfileKind, String?) -> Void)?
  /// A WebKit page said one of its cookies may have changed (before macOS 27: `PageCookieWord`).
  public var onWebKitPageWord: (@MainActor (ProfileKind, PageCookieWord) -> Void)?
  /// The WebKit engine was made this run (`webKitEngine()`).
  public var onWebKitMade: (@MainActor () -> Void)?
  /// WebKit's cookies of a profile may have changed: its store reported a change, or Dew wrote, cleared or deleted them.
  public var onWebKitCookiesChanged: (@MainActor (ProfileKind, _ site: String?) -> Void)?
  /// Dew wrote cookies into an engine's store of a profile from outside a page and the cookie follow (another Mac's set,
  /// an import): a site the other engine has too may now differ there.
  public var onCookiesWritten: (@MainActor (ProfileKind, [CookieRecord], PageEngine) -> Void)?
  /// How many changes WebKit's stores reported this run (tests).
  public private(set) var webKitCookieReports = 0
  nonisolated static let storesUsedKey = "webKitStoresUsed"

  public init(primary: any BrowserEngine, defaults: UserDefaults = .standard, makeWebKit: @escaping @MainActor () -> any BrowserEngine) {
    self.primary = primary
    self.defaults = defaults
    self.makeWebKit = makeWebKit
  }

  /// A WebKit store was made with these settings (any run): data clearing must reach WebKit. `defaults` is the launch's
  /// profile settings: the Mac's for a person's install, a data folder's own for a launch with one.
  public var webKitStoresUsed: Bool { defaults.bool(forKey: Self.storesUsedKey) }

  /// The WebKit engine, made now if it isn't yet (the first WebKit page).
  public func webKitEngine() -> any BrowserEngine {
    if let webKit { return webKit }
    let engine = makeWebKit()
    engine.delegate = primary.delegate
    if let colorScheme { engine.setColorScheme(colorScheme) }
    if let userScripts { engine.setUserScripts(userScripts) }
    if let passkeyStore { (engine as? any PasskeyStoreEngine)?.installPasskeyStore(passkeyStore) }
    if let thirdPartyCookiesAllowed { engine.setThirdPartyCookiesAllowed(thirdPartyCookiesAllowed) }
    if let account { engine.openProfiles(ofAccount: account) }
    engine.observeCookieChanges { [weak self] profile, word in
      if let word { self?.onWebKitPageWord?(profile, word) } else { self?.webKitCookiesReported(profile) }
    }
    webKit = engine
    defaults.set(true, forKey: Self.storesUsedKey)
    onWebKitMade?()
    return engine
  }

  /// WebKit's store of `profile` changed: it said so, or a look at `site`'s cookies saw it (`WebKitCookieFollow`).
  func webKitCookiesReported(_ profile: ProfileKind, site: String? = nil) {
    webKitCookieReports += 1
    onWebKitCookiesChanged?(profile, site)
    onWebKitCookiesReported?(profile, site)
  }

  /// For data calls: the WebKit engine when it has (or ever had) stores; nil costs nothing.
  private var webKitForData: (any BrowserEngine)? { webKit ?? (webKitStoresUsed ? webKitEngine() : nil) }

  public var delegate: (any BrowserEngineDelegate)? {
    get { primary.delegate }
    set {
      primary.delegate = newValue
      webKit?.delegate = newValue
    }
  }
  public var extensions: any ExtensionsController { primary.extensions }
  public var canDiscardPages: Bool { primary.canDiscardPages }
  public var holdsPageFocus: Bool { primary.holdsPageFocus }
  public var canKeepPopupsInPage: Bool { primary.canKeepPopupsInPage }
  public var extensionsSeePrivatePages: Bool { primary.extensionsSeePrivatePages }
  public var canReadPageContent: Bool { primary.canReadPageContent }
  public var versionDescription: String { primary.versionDescription }

  public func createBrowser(_ config: BrowserConfig) -> any BrowserHandle {
    switch config.engine {
    case .chromium: return primary.createBrowser(config)
    case .webkit: return webKitEngine().createBrowser(config)
    }
  }

  public func setUserScripts(_ scripts: [UserScript]) {
    userScripts = scripts
    primary.setUserScripts(scripts)
    webKit?.setUserScripts(scripts)
  }

  /// Dew's passkey store answers WebKit pages' passkey requests too (the primary engine gets it through `underlying`).
  public func setWebKitPasskeyStore(_ store: (any PasskeyStoreHost)?) {
    passkeyStore = store
    (webKit as? any PasskeyStoreEngine)?.installPasskeyStore(store)
  }

  /// A Chromium renderer, else a WebKit page's web content process (WebKit's own, outside Dew's tree).
  public func endRendererProcess(_ pid: Int32, startTime: UInt64) -> Bool {
    primary.endRendererProcess(pid, startTime: startTime) || (webKit?.endRendererProcess(pid, startTime: startTime) ?? false)
  }

  public func processesOutsideDew() -> [ProcessCensus.OutsideProcess] {
    primary.processesOutsideDew() + (webKit?.processesOutsideDew() ?? [])
  }

  public func requiresSecureConnections(host: String, profile: ProfileKind) async -> Bool {
    await primary.requiresSecureConnections(host: host, profile: profile)
  }

  public func httpAllowed(host: String, profile: ProfileKind) -> Bool? { primary.httpAllowed(host: host, profile: profile) }

  @discardableResult
  public func allowHttp(host: String, profile: ProfileKind) -> Bool { primary.allowHttp(host: host, profile: profile) }

  /// Both: a page of either engine may be on the server.
  @discardableResult
  public func forgetClientCertificates(profile: ProfileKind, choosingFor server: ClientCertificateChoices.Server?) -> Int {
    primary.forgetClientCertificates(profile: profile, choosingFor: server)
      + (webKit?.forgetClientCertificates(profile: profile, choosingFor: server) ?? 0)
  }

  /// Chromium's connections go on.
  public func interruptedByChoosing(for server: ClientCertificateChoices.Server, on page: any BrowserHandle) -> ClientCertificateInterruption? {
    webKit?.interruptedByChoosing(for: server, on: page)
  }

  public func clearWebsiteData(profile: ProfileKind) async -> WebsiteDataClearResult {
    let generation = accountGeneration
    let primaryResult = await primary.clearWebsiteData(profile: profile)
    guard accountGeneration == generation else { return .failed }
    defer { onWebKitCookiesChanged?(profile, nil) }
    return primaryResult.combining(await webKitForData?.clearWebsiteData(profile: profile))
  }

  public func clearCookies(profile: ProfileKind) async -> Bool {
    let generation = accountGeneration
    let primaryCleared = await primary.clearCookies(profile: profile)
    guard accountGeneration == generation else { return false }
    let webKitCleared = await webKitForData?.clearCookies(profile: profile) ?? true
    onWebKitCookiesChanged?(profile, nil)
    return primaryCleared && webKitCleared
  }

  public func setCookies(_ cookies: [HTTPCookie], profile: ProfileKind) async -> Int { await primary.setCookies(cookies, profile: profile) }
  public func importCookies(_ cookies: [CookieRecord], profile: ProfileKind) async -> Int {
    await importCookies(cookies, profile: profile, in: .chromium)
  }
  public func allCookies(profile: ProfileKind) async -> [CookieRecord] { await primary.allCookies(profile: profile) }
  public func readCookies(profile: ProfileKind) async -> [CookieRecord]? { await primary.readCookies(profile: profile) }
  public func cookies(profile: ProfileKind, mayBeIn sites: Set<String>) async -> [CookieRecord] {
    await primary.cookies(profile: profile, mayBeIn: sites)
  }
  public func knowsCookiePartitions(profile: ProfileKind) -> Bool { primary.knowsCookiePartitions(profile: profile) }
  @discardableResult
  public func watchCookieChanges(profile: ProfileKind, sites: Set<String>?, _ changed: @escaping @MainActor (CookieChangeNotice) -> Void) -> Bool {
    primary.watchCookieChanges(profile: profile, sites: sites, changed)
  }
  public func unwatchCookieChanges(profile: ProfileKind) { primary.unwatchCookieChanges(profile: profile) }
  public func websiteDataInventory(profile: ProfileKind) async -> WebsiteDataInventory {
    let generation = accountGeneration
    var inventory = await primary.websiteDataInventory(profile: profile)
    guard accountGeneration == generation else { return WebsiteDataInventory() }
    let webKit = await webKitForData?.websiteDataInventory(profile: profile)
    guard accountGeneration == generation else { return WebsiteDataInventory() }
    inventory.records = WebsiteDataCatalog.merged(inventory.records + (webKit?.records ?? []))
    return inventory
  }
  public func flushCookies(profile: ProfileKind) async { await primary.flushCookies(profile: profile) }
  public func flushCookiesConfirmed(profile: ProfileKind) async -> CookieFlushResult { await primary.flushCookiesConfirmed(profile: profile) }

  // Each engine's own store, for live sync (`LiveCookies`). WebKit's is read only once the engine is made in this run,
  // never made to be read: nil until then (`LiveCookieStore.cookiesIfOpen`), none where no WebKit store was ever made.
  // What its stores hold may have changed since live sync last read them (a run with Cookies sync off, or a quit after
  // the last check), so live sync opens it to read when that matters (`LiveCookies.read(openingWebKit:)`). A write
  // makes the engine, as a WebKit page would.
  // Chromium's: nil when its read failed (`readCookies`), never a read that may give partitioned cookies as plain ones
  // while the engine says it tells them.
  public func allCookies(profile: ProfileKind, in pageEngine: PageEngine) async -> [CookieRecord]? {
    switch pageEngine {
    case .chromium: return await primary.readCookies(profile: profile)
    case .webkit:
      guard let webKit else { return webKitStoresUsed ? nil : [] }
      let generation = accountGeneration
      let cookies = await webKit.allCookies(profile: profile)
      return accountGeneration == generation ? cookies : nil
    }
  }
  /// `allCookies(profile:in:)`, of only the cookies whose domain can be one of `sites'` (`BrowserEngine.cookies(profile:mayBeIn:)`).
  public func cookies(profile: ProfileKind, mayBeIn sites: Set<String>, in pageEngine: PageEngine) async -> [CookieRecord]? {
    switch pageEngine {
    case .chromium: return await primary.readCookies(profile: profile)?.filter { WebKitCookieJars.domain($0.domain, mayBeIn: sites) }
    case .webkit:
      guard let webKit else { return webKitStoresUsed ? nil : [] }
      let generation = accountGeneration
      let cookies = await webKit.cookies(profile: profile, mayBeIn: sites)
      return accountGeneration == generation ? cookies : nil
    }
  }
  // MARK: Chromium's cookie changes

  /// Who listens to Chromium's cookie changes of a profile (`watchChromiumCookies`): the cookie follow, for its joined
  /// sites, and live sync, for every site.
  public enum CookieWatcher: Hashable, Sendable { case follow, sync }
  /// Each profile's listeners and the sites each listens to (nil: every site).
  private var chromiumWatches: [ProfileKind: [CookieWatcher: (sites: Set<String>?, changed: @MainActor (CookieChangeNotice) -> Void)]] = [:]
  /// What Chromium was last asked to watch in each profile (`.some(nil)`: every site).
  private var chromiumWatched: [ProfileKind: Set<String>?] = [:]

  /// Calls `changed` with which of `sites` (registrable domains; nil: every site) had a cookie change in Chromium's store
  /// of `profile` (`BrowserEngine.watchCookieChanges`, Chromium patch 0119). The engine watches one list per profile, so
  /// the listeners share it: it asks for every site once one listener wants them all, and each gets only its own. A
  /// notice that changes were missed goes to every listener of the profile. A second call from the same listener
  /// replaces its first; an empty `sites` stops it. False when Chromium can't tell (no patch, a private profile): the
  /// listener then has only its own checks.
  @discardableResult
  public func watchChromiumCookies(_ watcher: CookieWatcher, profile: ProfileKind, sites: Set<String>?,
                                   _ changed: @escaping @MainActor (CookieChangeNotice) -> Void) -> Bool {
    guard !profile.isIncognito, primary.knowsCookiePartitions(profile: profile) else { return false }
    if let sites, sites.isEmpty {
      unwatchChromiumCookies(watcher, profile: profile)
      return true
    }
    chromiumWatches[profile, default: [:]][watcher] = (sites, changed)
    return rewatch(profile)
  }

  public func unwatchChromiumCookies(_ watcher: CookieWatcher, profile: ProfileKind) {
    guard chromiumWatches[profile]?.removeValue(forKey: watcher) != nil else { return }
    if chromiumWatches[profile]?.isEmpty == true { chromiumWatches[profile] = nil }
    rewatch(profile)
  }

  /// Asks Chromium to watch what the profile's listeners want together, when that changed.
  @discardableResult
  private func rewatch(_ profile: ProfileKind) -> Bool {
    guard let watches = chromiumWatches[profile] else {
      if chromiumWatched.removeValue(forKey: profile) != nil { primary.unwatchCookieChanges(profile: profile) }
      return true
    }
    let wanted: Set<String>? = watches.values.contains { $0.sites == nil } ? nil : watches.values.reduce(into: []) { $0.formUnion($1.sites ?? []) }
    if let watched = chromiumWatched[profile], watched == wanted { return true }
    chromiumWatched[profile] = .some(wanted)
    let generation = accountGeneration
    let watching = primary.watchCookieChanges(profile: profile, sites: wanted) { [weak self] notice in
      guard let self, self.accountGeneration == generation else { return }
      for (_, watch) in self.chromiumWatches[profile] ?? [:] {
        let sites = watch.sites.map { mine in Set(notice.sites.flatMap { Self.sites($0, in: mine) }) } ?? notice.sites
        if notice.missed || !sites.isEmpty { watch.changed(CookieChangeNotice(sites: sites, missed: notice.missed)) }
      }
    }
    if !watching { chromiumWatched[profile] = nil }
    return watching
  }

  /// The listener's sites a site Chromium named stands for: the same one, or one under or over it. Watching every site,
  /// Chromium names a change by its cookie's registrable domain, private registries included, which can be narrower or
  /// wider than Dew's site (`shop.myshopify.com` for Dew's `myshopify.com`): the listener hears its own name for it.
  private static func sites(_ named: String, in sites: Set<String>) -> [String] {
    sites.filter { $0 == named || named.hasSuffix("." + $0) || $0.hasSuffix("." + named) }
  }

  public func importCookies(_ cookies: [CookieRecord], profile: ProfileKind, in pageEngine: PageEngine) async -> Int {
    switch pageEngine {
    case .chromium:
      let stored = await primary.importCookies(cookies, profile: profile)
      if stored > 0 { onCookiesWritten?(profile, cookies, .chromium) }
      return stored
    case .webkit:
      // Before the write as well as after: a Chromium load of one of its sites asking while it's under way has work to do
      // and reads (behind the turn live sync writes it in), rather than going with WebKit's old cookies.
      onWebKitCookiesChanged?(profile, nil)
      onCookiesWritten?(profile, cookies, .webkit)
      let stored = await webKitEngine().importCookies(cookies, profile: profile)
      onWebKitCookiesChanged?(profile, nil)
      if stored > 0 { onCookiesWritten?(profile, cookies, .webkit) }
      return stored
    }
  }
  /// The cookie follow's own writes (`importCookies(_:profile:in:)` without `onCookiesWritten` or
  /// `onWebKitCookiesChanged`: the follow notes what it wrote itself).
  func importFollowedCookies(_ cookies: [CookieRecord], profile: ProfileKind, in pageEngine: PageEngine,
                             while proceed: @escaping @MainActor () -> Bool = { true }) async -> Int {
    switch pageEngine {
    case .chromium: return await primary.importCookies(cookies, profile: profile, while: proceed)
    case .webkit: return await webKitEngine().importCookies(cookies, profile: profile, while: proceed)
    }
  }
  /// Starts readying WebKit's store of `profile` for cookies (`startReadyingCookies`) when the WebKit engine was made this
  /// run (never made for it): its next read or write waits only for what's left of it.
  public func startReadyingWebKitCookies(profile: ProfileKind) { webKit?.startReadyingCookies(profile: profile) }
  /// Whether the store confirmed its changes are on disk (failed with no such store open: nothing of it to write).
  public func flushCookiesConfirmed(profile: ProfileKind, in pageEngine: PageEngine) async -> CookieFlushResult {
    switch pageEngine {
    case .chromium: return await primary.flushCookiesConfirmed(profile: profile)
    case .webkit: return await webKit?.flushCookiesConfirmed(profile: profile) ?? .failed
    }
  }
  /// The cookie follow's writes into `pageEngine`'s store, written to disk: true once the store confirmed it within
  /// `budget` (`flushCookiesConfirmed`), or has no flush to call (`noFlush`: it never can, so the follow marks as before
  /// there was a flush, unprotected against a kill); false when it failed, didn't answer in time, or there's no such
  /// store.
  public func flushFollowedCookies(profile: ProfileKind, in pageEngine: PageEngine, within budget: Duration) async -> Bool {
    guard let engine: any BrowserEngine = pageEngine == .chromium ? primary : webKit else { return false }
    final class Answer { var confirmed = false }
    let answer = Answer()
    let inTime = await CookieTurns.run(within: budget) { answer.confirmed = await engine.flushCookiesConfirmed(profile: profile) != .failed }
    return inTime && answer.confirmed
  }

  @discardableResult
  public func deleteWebsiteData(sites: [String], profile: ProfileKind) async -> WebsiteDataClearResult {
    let generation = accountGeneration
    let primaryResult = await primary.deleteWebsiteData(sites: sites, profile: profile)
    guard accountGeneration == generation else { return .failed }
    defer { onWebKitCookiesChanged?(profile, nil) }
    return primaryResult.combining(await webKitForData?.deleteWebsiteData(sites: sites, profile: profile))
  }

  // A WebKit page's site prompts read the persistent profiles' settings from Chromium (`WebKitSiteDecisions`). Writes
  // reach the WebKit engine too: it keeps its private pages' (Chromium has no context for them), and a lasting write
  // ends a WebKit page's Allow for this visit, as it ends Chromium's.
  public func setContentSetting(_ kind: ContentSettingKind, origin: URL, value: ContentSettingValue, profile: ProfileKind) {
    primary.setContentSetting(kind, origin: origin, value: value, profile: profile)
    webKit?.setContentSetting(kind, origin: origin, value: value, profile: profile)
  }
  public func clearContentSetting(_ kind: ContentSettingKind, origin: URL, ifCurrently value: ContentSettingValue, profile: ProfileKind) {
    primary.clearContentSetting(kind, origin: origin, ifCurrently: value, profile: profile)
    webKit?.clearContentSetting(kind, origin: origin, ifCurrently: value, profile: profile)
  }
  public func reconcileContentSetting(_ kind: ContentSettingKind, origin: URL, value: ContentSettingValue, profile: ProfileKind) {
    primary.reconcileContentSetting(kind, origin: origin, value: value, profile: profile)
    webKit?.reconcileContentSetting(kind, origin: origin, value: value, profile: profile)
  }
  public func contentSetting(_ kind: ContentSettingKind, origin: URL, profile: ProfileKind) -> ContentSettingValue {
    let value = primary.contentSetting(kind, origin: origin, profile: profile)
    guard value == .default, profile.isIncognito, let webKit else { return value }
    return webKit.contentSetting(kind, origin: origin, profile: profile)
  }
  public func contentSettingIsAllowedOnce(_ kind: ContentSettingKind, origin: URL, profile: ProfileKind) -> Bool {
    primary.contentSettingIsAllowedOnce(kind, origin: origin, profile: profile)
      || webKit?.contentSettingIsAllowedOnce(kind, origin: origin, profile: profile) == true
  }

  public func deleteProfileData(_ profile: ProfileKind) async {
    await primary.deleteProfileData(profile)
    await webKitForData?.deleteProfileData(profile)
    onWebKitCookiesChanged?(profile, nil)
  }

  public func setThirdPartyCookiesAllowed(_ allowed: Bool) {
    thirdPartyCookiesAllowed = allowed
    primary.setThirdPartyCookiesAllowed(allowed)
    webKit?.setThirdPartyCookiesAllowed(allowed)
  }

  // Third-party cookies per site live in Chromium (patch 0054); a WebKit page reads them there when its frames ask for
  // their cookies, and a private WebKit page's are the WebKit engine's (Chromium has no context for it).
  public var supportsThirdPartyCookiesPerSite: Bool { primary.supportsThirdPartyCookiesPerSite }
  // Workers' user agents are Chromium's (patch 0076); a WebKit page's are Safari's shape anyway.
  public var supportsWorkerUserAgents: Bool { primary.supportsWorkerUserAgents }
  public var decidesSiteUserAgents: Bool { primary.decidesSiteUserAgents }
  public func setWorkerUserAgents(_ table: WorkerUserAgentTable, offTheRecord: Bool) {
    primary.setWorkerUserAgents(table, offTheRecord: offTheRecord)
  }
  // FedCM is Chromium's (WebKit-routed sites have none).
  public var supportsSignInPrompts: Bool { primary.supportsSignInPrompts }
  public var keepsDevToolsInOwnWindow: Bool { primary.keepsDevToolsInOwnWindow }

  @discardableResult
  public func setThirdPartyCookies(_ allowed: Bool, onSite site: URL, profile: ProfileKind) -> Bool {
    let set = primary.setThirdPartyCookies(allowed, onSite: site, profile: profile)
    if profile.isIncognito, let webKit { return webKit.setThirdPartyCookies(allowed, onSite: site, profile: profile) || set }
    // A persistent profile's row is Chromium's alone; Blocked also takes back the yeses WebKit kept from it.
    if !allowed { _ = webKitForData?.setThirdPartyCookies(false, onSite: site, profile: profile) }
    return set
  }

  public func areThirdPartyCookiesAllowed(onSite site: URL, profile: ProfileKind) -> Bool {
    primary.areThirdPartyCookiesAllowed(onSite: site, profile: profile)
      || (profile.isIncognito && webKit?.areThirdPartyCookiesAllowed(onSite: site, profile: profile) == true)
  }

  public func thirdPartyCookieSites(profile: ProfileKind) -> [String] { primary.thirdPartyCookieSites(profile: profile) }

  public func mediaOrigins(profile: ProfileKind) -> [URL] { primary.mediaOrigins(profile: profile) }

  public func whenProfileReady(_ profile: ProfileKind, run block: @escaping @MainActor () -> Void) {
    primary.whenProfileReady(profile, run: block)
  }

  /// Chromium's grants, then a WebKit page's prompt's for sites Chromium has none for (one line per embedded site).
  public func storageAccessGrants(onSite site: URL, profile: ProfileKind) -> [StorageAccessGrant] {
    let chromium = primary.storageAccessGrants(onSite: site, profile: profile)
    guard let webKit = webKitForData else { return chromium }
    let hosts = Set(chromium.map { Self.grantHost($0.site) })
    return chromium + webKit.storageAccessGrants(onSite: site, profile: profile).filter { !hosts.contains(Self.grantHost($0.site)) }
  }

  @discardableResult
  public func revokeStorageAccess(for embeddedSite: String, onSite site: URL, profile: ProfileKind) -> Bool {
    let chromium = primary.revokeStorageAccess(for: embeddedSite, onSite: site, profile: profile)
    let webKit = webKitForData?.revokeStorageAccess(for: embeddedSite, onSite: site, profile: profile) == true
    return chromium || webKit
  }

  /// "https://google.com" (Chromium's) and "google.com" (WebKit's) name one site.
  private static func grantHost(_ site: String) -> String { URL(string: site)?.host(percentEncoded: false) ?? site }

  public func setColorScheme(_ scheme: BrowserColorScheme) {
    colorScheme = scheme
    primary.setColorScheme(scheme)
    webKit?.setColorScheme(scheme)
  }

  public func setDefaultContentSetting(_ kind: ContentSettingKind, value: ContentSettingValue) {
    primary.setDefaultContentSetting(kind, value: value)
    if kind == .notifications { webKit?.setDefaultContentSetting(kind, value: value) }
  }
  public func setProtectedPlaybackWatch(_ on: Bool) { primary.setProtectedPlaybackWatch(on) }
  public func setPictureInPictureCorners(radius: CGFloat, continuous: Bool) { primary.setPictureInPictureCorners(radius: radius, continuous: continuous) }
  // The system's Picture in Picture (WebKit pages) has no such hook: only Chromium's window asks.
  @discardableResult
  public func setPictureInPictureCloseHandler(_ handler: PictureInPictureCloseHandler?) -> Bool {
    primary.setPictureInPictureCloseHandler(handler)
  }
  public func setPageWindowMovesHeld(_ held: Bool, in window: NSWindow) { primary.setPageWindowMovesHeld(held, in: window) }
  public func setPageWindowsOff(_ off: Bool, of window: NSWindow) { primary.setPageWindowsOff(off, of: window) }
  public func startMessagePump() { primary.startMessagePump() }
  public func pumpLaunchWork() { primary.pumpLaunchWork() }
  public func pumpLaunchWork(budgetMs: Double) { primary.pumpLaunchWork(budgetMs: budgetMs) }
  @discardableResult
  public func pumpUntilAccountProfileReady(budgetMs: Double) -> Bool {
    primary.pumpUntilAccountProfileReady(budgetMs: budgetMs)
  }

  public func closeAccountProfiles() async {
    accountGeneration &+= 1
    for profile in Array(chromiumWatches.keys) { primary.unwatchCookieChanges(profile: profile) }
    chromiumWatches = [:]
    chromiumWatched = [:]
    await primary.closeAccountProfiles()
    await webKit?.closeAccountProfiles()
  }

  public func openProfiles(ofAccount account: String) {
    self.account = account
    accountGeneration &+= 1
    primary.openProfiles(ofAccount: account)
    webKit?.openProfiles(ofAccount: account)
  }

  public func shutdown() async {
    await webKit?.shutdown()
    await primary.shutdown()
  }
}

extension WebsiteDataClearResult {
  /// A profile's clear reaches both engines once WebKit has stores; neither engine can hide the other's incomplete clear.
  func combining(_ other: Self?) -> Self {
    if self == .failed || other == .failed { return .failed }
    if self == .partial || other == .partial { return .partial }
    return .cleared
  }
}

public extension BrowserEngine {
  /// The engine that makes WebKit pages, if this one routes (`RoutingEngine`), under an account's scope or not.
  var routing: RoutingEngine? {
    var engine: any BrowserEngine = self
    while let scoped = engine as? AccountScopedEngine { engine = scoped.wrapped }
    return engine as? RoutingEngine
  }
}
