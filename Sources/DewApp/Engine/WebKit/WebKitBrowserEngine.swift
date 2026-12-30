import AppKit
import CryptoKit
import DewCore
import Network
import WebKit

/// Dew's WebKit engine: system `WKWebView` pages for WebKit routing
/// (FairPlay). Made by `RoutingEngine` on the first WebKit page, never at launch. Each profile has its own store:
/// an id fixed per account and profile (shared, a workspace's isolated one): made from a folder in the app group's
/// container, which macOS keeps other apps out of, when the app claims one (`WebKitStoreLocation`, `WebKitFolderStores`),
/// else `WKWebsiteDataStore(forIdentifier:)` where WebKit keeps it. A private page's context is `.nonPersistent()`,
/// shared with the pages it opens and emptied when its last page closes.
/// Extensions and DevTools are Chromium's only: a WebKit page has none (`PageCapabilities.none`). Its site prompts
/// (location, camera, microphone, screen sharing) answer from Chromium's site settings and keep their answers there
/// (`siteDecisions`), so both engines' pages share them; a private page's are kept here.
/// A site's notifications (`WebKitNotifications`) answer from and keep to the same site settings (`siteDecisions`).
/// On macOS 15.4+, with Chromium's extension bridge (patch 0077), every WebKit page runs the page side of the extensions
/// its Chromium profile has on, in WebKit's own extension engine (`WebKitExtensionHost`, one per profile; a private page
/// runs its parent profile's); the rest of each is its Chromium copy (`WebKitExtensionBridge`).
@MainActor
final class WebKitBrowserEngine: BrowserEngine {
  weak var delegate: (any BrowserEngineDelegate)?
  let extensions: any ExtensionsController = WebKitNoExtensions()
  var versionDescription: String { "WebKit (system, Safari \(SafariShapedUserAgent.installedSafariVersion() ?? "?"))" }

  /// The open account's folder name: its stores are its own (`openProfiles(ofAccount:)`).
  private(set) var account: String?
  /// Dew's website data folder: WebKit keeps its stores in the app's own library, so a test run's or a dev copy's data
  /// folder keys its stores apart from the person's.
  private let dataRoot: String
  private var colorScheme: BrowserColorScheme = .system
  /// The Mac's Light / Dark (the app's appearance, which Dew never sets): pages following it are updated when it changes.
  private var macAppearanceObservation: NSKeyValueObservation?
  private var pages: [WeakPage] = []
  private var privateStores: [String: WKWebsiteDataStore] = [:]
  /// The persistent profiles' stores of the open account, made once each: pages and the cookie copy share one.
  private var stores: [UUID: WKWebsiteDataStore] = [:]
  /// Each store readied for cookies (`readyCookies(of:)`), with the readying: by the store object, so a store made again
  /// for the same profile (an account opened again) is readied again.
  private var cookiesReady: [ObjectIdentifier: (store: WeakStore, readying: Task<Void, Never>)] = [:]
  private struct WeakStore { weak var store: WKWebsiteDataStore? }
  /// Each persistent store's profile (a service worker's notification names its store).
  private var storeProfiles: [UUID: ProfileKind] = [:]
  /// Pages made so far (each one's id comes from it).
  private(set) var nextID = 0
  /// `applicationNameForUserAgent` of every page; nil: the stock user agent. Set when a page is made, so its
  /// redirects and popups keep it. Its WebKit token is WebKit's frozen one until the first page's own user agent was
  /// read (`observeWebKitToken`): a WebKit that sends another token gets it on its later pages.
  private(set) lazy var applicationName: String? = SafariShapedUserAgent.applicationName(safariVersion: safariVersion)
  private lazy var safariVersion = SafariShapedUserAgent.installedSafariVersion()
  private var tokenObserved = false
  /// `Notification.Name.chromiumExtensionsChanged`'s observer, once a host exists.
  fileprivate var extensionsObserver: NSObjectProtocol?
  /// Chromium's change notes don't sync the hosts while set: the E2E sets states of its own (`WebKitExtensionHost.sync`),
  /// which a note (a private or separate profile's stand-in opening) would put back to Chromium's.
  var holdsExtensionChanges = false

  /// Chromium, whose extensions the pages run (`WebKitExtensionHost`).
  private let chromium: (any BrowserEngine)?
  /// The extensions' hosts (`WebKitExtensionHost`, macOS 15.4+) by Chromium profile (`extensionProfileKey`), each made by
  /// that profile's first page.
  fileprivate var extensionHostObjects: [String: AnyObject] = [:]
  /// How long a page's first load waits for its profile's first extension sync (`WebKitExtensionHost.firstSync`).
  static let firstSyncCap: Duration = .seconds(3)

  /// Reads the stock WebKit token from a page's own user agent, once per run.
  func observeWebKitToken(_ webView: WKWebView) {
    guard !tokenObserved else { return }
    tokenObserved = true
    webView.evaluateJavaScript("navigator.userAgent") { [weak self] result, _ in
      MainActor.assumeIsolated {
        guard let self, let ua = result as? String, let token = SafariShapedUserAgent.webKitToken(inUserAgent: ua),
              token != SafariShapedUserAgent.frozenWebKitToken else { return }
        self.applicationName = SafariShapedUserAgent.applicationName(safariVersion: self.safariVersion, webKitToken: token)
      }
    }
  }

  private struct WeakPage { weak var page: WebKitBrowserHandle? }

  /// The site prompts' answers and Website settings (Chromium's, `settings`; private pages' here).
  let siteDecisions: WebKitSiteDecisions
  /// Chromium, whose site settings these pages share: a site's "Third-party cookies" row among them.
  private let settings: (any BrowserEngine)?
  /// An account's own settings (in its folder, so they go with it), where its storage-access answers are saved; nil:
  /// kept for the run.
  private let accountSettings: (String?) -> UserDefaults?
  /// Frames' storage-access answers for the open account (`makeStorageAccess`).
  private(set) var storageAccess = WebKitStorageAccess()

