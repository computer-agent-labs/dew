import AppKit
import DewCore
import DewEngine
import WebKit

/// One extension, Chromium's, for WebKit pages: the router between a WebKit page's content scripts (Dew's shim,
/// `WebKitExtensionShim`, in each extension's world) and the extension's Chromium copy (Chromium patch 0077,
/// `DewExtensionBridge`).
///
/// Each WebKit page has a **stand-in**: a hidden Chromium page in the page's Chromium profile, kept at the page's address
/// as a placeholder (`loadPlaceholder`, nothing fetched) with its title, which the extension sees as the page's tab. What
/// a content script says goes in as from the stand-in (its top frame, or the WebKit frame it names); what the extension
/// sends the stand-in (`tabs.sendMessage`, `tabs.connect`, `scripting`, `captureVisibleTab`) comes here and is done on
/// the page; a storage change the page's content scripts may see is told to them.
///
/// A page has a stand-in only while an extension it runs (`WebKitExtensionHost.applicable`) is loaded, or for a click on
/// an extension's button over it. Only when the engine has the patch (`isAvailable`): without it WebKit pages run no
/// extensions.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionBridge: NSObject, WKScriptMessageHandlerWithReply {
  static let shared = WebKitExtensionBridge()

  static let handlerName = "dewExtension"

  var isAvailable: Bool { DewExtensionBridge.available && !Self.disabledByEnvironment }
  /// Off for A/B checks: WebKit pages run no extensions.
  static let disabledByEnvironment = ProcessInfo.processInfo.environment["DEW_WEBKIT_EXTENSION_BRIDGE_OFF"] == "1"

  /// Extensions the bridge can't serve: they run on Chromium pages only (no copy on WebKit pages). Ids only, empty
  /// until a real-extension check finds one.
  static let notOnWebKitPages: Set<String> = []

  // MARK: Stand-ins

  @MainActor final class Frame {
    let token: String
    let frameID: Int
    /// The WebKit frame it's in (`frameKey`): each extension's content scripts in one frame have tokens of their own.
    let webKitFrame: AnyHashable
    var info: WKFrameInfo
    var url: String
    var origin: String
    var parentTop: Bool
    /// Extensions whose content scripts said hello in this document.
    var extensions: Set<String> = []
    init(token: String, frameID: Int, webKitFrame: AnyHashable, info: WKFrameInfo, url: String, origin: String, parentTop: Bool) {
      self.token = token
      self.frameID = frameID
      self.webKitFrame = webKitFrame
      self.info = info
      self.url = url
      self.origin = origin
      self.parentTop = parentTop
    }
  }

  @MainActor final class StandIn {
    weak var page: WebKitBrowserHandle?
    let handle: any BrowserHandle
    let profile: ProfileKind
    var browserID: Int { handle.id.rawValue }
    var ready = false
    var pendingPlaceholder: (URL, String)?
    var frames: [String: Frame] = [:]
    /// Each WebKit frame's id (`frameKey`), the same for every extension's content scripts there.
    var frameIDs: [AnyHashable: Int] = [:]
    var nextFrameID = 1
    /// The folder of the Chromium profile whose extensions the page runs (a private page's: its parent's), as Chromium
    /// names it in a storage change; nil until it's known, when no change is told to the page.
    var profileFolder: String?
    /// When its current document began (it was asked for, or its placeholder for the page's new document was): in
    /// the seconds after, a call that fails is tried again (`retrying`): the extension may not be in its profile yet (a
    /// separate profile opened with the page installs it a moment later), and no channel opens while the placeholder
    /// loads (patch 0077).
    var documentStarted = Date()
    /// Calls that came before it could take them (its browser not made yet), in order: run once it's ready, answered
    /// with an error if it never is.
    var waiting: [(run: @MainActor () -> Void, fail: @MainActor () -> Void)] = []
    /// Ports the page opened whose channel is still being made (`retrying`): the page's messages on them, in order.
    var opening: [String: [[String: Any]]] = [:]
    /// The page's documents as placeholders started (`placeholder`), counted, and each extension's top document as the
    /// bridge serves it (its shim's token in that extension's world) with the count it was taken at. A new top document
    /// is taken only once the placeholder for it has started: WebKit doesn't order `didCommit` against a page's script
    /// messages, and until then the stand-in is still the old document.
    var documentGeneration = 0
    var tops: [String: (token: String, generation: Int)] = [:]
    /// The new document's address can't be stood in for (not http or https): its calls are refused.
    var unserved = false
    /// Top documents the page has left: what they still send is refused, unless one comes back (the back-forward cache)
    /// and takes a new placeholder.
    var retiredTops: [String] = []
    /// Messages of a new top document that came before its placeholder started: run once it has, refused if the page
    /// goes first.
    var heldForDocument: [(run: @MainActor () -> Void, fail: @MainActor () -> Void)] = []
    /// A placeholder load under way (`open` is refused until Chromium says it's done: `placeholderReady`), and what
    /// waits for it.
    var placeholderLoading = false
    var placeholderWaiters: [@MainActor () -> Void] = []
    /// Its handle's delegate (`StandInDelegate`), kept here (a handle's delegate is weak).
    var delegate: StandInDelegate?
    init(page: WebKitBrowserHandle, handle: any BrowserHandle, profile: ProfileKind) {
      self.page = page
      self.handle = handle
      self.profile = profile
    }
  }

  private var standIns: [ObjectIdentifier: StandIn] = [:]

  /// What Chromium asks of a stand-in as of any Chromium page (`tabs.remove` closes it, `tabs.update({active})` and
  /// `windows.update({focused})` ask for it in front): asked of its WebKit page instead.
  @MainActor final class StandInDelegate: BrowserHandleDelegate {
    weak var page: WebKitBrowserHandle?
    init(page: WebKitBrowserHandle) { self.page = page }
    func browserDidRequestClose(_ browser: any BrowserHandle) {
      guard let page else { return }
      page.delegate?.browserDidRequestClose(page)
    }
    func browser(_ browser: any BrowserHandle, requestsActivation reason: ActivationReason) {
      guard let page else { return }
      page.delegate?.browser(page, requestsActivation: .extensionRequest)
    }
  }

  /// A tab call on a WebKit page's stand-in, done as Dew does it to the page (its tab's address, history, engine):
  /// `tabs.update`'s url and muted, `reload`, `goBack`, `goForward`, `duplicate`.
  enum PageCall {
    case navigate(URL)
    case reload(ignoringCache: Bool)
    case goBack
    case goForward
    case duplicate
    case mute(Bool)
  }

  /// Each window's handler of page calls (the app adds them): true from the one that has the page.
  var pageCallHandlers: [@MainActor (WebKitBrowserHandle, PageCall) -> Bool] = []

  private func perform(_ call: PageCall, on page: WebKitBrowserHandle) -> Bool {
    pageCallHandlers.contains { $0(page, call) }
  }
  private var started = false

  /// Extensions loaded for WebKit pages (their clone folders: what `removeCSS` from a file reads).
  private(set) var cloneFolders: [String: URL] = [:]

  func start() {
    guard !started, isAvailable else { return }
    started = true
    DewExtensionBridge.setEventHandler { [weak self] event in
      MainActor.assumeIsolated { self?.event(event as? [String: Any] ?? [:]) }
    }
  }

  /// A WebKit page runs `extensions` (WebKit's copies loaded for it, `WebKitExtensionHost.applicable`): the reply handler
  /// in each one's world, and its stand-in, made the first time it runs one.
  func serve(_ page: WebKitBrowserHandle, extensions: [String]) {
    guard isAvailable else { return }
    for id in extensions { addHandler(id, to: page) }
    if !extensions.isEmpty { _ = makeStandIn(for: page) }
  }

  /// `page`'s stand-in, made in Chromium (hidden) and marked before its first document if it has none. A page already
  /// showing a document (an extension loaded while it was open) gets its placeholder at once.
  private func makeStandIn(for page: WebKitBrowserHandle) -> StandIn? {
    if let standIn = standIns[ObjectIdentifier(page)] { return standIn }
    guard isAvailable, let chromium = page.engine?.chromiumEngine else { return nil }
    start()
    let profile = page.profile
    let handle = chromium.createBrowser(BrowserConfig(initialURL: nil, profile: profile, startsHidden: true))
    let standIn = StandIn(page: page, handle: handle, profile: profile)
    standIn.delegate = StandInDelegate(page: page)
    handle.delegate = standIn.delegate
    standIns[ObjectIdentifier(page)] = standIn
    if let url = page.webView.url { placeholder(standIn, url, page.webView.title ?? "") }
    Task { @MainActor [weak self, weak standIn] in
      // The stand-in's CEF browser comes a moment after it's asked for.
      for _ in 0..<200 {
        guard let standIn else { return }
        if standIn.browserID > 0 { break }
        try? await Task.sleep(for: .milliseconds(25))
      }
      guard let self, let standIn else { return }
      guard standIn.browserID > 0, DewExtensionBridge.setStandIn(true, browser: standIn.browserID) else {
        let waiting = standIn.waiting
        standIn.waiting = []
        for call in waiting { call.fail() }
        return
      }
      standIn.ready = true
      // Its page is the one in front (it was shown before its stand-in was made): the stand-in takes its place for
      // extensions as the current window's active tab.
      if let page = standIn.page, PageActivation.last === page { standIn.handle.activateForExtensions() }
      // The page's document committed before its stand-in was made: its placeholder now, before any of its calls.
      if let (url, title) = standIn.pendingPlaceholder {
        standIn.pendingPlaceholder = nil
        self.placeholder(standIn, url, title)
      }
      let waiting = standIn.waiting
      standIn.waiting = []
      for call in waiting { call.run() }
      if page.state.isMuted { standIn.handle.setAudioMuted(true) }
      // Storage changes are Chromium's for the profile whose extensions the page runs (a private page's parent's).
      let owner = WebKitBrowserEngine.extensionProfile(of: profile)
      if let folder = await chromium.extensions.profileFolder(for: owner) { standIn.profileFolder = Self.folderKey(folder.path) }
    }
    return standIn
  }

  /// The Chromium tab a click on extension `id`'s button over `tab` acts on: a WebKit page's stand-in, made for the click
  /// if the page has none (a private page runs no extension until one is allowed in incognito, which the click does:
  /// Chromium allows it on a private page's click, and the page loads again once WebKit's copy may run there,
  /// `accessGranted`); nil for any other page.
  func clickTarget(for tab: any BrowserHandle, extension id: String) async -> (any BrowserHandle)? {
    guard isAvailable, !Self.notOnWebKitPages.contains(id), let page = tab as? WebKitBrowserHandle,
          let standIn = makeStandIn(for: page) else { return nil }
    if page.profile.isIncognito { reloadWhenAllowed[ObjectIdentifier(page)] = (id, Date()) }
    for _ in 0..<200 where !standIn.ready && standIns[ObjectIdentifier(page)] === standIn {
      try? await Task.sleep(for: .milliseconds(25))
    }
    return standIn.ready ? standIn.handle : nil
  }

  /// Private pages a click on an extension's button asked to run it (`clickTarget`), with when.
  private var reloadWhenAllowed: [ObjectIdentifier: (id: String, at: Date)] = [:]

  /// Extension `id` may now run on private pages (WebKit's copy allowed in incognito): a private page whose click on its
  /// button asked for it in the last half minute loads again, so its content scripts run there (Chromium's click reloads
  /// the page it was on, as Chrome injects them only into pages loaded after).
  func accessGranted(_ id: String, on pages: [WebKitBrowserHandle]) {
    for page in pages where page.profile.isIncognito {
      let key = ObjectIdentifier(page)
      guard let asked = reloadWhenAllowed[key], asked.id == id else { continue }
      reloadWhenAllowed[key] = nil
      if Date().timeIntervalSince(asked.at) < 30 { page.reload(ignoringCache: false) }
    }
  }

  func extensionUnloaded(_ id: String, on pages: [WebKitBrowserHandle]) {
    cloneFolders[id] = nil
    withdraw(id, from: pages)
  }

  /// `pages` no longer run extension `id` (unloaded, or no longer allowed on private pages): its handler goes.
  func withdraw(_ id: String, from pages: [WebKitBrowserHandle]) {
    for page in pages where handlers[ObjectIdentifier(page)]?.remove(id) != nil {
      page.webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.world(id))
      // Its content scripts there are gone: the top document it served is forgotten, so when it's back (WebKit runs its
      // content scripts again in the open document) that document is its served one, and the next document the page's own.
      // Kept, it would read as the page's older document: held, then claiming the page's next document as its own, and
      // that document's calls held for good.
      if let standIn = standIns[ObjectIdentifier(page)], let old = standIn.tops.removeValue(forKey: id) {
        standIn.retiredTops.append(old.token)
        if standIn.retiredTops.count > 64 { standIn.retiredTops.removeFirst() }
      }
    }
  }

  /// The extensions each page has the reply handler for.
  private var handlers: [ObjectIdentifier: Set<String>] = [:]

  /// Extension `id`'s clone folder (what `removeCSS` from a file reads).
  func extensionLoaded(_ id: String, folder: URL) { cloneFolders[id] = folder }

  private func addHandler(_ id: String, to page: WebKitBrowserHandle) {
    guard handlers[ObjectIdentifier(page), default: []].insert(id).inserted else { return }
    let controller = page.webView.configuration.userContentController
    controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.world(id))
    controller.addScriptMessageHandler(self, contentWorld: Self.world(id), name: Self.handlerName)
  }

  /// The extension's content-script world (WebKit's name for it: `WebExtension-<id>`).
  static func world(_ id: String) -> WKContentWorld { WKContentWorld.world(name: "WebExtension-\(id)") }

  /// The page's main document changed (or its title): the stand-in follows.
  func pageChanged(_ page: WebKitBrowserHandle, newDocument: Bool) {
    guard let standIn = standIns[ObjectIdentifier(page)], let url = page.webView.url else { return }
    let title = page.webView.title ?? ""
    if newDocument {
      standIn.frames.removeAll()
      standIn.frameIDs.removeAll()
      standIn.nextFrameID = 1
      placeholder(standIn, url, title)
    } else if standIn.ready {
      // Same document (a title, or the address by the History API): the placeholder follows without loading again.
      let script = "document.title = \(Self.jsonString(title)); try { if (location.href !== \(Self.jsonString(url.absoluteString))) "
        + "history.replaceState(null, '', \(Self.jsonString(url.absoluteString))); } catch (e) {} true"
      let handle = standIn.handle
      Task { @MainActor in _ = try? await handle.evaluateJavaScript(script) }
    }
  }

  /// The page's new document (`didCommit`; never a same-document navigation): the stand-in loads its placeholder, then
  /// the new document's held messages go.
  private func placeholder(_ standIn: StandIn, _ url: URL, _ title: String) {
    guard standIn.ready else {
      standIn.pendingPlaceholder = (url, title)
      return
    }
    let served = (url.scheme == "http" || url.scheme == "https")
      && DewExtensionBridge.loadPlaceholder(inBrowser: standIn.browserID, url: url, title: title)
    standIn.unserved = !served
    standIn.placeholderLoading = served
    if served {
      // Chromium always says when it's done; should it not, what waits goes on after the retry window.
      let generation = standIn.documentGeneration + 1
      Task { @MainActor [weak self, weak standIn] in
        try? await Task.sleep(for: .seconds(Self.startupRetry.window))
        guard let self, let standIn, standIn.documentGeneration == generation, standIn.placeholderLoading else { return }
        self.placeholderReady(["browserId": NSNumber(value: standIn.browserID)])
      }
    }
    standIn.documentStarted = Date()
    standIn.documentGeneration += 1
    let held = standIn.heldForDocument
    standIn.heldForDocument = []
    for call in held { call.run() }
  }

  /// A tab call an extension aimed at a stand-in (patch 0077's `tabCall`), done to its WebKit page as Chromium does it to
  /// a page: `tabs.update`'s url and active, `reload`, `goBack`, `goForward`, `duplicate` (whose new tab is the copy's
  /// stand-in).
  /// Tab calls as they came, by kind (a failing test's log).
  private(set) var tabCallCounts: [String: Int] = [:]

  private func tabCall(_ event: [String: Any]) {
    tabCallCounts[event["call"] as? String ?? "?", default: 0] += 1
    // An activation or a mute has no request (it needs no answer).
    if event["call"] as? String == "activate" || event["call"] as? String == "mute" {
      if let browser = (event["browserId"] as? NSNumber)?.intValue,
         let page = standIns.values.first(where: { $0.browserID == browser })?.page {
        if event["call"] as? String == "mute" {
          _ = perform(.mute(event["muted"] as? Bool == true), on: page)
        } else {
          page.delegate?.browser(page, requestsActivation: .extensionRequest)
        }
      }
      return
    }
    guard let request = (event["request"] as? NSNumber)?.intValue else { return }
    let answer: @MainActor (String?, Int) -> Void = { DewExtensionBridge.answerTabCall(request, error: $0, madeBrowser: $1) }
    guard let browser = (event["browserId"] as? NSNumber)?.intValue,
          let standIn = standIns.values.first(where: { $0.browserID == browser }), let page = standIn.page else {
      return answer("The page isn't available.", 0)
    }
    switch event["call"] as? String {
    case "navigate":
      // Any address Dew can open in the tab: Dew's routing gives it its engine (an extension's own page or a browser page
      // goes to Chromium, as a person's would). A javascript: address isn't a navigation.
      guard let url = (event["url"] as? String).flatMap(URL.init(string:)), url.scheme?.lowercased() != "javascript" else {
        return answer("Cannot navigate this tab to \(event["url"] as? String ?? "that address").", 0)
      }
      answer(perform(.navigate(url), on: page) ? nil : "Cannot navigate this tab.", 0)
    case "reload":
      answer(perform(.reload(ignoringCache: event["bypassCache"] as? Bool == true), on: page) ? nil : "Cannot reload this tab.", 0)
    case "goBack":
      guard page.webView.canGoBack else { return answer("Cannot find a next page in history.", 0) }
      answer(perform(.goBack, on: page) ? nil : "Cannot find a next page in history.", 0)
    case "goForward":
      guard page.webView.canGoForward else { return answer("Cannot find a next page in history.", 0) }
      answer(perform(.goForward, on: page) ? nil : "Cannot find a next page in history.", 0)
    case "duplicate":
      let before = Set(standIns.values.map { ObjectIdentifier($0) })
      let address = page.webView.url
      guard perform(.duplicate, on: page) else { return answer("Cannot duplicate this tab.", 0) }
      // The copy is a page of its own, with a stand-in of its own (made, marked, at the page's address): that is the
      // call's new tab.
      Task { @MainActor [weak self, weak page] in
        for _ in 0..<200 {
          if let self, let made = self.standIns.values.first(where: { standIn in
            !before.contains(ObjectIdentifier(standIn)) && standIn.page !== page && standIn.ready && standIn.browserID > 0
              && standIn.page?.webView.url?.absoluteString == address?.absoluteString
          }) {
            return answer(nil, made.browserID)
          }
          try? await Task.sleep(for: .milliseconds(50))
        }
        answer("Cannot duplicate this tab.", 0)
      }
    default:
      answer("Unknown tab call.", 0)
    }
  }

  /// Chromium's placeholder load finished (`placeholderReady`): what waited for it is tried again.
  private func placeholderReady(_ event: [String: Any]) {
    guard let browser = (event["browserId"] as? NSNumber)?.intValue,
          let standIn = standIns.values.first(where: { $0.browserID == browser }) else { return }
    standIn.placeholderLoading = false
    let waiters = standIn.placeholderWaiters
    standIn.placeholderWaiters = []
    for waiter in waiters { waiter() }
  }

  /// `page` is now the one in front: its stand-in, once ready, is Chrome's last-active browser (extensions' current window
  /// and active tab, as for a Chromium page in front). A stand-in made later takes it then (`ready`).
  func pageActivated(_ page: WebKitBrowserHandle) {
    guard let standIn = standIns[ObjectIdentifier(page)], standIn.ready else { return }
    standIn.handle.activateForExtensions()
  }

  func pageClosed(_ page: WebKitBrowserHandle) {
    handlers[ObjectIdentifier(page)] = nil
    guard let standIn = standIns.removeValue(forKey: ObjectIdentifier(page)) else { return }
    let waiting = standIn.waiting + standIn.heldForDocument
    standIn.waiting = []
    standIn.heldForDocument = []
    for call in waiting { call.fail() }
    standIn.opening = [:]
    let waiters = standIn.placeholderWaiters
    standIn.placeholderWaiters = []
    for waiter in waiters { waiter() }
    reloadWhenAllowed[ObjectIdentifier(page)] = nil
    for (key, route) in routes where route.standIn === standIn {
      DewExtensionBridge.closePort(key, error: nil)
      routes[key] = nil
      if route.pageKey != key { pageKeys[route.pageKey] = nil }
    }
    if standIn.browserID > 0 { DewExtensionBridge.setStandIn(false, browser: standIn.browserID) }
    standIn.handle.close(force: true)
  }

  /// `page` muted or unmuted (Dew's sound button, or an extension's `tabs.update`): its stand-in follows, so the tab's
  /// `mutedInfo` is the page's.
  func pageMuted(_ page: WebKitBrowserHandle, _ muted: Bool) {
    guard let standIn = standIns[ObjectIdentifier(page)], standIn.ready else { return }
    standIn.handle.setAudioMuted(muted)
  }

  /// How many pages have a stand-in (a test's count).
  var standInCount: Int { standIns.count }

  /// The stand-in of `page` (the popup's "current tab", the toolbar's state).
  func standIn(for page: WebKitBrowserHandle) -> (any BrowserHandle)? { standIns[ObjectIdentifier(page)]?.handle }

  /// The Chromium tab extension `id` acts on for `tab`: a WebKit page's stand-in when the bridge serves `id` there (the
  /// toolbar's state and badge for the page, its click, its popup's current tab); nil for any other page.
  func chromiumTab(for tab: any BrowserHandle, extension id: String) -> (any BrowserHandle)? {
    guard isAvailable, !Self.notOnWebKitPages.contains(id), let page = tab as? WebKitBrowserHandle else { return nil }
    return standIn(for: page)
  }

  /// The stand-in's state for `page`, in a line (a failing test's log): documents, served tops, held calls.
  func debugState(for page: WebKitBrowserHandle) -> String {
    guard let standIn = standIns[ObjectIdentifier(page)] else { return "no stand-in" }
    let tops = standIn.tops.map { "\($0.key.prefix(6)):\($0.value.token.prefix(6))@\($0.value.generation)" }
    return "generation \(standIn.documentGeneration), tops \(tops), held \(standIn.heldForDocument.count), waiting "
      + "\(standIn.waiting.count), placeholder loading \(standIn.placeholderLoading) (\(standIn.placeholderWaiters.count) wait), "
      + "unserved \(standIn.unserved), at \(standIn.handle.state.url?.absoluteString ?? "-"), tab calls \(tabCallCounts)"
  }

  /// The WebKit page `handle` stands in for (`chrome.action.openPopup()` names the stand-in).
  func page(standingIn handle: any BrowserHandle) -> WebKitBrowserHandle? {
    standIns.values.first { $0.handle === handle }?.page
  }

  // MARK: Ports

  /// A channel's page side: where its messages go.
  @MainActor final class Route {
    let standIn: StandIn
    let extensionID: String
    /// The page's key for it (a port the page opened), or nil (the bridge's key, which the page uses).
    let pageKey: String
    /// The frames its messages go to (one for a port the page opened; those addressed for one the extension opened),
    /// while each still has it open: the channel closes when the last does (as Chrome keeps a channel to several frames
    /// until every one is done).
    var frames: [String]
    /// A one-time message the extension sent (`tabs.sendMessage`): the first frame's answer is the answer, and closes it.
    var oneTime = false
    /// A one-time message the page sent, waiting for its answer.
    var reply: (@MainActor (Any?, String?) -> Void)?
    /// What's told to its frames, in order (its connect first, then its messages).
    private var queue: Task<Void, Never>?
    init(standIn: StandIn, extensionID: String, pageKey: String, frames: [String]) {
      self.standIn = standIn
      self.extensionID = extensionID
      self.pageKey = pageKey
      self.frames = frames
    }
    func enqueue(_ work: @escaping @MainActor () async -> Void) {
      let previous = queue
      queue = Task { @MainActor in
        await previous?.value
        await work()
      }
    }
  }

  /// By the bridge's port key.
  private var routes: [String: Route] = [:]
  /// A page's port key to the bridge's.
  private var pageKeys: [String: String] = [:]

  // MARK: From pages

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                             replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
    let worldName = message.world.name ?? ""
    guard worldName.hasPrefix("WebExtension-"), let body = message.body as? [String: Any], let op = body["op"] as? String,
          let token = body["frame"] as? String,
          let standIn = standIns.values.first(where: { $0.page?.webView === message.webView }) else {
      return replyHandler(nil, "This page isn't connected to its extensions.")
    }
    let extensionID = String(worldName.dropFirst("WebExtension-".count))
    // A top document the bridge doesn't serve yet: the page's new one, taken once its placeholder has started (held till
    // then); one the page has left is refused.
    // A top document that isn't the one served: taken by a placeholder started since the served one was (the page's new
    // document, or one back from WebKit's back-forward cache with its old token); without one, a new document waits for
    // it and one the page has left is refused.
    if message.frameInfo.isMainFrame, token != standIn.tops[extensionID]?.token {
      let unclaimed = standIn.documentGeneration > (standIn.tops[extensionID]?.generation ?? 0)
      if !unclaimed, standIn.retiredTops.contains(token) { return replyHandler(nil, "The page went to another document.") }
      guard unclaimed else {
        standIn.heldForDocument.append((run: { [weak self] in
          guard let self else { return replyHandler(nil, "This page isn't connected to its extensions.") }
          self.userContentController(controller, didReceive: message, replyHandler: replyHandler)
        }, fail: { replyHandler(nil, "This page isn't connected to its extensions.") }))
        return
      }
      if let old = standIn.tops[extensionID]?.token {
        standIn.retiredTops.append(old)
        if standIn.retiredTops.count > 64 { standIn.retiredTops.removeFirst() }
      }
      standIn.retiredTops.removeAll { $0 == token }
      standIn.tops[extensionID] = (token, standIn.documentGeneration)
    }
    let frame = register(standIn, token: token, body: body, info: message.frameInfo, extensionID: extensionID)
    if op == "hello" { return replyHandler(nil, nil) }
    if standIn.unserved { return replyHandler(nil, "This page isn't connected to its extensions.") }
    // Its stand-in isn't made yet (the page's first moments): the call waits for it.
    guard standIn.ready else {
      standIn.waiting.append((run: { [weak self, weak standIn] in
        guard let self, let standIn else { return replyHandler(nil, "This page isn't connected to its extensions.") }
        self.handle(op, body, standIn, extensionID, frame, replyHandler)
      }, fail: { replyHandler(nil, "This page isn't connected to its extensions.") }))
      return
    }
    handle(op, body, standIn, extensionID, frame, replyHandler)
  }

  private func handle(_ op: String, _ body: [String: Any], _ standIn: StandIn, _ extensionID: String, _ frame: Frame,
                      _ replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
    switch op {
    case "send":
      retrying(standIn, attempt: { self.open(standIn, extensionID, frame, connect: false, name: "") }) { [weak self] key in
        guard let self, let key else { return replyHandler(nil, "Could not establish connection. Receiving end does not exist.") }
        let route = Route(standIn: standIn, extensionID: extensionID, pageKey: key, frames: [frame.token])
        route.reply = replyHandler
        self.routes[key] = route
        DewExtensionBridge.post(onPort: key, json: body["data"] as? String ?? "null", userGesture: false)
      }
    case "connect":
      guard let pageKey = body["port"] as? String else { return replyHandler(nil, "No port.") }
      replyHandler(nil, nil)
      standIn.opening[pageKey] = []
      retrying(standIn, attempt: { self.open(standIn, extensionID, frame, connect: true, name: body["name"] as? String ?? "") }) {
        [weak self, weak standIn] key in
        guard let self, let standIn, let queued = standIn.opening.removeValue(forKey: pageKey) else {
          // Closed by the page meanwhile (or its page went): the channel goes too.
          if let key { DewExtensionBridge.closePort(key, error: nil) }
          return
        }
        guard let key else {
          self.dispatch(standIn, extensionID, [frame.token], ["kind": "disconnect", "port": pageKey,
                                                              "error": "Could not establish connection. Receiving end does not exist."])
          return
        }
        self.routes[key] = Route(standIn: standIn, extensionID: extensionID, pageKey: pageKey, frames: [frame.token])
        self.pageKeys[pageKey] = key
        // What the page posted while it was being made, in order.
        for message in queued { DewExtensionBridge.post(onPort: key, json: message["data"] as? String ?? "null", userGesture: false) }
      }
    case "portPost":
      guard let port = body["port"] as? String else { return replyHandler(nil, nil) }
      if standIn.opening[port] != nil {
        standIn.opening[port]?.append(body)
      } else if let key = ownKey(port, standIn, extensionID, frame), let route = routes[key] {
        DewExtensionBridge.post(onPort: key, json: body["data"] as? String ?? "null", userGesture: false)
        // The first frame's answer to the extension's one-time message: the channel's done.
        if route.oneTime { close(key) }
      }
      replyHandler(nil, nil)
    case "portClose":
      if let port = body["port"] as? String, standIn.opening.removeValue(forKey: port) == nil,
         let key = ownKey(port, standIn, extensionID, frame), let route = routes[key] {
        // This frame is done with it: the channel closes when every frame it went to is.
        route.frames.removeAll { $0 == frame.token }
        if route.frames.isEmpty { close(key) }
      }
      replyHandler(nil, nil)
    case "storage":
      guard let area = body["area"] as? String, let method = body["method"] as? String else { return replyHandler(nil, "Bad call.") }
      storage(standIn, extensionID, area: area, method: method, args: body["args"] as? String, replyHandler)
    default:
      replyHandler(nil, "Unknown call \(op).")
    }
  }

  /// The bridge's key for the channel a page's `port` names, when it's one of this frame's (of its page and extension):
  /// a page can't post on or close another's.
  private func ownKey(_ port: String, _ standIn: StandIn, _ extensionID: String, _ frame: Frame) -> String? {
    let key = pageKeys[port] ?? port
    guard let route = routes[key], route.standIn === standIn, route.extensionID == extensionID, route.frames.contains(frame.token) else {
      return nil
    }
    return key
  }

  /// The channel `key` closes from the page's side.
  private func close(_ key: String) {
    guard let route = routes.removeValue(forKey: key) else { return }
    if route.pageKey != key { pageKeys[route.pageKey] = nil }
    DewExtensionBridge.closePort(key, error: nil)
  }

  /// Chromium's storage error for an extension not on in the stand-in's profile (patch 0077).
  static let notInProfile = "No such extension is on in this profile."

  /// How long after a stand-in's document begins a page's call that fails is tried again (`StandIn.documentStarted`),
  /// and how often.
  static let startupRetry: (window: TimeInterval, every: Duration) = (10, .milliseconds(250))

  /// `attempt` now; while it fails in the first seconds of the stand-in's document (`startupRetry`), again, until it
  /// works or they're over (or the page goes): when its placeholder load is done (`placeholderReady`) if one is under
  /// way, else every `startupRetry.every` (the extension coming into a separate profile opened with the page). `done`
  /// gets its result.
  private func retrying<T>(_ standIn: StandIn, attempt: @escaping @MainActor () -> T?, done: @escaping @MainActor (T?) -> Void) {
    if let value = attempt() { return done(value) }
    guard Date().timeIntervalSince(standIn.documentStarted) < Self.startupRetry.window,
          standIns.values.contains(where: { $0 === standIn }) else { return done(nil) }
    let again: @MainActor () -> Void = { [weak self, weak standIn] in
      guard let self, let standIn else { return done(nil) }
      self.retrying(standIn, attempt: attempt, done: done)
    }
    if standIn.placeholderLoading {
      standIn.placeholderWaiters.append(again)
    } else {
      Task { @MainActor in
        try? await Task.sleep(for: Self.startupRetry.every)
        again()
      }
    }
  }

  /// A content script's chrome.storage call; one refused in the first seconds of the stand-in's document because the
  /// extension isn't in its profile yet is tried again (`startupRetry`). Any other error is the page's at once.
  private func storage(_ standIn: StandIn, _ extensionID: String, area: String, method: String, args: String?,
                       _ replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
    let started = DewExtensionBridge.storage(inBrowser: standIn.browserID, extension: extensionID, area: area, operation: method,
                                            argumentsJSON: args, fromContentScript: true) { [weak self, weak standIn] ok, json in
      MainActor.assumeIsolated {
        if ok { return replyHandler(json, nil) }
        guard let self, let standIn, Self.errorText(json) == Self.notInProfile,
              Date().timeIntervalSince(standIn.documentStarted) < Self.startupRetry.window,
              self.standIns.values.contains(where: { $0 === standIn }) else { return replyHandler(nil, Self.errorText(json)) }
        Task { @MainActor [weak self, weak standIn] in
          try? await Task.sleep(for: Self.startupRetry.every)
          guard let self, let standIn else { return replyHandler(nil, Self.errorText(json)) }
          self.storage(standIn, extensionID, area: area, method: method, args: args, replyHandler)
        }
      }
    }
    if !started { replyHandler(nil, "Storage isn't available on this page.") }
  }

  private func register(_ standIn: StandIn, token: String, body: [String: Any], info: WKFrameInfo, extensionID: String) -> Frame {
    // A frame's address and origin are WebKit's (`WKFrameInfo`), never what the script says; its token only names it.
    let url = info.request.url?.absoluteString ?? ""
    let origin = Self.origin(info.securityOrigin)
    let frame: Frame
    if let known = standIn.frames[token] {
      known.info = info
      known.url = url
      known.origin = origin
      frame = known
    } else {
      // One id per WebKit frame, whichever extension's content script names it first.
      let key = Self.frameKey(info, token: token)
      let frameID: Int
      if info.isMainFrame {
        frameID = 0
      } else if let known = standIn.frameIDs[key] {
        frameID = known
      } else {
        frameID = standIn.nextFrameID
        standIn.nextFrameID += 1
        standIn.frameIDs[key] = frameID
      }
      frame = Frame(token: token, frameID: frameID, webKitFrame: info.isMainFrame ? AnyHashable(0) : key, info: info, url: url,
                    origin: origin, parentTop: body["parentTop"] as? Bool == true)
      standIn.frames[token] = frame
    }
    frame.extensions.insert(extensionID)
    return frame
  }

  /// A channel from `frame` (the stand-in's top frame for the page's own, a named frame otherwise).
  private func open(_ standIn: StandIn, _ extensionID: String, _ frame: Frame, connect: Bool, name: String) -> String? {
    let named: [String: Any]? = frame.frameID == 0 ? nil : [
      "frameId": frame.frameID, "parentFrameId": frame.parentTop ? 0 : -1, "documentId": frame.token,
      "url": frame.url, "origin": frame.origin,
    ]
    return DewExtensionBridge.openPort(inBrowser: standIn.browserID, extension: extensionID, frame: named, extensionFrame: false,
                                      connect: connect, name: name)
  }

  // MARK: From Chromium

  private func event(_ event: [String: Any]) {
    switch event["event"] as? String {
    case "message": message(event)
    case "disconnect": disconnect(event)
    case "connect": connect(event)
    case "storageChanged": storageChanged(event)
    case "inject": inject(event)
    case "capture": capture(event)
    case "placeholderReady": placeholderReady(event)
    case "tabCall": tabCall(event)
    default: break
    }
  }

  private func message(_ event: [String: Any]) {
    guard let key = event["port"] as? String, let route = routes[key] else { return }
    let data = event["data"] as? String ?? "null"
    if let reply = route.reply {
      // The answer to the page's one-time message: the channel's done.
      route.reply = nil
      routes[key] = nil
      reply(data, nil)
      DewExtensionBridge.closePort(key, error: nil)
      return
    }
    let event: [String: Any] = ["kind": "message", "port": route.pageKey, "data": data]
    route.enqueue { [weak self, weak route] in
      guard let self, let route else { return }
      for token in route.frames {
        // A frame gone meanwhile (its document replaced) is done with the channel.
        if await self.dispatchAwaiting(route.standIn, route.extensionID, token, event) == nil, self.routes[key] === route {
          route.frames.removeAll { $0 == token }
          if route.frames.isEmpty { self.close(key) }
        }
      }
    }
  }

  private func disconnect(_ event: [String: Any]) {
    guard let key = event["port"] as? String, let route = routes.removeValue(forKey: key) else { return }
    pageKeys[route.pageKey] = nil
    let error = event["error"] as? String ?? ""
    if let reply = route.reply {
      // No answer: Chrome's promise has nothing (no listener answered), or the error (no receiver).
      error.isEmpty ? reply(nil, nil) : reply(nil, error)
      return
    }
    let event: [String: Any] = ["kind": "disconnect", "port": route.pageKey, "error": error]
    route.enqueue { [weak self, weak route] in
      guard let self, let route else { return }
      for token in route.frames { _ = await self.dispatchAwaiting(route.standIn, route.extensionID, token, event) }
    }
  }

  /// The extension opened a channel to the stand-in: the page's frames it's for, with the extension's content scripts.
  private func connect(_ event: [String: Any]) {
    guard let key = event["port"] as? String, let browserID = (event["browserId"] as? NSNumber)?.intValue,
          let extensionID = event["extensionId"] as? String,
          let standIn = standIns.values.first(where: { $0.browserID == browserID }) else {
      if let key = event["port"] as? String { DewExtensionBridge.closePort(key, error: "Could not establish connection. Receiving end does not exist.") }
      return
    }
    let frameID = (event["frameId"] as? NSNumber)?.intValue ?? -1
    let documentID = event["documentId"] as? String ?? ""
    let frames = standIn.frames.values.filter { $0.extensions.contains(extensionID) }
    // A document id names a WebKit subframe by its token; any other is the stand-in's own document, which Chromium
    // checked: the page's top frame (`sender.documentId` of a message from it).
    let named = frames.filter { $0.token.caseInsensitiveCompare(documentID) == .orderedSame }
    let targets = documentID.isEmpty ? frames.filter { frameID < 0 || $0.frameID == frameID }
      : !named.isEmpty ? named : frames.filter { $0.frameID == 0 && (frameID < 0 || frameID == 0) }
    guard !targets.isEmpty else {
      DewExtensionBridge.closePort(key, error: "Could not establish connection. Receiving end does not exist.")
      return
    }
    let channelType = event["channelType"] as? String ?? "sendMessage"
    let route = Route(standIn: standIn, extensionID: extensionID, pageKey: key, frames: targets.map(\.token))
    route.oneTime = channelType == "sendMessage"
    routes[key] = route
    let connectEvent: [String: Any] = [
      "kind": "connect", "port": key, "channelType": channelType,
      "name": event["channelName"] as? String ?? "", "sender": event["sender"] as? [String: Any] ?? [:],
    ]
    // Told to each frame before any message (`enqueue`). Frames with no listener aren't on the channel (Chrome's
    // receiving end is the frames that listen); none at all: no receiving end.
    route.enqueue { [weak self, weak route] in
      guard let self, let route else { return }
      var listening: [String] = []
      for token in route.frames {
        let answer = await self.dispatchAwaiting(standIn, extensionID, token, connectEvent)
        if ((answer?["listeners"] as? NSNumber)?.intValue ?? 0) > 0 {
          listening.append(token)
        } else {
          _ = await self.dispatchAwaiting(standIn, extensionID, token, ["kind": "disconnect", "port": key, "quiet": true])
        }
      }
      // A frame that closed it meanwhile (its own onConnect's `disconnect()`) stays off.
      route.frames = route.frames.filter(listening.contains)
      if route.frames.isEmpty, self.routes[key] === route {
        self.routes[key] = nil
        DewExtensionBridge.closePort(key, error: "Could not establish connection. Receiving end does not exist.")
      }
    }
  }

  private func storageChanged(_ event: [String: Any]) {
    // Only what a content script may see (the area's access level), and only to pages that run the extensions of the
    // profile it changed in (Chromium's folder for it, a private page's parent's): none while a page's isn't known.
    guard event["untrusted"] as? Bool == true, let extensionID = event["extensionId"] as? String,
          let area = event["area"] as? String, let changes = event["changes"],
          let path = event["profile"] as? String, !path.isEmpty else { return }
    let profile = Self.folderKey(path)
    for standIn in standIns.values where standIn.profileFolder == profile {
      let tokens = standIn.frames.values.filter { $0.extensions.contains(extensionID) }.map(\.token)
      dispatch(standIn, extensionID, tokens, ["kind": "storage", "area": area, "changes": changes])
    }
  }

  // MARK: scripting and captures aimed at a stand-in

  private func inject(_ event: [String: Any]) {
    guard let request = (event["request"] as? NSNumber)?.intValue else { return }
    guard let browserID = (event["browserId"] as? NSNumber)?.intValue,
          let standIn = standIns.values.first(where: { $0.browserID == browserID }), let page = standIn.page,
          let extensionID = event["extensionId"] as? String else {
      DewExtensionBridge.answerInjection(request, frames: nil, error: "The page isn't available.")
      return
    }
    // Its access was checked for this address: elsewhere by now, it's refused.
    if let checked = event["url"] as? String, page.webView.url?.absoluteString != checked {
      DewExtensionBridge.answerInjection(request, frames: nil, error: "The page has moved on.")
      return
    }
    let kind = event["kind"] as? String ?? "script"
    let sources = event["sources"] as? [String] ?? []
    let files = event["files"] as? [String] ?? []
    let mainWorld = event["mainWorld"] as? Bool == true
    let allFrames = event["allFrames"] as? Bool == true
    let frameIDs = Set((event["frameIds"] as? [NSNumber] ?? []).map(\.intValue))
    let documentIDs = Set((event["documentIds"] as? [String] ?? []).map { $0.uppercased() })
    // The WebKit frames the bridge knows (those where a content script of an extension it serves said hello; WebKit
    // tells of no others), once each, under the caller's own token there when it has one.
    var known: [Int: Frame] = [:]
    for frame in standIn.frames.values {
      if let seen = known[frame.frameID], seen.extensions.contains(extensionID) || !frame.extensions.contains(extensionID) { continue }
      known[frame.frameID] = frame
    }
    let entry = { (frame: Frame) -> (id: Int, token: String?, info: WKFrameInfo?) in (frame.frameID, frame.token, frame.frameID == 0 ? nil : frame.info) }
    // The frames it's for: the top frame by default, all with `allFrames`, or those named.
    var targets: [(id: Int, token: String?, info: WKFrameInfo?)] = []
    if !documentIDs.isEmpty {
      targets = known.values.filter { documentIDs.contains($0.token.uppercased()) }.map(entry)
    } else if allFrames {
      targets = [(0, known[0]?.token, nil)] + known.values.filter { $0.frameID != 0 }.sorted { $0.frameID < $1.frameID }.map(entry)
    } else {
      let ids = frameIDs.isEmpty ? [0] : frameIDs
      targets = ids.sorted().compactMap { id in id == 0 ? (0, known[0]?.token, nil) : known[id].map(entry) }
    }
    guard !targets.isEmpty else {
      DewExtensionBridge.answerInjection(request, frames: nil, error: "No frame with that id in the tab.")
      return
    }
    // Each subframe it runs in must be one the extension may access (the top frame was checked by Chromium).
    targets = targets.filter { target in
      guard target.id != 0, let url = target.info?.request.url else { return true }
      return DewExtensionBridge.canAccess(inBrowser: standIn.browserID, extension: extensionID, url: url)
    }
    guard !targets.isEmpty else {
      DewExtensionBridge.answerInjection(request, frames: nil, error: "Cannot access contents of the page.")
      return
    }
    let world: WKContentWorld = mainWorld ? .page : Self.world(extensionID)
    let cssSources = kind == "removeCSS" && sources.isEmpty
      ? files.compactMap { file in self.cloneFolders[extensionID].flatMap { try? String(contentsOf: $0.appending(path: file), encoding: .utf8) } }
      : sources
    Task { @MainActor in
      var results: [[String: Any]] = []
      for target in targets {
        var result: [String: Any] = ["frameId": target.id]
        if let token = target.token { result["documentId"] = token }
        do {
          switch kind {
          case "insertCSS", "removeCSS":
            _ = try await page.webView.callAsyncJavaScript(Self.styleScript, arguments: ["sheets": cssSources, "add": kind == "insertCSS"],
                                                           in: target.info, contentWorld: Self.world(extensionID))
          default:
            var value: Any?
            // Code run in the extension's world talks to the extension through Dew's shim, there already when the
            // extension's own content scripts ran in the frame, else put there first (an extension with none, whose
            // popup injects its script on a click).
            if !mainWorld {
              _ = try? await page.webView.callAsyncJavaScript(WebKitExtensionShim.source, arguments: [:], in: target.info,
                                                              contentWorld: world)
            }
            for source in sources {
              value = try await page.webView.callAsyncJavaScript("return await (0, eval)(source);", arguments: ["source": source],
                                                                 in: target.info, contentWorld: world)
            }
            if let value, JSONSerialization.isValidJSONObject([value]) { result["result"] = value }
          }
        } catch {
          result["error"] = String(describing: error)
        }
        results.append(result)
      }
      DewExtensionBridge.answerInjection(request, frames: results, error: nil)
    }
  }

  /// insertCSS / removeCSS in a frame: style elements of the extension's, added or removed by their text.
  static let styleScript = """
    const marker = 'data-dew-extension-style';
    for (const sheet of sheets) {
      if (add) {
        const style = document.createElement('style');
        style.setAttribute(marker, '');
        style.textContent = sheet;
        (document.head || document.documentElement).appendChild(style);
      } else {
        for (const style of document.querySelectorAll('style[' + marker + ']')) {
          if (style.textContent === sheet) { style.remove(); break; }
        }
      }
    }
    return true;
    """

  private func capture(_ event: [String: Any]) {
    guard let request = (event["request"] as? NSNumber)?.intValue else { return }
    guard let browserID = (event["browserId"] as? NSNumber)?.intValue,
          let standIn = standIns.values.first(where: { $0.browserID == browserID }), let page = standIn.page else {
      DewExtensionBridge.answerCapture(request, dataURL: nil, error: "The page isn't available.")
      return
    }
    if let checked = event["url"] as? String, page.webView.url?.absoluteString != checked {
      DewExtensionBridge.answerCapture(request, dataURL: nil, error: "The page has moved on.")
      return
    }
    let png = event["format"] as? String == "png"
    let quality = Double((event["quality"] as? NSNumber)?.intValue ?? 90) / 100
    Task { @MainActor in
      guard let image = await page.captureSnapshot(), let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
            let data = bitmap.representation(using: png ? .png : .jpeg, properties: png ? [:] : [.compressionFactor: quality]) else {
        DewExtensionBridge.answerCapture(request, dataURL: nil, error: "The page couldn't be captured.")
        return
      }
      DewExtensionBridge.answerCapture(request, dataURL: "data:image/\(png ? "png" : "jpeg");base64,\(data.base64EncodedString())", error: nil)
    }
  }

  // MARK: Into pages

  private func dispatch(_ standIn: StandIn, _ extensionID: String, _ tokens: [String], _ event: [String: Any]) {
    Task { @MainActor [weak self] in
      for token in tokens { _ = await self?.dispatchAwaiting(standIn, extensionID, token, event) }
    }
  }

  private func dispatchAwaiting(_ standIn: StandIn, _ extensionID: String, _ token: String, _ event: [String: Any]) async -> [String: Any]? {
    guard let page = standIn.page, let frame = standIn.frames[token],
          let data = try? JSONSerialization.data(withJSONObject: event), let json = String(data: data, encoding: .utf8) else { return nil }
    let answer = try? await page.webView.callAsyncJavaScript("return globalThis.__dewBridge ? globalThis.__dewBridge.dispatch(json) : null;",
                                                             arguments: ["json": json], in: frame.frameID == 0 ? nil : frame.info,
                                                             contentWorld: Self.world(extensionID))
    return answer as? [String: Any]
  }

  // MARK: Helpers

  static func origin(_ origin: WKSecurityOrigin) -> String {
    guard !origin.protocol.isEmpty, !origin.host.isEmpty else { return "null" }
    let defaultPort = (origin.protocol == "https" && origin.port == 443) || (origin.protocol == "http" && origin.port == 80) || origin.port == 0
    return "\(origin.protocol)://\(origin.host)" + (defaultPort ? "" : ":\(origin.port)")
  }

  /// A WebKit frame's identity, the same in every content world (WebKit's frame handle, `-[WKFrameInfo _handle]`); the
  /// token alone (each world's frame apart) where this WebKit has none.
  static func frameKey(_ info: WKFrameInfo, token: String) -> AnyHashable {
    let selector = NSSelectorFromString("_handle")
    if info.responds(to: selector), let handle = info.perform(selector)?.takeUnretainedValue() as? NSObject { return AnyHashable(handle) }
    return AnyHashable(token)
  }

  /// A profile folder's path as compared (`StandIn.profileFolder` against a storage change's).
  static func folderKey(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }

  static func jsonString(_ text: String) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
    return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
  }

  static func errorText(_ json: String) -> String {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) as? String ?? json
  }
}