  /// `settings`: the engine whose site settings a WebKit page's prompts share, and whose extensions it can run
  /// (Chromium, `RoutingEngine.primary`).
  /// `accountSettings`: an account's own settings, by its folder's name, where frames' storage-access answers are kept.
  init(account: String?, dataRoot: URL, settings: (any BrowserEngine)? = nil, accountSettings: @escaping (String?) -> UserDefaults? = { _ in nil },
       mayAskMacOSForNotifications: Bool = false) {
    self.account = account
    self.dataRoot = dataRoot.standardizedFileURL.path
    self.settings = settings
    self.accountSettings = accountSettings
    chromium = settings
    siteDecisions = WebKitSiteDecisions(shared: settings)
    storageAccess = makeStorageAccess()
    let notifications = WebKitNotifications.shared
    notifications.engine = self
    notifications.setting = { [weak self] origin, profile in
      self?.siteDecisions.value(.notifications, origin: origin, profile: profile) ?? .default
    }
    notifications.keep = { [weak self] origin, value, profile in
      self?.siteDecisions.set(.notifications, origin: origin, value: value, profile: profile)
    }
    notifications.poster.mayAskMacOS = mayAskMacOSForNotifications
    macAppearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
      Task { @MainActor [weak self] in
        guard let self, self.colorScheme == .system else { return }
        for page in self.livePages { page.applyColorScheme(.system) }
      }
    }
  }

  /// Automation: WebKit's own fake camera and microphone (a test Mac has none), as Chromium's fake devices.
  static var usesMockCaptureDevices = false

  // MARK: Task Manager

  /// The pages' web content processes, and WebKit's shared GPU and network processes, which the system starts for
  /// WebKit outside Dew's own tree (Task Manager measures them by pid: `ProcessCensus.adding`).
  func processesOutsideDew() -> [ProcessCensus.OutsideProcess] {
    var out: [ProcessCensus.OutsideProcess] = []
    for page in livePages where !page.closed && !page.state.isDiscarded {
      if let pid = page.mainRendererProcessID { out.append(.init(pid: pid, type: "renderer", name: "WebKit page")) }
      if let pid = page.sharedProcessID(WebKitBrowserHandle.gpuProcessSelector) { out.append(.init(pid: pid, type: TaskList.webKitGPU, name: "WebKit GPU")) }
      if let pid = page.sharedProcessID(WebKitBrowserHandle.networkProcessSelector) {
        out.append(.init(pid: pid, type: TaskList.webKitNetwork, name: "WebKit network"))
      }
    }
    return out
  }

  /// Task Manager's End process for a WebKit page's web content process: only while it's still the process that started
  /// at `startTime` and a live page's, never Dew's own. Every page in it hears `RenderTermination.endedStuck`.
  func endRendererProcess(_ pid: Int32, startTime: UInt64) -> Bool {
    guard pid > 0, pid != getpid(), ProcessCensus.startTime(of: pid) == startTime else { return false }
    let pages = livePages.filter { !$0.closed && !$0.state.isDiscarded && $0.mainRendererProcessID == pid }
    guard let first = pages.first else { return false }
    for page in pages { page.endsOnPurpose = true }
    guard first.endWebContentProcess(pid) else {
      for page in pages { page.endsOnPurpose = false }
      return false
    }
    return true
  }

  var livePages: [WebKitBrowserHandle] {
    pages = pages.filter { $0.page != nil }
    return pages.compactMap(\.page)
  }

  // MARK: Stores

  /// The store's fixed id for a persistent profile of the open account.
  func storeIdentifier(for profile: ProfileKind) -> UUID? { Self.storeIdentifier(dataRoot: dataRoot, account: account, profile: profile) }

  static func storeIdentifier(dataRoot: String, account: String?, profile: ProfileKind) -> UUID? {
    let key: String
    switch profile {
    case .shared: key = "shared"
    case .isolated(let id): key = "isolated:" + id
    case .incognito: return nil
    }
    var bytes = Array(SHA256.hash(data: Data("dew-webkit-store|\(dataRoot)|\(account ?? "")|\(key)".utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50  // a name-based UUID (version 5's bits)
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10],
                       bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }

  func store(for profile: ProfileKind) -> WKWebsiteDataStore {
    if case .incognito(let id, _) = profile {
      if let store = privateStores[id] { return store }
      let store = WKWebsiteDataStore.nonPersistent()
      privateStores[id] = store
      applyThirdPartyCookies(to: store)
      return store
    }
    let id = storeIdentifier(for: profile)!
    if let store = stores[id] { return store }
    let store: WKWebsiteDataStore
    let place: WebKitStoreLocation.Place
    if let kept = folderStores[id] {
      // Used again this run (after an account switch, or deleted and used again): the same store, as
      // `forIdentifier:` gives back an identifier store's, so WebKit never has two sessions on one folder.
      (store, place) = (kept.store, .folder(kept.folder))
      WebKitStoreLocation.unmarkDeleted(kept.folder)
    } else if case .identifier(let earlier)? = storePlaces[id] {
      // An identifier store this run used (one whose move failed isn't moved while WebKit may have it open).
      (store, place) = (WKWebsiteDataStore(forIdentifier: earlier), .identifier(earlier))
    } else {
      (store, place) = Self.makeStore(id, location: storeLocation)
    }
    if case .folder(let folder) = place { folderStores[id] = (store, folder) }
    stores[id] = store
    storePlaces[id] = place
    storeProfiles[id] = profile
    applyThirdPartyCookies(to: store)
    storageAccess.sweep()  // grants that ran out while no store was open: WebKit's yeses go (`forgetWebKitGrants`)
    observe(store, profile: profile)
    return store
  }

  /// Where each persistent store made this run is (kept through account switches).
  private var storePlaces: [UUID: WebKitStoreLocation.Place] = [:]
  /// The folder stores made this run, for the rest of it: WebKit gives no way back to a live one.
  private var folderStores: [UUID: (store: WKWebsiteDataStore, folder: URL)] = [:]

  /// Where this run's persistent stores are (`WebKitStoreLocation`): the app group's container when the app claims
  /// one, else WebKit's own place. Worked out at the first persistent store, so a run with no WebKit page never asks.
  private(set) lazy var storeLocation: WebKitStoreLocation = {
    let location = Self.makeStoreLocation()
    let swept = location.sweepDeleted()
    if swept > 0 { NSLog("Dew: WebKit stores: %d deleted folders removed", swept) }
    return location
  }()

  /// Automation: the groups the app's signature is taken to claim, in place of its own (`--webkit-store-team`). The Mac
  /// hosts' builds are ad hoc and claim none; everything after the claim (macOS's folder for the group, the write test,
  /// the move) is the shipping path.
  static var e2eClaimedGroups: [String]?

  static func makeStoreLocation() -> WebKitStoreLocation {
    let bundleID = Bundle.main.bundleIdentifier ?? ""
    let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
    let claimed = e2eClaimedGroups ?? claimedAppGroups()
    let (root, choice) = WebKitStoreLocation.chooseRoot(
      folderStores: WebKitFolderStores.available,
      group: WebKitStoreLocation.group(claimedGroups: claimed, bundleID: bundleID),
      container: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) },
      canWrite: { WebKitStoreLocation.canWrite($0) })
    NSLog("Dew: WebKit stores: %@", String(describing: choice))
    return WebKitStoreLocation(root: root, identifierRoot: WebKitStoreLocation.identifierRoot(library: library, bundleID: bundleID))
  }

  /// The app groups this app's signature claims.
  static func claimedAppGroups() -> [String] {
    guard let task = SecTaskCreateFromSelf(nil),
          let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) else { return [] }
    return value as? [String] ?? []
  }

  /// A persistent store: made from its folder in the group's container (its old folder moved there first), else an
  /// identifier store where WebKit keeps it.
  static func makeStore(_ id: UUID, location: WebKitStoreLocation) -> (WKWebsiteDataStore, WebKitStoreLocation.Place) {
    let (place, move) = location.place(for: id)
    if move != .none { NSLog("Dew: WebKit store %@: %@", id.uuidString, String(describing: move)) }
    if case .folder(let folder) = place {
      if let store = WebKitFolderStores.store(at: folder) { return (store, place) }
      // Can't happen once `available` said yes; a moved folder goes back so the identifier store finds its data.
      NSLog("Dew: WebKit store %@: no folder store, using WebKit's place", id.uuidString)
      if move == .moved { try? FileManager.default.moveItem(at: folder, to: location.identifierFolder(for: id)) }
    }
    return (WKWebsiteDataStore(forIdentifier: id), .identifier(id))
  }

  /// Where a persistent profile's store is this run (or will be, before it's made).
  func storePlace(for profile: ProfileKind) -> WebKitStoreLocation.Place? {
    guard let id = storeIdentifier(for: profile) else { return nil }
    if let place = storePlaces[id] { return place }
    return storeLocation.folder(for: id).map { .folder($0) } ?? .identifier(id)
  }

  /// A store that exists now, never one made for asking: an incognito context without pages has none.
  private func existingStore(for profile: ProfileKind) -> WKWebsiteDataStore? {
    if case .incognito(let id, _) = profile { return privateStores[id] }
    return store(for: profile)
  }

  // MARK: Pages

  /// Each profile's process pool (a popup's configuration is its opener's copy, so it keeps its opener's). WebKit keeps
  /// its notification permission map per pool (`WebKitNotifications`), so profiles never share one: a private page never
  /// hears the person's answers, and one profile's never hides another's. A persistent profile's pool is kept for the
  /// run (macOS 15 gives each new configuration a pool of its own, and a notification manager whose pool went crashed
  /// WebKit); a private context's goes with its store, and no provider is ever installed on it.
  private var pools: [String: WKProcessPool] = [:]

  func processPool(for profile: ProfileKind) -> WKProcessPool {
    let key = WebKitNotifications.profileKey(profile)
    if let pool = pools[key] { return pool }
    let pool = WKProcessPool()
    pools[key] = pool
    return pool
  }

  func createBrowser(_ config: BrowserConfig) -> any BrowserHandle {
    let configuration = WKWebViewConfiguration()
    configuration.processPool = processPool(for: config.profile)
    configuration.websiteDataStore = store(for: config.profile)
    if #available(macOS 15.4, *), let host = extensionHost(for: config.profile) {
      configuration.webExtensionController = host.controller
    }
    return makePage(configuration: configuration, config: config)
  }

  /// A page with `configuration` (a popup's is WebKit's own, which keeps `window.opener`).
  func makePage(configuration: WKWebViewConfiguration, config: BrowserConfig, opener: WebKitBrowserHandle? = nil) -> WebKitBrowserHandle {
    nextID += 1
    // A popup's configuration is its opener's copy, with the opener's content controller: the page's own scripts and
    // message handlers go on a controller of its own (adding a handler name twice throws).
    if opener != nil { configuration.userContentController = WKUserContentController() }
    // And on preferences of its own: what's turned on for one page (developer extras when it's inspected) stays its own.
    if opener != nil, let own = configuration.preferences.copy() as? WKPreferences { configuration.preferences = own }
    // An inspected opener's extras aren't the popup's: it gets them when it's inspected itself.
    if opener != nil { Self.setPrivatePreference("developerExtrasEnabled", false, in: configuration.preferences) }
    configuration.applicationNameForUserAgent = applicationName
    configuration.mediaTypesRequiringUserActionForPlayback = []
    configuration.preferences.isElementFullscreenEnabled = true
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
    configuration.allowsAirPlayForMediaPlayback = true
    // Picture in Picture (Dew's toggle and the page's own): off by default for an app's WebKit (private; Dew turns it on).
    Self.setPrivatePreference("allowsPictureInPictureMediaPlayback", true, in: configuration.preferences)
    if Self.usesMockCaptureDevices { Self.setPrivatePreference("mockCaptureDevicesEnabled", true, in: configuration.preferences) }
    // Delete with no field focused goes Back in WebKit (its default; Chromium dropped it in 2016): a Delete on a player
    // left the video. Off, as on Dew's Chromium pages.
    Self.setPrivatePreference("backspaceKeyNavigationEnabled", false, in: configuration.preferences)
    // No capital letter put at the start of what's typed, as in Safari: its correction bubble took the next click
    // (`WebKitTextChecking`).
    WebKitTextChecking.prepare(configuration)
    WebKitNotifications.shared.prepare(configuration, profile: config.profile)
    // The extensions' rule lists WebKit won't give this page (one made while an extension's rules compile, or on macOS
    // 15 any page made after a compile landed): copies of them, before the page exists (`WebKitRuleListCopies`).
    // Lazy Search's spare (`emptySpare`) gets them once it's taken, for the address it loads (`whenTaken`).
    if #available(macOS 15.4, *), !config.emptySpare, let controller = configuration.webExtensionController,
       let host = extensionHosts.first(where: { $0.controller === controller }) {
      host.giveCopies(to: configuration, initialURL: config.initialURL, privatePage: config.profile.isIncognito)
    }
    let page = WebKitBrowserHandle(id: BrowserID(Self.idBase + nextID), profile: config.profile, configuration: configuration,
                                   engine: self)
    page.hasOpener = opener != nil
    // A page with an extensions' controller (a popup's configuration is its opener's copy, controller and all) is a tab
    // to them. Its first load waits for the profile's first sync (capped), so its first document runs their scripts.
    var waitsForExtensions: (@MainActor () async -> Void)?
    if #available(macOS 15.4, *), let controller = configuration.webExtensionController,
       let host = extensionHosts.first(where: { $0.controller === controller }) {
      if config.emptySpare {
        // A spare isn't a tab to them until it's taken: not shown to them, no copies, until its first load.
        let privatePage = config.profile.isIncognito
        page.whenTaken = { [weak host, weak page] url in
          guard let host, let page else { return }
          host.giveCopies(to: configuration, initialURL: url, privatePage: privatePage)
          host.pageOpened(page)
        }
      } else {
        host.pageOpened(page)
        if !host.hasSynced { waitsForExtensions = { await host.firstSync(cap: Self.firstSyncCap) } }
      }
    }
    // Its web content process starts now, not at the load it's taken for.
    if config.emptySpare { page.warmUp() }
    page.applyColorScheme(colorScheme)
    page.setPageScripts(pageScripts)
    if let url = config.initialURL {
      if let waitsForExtensions {
        Task { @MainActor [weak page] in
          await waitsForExtensions()
          // Only if nothing else was loaded meanwhile (Dew's own load of another address, a restore).
          guard let page, page.webView.url == nil, !page.webView.isLoading else { return }
          page.load(url)
        }
      } else {
        page.load(url)
      }
    }
    pages.append(WeakPage(page: page))
    return page
  }

  /// A private `WKPreferences` setting (`_set<Key>:`, found by key-value coding), only where this macOS's WebKit has it:
  /// a key it doesn't know would throw.
  static func setPrivatePreference(_ key: String, _ value: Bool, in preferences: WKPreferences) {
    let setter = "_set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
    guard preferences.responds(to: NSSelectorFromString(setter)) else { return }
    preferences.setValue(value, forKey: key)
  }

  /// The persistent profile of a store this run made (a service worker's notification).
  func profile(forStoreIdentifier id: UUID) -> ProfileKind? { storeProfiles[id] }

  /// A service worker's `clients.openWindow(url)` (its notification's click): a new page in the profile, adopted as a
  /// tab as an extension's would be.
  func openPageForServiceWorker(_ url: URL, profile: ProfileKind) -> WKWebView? {
    let page = createBrowser(BrowserConfig(initialURL: url, profile: profile)) as! WebKitBrowserHandle
    delegate?.engine(self, didCreateUnparentedBrowser: page, disposition: .newForegroundTab)
    return page.webView
  }

  /// WebKit pages' ids sit far above Chromium's (`BrowserID`), so the two never meet in Dew's tables. Downloads' too
  /// (`DownloadItem.id`, Chromium's count from 1).
  static let idBase = 1_000_000_000

  // MARK: Downloads

  /// Downloads under way, held until they end (a page's `WKDownload` outlives the page).
  private var downloads: [Int: WebKitDownload] = [:]
  private var nextDownloadID = 0
  /// Names given to downloads under way: free on disk until WebKit writes, so not given twice meanwhile.
  private var reservedPaths: Set<String> = []

  /// A `WKDownload` a page started (a navigation or response that saves, its context menu's Download items).
  /// `startedByPage`: false for one the person started from Dew (the context menu), which Chrome's limit on a page's own
  /// downloads doesn't count (`WebKitBrowserHandle.mayStartDownload`).
  func adopt(_ download: WKDownload, from page: WebKitBrowserHandle?, startedByPage: Bool = true) {
    nextDownloadID += 1
    let item = WebKitDownload(id: Self.idBase + nextDownloadID, download: download, page: page, startedByPage: startedByPage, engine: self)
    downloads[item.id] = item
  }

  /// Data WebKit hands over to save (the PDF viewer's save button).
  func save(_ data: Data, suggestedFilename: String, mimeType: String, url: URL?, from page: WebKitBrowserHandle?) {
    nextDownloadID += 1
    let item = WebKitDownload(id: Self.idBase + nextDownloadID, data: data, suggestedFilename: suggestedFilename, mimeType: mimeType,
                              url: url, page: page, engine: self)
    downloads[item.id] = item
  }

  func downloadEnded(_ item: WebKitDownload) { downloads[item.id] = nil }

  /// Sites' kept answers to the "Download multiple files" question (Remember for this site), per profile, for this run:
  /// Chromium keeps its own, which a WebKit page can't read.
  private var automaticDownloads: [(profile: ProfileKind, host: String, allow: Bool)] = []
  func rememberedAutomaticDownloads(host: String, profile: ProfileKind) -> Bool? {
    automaticDownloads.last { $0.host == host && $0.profile.isSameJar(as: profile) }?.allow
  }
  func rememberAutomaticDownloads(_ allow: Bool, host: String, profile: ProfileKind) {
    forgetAutomaticDownloads(of: profile, host: host)
    automaticDownloads.append((profile, host, allow))
  }
  private func forgetAutomaticDownloads(of profile: ProfileKind?, host: String? = nil) {
    automaticDownloads.removeAll { kept in
      (profile.map { kept.profile.isSameJar(as: $0) } ?? true) && (host.map { kept.host == $0 } ?? true)
    }
  }

  // MARK: Third-party cookies

  /// Settings › Websites › Third-party cookies. On: every store lets frames use their cookies, as Chromium pages do
  /// (WebKit's tracking prevention off and its cookie policy Always, both private calls: tracking prevention off alone
  /// still refuses new cookies to a frame whose site was never visited). Off: WebKit's own rules (tracking prevention,
  /// cookies only from sites visited). Applies to every request from now on: open pages' frames get it at their next
  /// load, as Chromium pages' do. Each store gets the setting as it opens, off included: none keeps an earlier run's.
  private var thirdPartyCookiesAllowed = false

  func setThirdPartyCookiesAllowed(_ allowed: Bool) {
    guard allowed != thirdPartyCookiesAllowed else { return }
    thirdPartyCookiesAllowed = allowed
    for store in Array(stores.values) + Array(privateStores.values) { applyThirdPartyCookies(to: store) }
  }

  /// WebKit's own default cookie policy ("Allow from websites I visit").
  static let webKitCookiePolicy = HTTPCookie.AcceptPolicy.onlyFromMainDocumentDomain

  private func applyThirdPartyCookies(to store: WKWebsiteDataStore) {
    let allowed = thirdPartyCookiesAllowed
    let tracking = NSSelectorFromString("_setResourceLoadStatisticsEnabled:")
    let policy = NSSelectorFromString("_setCookieAcceptPolicy:completionHandler:")
    guard store.responds(to: tracking), store.httpCookieStore.responds(to: policy) else {
      // Without both calls the setting can't reach WebKit pages: they keep WebKit's own blocking.
      NSLog("Dew: WebKit third-party cookies: private calls missing; WebKit pages keep its own blocking")
      return
    }
    typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
    typealias SetPolicy = @convention(c) (AnyObject, Selector, UInt, @escaping @convention(block) () -> Void) -> Void
    unsafeBitCast(store.method(for: tracking), to: SetBool.self)(store, tracking, !allowed)
    let cookies = store.httpCookieStore
    unsafeBitCast(cookies.method(for: policy), to: SetPolicy.self)(
      cookies, policy, (allowed ? HTTPCookie.AcceptPolicy.always : Self.webKitCookiePolicy).rawValue, {})
  }

  // A private page's "Third-party cookies" row (Chromium has no context for a WebKit page's private profile): kept here.
  // A persistent profile's is Chromium's (`settings`), written there first (`RoutingEngine`); this engine hears its
  // Blocked ones too.
  func setThirdPartyCookies(_ allowed: Bool, onSite site: URL, profile: ProfileKind) -> Bool {
    guard let top = WebKitStorageAccess.site(of: site) else { return false }
    if profile.isIncognito { storageAccess.setSiteAllowed(allowed, topSite: top, profile: profile) }
    if !allowed {
      // Blocked: the yeses the row gave its frames go from WebKit too (it keeps them), where the row no longer allows
      // them (a private page whose own row still does keeps its).
      let profiles = ([profile] + storageAccess.privateProfiles(of: profile)).filter { !allowsThirdPartyCookies(onPage: site, profile: $0) }
      for forget in storageAccess.rowBlocked(topSite: top, profiles: profiles) { forgetWebKitGrants(of: forget.site, profile: forget.profile) }
    }
    return profile.isIncognito
  }
  /// A private page's row: its own, or its workspace's, which it follows as a Chromium private page does (Chromium's
  /// cookie settings carry into its incognito profiles).
  func areThirdPartyCookiesAllowed(onSite site: URL, profile: ProfileKind) -> Bool {
    guard profile.isIncognito, let top = WebKitStorageAccess.site(of: site) else { return false }
    if storageAccess.isSiteAllowed(topSite: top, profile: profile) { return true }
    return WebKitStorageAccess.parent(of: profile).map { settings?.areThirdPartyCookiesAllowed(onSite: site, profile: $0) == true } ?? false
  }

  /// Whether `page`'s site has "Third-party cookies: Allowed" (Chromium's row, or a private page's own here).
  func allowsThirdPartyCookies(onPage page: URL, profile: ProfileKind) -> Bool {
    settings?.areThirdPartyCookiesAllowed(onSite: page, profile: profile) == true || areThirdPartyCookiesAllowed(onSite: page, profile: profile)
  }

  // The site's settings list these grants beside Chromium's, with Remove (`RoutingEngine`).
  func storageAccessGrants(onSite site: URL, profile: ProfileKind) -> [StorageAccessGrant] {
    guard let top = WebKitStorageAccess.site(of: site) else { return [] }
    return storageAccess.grants(onTopSite: top, profile: profile)
  }
  func revokeStorageAccess(for embeddedSite: String, onSite site: URL, profile: ProfileKind) -> Bool {
    guard let top = WebKitStorageAccess.site(of: site),
          storageAccess.revoke(site: embeddedSite, onTopSite: top, profile: profile) else { return false }
    forgetWebKitGrants(of: WebKitStorageAccess.site(named: embeddedSite), profile: profile)
    return true
  }

  /// WebKit's tracking-prevention record (private: `allWebsiteDataTypes` leaves it out).
  static let trackingRecordType = "_WKWebsiteDataTypeResourceLoadStatistics"

  /// WebKit keeps a yes of its own and answers the frame's next asks with it, without asking Dew. No call takes one
  /// grant away, so the frame's site's whole record goes: its grants on every site, and its mark as a site the person
  /// used. WebKit asks again once they use it directly; Dew answers it on the other sites it kept a yes for (their rows
  /// stay listed: still Dew's answer, as WebKit's ask after any lapse of that mark).
  private func forgetWebKitGrants(of site: String, profile: ProfileKind) {
    guard let store = existingStore(for: profile) else { return }
    let types: Set<String> = [Self.trackingRecordType]
    store.fetchDataRecords(ofTypes: types) { records in
      let matching = records.filter { WebKitStorageAccess.site($0.displayName) == site }
      guard !matching.isEmpty else { return }
      store.removeData(ofTypes: types, for: matching) {}
    }
  }

  static let storageAccessKey = "webKitStorageAccess"

  /// The open account's answers, saved in its own settings (removing the account removes them); a grant that runs out
  /// takes WebKit's yes with it.
  private func makeStorageAccess() -> WebKitStorageAccess {
    let defaults = accountSettings(account), key = Self.storageAccessKey
    let saved = defaults?.dictionary(forKey: key) as? [String: Data] ?? [:]
    return WebKitStorageAccess(saved: saved, save: { records in
      if records.isEmpty { defaults?.removeObject(forKey: key) } else { defaults?.set(records, forKey: key) }
    }, expired: { [weak self] in self?.forgetWebKitGrants(of: $0.site, profile: $0.profile) })
  }

  /// A free name for `name` in `folder` (`DownloadNaming`, made if missing), held until the download ends.
  func reserveDestination(in folder: URL, name: String) -> URL {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let fm = FileManager.default
    return reserve(DownloadNaming.uniqueDestination(in: folder, name: name) { [reservedPaths] in
      reservedPaths.contains($0) || fm.fileExists(atPath: $0)
    })
  }
  @discardableResult func reserve(_ url: URL) -> URL {
    reservedPaths.insert(url.path)
    return url
  }
  func release(_ url: URL) { reservedPaths.remove(url.path) }

  /// Cancels the downloads of `profile`'s pages (its pages and store go), or all.
  private func cancelDownloads(of profile: ProfileKind? = nil) {
    for item in Array(downloads.values) where profile.map({ item.profile?.isSameJar(as: $0) ?? false }) ?? true { item.cancel() }
  }

  /// A page closed: a private context with no page left is emptied and let go (nothing of it stays in memory).
  func pageClosed(_ page: WebKitBrowserHandle) {
    if #available(macOS 15.4, *) {
      // Its stand-in goes, whether or not a host still has it (an account's hosts go before its pages close).
      WebKitExtensionBridge.shared.pageClosed(page)
      for host in extensionHosts { host.pageClosed(page) }
      releaseIdleExtensionHosts()
    }
    pages.removeAll { $0.page == nil || $0.page === page }
    visitsChanged()
    guard case .incognito(let id, _) = page.profile,
          !livePages.contains(where: { if case .incognito(let other, _) = $0.profile { return other == id } else { return false } }),
          let store = privateStores.removeValue(forKey: id) else { return }
    forgetAutomaticDownloads(of: page.profile)
    pools[WebKitNotifications.profileKey(page.profile)] = nil
    store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    siteDecisions.forget(page.profile)
    storageAccess.forget(page.profile)
    certificateServers = certificateServers.filter { $0.profile != page.profile }
  }

  /// A page committed a document, was freed in place or closed: an Allow for this visit ends for a site no page of its
  /// profile shows. A freed page (a hidden one, or one an engine switch left for Back) shows none: it loads its entry
  /// again when it comes back, and asks again.
  func visitsChanged() {
    siteDecisions.endVisits(showing: livePages.filter { !$0.state.isDiscarded }.map { ($0.profile, $0.promptSite) })
  }

  /// The page scripts that run on WebKit pages (`UserScript.onWebKitPages`: the login and address / card scripts), as
  /// `WebKitFieldScripts` builds them. Every page gets them when it's made; a change reaches every page's next documents.
  private(set) var pageScripts: [WKUserScript] = []
  private var pageScriptSources: [WebKitFieldScripts.Script] = []

  func setUserScripts(_ scripts: [UserScript]) {
    let sources = WebKitFieldScripts.scripts(for: scripts)
    guard sources != pageScriptSources else { return }
    pageScriptSources = sources
    rebuildPageScripts()
  }

  /// Dew's own passkey store (`PasskeyService`): WebKit pages' `publicKey` requests go to it (`WebKitPasskeyPage`) once
  /// their next document starts with the passkey script.
  private(set) var passkeyStore: (any PasskeyStoreHost)?

  private func rebuildPageScripts() {
    pageScripts = pageScriptSources.map { script in
      WKUserScript(source: script.source, injectionTime: script.injectionTime == .documentStart ? .atDocumentStart : .atDocumentEnd,
                   forMainFrameOnly: script.mainFrameOnly, in: WebKitPageScripts.world)
    }
    if passkeyStore != nil {
      // The shim stands in for the page's own WebAuthn functions, so it runs in the page's world; it reaches the app
      // only through the relay in Dew's world (`WebKitPasskeys.relay`), so the page's world has no handler of Dew's.
      pageScripts.append(WKUserScript(source: WebKitPasskeys.relay, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                                      in: WebKitPageScripts.world))
      pageScripts.append(WKUserScript(source: WebKitPasskeys.shim, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
    }
    for page in livePages { page.setPageScripts(pageScripts) }
  }

  // MARK: Data

  func clearWebsiteData(profile: ProfileKind) async -> WebsiteDataClearResult {
    guard let store = existingStore(for: profile) else { return .cleared }
    await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    return .cleared
  }

  /// Servers whose certificate question a page of each profile answered since its connections were last let go.
  var certificateServers: Set<ClientCertificateChoices.Server> = []

  /// WebKit keeps no answer of its own (`URLCredential`'s persistence is none), but a connection open since then sends
  /// no question. It has no call to close one: it starts a store's network sessions afresh, cookies kept, when its
  /// proxies change to one that can't be added to a running session. Oblivious HTTP is; this one is for a name that can't
  /// exist (RFC 2606), and goes at once. Released WebKit cancels the profile's loads under way with it (later versions let
  /// them finish), so only for a server the person is choosing for again, that a WebKit page of this profile answered.
  @discardableResult
  func forgetClientCertificates(profile: ProfileKind, choosingFor server: ClientCertificateChoices.Server?) -> Int {
    guard let server, certificateServers.contains(server), let store = existingStore(for: profile) else { return 0 }
    certificateServers = certificateServers.filter { $0.profile != profile }
    // WebKit doesn't say when it drops a download with its session: it would show as under way for good.
    // The store's own pages and downloads: a private session's or a workspace's with its own cookies has another.
    func usesStore(_ other: ProfileKind?) -> Bool { other.flatMap(existingStore) === store }
    let stopped = Array(downloads.values).filter { usesStore($0.profile) && $0.connectionGoes() }.count
    let nowhere = NWEndpoint.hostPort(host: "client-certificates.invalid", port: 443)
    let proxy = ProxyConfiguration(obliviousHTTPRelay: .init(http2RelayEndpoint: nowhere), relayResourcePath: "/",
                                   gatewayKeyConfig: Data(count: 41), matchDomains: ["client-certificates.invalid"])
    let proxies = store.proxyConfigurations
    store.proxyConfigurations = proxies + [proxy]
    store.proxyConfigurations = proxies
    for page in livePages where usesStore(page.profile) { page.connectionsClosed() }
    return stopped
  }

  /// As `forgetClientCertificates` would: the store's other pages and its downloads only when its connections go.
  func interruptedByChoosing(for server: ClientCertificateChoices.Server, on page: any BrowserHandle) -> ClientCertificateInterruption? {
    let thisPage = livePages.first { $0.id == page.id }?.mayLoseWork == true
    guard certificateServers.contains(server), let store = existingStore(for: server.profile) else { return .init(thisPage: thisPage) }
    func usesStore(_ other: ProfileKind?) -> Bool { other.flatMap(existingStore) === store }
    let downloads = downloads.values.filter { usesStore($0.profile) && $0.hasConnection }.sorted { $0.id < $1.id }
    let pages = livePages.filter { $0.id != page.id && !$0.closed && !$0.state.isDiscarded && usesStore($0.profile) }
    // A failed load isn't in `url`, which stays the page before's: its error page is about `failedURL`.
    func shown(_ state: BrowserState) -> URL? { state.lastError?.failedURL ?? state.url ?? state.pendingNavigationURL }
    return .init(downloads: downloads.map { $0.destination?.lastPathComponent ?? $0.suggestedFilename },
                 pages: pages.compactMap { shown($0.state) }.filter(EngineRouter.isWeb), thisPage: thisPage)
  }

  func clearCookies(profile: ProfileKind) async -> Bool {
    guard let store = existingStore(for: profile) else { return true }
    await store.removeData(ofTypes: [WKWebsiteDataTypeCookies], modifiedSince: .distantPast)
    return true
  }

  /// Bounded wave size for pipelined `WKHTTPCookieStore.setCookie` XPC calls.
  static let cookieWriteWaveSize = 64

  private struct CookieKey: Hashable {
    let domain: String
    let path: String
    let name: String
  }

  /// Keeps the last cookie for each `(domain, path, name)` identity so pipelined writes never race on the same key
  /// while preserving the exact final cookie jar state (including host-only vs domain cookies).
  static func deduplicatedCookiesKeepingLast(_ cookies: [HTTPCookie]) -> [HTTPCookie] {
    guard cookies.count > 1 else { return cookies }
    var lastIndex: [CookieKey: Int] = Dictionary(minimumCapacity: cookies.count)
    for (idx, cookie) in cookies.enumerated() {
      let key = CookieKey(domain: cookie.domain.lowercased(), path: cookie.path, name: cookie.name)
      lastIndex[key] = idx
    }
    guard lastIndex.count < cookies.count else { return cookies }
    return cookies.enumerated().compactMap { idx, cookie in
      let key = CookieKey(domain: cookie.domain.lowercased(), path: cookie.path, name: cookie.name)
      return lastIndex[key] == idx ? cookie : nil
    }
  }

  @MainActor
  private final class CookieWriteBarrier {
    var remaining: Int
    init(_ count: Int) { remaining = count }
  }

  /// Pipelines distinct cookie writes in bounded concurrent waves on `@MainActor`, waiting for each wave to finish
  /// before starting the next.
  /// `proceed`: asked before each wave; no, and the rest isn't written. Returns how many were written.
  @discardableResult
  static func writeCookies(
    _ cookies: [HTTPCookie],
    waveSize: Int = cookieWriteWaveSize,
    while proceed: @MainActor () -> Bool = { true },
    using write: @MainActor (HTTPCookie, @escaping @MainActor @Sendable () -> Void) -> Void
  ) async -> Int {
    let unique = deduplicatedCookiesKeepingLast(cookies)
    guard !unique.isEmpty else { return 0 }
    let step = max(1, waveSize)
    var start = 0
    while start < unique.count, proceed() {
      let end = min(start + step, unique.count)
      let wave = unique[start..<end]
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let barrier = CookieWriteBarrier(wave.count)
        for cookie in wave {
          write(cookie) {
            barrier.remaining -= 1
            if barrier.remaining == 0 { continuation.resume() }
          }
        }
      }
      start = end
    }
    return start
  }

  func setCookies(_ cookies: [HTTPCookie], profile: ProfileKind) async -> Int {
    guard !cookies.isEmpty else { return 0 }
    return await setCookies(cookies, in: store(for: profile), profile: profile)
  }

  private func setCookies(_ cookies: [HTTPCookie], in dataStore: WKWebsiteDataStore, profile: ProfileKind,
                          while proceed: @MainActor () -> Bool = { true }) async -> Int {
    await readyCookies(of: dataStore, profile: profile)
    let store = dataStore.httpCookieStore
    let written = await Self.writeCookies(cookies, while: proceed) { cookie, done in
      store.setCookie(cookie, completionHandler: done)
    }
    return written < Self.deduplicatedCookiesKeepingLast(cookies).count ? written : cookies.count
  }

  /// An expired cookie deletes the store's cookie with its name, domain and path (`deleteCookie`: a write of an expired
  /// cookie isn't one WebKit documents as a delete); the rest are written. The store is the profile's when the call
  /// comes: another account's profiles opening meanwhile don't move the writes into theirs.
  func importCookies(_ cookies: [CookieRecord], profile: ProfileKind) async -> Int {
    await importCookies(cookies, profile: profile, while: { true })
  }

  func importCookies(_ cookies: [CookieRecord], profile: ProfileKind, while proceed: @escaping @MainActor () -> Bool) async -> Int {
    let now = Date()
    let gone = Set(cookies.filter { $0.isExpired(at: now) }.map(\.key))
    let kept = cookies.filter { !$0.isExpired(at: now) }.compactMap(\.httpCookie)
    let existing = existingStore(for: profile)
    let target = kept.isEmpty ? nil : existing ?? store(for: profile)
    var deleted = 0
    if !gone.isEmpty, let dataStore = existing {
      await readyCookies(of: dataStore, profile: profile)
      let store = dataStore.httpCookieStore
      for cookie in await store.allCookies() where gone.contains(CookieRecord(httpCookie: cookie).key) {
        guard proceed() else { return deleted }
        await store.deleteCookie(cookie)
        deleted += 1
      }
    }
    guard let target, proceed() else { return deleted }
    return await setCookies(kept, in: target, profile: profile, while: proceed) + deleted
  }

  /// What `observeCookieChanges` was given, and each persistent store's observer (a store keeps its observers weakly),
  /// with the store it watches: a folder store is the same object all run, across account switches; an identifier
  /// store opened again may be a new one, which gets its own.
  private var cookieChanged: (@MainActor (ProfileKind, PageCookieWord?) -> Void)?
  private var cookieObservers: [UUID: (store: WeakStore, relay: CookieChangeRelay)] = [:]

  func observeCookieChanges(_ changed: @escaping @MainActor (ProfileKind, PageCookieWord?) -> Void) {
    cookieChanged = changed
    for (id, store) in stores { if let profile = storeProfiles[id] { observe(store, profile: profile) } }
  }

  private func observe(_ store: WKWebsiteDataStore, profile: ProfileKind) {
    guard cookieChanged != nil, let id = storeIdentifier(for: profile), cookieObservers[id]?.store.store !== store else { return }
    let relay = CookieChangeRelay { [weak self] in self?.cookieChanged?(profile, nil) }
    if let old = cookieObservers[id], let watched = old.store.store { watched.httpCookieStore.remove(old.relay) }
    cookieObservers[id] = (WeakStore(store: store), relay)
    store.httpCookieStore.add(relay)
  }

  /// A page's word that one of its cookies may have changed (`WebKitPageCookies`).
  func pageMayHaveChangedCookies(_ word: PageCookieWord, profile: ProfileKind) { cookieChanged?(profile, word) }

  func allCookies(profile: ProfileKind) async -> [CookieRecord] {
    guard let store = existingStore(for: profile) else { return [] }
    await readyCookies(of: store, profile: profile)
    // Converted off the main thread: thousands of cookies take tens of milliseconds.
    let cookies = await store.httpCookieStore.allCookies()
    return await Task.detached(priority: .userInitiated) { cookies.map(CookieRecord.init(httpCookie:)) }.value
  }

  /// Writes the store's cookies to disk now, with WebKit's private `_flushCookiesToDiskWithCompletionHandler:`: failed
  /// with no store open; `noFlush` where WebKit lacks it (it then writes a change a few seconds after it, and nothing
  /// confirms it). Unbounded: callers bound it.
  func flushCookiesConfirmed(profile: ProfileKind) async -> CookieFlushResult {
    guard let cookies = existingStore(for: profile)?.httpCookieStore else { return .failed }
    let selector = NSSelectorFromString("_flushCookiesToDiskWithCompletionHandler:")
    guard cookies.responds(to: selector) else { return .noFlush }
    await withCheckedContinuation { (flushed: CheckedContinuation<Void, Never>) in
      let completion: @convention(block) () -> Void = { flushed.resume() }
      _ = cookies.perform(selector, with: completion)
    }
    return .onDisk
  }

  /// Converts only the cookies whose domain can be one of `sites`'.
  func cookies(profile: ProfileKind, mayBeIn sites: Set<String>) async -> [CookieRecord] {
    guard let store = existingStore(for: profile) else { return [] }
    await readyCookies(of: store, profile: profile)
    // Filtered and converted off the main thread (a big store's thousands of cookies).
    let cookies = await store.httpCookieStore.allCookies()
    return await Task.detached(priority: .userInitiated) {
      cookies.filter { WebKitCookieJars.domain($0.domain, mayBeIn: sites) }.map(CookieRecord.init(httpCookie:))
    }.value
  }

  /// One read per address, about 1 ms each however many cookies the store has: public API from macOS 27, before it
  /// WebKit's private `_getCookiesForURL:completionHandler:` (nil where WebKit lacks it). A cookie that several of the
  /// addresses get comes once for each. Converted off the main thread.
  func cookies(profile: ProfileKind, for urls: Set<URL>) async -> [CookieRecord]? {
    guard let store = existingStore(for: profile) else { return nil }
    await readyCookies(of: store, profile: profile)
    let cookies = store.httpCookieStore
    var found: [HTTPCookie] = []
    for url in urls {
      if #available(macOS 27.0, *) {
        found += await cookies.cookies(for: url)
      } else {
        let selector = NSSelectorFromString("_getCookiesForURL:completionHandler:")
        guard cookies.responds(to: selector) else { return nil }
        found += await withCheckedContinuation { (read: CheckedContinuation<[HTTPCookie], Never>) in
          let completion: @convention(block) ([HTTPCookie]) -> Void = { read.resume(returning: $0) }
          _ = cookies.perform(selector, with: url, with: completion)
        }
      }
    }
    let read = found
    return await Task.detached(priority: .userInitiated) { read.map(CookieRecord.init(httpCookie:)) }.value
  }

  /// Starts readying `profile`'s store for cookies now (`readyCookies(of:profile:)`), for a caller that will read or
  /// write its cookies soon.
  func startReadyingCookies(profile: ProfileKind) {
    let store = store(for: profile)
    Task { @MainActor [weak self] in await self?.readyCookies(of: store, profile: profile) }
  }

  /// On macOS 15 and 26, a saved store opened in a new process reads as having no cookies until a page on it has
  /// loaded, whatever it holds. Listing its cookie records first makes its cookie reads and writes right. That costs
  /// tens of milliseconds the first time and almost nothing after, and it runs once per store object, shared by callers
  /// that come at once, before the store's first cookie read or write. A private store starts empty and needs none.
  private func readyCookies(of store: WKWebsiteDataStore, profile: ProfileKind) async {
    guard !profile.isIncognito else { return }
    let key = ObjectIdentifier(store)
    if let entry = cookiesReady[key], entry.store.store === store { return await entry.readying.value }
    cookiesReady = cookiesReady.filter { $0.value.store.store != nil }
    let readying = Task { @MainActor in _ = await store.dataRecords(ofTypes: [WKWebsiteDataTypeCookies]) }
    cookiesReady[key] = (WeakStore(store: store), readying)
    await readying.value
  }

  func websiteDataInventory(profile: ProfileKind) async -> WebsiteDataInventory {
    guard let store = existingStore(for: profile) else { return WebsiteDataInventory() }
    let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
    let rows = records.compactMap { record -> WebsiteDataRecord? in
      guard let site = Self.websiteDataSite(record) else { return nil }
      let names = [
        (WKWebsiteDataTypeCookies, "Cookies"),
        (WKWebsiteDataTypeLocalStorage, "Local Storage"),
        (WKWebsiteDataTypeIndexedDBDatabases, "IndexedDB"),
        (WKWebsiteDataTypeFetchCache, "Cache Storage"),
      ]
      var kinds = names.filter { record.dataTypes.contains($0.0) }.map { $0.1 }
      if !record.dataTypes.isSubset(of: Set(names.map { $0.0 })) { kinds.append("Site storage") }
      return WebsiteDataRecord(domain: site, kinds: kinds)
    }
    return WebsiteDataInventory(records: WebsiteDataCatalog.merged(rows))
  }

  @discardableResult
  func deleteWebsiteData(sites: [String], profile: ProfileKind) async -> WebsiteDataClearResult {
    guard !sites.isEmpty else { return .failed }
    guard let store = existingStore(for: profile) else { return .cleared }
    let wanted = Set(sites.map { $0.lowercased() })
    let types = WKWebsiteDataStore.allWebsiteDataTypes()
    let records = await store.dataRecords(ofTypes: types).filter { Self.websiteDataSite($0).map(wanted.contains) ?? false }
    guard !records.isEmpty else { return .cleared }
    await store.removeData(ofTypes: types, for: records)
    return .cleared
  }

  private static func websiteDataSite(_ record: WKWebsiteDataRecord) -> String? {
    // WebKit already groups its records by site. Match that key when deleting the records.
    return SiteMatching.normalizedHost(record.displayName).flatMap(PublicSuffixList.asciiHost)
  }

  func deleteProfileData(_ profile: ProfileKind) async {
    cancelDownloads(of: profile)
    forgetAutomaticDownloads(of: profile)
    storageAccess.forget(profile)
    for page in livePages where page.profile.isSameJar(as: profile) { page.close(force: true) }
    // A separate profile's extensions go with it, their WebKit data too.
    if #available(macOS 15.4, *), case .isolated = profile {
      let key = Self.extensionProfileKey(profile)
      // Its private pages run its extensions too: they close first, so nothing uses its host's storage after this.
      for page in livePages where Self.extensionProfileKey(page.profile) == key { page.close(force: true) }
      if let host = extensionHostObjects[key] as? WebKitExtensionHost {
        host.unloadAll()
        host.removeAllData()
      } else {
        WebKitExtensionHost.removeAllData(identifier: Self.extensionStorageIdentifier(dataRoot: dataRoot, account: account, profileKey: key))
      }
      extensionHostObjects[key] = nil
    }
    if case .incognito(let id, _) = profile {
      privateStores[id]?.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
      privateStores[id] = nil
      pools[WebKitNotifications.profileKey(profile)] = nil
      return
    }
    guard let id = storeIdentifier(for: profile) else { return }
    stores[id] = nil
    let open = folderStores[id]
    let deletion = storeLocation.deletion(for: id, made: storePlaces.removeValue(forKey: id))
    // WebKit's class-level store calls crash (in the completion's hop back to the main run loop) when they are the
    // process's first WebKit call: a relaunch with no WebKit page yet that deletes a profile. An API object first sets
    // WebKit up; an in-memory store writes nothing.
    _ = WKWebsiteDataStore.nonPersistent()
    let all = WKWebsiteDataStore.allWebsiteDataTypes()
    if let folder = deletion.folder {
      if let open, open.folder == folder {
        // Open this run: WebKit clears it (its session forgets it too) and may still write there, so the folder goes at
        // the next launch, before any store opens, unless the profile is used again first (it keeps this store). Marked
        // first, so a quit during the clear still has it removed.
        WebKitStoreLocation.markDeleted(folder)
        await open.store.removeData(ofTypes: all, modifiedSince: .distantPast)
      } else {
        // Not opened this run (the profile lock keeps other copies of the app out): nothing has it open.
        do { try FileManager.default.removeItem(at: folder) } catch { NSLog("Dew: WebKit store %@: folder not removed", id.uuidString) }
      }
    }
    guard deletion.identifierStore else { return }
    do { try await WKWebsiteDataStore.remove(forIdentifier: id) } catch {
      // Still in use (a page closing): its data goes at least.
      await WKWebsiteDataStore(forIdentifier: id).removeData(ofTypes: all, modifiedSince: .distantPast)
    }
  }

  // Content settings are Chromium's, which a WebKit page's prompts read (`siteDecisions`); `RoutingEngine` sends its
  // writes here too. A private profile's are kept here (Chromium has no context for a WebKit page's); for any profile a
  // lasting write ends an Allow for this visit, as Chrome's do (a site row's "Ask me first" doesn't, patch 0033).
  func setContentSetting(_ kind: ContentSettingKind, origin: URL, value: ContentSettingValue, profile: ProfileKind) {
    if profile.isIncognito { siteDecisions.set(kind, origin: origin, value: value, profile: profile) } else { siteDecisions.endOnce(kind, origin: origin, profile: profile) }
    if kind == .notifications { WebKitNotifications.shared.settingChanged(origin: origin, profile: profile) }
  }
  func clearContentSetting(_ kind: ContentSettingKind, origin: URL, ifCurrently value: ContentSettingValue, profile: ProfileKind) {
    if profile.isIncognito, siteDecisions.keptValue(kind, origin: origin, profile: profile) == value {
      siteDecisions.set(kind, origin: origin, value: .default, profile: profile)
    }
    if kind == .notifications { WebKitNotifications.shared.settingChanged(origin: origin, profile: profile) }
  }
  func reconcileContentSetting(_ kind: ContentSettingKind, origin: URL, value: ContentSettingValue, profile: ProfileKind) {
    if kind == .notifications { WebKitNotifications.shared.settingChanged(origin: origin, profile: profile) }
    if value == .ask || value == .default, siteDecisions.isAllowedOnce(kind, origin: origin, profile: profile) { return }
    guard profile.isIncognito else { siteDecisions.endOnce(kind, origin: origin, profile: profile); return }
    guard siteDecisions.keptValue(kind, origin: origin, profile: profile) != value else { return }
    siteDecisions.set(kind, origin: origin, value: value, profile: profile)
  }
  func contentSetting(_ kind: ContentSettingKind, origin: URL, profile: ProfileKind) -> ContentSettingValue {
    profile.isIncognito ? siteDecisions.value(kind, origin: origin, profile: profile) : .default
  }
  func contentSettingIsAllowedOnce(_ kind: ContentSettingKind, origin: URL, profile: ProfileKind) -> Bool {
    siteDecisions.isAllowedOnce(kind, origin: origin, profile: profile)
  }
  func setDefaultContentSetting(_ kind: ContentSettingKind, value: ContentSettingValue) {
    if kind == .notifications { WebKitNotifications.shared.defaultChanged() }
  }

  func setColorScheme(_ scheme: BrowserColorScheme) {
    colorScheme = scheme
    for page in livePages { page.applyColorScheme(scheme) }
  }

  func closeAccountProfiles() async {
    cancelDownloads()
    forgetAutomaticDownloads(of: nil)
    for page in livePages { page.close(force: true) }
    // The account's extension storage is its own: the next account's first page makes its hosts.
    if #available(macOS 15.4, *) { for host in extensionHosts { host.unloadAll() } }
    extensionHostObjects = [:]
    WebKitNotifications.shared.accountClosed()
    privateStores.removeAll()
    stores.removeAll()
  }

  func openProfiles(ofAccount account: String) {
    self.account = account
    storageAccess = makeStorageAccess()
  }

  func shutdown() async {
    for page in livePages { page.close(force: true) }
  }
}

// MARK: Extensions (Chromium's, on WebKit pages)

extension WebKitBrowserEngine {
  /// Chromium's extensions, whose page side WebKit pages run (their grants are kept there).
  var chromiumExtensions: (any ExtensionsController)? { chromium?.extensions }
  /// This data folder's extension clones (`WebKitExtensionClone.root`), a folder per Chromium profile in it.
  var extensionCloneRoot: URL { WebKitExtensionClone.root(dataRoot: dataRoot) }

  /// Chromium, where a WebKit page's stand-in is made (`WebKitExtensionBridge`).
  var chromiumEngine: (any BrowserEngine)? { chromium }

  /// The hosts made so far.
  @available(macOS 15.4, *)
  var extensionHosts: [WebKitExtensionHost] { extensionHostObjects.values.compactMap { $0 as? WebKitExtensionHost } }

  /// The Chromium profile whose extensions a page of `profile` runs: its own, or a private page's parent's (Chromium's
  /// incognito runs its parent's extensions, those allowed in incognito: `WebKitExtensionSource.incognito`).
  static func extensionProfile(of profile: ProfileKind) -> ProfileKind {
    guard case .incognito(_, let parent) = profile else { return profile }
    return parent.map { .isolated(id: $0) } ?? .shared
  }

  static func extensionProfileKey(_ profile: ProfileKind) -> String {
    switch extensionProfile(of: profile) {
    case .isolated(let id): return "isolated:\(id)"
    default: return "shared"
    }
  }

  /// The host for `profile`'s pages, made (and its first sync started) the first time; nil without Chromium or its
  /// extension bridge (patch 0077: one extension, Chromium's; without it WebKit pages run no extensions).
  @available(macOS 15.4, *)
  func extensionHost(for profile: ProfileKind) -> WebKitExtensionHost? {
    guard chromium != nil, WebKitExtensionBridge.shared.isAvailable else { return nil }
    let key = Self.extensionProfileKey(profile)
    if let host = extensionHostObjects[key] as? WebKitExtensionHost { return host }
    let owner = Self.extensionProfile(of: profile)
    let host = WebKitExtensionHost(profile: owner,
                                   identifier: Self.extensionStorageIdentifier(dataRoot: dataRoot, account: account, profileKey: key),
                                   store: store(for: owner), pool: processPool(for: owner), cloneRoot: WebKitExtensionClone.root(dataRoot: dataRoot, profileKey: key))
    extensionHostObjects[key] = host
    observeExtensionChanges()
    // Reading Chromium's list and the first sync: what the profile's first page waits for.
    host.firstLoad = Task { @MainActor [weak self, weak host] in
      guard let self, let host, let extensions = self.chromium?.extensions else { return }
      await self.sync(host, using: extensions)
    }
    return host
  }

  /// `host` follows `extensions`' list: nothing at all while that list isn't current (a failed listing is empty, and
  /// read as one it would unload every extension and take its data as uninstalled).
  @available(macOS 15.4, *)
  func sync(_ host: WebKitExtensionHost, using extensions: any ExtensionsController) async {
    guard let sources = await Self.extensionSources(for: host.profile, using: extensions), extensions.isInstalledListCurrent else { return }
    await host.sync(sources, installed: Set(extensions.installed.map(\.id)))
    // Clones no host loads (an update's old version, an uninstalled or turned-off extension's) go: their hard links
    // would keep files Chromium removed.
    WebKitExtensionClone.pruneProfiles(keeping: extensionHosts.reduce(into: Set<URL>()) { $0.formUnion($1.clonesInUse) },
                                       base: extensionCloneRoot)
  }

  /// A separate profile's host with no page left goes (its extensions unloaded): the next page makes it again. The shared
  /// profile's stays.
  @available(macOS 15.4, *)
  func releaseIdleExtensionHosts() {
    for (key, object) in extensionHostObjects where key != "shared" {
      guard let host = object as? WebKitExtensionHost, host.pages.isEmpty, host.hasSynced else { continue }
      host.unloadAll()
      extensionHostObjects[key] = nil
    }
  }

  /// The extensions' storage: this data folder's, account's and profile's (a test run's or a dev copy's isn't the
  /// person's). The shared profile's key is the proof's, so a copy that ran it keeps that storage.
  static func extensionStorageIdentifier(dataRoot: String, account: String?, profileKey: String = "shared") -> UUID {
    let profilePart = profileKey == "shared" ? "" : "|\(profileKey)"
    var bytes = Array(SHA256.hash(data: Data("dew-webkit-extensions|\(dataRoot)|\(account ?? "")\(profilePart)".utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10],
                       bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }

  /// Chromium's extensions changed (`Notification.Name.chromiumExtensionsChanged`): every host follows.
  private func observeExtensionChanges() {
    guard extensionsObserver == nil else { return }
    extensionsObserver = NotificationCenter.default.addObserver(forName: .chromiumExtensionsChanged, object: nil,
                                                                queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        Task { @MainActor [weak self] in
          guard let self, !self.holdsExtensionChanges else { return }
          await self.syncExtensions()
        }
      }
    }
  }

  /// Loads into each host what its profile has on in Chromium, and unloads what it no longer has. `extensions`: Chromium's
  /// (the E2E passes another).
  func syncExtensions(using extensions: (any ExtensionsController)? = nil) async {
    guard #available(macOS 15.4, *), let extensions = extensions ?? chromium?.extensions else { return }
    for host in extensionHosts { await sync(host, using: extensions) }
  }

  /// `profile`'s extensions that are on in Chromium (the shared profile's list; a separate profile's set, as Chromium
  /// has it: `ExtensionsController.isolatedProfileExtensions`), with the folders Chromium runs them from, what it
  /// granted them and whether they may run in incognito there. A separate profile's grants aren't in Chromium's listing
  /// (it's the shared profile's): there each gets what a new install has; its folder is the shared copy's, which
  /// Chromium's separate profiles run too.
  func chromiumExtensionSources(for profile: ProfileKind) async -> [WebKitExtensionSource] {
    guard let extensions = chromium?.extensions else { return [] }
    return await Self.extensionSources(for: profile, using: extensions) ?? []
  }

  /// `chromiumExtensionSources` from `extensions`; nil while its list isn't current (after a refresh).
  static func extensionSources(for profile: ProfileKind, using extensions: any ExtensionsController) async -> [WebKitExtensionSource]? {
    if !extensions.isInstalledListCurrent { await extensions.refresh() }
    guard extensions.isInstalledListCurrent else { return nil }
    return runnable(extensions.installed, in: profile, isolatedSet: { extensions.isolatedProfileExtensions?($0) }).compactMap { info in
      extensions.installedFolder(of: info.id).map {
        WebKitExtensionSource(id: info.id, version: info.version, folder: $0,
                              grants: Self.extensionGrants(of: info, in: profile),
                              incognito: extensions.allowedInIncognito(info.id, profile: profile))
      }
    }
  }

  /// Which of Chromium's `listed` extensions run on `profile`'s WebKit pages: the shared profile's that are on; a separate
  /// profile's set (`isolatedSet`, Dew's scopes), without an update waiting for the person's OK (`needsPermissionApproval`:
  /// the listing has its new version, which Chromium's separate copy doesn't run until it's accepted). One entry per id,
  /// Chromium's first (as Dew's own list reads it).
  static func runnable(_ listed: [ExtensionInfo], in profile: ProfileKind, isolatedSet: (String) -> Set<String>?) -> [ExtensionInfo] {
    var seen = Set<String>()
    let unique = listed.filter { seen.insert($0.id).inserted }
    if case .isolated(let id) = profile, let set = isolatedSet(id) {
      return unique.filter { set.contains($0.id) && !$0.needsPermissionApproval }
    }
    return unique.filter(\.isEnabled)
  }

  /// What `info`'s WebKit copy in `profile` is granted: Chromium's grants in the shared profile (none while Chromium can't
  /// say), a new install's in a separate one.
  static func extensionGrants(of info: ExtensionInfo, in profile: ProfileKind) -> WebKitExtensionSource.Grants {
    if case .isolated = extensionProfile(of: profile) { return .atInstall }
    return info.permissionsKnown ? .chromium(permissions: info.apiPermissions, hosts: info.hostPermissions) : .unknown
  }
}

/// A WebKit page has no extensions (they're Chromium's).
@MainActor
final class WebKitNoExtensions: ExtensionsController {
  struct Unsupported: Error, CustomStringConvertible { var description: String { "WebKit pages have no extensions" } }
  var installed: [ExtensionInfo] { [] }
  var onChange: (@MainActor () -> Void)?
  var onInstallRequest: (@MainActor (any ExtensionInstallRequest) -> Void)?
  var webStoreURL: URL { URL(string: "https://chromewebstore.google.com/")! }
  func refresh() async {}
  func setEnabled(_ id: String, enabled: Bool) async throws { throw Unsupported() }
  func acceptNewPermissions(_ id: String, version: String?) async throws { throw Unsupported() }
  func uninstall(_ id: String) async throws { throw Unsupported() }
  func loadUnpacked(at url: URL) async throws -> String { throw Unsupported() }
  func actionState(_ id: String, for tab: any BrowserHandle) -> ExtensionActionState? { nil }
  func openAction(_ id: String, for tab: any BrowserHandle, presentation: ExtensionPopupPresentation) async throws -> (any BrowserHandle)? {
    throw Unsupported()
  }
}

extension WebKitBrowserEngine: PasskeyStoreEngine {
  var passkeyStoreAvailable: Bool { true }
  func installPasskeyStore(_ store: (any PasskeyStoreHost)?) {
    guard store !== passkeyStore else { return }
    passkeyStore = store
    rebuildPageScripts()
  }
}

/// A store's `WKHTTPCookieStoreObserver`: WebKit calls it on the main thread.
private final class CookieChangeRelay: NSObject, WKHTTPCookieStoreObserver {
  private let changed: @MainActor () -> Void
  init(_ changed: @escaping @MainActor () -> Void) { self.changed = changed }
  func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
    if Thread.isMainThread { MainActor.assumeIsolated { changed() } } else { Task { @MainActor in changed() } }
  }
}
