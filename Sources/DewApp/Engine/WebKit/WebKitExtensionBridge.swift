import AppKit
import DewCore
import DewEngine
import JavaScriptCore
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
  /// The page-world handler an extension's own frames reach (`WebKitExtensionShim.frameSource`). Every frame of the page
  /// can see it: only a frame WebKit says is at `chrome-extension://<id>/` of an extension the page runs is heard, and
  /// anything else gets nothing back at all (`frameMessage`), so a page learns nothing of which extensions are there.
  static let frameHandlerName = "dewExtensionFrame"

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
    /// Its parent's id (0 for the page's top frame, -1 when the parent isn't known: no extension's scripts named it).
    var parentFrameID = -1
    /// Extensions whose content scripts said hello in this document.
    var extensions: Set<String> = []
    /// Extensions this frame's commit was told to (or is held for): each of its calls to one comes after it.
    var committedFor: Set<String> = []
    /// Whether a content script here listens to storage changes (`storageListen`): only then are they sent here.
    var listensToStorage = false
    /// The extension whose own document this is (its page in a frame at `chrome-extension://<id>/`, Dew's frame shim
    /// in the page world, `frameHandlerName`), nil for a content script's: Chromium sees it as that extension's frame,
    /// with an extension page's storage, and Dew answers it in the page world.
    var ownExtension: String?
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
    /// Whether Chromium has marked it a stand-in, and the placeholder that waits for that (`StandInPlaceholderGate`).
    var gate = StandInPlaceholderGate<(url: URL, title: String)>()
    var ready: Bool { gate.marked }
    /// The tab id extensions see for it (once ready).
    var tabID = -1
    var frames: [String: Frame] = [:]
    /// Each WebKit frame's id (`frameKey`), the same for every extension's content scripts there.
    var frameIDs: [AnyHashable: Int] = [:]
    /// Each extension's subframes as told to Chromium (`reportFrame`): their current document's token, by frame id.
    var reportedFrames: [String: [Int: String]] = [:]
    var nextFrameID = 1
    /// The folder of the Chromium profile whose extensions the page runs (a private page's: its parent's), as Chromium
    /// names it in a storage change; nil until it's known, when no change is told to the page.
    var profileFolder: String?
    /// When its current document began (it was asked for, or its placeholder for the page's new document was): in
    /// the seconds after, a call that fails is tried again (`retrying`): the extension may not be in its profile yet (a
    /// separate profile opened with the page installs it a moment later), and no channel opens while the placeholder
    /// loads (patch 0077).
    var documentStarted = Date()
    /// The placeholders loaded for it so far, one for each new document of its page, counted as patch 0077 counts them: a
    /// channel an extension opened carries the count it was opened at (`connect`).
    var placeholderLoads = 0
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
    /// CSS extensions inserted in its top document, as WebKit user stylesheets (`UserSheets`): taken off by removeCSS,
    /// and all of them when the document goes.
    var insertedSheets: [InsertedSheet] = []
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
    /// Its renderer ended and it hasn't loaded its placeholder again yet (`rendererEnded`); `down` once it ended too often
    /// to come back (`StandInRevival`), until its page's next document.
    var crashed = false
    var down = false
    var revival = StandInRevival()
    /// How many times its renderer ended.
    var rendererEnds = 0
    /// Its placeholder is loading again after its renderer ended: one of the revivals under way (`revivalsAtOnce`).
    var reviving = false
    /// Its page's size changes (`followSize`).
    var sizeObserver: NSObjectProtocol?
    init(page: WebKitBrowserHandle, handle: any BrowserHandle, profile: ProfileKind) {
      self.page = page
      self.handle = handle
      self.profile = profile
    }
  }

  private var standIns: [ObjectIdentifier: StandIn] = [:]

  /// `standIn` keeps `page`'s size: a hidden browser left without one is 1280 by 800 points, whatever the page's.
  private func followSize(of page: WebKitBrowserHandle, in standIn: StandIn) {
    let view = page.webView
    view.postsFrameChangedNotifications = true
    standIn.handle.setDetachedSize(view.bounds.size)
    standIn.sizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view,
                                                                  queue: .main) { [weak view, weak standIn] _ in
      MainActor.assumeIsolated {
        guard let view, let standIn else { return }
        standIn.handle.setDetachedSize(view.bounds.size)
      }
    }
  }

  /// What Chromium asks of a stand-in as of any Chromium page (`tabs.remove` closes it, `tabs.update({active})` and
  /// `windows.update({focused})` ask for it in front): asked of its WebKit page instead.
  @MainActor final class StandInDelegate: BrowserHandleDelegate {
    weak var page: WebKitBrowserHandle?
    /// The stand-in's renderer ended (`WebKitExtensionBridge.rendererEnded`).
    var rendererEnded: (@MainActor (String) -> Void)?
    init(page: WebKitBrowserHandle) { self.page = page }
    func browser(_ browser: any BrowserHandle, renderProcessTerminated reason: String) { rendererEnded?(reason) }
    /// What an extension records is marked on the stand-in, whose page's row shows it (`AppEffects.desktopPickMark`).
    func browserDidUpdateState(_ browser: any BrowserHandle, changed: BrowserState.Fields) {
      if changed.contains(.capture) { page?.followStandInCapture(browser.state.isCapturedByExtension) }
    }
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

  /// Extensions loaded for WebKit pages (their clone folders: what `removeCSS` from a file reads), and their copies' base
  /// addresses.
  private(set) var cloneFolders: [String: URL] = [:]
  /// Each loaded extension's namespace stand-in (`namespaceStandIn`), as JSON for a page that isn't private and for one
  /// that is: built once per load.
  private var namespaces: [String: (normal: String, private: String)] = [:]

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
    // A page kept for Back after an engine switch is no tab meanwhile: it gets one when it's back (`pageBack`).
    guard isAvailable, !page.keptForBack, let chromium = page.engine?.chromiumEngine else { return nil }
    start()
    let profile = page.profile
    // The page's own size, as extensions read it off the tab (`tab.width`, `height`), and the most its surface takes.
    let size = page.webView.bounds.size
    let handle = chromium.createBrowser(BrowserConfig(initialURL: nil, profile: profile, startsHidden: true,
                                                      initialSize: size.width >= 50 && size.height >= 50 ? size : .zero))
    let standIn = StandIn(page: page, handle: handle, profile: profile)
    standIn.delegate = StandInDelegate(page: page)
    standIn.delegate?.rendererEnded = { [weak self, weak standIn] reason in
      guard let self, let standIn else { return }
      self.rendererEnded(standIn, reason: reason)
    }
    handle.delegate = standIn.delegate
    followSize(of: page, in: standIn)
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
        _ = standIn.gate.markEnded(succeeded: false)
        let waiting = standIn.waiting
        standIn.waiting = []
        for call in waiting { call.fail() }
        return
      }
      let pending = standIn.gate.markEnded(succeeded: true)
      standIn.tabID = DewExtensionBridge.tabID(ofBrowser: standIn.browserID)
      // Its page is the one in front (it was shown before its stand-in was made): the stand-in takes its place for
      // extensions as the current window's active tab.
      if let page = standIn.page, PageActivation.last === page { standIn.handle.activateForExtensions() }
      self.trace(standIn, "ready")
      // The page's document committed before its stand-in was made: its placeholder now, before any of its calls.
      if let pending { self.placeholder(standIn, pending.url, pending.title) }
      let waiting = standIn.waiting
      standIn.waiting = []
      for call in waiting { call.run() }
      if let page = standIn.page {
        if page.state.isMuted { standIn.handle.setAudioMuted(true) }
        // Its host's relays can read what their extensions set up at run time now.
        self.host(of: page)?.relayAll()
      }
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
    namespaces[id] = nil
    withdraw(id, from: pages)
  }

  /// `pages` no longer run extension `id` (unloaded, or no longer allowed on private pages): its handler goes.
  func withdraw(_ id: String, from pages: [WebKitBrowserHandle]) {
    for page in pages where handlers[ObjectIdentifier(page)]?.remove(id) != nil {
      let controller = page.webView.configuration.userContentController
      controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.world(id))
      if handlers[ObjectIdentifier(page)]?.isEmpty == true, frameListeners.removeValue(forKey: ObjectIdentifier(page)) != nil {
        controller.removeScriptMessageHandler(forName: Self.frameHandlerName, contentWorld: .page)
      }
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

  /// Each page's listener for its extensions' own frames (`frameHandlerName`), while it runs any extension.
  private var frameListeners: [ObjectIdentifier: FrameListener] = [:]

  /// The page-world handler for one page: no reply handler, so a call gets nothing back whoever makes it (answers go
  /// into the frame, `replyToFrame`).
  private final class FrameListener: NSObject, WKScriptMessageHandler {
    weak var bridge: WebKitExtensionBridge?
    weak var page: WebKitBrowserHandle?
    init(bridge: WebKitExtensionBridge, page: WebKitBrowserHandle) {
      self.bridge = bridge
      self.page = page
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      MainActor.assumeIsolated {
        guard let page else { return }
        bridge?.frameMessage(message, page: page)
      }
    }
  }

  /// Extension `id`'s own frames on `page` (a test's look).
  func ownFrames(of id: String, on page: WebKitBrowserHandle) -> [WKFrameInfo] {
    standIns[ObjectIdentifier(page)]?.frames.values.filter { $0.ownExtension == id }.map(\.info) ?? []
  }

  /// Page-world messages refused (not from a loaded extension's own frame on that page, or not a call): counted, never
  /// answered, the sender's address never kept.
  var framesRefused = 0

  /// The extensions each page has the reply handler for.
  private var handlers: [ObjectIdentifier: Set<String>] = [:]

  /// Extension `id`'s clone folder (what `removeCSS` from a file reads).
  func extensionLoaded(_ id: String, folder: URL, baseURL: URL) {
    cloneFolders[id] = folder
    namespaces[id] = Self.namespaceJSON(id, folder: folder, baseURL: baseURL)
  }

  /// What WebKit's own namespace gives extension `id`'s content-script world, for the shim in a world WebKit never set
  /// up: a page open before the extension loaded, where it has no content script of its own, which its worker covers
  /// with `scripting.executeScript` (as password managers do). Its id, its copy's base address, its manifest, the
  /// messages of its locale for this Mac's languages, and whether the page is private; nothing more. JSON, for its own
  /// world only (`__dewNamespace`); nil when the copy isn't known.
  func namespaceStandIn(_ id: String, private isPrivate: Bool) -> String? {
    namespaces[id].map { isPrivate ? $0.private : $0.normal }
  }

  /// The namespace stand-in's JSON for extension `id`'s copy in `folder` at `baseURL`, for a page that isn't private and
  /// for one that is (read from its files once, as it loads).
  static func namespaceJSON(_ id: String, folder: URL, baseURL: URL) -> (normal: String, private: String)? {
    let manifest = (try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json")))) as? [String: Any] ?? [:]
    let (locale, messages) = Self.messages(in: folder, defaultLocale: manifest["default_locale"] as? String, languages: Locale.preferredLanguages)
    let uiLocale = (Locale.preferredLanguages.first ?? "en").replacingOccurrences(of: "-", with: "_")
    let json = { (isPrivate: Bool) -> String? in
      let namespace: [String: Any] = ["id": id, "base": baseURL.absoluteString, "manifest": manifest, "messages": messages,
                                      "locale": locale, "uiLocale": uiLocale, "incognito": isPrivate]
      return (try? JSONSerialization.data(withJSONObject: namespace)).map { String(decoding: $0, as: UTF8.self) }
    }
    guard let normal = json(false), let privatePage = json(true) else { return nil }
    return (normal, privatePage)
  }

  /// An extension's messages as Chrome picks them: its default locale's, with those of the first of `languages` it has
  /// (`en_US`, then `en`) over them; keys lowercased, as `i18n.getMessage` looks names up.
  nonisolated static func messages(in folder: URL, defaultLocale: String?, languages: [String]) -> (locale: String, messages: [String: Any]) {
    guard let defaultLocale else { return ("", [:]) }
    let read = { (locale: String) -> [String: Any]? in
      (try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "_locales/\(locale)/messages.json")))) as? [String: Any]
    }
    let candidates = languages.flatMap { language -> [String] in
      let tag = language.replacingOccurrences(of: "-", with: "_")
      let parts = tag.split(separator: "_")
      return parts.count > 1 ? [tag, "\(parts[0])_\(parts[parts.count - 1])", String(parts[0])] : [tag]
    }
    let chosen = candidates.first { read($0) != nil } ?? defaultLocale
    var merged: [String: Any] = [:]
    for locale in [defaultLocale, chosen] {
      for (key, value) in read(locale) ?? [:] { merged[key.lowercased()] = value }
    }
    return (chosen, merged)
  }

  /// Extension `id`'s handler on `pages`, before it loads into their host (what its content scripts there reach).
  func prepare(_ id: String, on pages: [WebKitBrowserHandle]) {
    guard isAvailable else { return }
    for page in pages { addHandler(id, to: page) }
  }

  private func addHandler(_ id: String, to page: WebKitBrowserHandle) {
    guard handlers[ObjectIdentifier(page), default: []].insert(id).inserted else { return }
    let controller = page.webView.configuration.userContentController
    controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.world(id))
    controller.addScriptMessageHandler(self, contentWorld: Self.world(id), name: Self.handlerName)
    if frameListeners[ObjectIdentifier(page)] == nil {
      let listener = FrameListener(bridge: self, page: page)
      frameListeners[ObjectIdentifier(page)] = listener
      controller.removeScriptMessageHandler(forName: Self.frameHandlerName, contentWorld: .page)
      controller.add(listener, contentWorld: .page, name: Self.frameHandlerName)
    }
  }

  /// The extension's content-script world (WebKit's name for it: `WebExtension-<id>`).
  static func world(_ id: String) -> WKContentWorld { WKContentWorld.world(name: "WebExtension-\(id)") }

  /// The page's main document changed (or its title): the stand-in follows.
  func pageChanged(_ page: WebKitBrowserHandle, newDocument: Bool) {
    guard let standIn = standIns[ObjectIdentifier(page)], let url = page.webView.url else { return }
    let title = page.webView.title ?? ""
    if newDocument {
      trace(standIn, "new document")
      dropInsertedSheets(standIn, from: page)
      standIn.frames.removeAll()
      standIn.frameIDs.removeAll()
      standIn.reportedFrames.removeAll()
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
    // Only once Chromium has marked it: a document it committed before the mark would run extensions' content scripts.
    guard standIn.gate.request((url, title)) != nil else { return }
    // Loading it brings a stand-in whose renderer ended back (a new renderer): no revival left to do.
    if standIn.crashed || standIn.down {
      standIn.crashed = false
      standIn.down = false
      revivals.removeAll { $0 === standIn }
    }
    let served = (url.scheme == "http" || url.scheme == "https")
      && DewExtensionBridge.loadPlaceholder(inBrowser: standIn.browserID, url: url, title: title)
    standIn.unserved = !served
    standIn.placeholderLoading = served
    if served { standIn.placeholderLoads += 1 }
    trace(standIn, served ? "placeholder loading" : "placeholder not served")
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
    trace(standIn, "placeholder in (committed \((event["committed"] as? Bool).map(String.init) ?? "-"))")
    standIn.placeholderLoading = false
    revivalEnded(standIn)
    let waiters = standIn.placeholderWaiters
    standIn.placeholderWaiters = []
    for waiter in waiters { waiter() }
  }

  // MARK: Renderer endings

  /// Stand-ins whose renderer ended, waiting their turn to load their placeholder again (`reviveNext`): the page in
  /// front first, then as they ended.
  private var revivals: [StandIn] = []
  /// How many revivals load at once: a renderer that ended took every stand-in in it (with patch 0101, a profile's), and
  /// 30 placeholders at once would be a burst.
  static let revivalsAtOnce = 4
  /// The message a page's call waiting for an answer gets when its stand-in's renderer ended (Chrome's, for a channel
  /// closed before its answer).
  static let closedBeforeAnswer = "The message port closed before a response was received."

  /// `standIn`'s renderer ended: its channels close (Chromium's ended with it), and it loads its placeholder again in
  /// the same browser (a new renderer), so extensions see its tab reloaded under the same id, not one closed and another
  /// opened. Unless its renderer ended too often lately (`StandInRevival`): then it stays down until its page's next
  /// document.
  private func rendererEnded(_ standIn: StandIn, reason: String) {
    guard standIns.values.contains(where: { $0 === standIn }), let page = standIn.page else { return }
    trace(standIn, "renderer ended (\(reason))")
    standIn.rendererEnds += 1
    for (key, route) in routes where route.standIn === standIn {
      DewExtensionBridge.closePort(key, error: nil)
      disconnect(["port": key, "error": route.reply == nil ? "" : Self.closedBeforeAnswer])
    }
    // Chromium forgot the frames it was told of: told again once it's back.
    standIn.reportedFrames.removeAll()
    standIn.placeholderLoading = false
    if standIn.reviving {
      standIn.reviving = false
      revivingCount -= 1
    }
    guard standIn.ready, !standIn.unserved, page.webView.url != nil else { return }
    standIn.crashed = true
    guard standIn.revival.rendererEnded(at: Date()) else {
      standIn.down = true
      revivals.removeAll { $0 === standIn }
      trace(standIn, "left down: its renderer ended \(standIn.revival.ends.count) times in \(Int(standIn.revival.window)) s")
      WebKitExtensionHost.log.error("A stand-in's renderer ended \(standIn.revival.ends.count, privacy: .public) times in a minute: left down until its page's next document")
      // What waited for it goes on (and fails as Chromium answers), rather than waiting for a placeholder that won't come.
      let waiters = standIn.placeholderWaiters
      standIn.placeholderWaiters = []
      for waiter in waiters { waiter() }
      reviveNext()
      return
    }
    if PageActivation.last === page { revivals.insert(standIn, at: 0) } else { revivals.append(standIn) }
    reviveNext()
  }

  private var revivingCount = 0

  /// The next stand-ins waiting to come back load their placeholder, `revivalsAtOnce` at a time.
  private func reviveNext() {
    while revivingCount < Self.revivalsAtOnce, !revivals.isEmpty {
      let standIn = revivals.removeFirst()
      guard standIn.crashed, !standIn.down, standIns.values.contains(where: { $0 === standIn }), let page = standIn.page,
            let url = page.webView.url else { continue }
      // Its frames as extensions knew them, told again after its top document's commit (patch 0077 holds them till then).
      let told = standIn.frames.values.filter { $0.frameID > 0 && !$0.committedFor.isEmpty }.map { ($0, $0.committedFor) }
      for (frame, _) in told { frame.committedFor = [] }
      placeholder(standIn, url, page.webView.title ?? "")
      guard standIn.placeholderLoading else { continue }
      standIn.reviving = true
      revivingCount += 1
      trace(standIn, "reviving")
      for (frame, extensions) in told { for id in extensions.sorted() { reportFrame(standIn, id, frame, "committed") } }
    }
  }

  /// `standIn`'s revival is over (its placeholder in, or its page closed): the next one's turn.
  private func revivalEnded(_ standIn: StandIn) {
    guard standIn.reviving else { return }
    standIn.reviving = false
    revivingCount -= 1
    reviveNext()
  }

  /// `page` is now the one in front: its stand-in, once ready, is Chrome's last-active browser (extensions' current window
  /// and active tab, as for a Chromium page in front). A stand-in made later takes it then (`ready`).
  func pageActivated(_ page: WebKitBrowserHandle) {
    guard let standIn = standIns[ObjectIdentifier(page)], standIn.ready else { return }
    standIn.handle.activateForExtensions()
  }

  func pageClosed(_ page: WebKitBrowserHandle) {
    handlers[ObjectIdentifier(page)] = nil
    frameListeners[ObjectIdentifier(page)] = nil
    closeStandIn(of: page)
  }

  /// `page` was frozen for Back after an engine switch: no tab for extensions meanwhile, so its stand-in closes (its
  /// handlers stay on the page's configuration; `serve` makes a new stand-in when it's back).
  func pageKeptForBack(_ page: WebKitBrowserHandle) {
    closeStandIn(of: page)
  }

  private func closeStandIn(of page: WebKitBrowserHandle) {
    guard let standIn = standIns.removeValue(forKey: ObjectIdentifier(page)) else { return }
    dropInsertedSheets(standIn, from: page)
    revivals.removeAll { $0 === standIn }
    revivalEnded(standIn)
    if let observer = standIn.sizeObserver { NotificationCenter.default.removeObserver(observer) }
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
    // Closed still marked: un-marking would lift what keeps a stand-in to itself in the stand-ins' shared process while it's
    // still there. Chromium ends the bridge's work for it as it goes, and what an extension records on its mark.
    standIn.handle.close(force: true)
    page.followStandInCapture(false)
  }

  /// `page` muted or unmuted (Dew's sound button, or an extension's `tabs.update`): its stand-in follows, so the tab's
  /// `mutedInfo` is the page's.
  func pageMuted(_ page: WebKitBrowserHandle, _ muted: Bool) {
    guard let standIn = standIns[ObjectIdentifier(page)], standIn.ready else { return }
    standIn.handle.setAudioMuted(muted)
  }

  /// The extension host whose controller `page` runs.
  private func host(of page: WebKitBrowserHandle) -> WebKitExtensionHost? {
    page.engine?.extensionHosts.first { $0.controller === page.webView.configuration.webExtensionController }
  }

  /// A ready stand-in of a page of `host`'s (what its relays read their extensions' state through), if any.
  func readyStandInBrowser(of host: WebKitExtensionHost, allowingPrivate: Bool) -> Int? {
    let ready = standIns.values.filter { standIn in
      standIn.ready && standIn.browserID > 0 && standIn.page?.webView.configuration.webExtensionController === host.controller
    }
    // A private page's stand-in is in Chromium's incognito profile, where an extension not allowed there answers nothing.
    if let normal = ready.first(where: { $0.page?.profile.isIncognito == false }) { return normal.browserID }
    return allowingPrivate ? ready.first?.browserID : nil
  }

  /// An extension set up rules or content scripts at run time in a Chromium profile (patch 0077's
  /// `extensionStateChanged`): the hosts whose pages run that profile's extensions send it to their relay again.
  private func extensionStateChanged(_ event: [String: Any]) {
    guard let extensionID = event["extensionId"] as? String, let path = event["profile"] as? String, !path.isEmpty else { return }
    let profile = Self.folderKey(path)
    var hosts: [WebKitExtensionHost] = []
    for standIn in standIns.values where standIn.profileFolder == profile {
      if let page = standIn.page, let host = host(of: page), !hosts.contains(where: { $0 === host }) { hosts.append(host) }
    }
    for host in hosts { host.stateChanged(extensionID) }
  }

  /// How many pages have a stand-in (a test's count).
  var standInCount: Int { standIns.count }

  /// `host`'s WebKit pages whose stand-ins have tab ids `tabIDs`.
  func pages(withTabIDs tabIDs: Set<Int>, of host: WebKitExtensionHost) -> [WebKitBrowserHandle] {
    standIns.values.compactMap { standIn in
      guard standIn.ready, standIn.browserID > 0, let page = standIn.page, page.webView.configuration.webExtensionController === host.controller,
            tabIDs.contains(DewExtensionBridge.tabID(ofBrowser: standIn.browserID)) else { return nil }
      return page
    }
  }

  /// The tab ids extensions see for `host`'s WebKit pages (their stand-ins'): what a rule's tab condition names when
  /// it means one of them.
  func standInTabIDs(of host: WebKitExtensionHost) -> [Int] {
    standIns.values.filter { $0.ready && $0.browserID > 0 && $0.page?.webView.configuration.webExtensionController === host.controller }
      .map { DewExtensionBridge.tabID(ofBrowser: $0.browserID) }.filter { $0 >= 0 }
  }

  /// The stand-in of `page` (the popup's "current tab", the toolbar's state).
  func standIn(for page: WebKitBrowserHandle) -> (any BrowserHandle)? { standIns[ObjectIdentifier(page)]?.handle }
  /// Whether `page`'s stand-in is ready (its placeholder loaded; what it's read through).
  func isStandInReady(for page: WebKitBrowserHandle) -> Bool { standIns[ObjectIdentifier(page)]?.ready == true }
  /// How many times `page`'s stand-in's renderer ended, and whether it's waiting to come back (`rendererEnded`).
  func standInRendererEnds(for page: WebKitBrowserHandle) -> (ended: Int, down: Bool) {
    guard let standIn = standIns[ObjectIdentifier(page)] else { return (0, false) }
    return (standIn.rendererEnds, standIn.crashed || standIn.down || standIn.placeholderLoading)
  }

  /// The Chromium tab extension `id` acts on for `tab`: a WebKit page's stand-in when the bridge serves `id` there (the
  /// toolbar's state and badge for the page, its click, its popup's current tab); nil for any other page.
  func chromiumTab(for tab: any BrowserHandle, extension id: String) -> (any BrowserHandle)? {
    guard isAvailable, !Self.notOnWebKitPages.contains(id), let page = tab as? WebKitBrowserHandle else { return nil }
    return standIn(for: page)
  }

  /// Each stand-in's frame events in order, the last 1,000 (a diagnostic's look): the time in ms, the stand-in's tab id,
  /// and kinds and frame ids only.
  private(set) var frameTrace: [String] = []
  /// How many lines `frameTrace` keeps (a diagnostic may keep more).
  var frameTraceLimit = 1000
  private func trace(_ standIn: StandIn, _ line: String) {
    frameTrace.append("\(Int(Date().timeIntervalSince1970 * 1000)) t\(standIn.tabID) \(line)")
    if frameTrace.count > frameTraceLimit { frameTrace.removeFirst(frameTrace.count - frameTraceLimit) }
  }

  /// Storage changes sent to pages (a test's look): changes for a page, the frames of that page running the extension,
  /// and those that listen (the only ones sent it).
  private(set) var storageSends = (changes: 0, frames: 0, listening: 0)
  /// Each extension's storage changes of the last 5 s, as Dew got them (ms since 1970), per profile folder: a document's
  /// first listener is sent those it would have heard in Chrome (`replayStorage`).
  /// Kept for 5 s, 2,000 changes and about 16 MB at most per extension: a first listener whose start reaches Dew late
  /// (a busy main thread) still gets the changes made after it. At 400 changes, an extension writing every 2 ms kept
  /// 0.8 s of them.
  private var recentStorage: [String: [(at: Double, profile: String, area: String, changes: Any, size: Int)]] = [:]
  static let storageKept: (ms: Double, count: Int, bytes: Int) = (5000, 2000, 16 << 20)

  private func keepStorageChange(_ extensionID: String, profile: String, area: String, changes: Any, size: Int) {
    let now = Date().timeIntervalSince1970 * 1000
    var kept = recentStorage[extensionID, default: []].filter { now - $0.at < Self.storageKept.ms }
    kept.append((now, profile, area, changes, min(size, Self.storageKept.bytes)))
    // The oldest go first, past the count or the size (the newest always stays).
    var bytes = kept.reduce(0) { $0 + $1.size }
    var drop = 0
    while drop < kept.count - 1, kept.count - drop > Self.storageKept.count || bytes > Self.storageKept.bytes {
      bytes -= kept[drop].size
      drop += 1
    }
    if drop > 0 {
      storageDroppedEarly += drop
      droppedForSpace[extensionID] = kept[drop - 1].at
      kept.removeFirst(drop)
    }
    recentStorage[extensionID] = kept
    expireStorageLater(extensionID)
  }

  /// The pending drop of each extension's changes once they're 5 s old: an extension that goes quiet keeps none past
  /// that (the next change isn't what ends them).
  private var storageExpiries: [String: Task<Void, Never>] = [:]

  private func expireStorageLater(_ extensionID: String) {
    guard storageExpiries[extensionID] == nil, let oldest = recentStorage[extensionID]?.first?.at else { return }
    let wait = max(0, oldest + Self.storageKept.ms - Date().timeIntervalSince1970 * 1000)
    storageExpiries[extensionID] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(Int(wait) + 1))
      guard let self else { return }
      self.storageExpiries[extensionID] = nil
      let now = Date().timeIntervalSince1970 * 1000
      let kept = self.recentStorage[extensionID]?.filter { now - $0.at < Self.storageKept.ms } ?? []
      self.recentStorage[extensionID] = kept.isEmpty ? nil : kept
      self.expireStorageLater(extensionID)
    }
  }

  /// A document's first storage listener, added at `since` (ms since 1970, the page's clock, which is this Mac's): the
  /// changes Dew got from then on, before it heard of the listener, go to that frame now, in order and before any newer
  /// one (both go through `dispatch`'s chain), as in Chrome a listener hears every change made after addListener.
  private func replayStorage(_ standIn: StandIn, _ extensionID: String, _ frame: Frame, since: Double) {
    storageListenLag = max(storageListenLag, Date().timeIntervalSince1970 * 1000 - since)
    // A change Dew got after the listener's start, dropped for space before this replay: one the listener misses.
    if let dropped = droppedForSpace[extensionID], dropped >= since { storageReplayShort += 1 }
    for kept in recentStorage[extensionID] ?? [] where kept.at >= since && kept.profile == standIn.profileFolder {
      storageReplays += 1
      dispatch(standIn, extensionID, [frame.token], ["kind": "storage", "area": kept.area, "changes": kept.changes])
    }
  }
  /// Storage changes a first listener was sent on arrival (`replayStorage`; a test's look).
  private(set) var storageReplays = 0
  /// Kept changes dropped for the count before 5 s were up; replays whose kept changes may not have reached back to the
  /// listener's start; the longest a first listener's start took to reach Dew, in ms (a test's look).
  private(set) var storageDroppedEarly = 0
  private(set) var storageReplayShort = 0
  private(set) var storageListenLag: Double = 0
  /// When Dew got the newest change it dropped for space, per extension.
  private var droppedForSpace: [String: Double] = [:]

  /// The encoded size of storage changes (a test's look): the largest, and all together. Each change is sized, sent or
  /// not, only while `sizesStorageChanges` (a measuring test) is on.
  private(set) var storageBytes = (largest: 0, total: 0)
  var sizesStorageChanges = false
  private func noteStorageSize(_ bytes: Int) {
    storageBytes = (max(storageBytes.largest, bytes), storageBytes.total + bytes)
  }

  /// Frame reports sent to Chromium (`reportFrame`), counted by kind: event, scheme, parent, taken or refused.
  var frameReports: [String: Int] = [:]
  /// How each subframe's parent was found (`register`), counted.
  var parentLookups: [String: Int] = [:]
  /// Calls from a subframe whose commit Chromium hadn't been told of for that extension (its report then goes first),
  /// and calls held for a new document's placeholder, counted by kind.
  var frameCallOrder: [String: Int] = [:]

  /// The stand-in's state for `page`, in a line (a failing test's log): documents, served tops, held calls.
  func debugState(for page: WebKitBrowserHandle) -> String {
    guard let standIn = standIns[ObjectIdentifier(page)] else { return "no stand-in" }
    let tops = standIn.tops.map { "\($0.key.prefix(6)):\($0.value.token.prefix(6))@\($0.value.generation)" }
    return "generation \(standIn.documentGeneration), tops \(tops), held \(standIn.heldForDocument.count), waiting "
      + "\(standIn.waiting.count), placeholder loading \(standIn.placeholderLoading) (\(standIn.placeholderWaiters.count) wait), "
      + "unserved \(standIn.unserved), renderer ended \(standIn.rendererEnds) (crashed \(standIn.crashed), down \(standIn.down)), at \(standIn.handle.state.url?.absoluteString ?? "-"), tab calls \(tabCallCounts), channels \(routeLog)"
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
    guard worldName.hasPrefix("WebExtension-"), let body = message.body as? [String: Any] else {
      return replyHandler(nil, "This page isn't connected to its extensions.")
    }
    receive(body, info: message.frameInfo, webView: message.webView, extensionID: String(worldName.dropFirst("WebExtension-".count)),
            ownFrame: false, replyHandler)
  }

  /// A message on the page-world handler (`frameHandlerName`). Heard only from a subframe whose origin WebKit gives as
  /// `chrome-extension://<id>` of an extension `page` runs (WebKit's `WKFrameInfo`, never anything the message says);
  /// anything else is refused without a word back (counted, `framesRefused`).
  fileprivate func frameMessage(_ message: WKScriptMessage, page: WebKitBrowserHandle) {
    let info = message.frameInfo
    let origin = info.securityOrigin
    let id = origin.host
    guard !info.isMainFrame, origin.protocol.lowercased() == "chrome-extension", handlers[ObjectIdentifier(page)]?.contains(id) == true,
          message.webView === page.webView, let body = message.body as? [String: Any], let call = body["call"] as? String else {
      framesRefused += 1
      return
    }
    let token = body["frame"] as? String ?? ""
    receive(body, info: info, webView: page.webView, extensionID: id, ownFrame: true) { [weak self, weak page] value, error in
      guard let self, let page else { return }
      self.replyToFrame(page.webView, info, token: token, extensionID: id, call: call, value: value, error: error)
    }
  }

  /// The answer to an extension frame's call `call`, into its document (in order with what else Dew sends there): the one
  /// that made the call only (`frameDispatch`).
  private func replyToFrame(_ webView: WKWebView, _ info: WKFrameInfo, token: String, extensionID: String, call: String, value: Any?,
                            error: String?) {
    let event: [String: Any] = ["kind": "reply", "call": call, "value": value ?? NSNull(), "error": error ?? NSNull()]
    let previous = dispatchChain
    let encoded = Self.encode(event)
    dispatchesPending += 1
    dispatchChain = Task { @MainActor [weak self, weak webView] in
      await previous?.value
      defer { self?.dispatchesPending -= 1 }
      guard let json = await encoded.value, let webView else { return }
      _ = try? await webView.callAsyncJavaScript(Self.frameDispatch, arguments: ["json": json, "token": token, "origin": "chrome-extension://\(extensionID)"],
                                                in: info, contentWorld: .page)
    }
  }

  /// A page's call: from an extension's content script (`ownFrame` false, its world's handler) or from its own frame.
  private func receive(_ body: [String: Any], info: WKFrameInfo, webView: WKWebView?, extensionID: String, ownFrame: Bool,
                       _ answer: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
    // Its answer reaches the page after what's already on its way there, as in Chrome's renderers: a storage change
    // comes before the answer to the set that made it.
    let replyHandler: @MainActor @Sendable (Any?, String?) -> Void = { [weak self] value, error in
      guard let self else { return answer(value, error) }
      self.afterDispatches { answer(value, error) }
    }
    guard let op = body["op"] as? String, let token = body["frame"] as? String,
          let standIn = standIns.values.first(where: { $0.page?.webView === webView }) else {
      return replyHandler(nil, "This page isn't connected to its extensions.")
    }
    // A document's token names one kind of document: a content script's can't speak as an extension's frame, or the reverse.
    if let known = standIn.frames[token], known.ownExtension != (ownFrame ? extensionID : nil) {
      return replyHandler(nil, "This page isn't connected to its extensions.")
    }
    // A top document the bridge doesn't serve yet: the page's new one, taken once its placeholder has started (held till
    // then); one the page has left is refused.
    // A top document that isn't the one served: taken by a placeholder started since the served one was (the page's new
    // document, or one back from WebKit's back-forward cache with its old token); without one, a new document waits for
    // it and one the page has left is refused.
    if info.isMainFrame, token != standIn.tops[extensionID]?.token {
      let unclaimed = standIn.documentGeneration > (standIn.tops[extensionID]?.generation ?? 0)
      if !unclaimed, standIn.retiredTops.contains(token) {
        return replyHandler(nil, "The page went to another document.")
      }
      guard unclaimed else {
        standIn.heldForDocument.append((run: { [weak self, weak webView] in
          guard let self else { return replyHandler(nil, "This page isn't connected to its extensions.") }
          self.receive(body, info: info, webView: webView, extensionID: extensionID, ownFrame: ownFrame, replyHandler)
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
    let registered = standIn.frames[token] != nil
    let frame = register(standIn, token: token, body: body, info: info, extensionID: extensionID)
    if ownFrame { frame.ownExtension = extensionID }
    // A subframe's document starts and goes: told to Chromium as that extension's webNavigation sees frames.
    if op == "hello" {
      reportFrame(standIn, extensionID, frame, "committed")
      return replyHandler(nil, nil)
    }
    // Any other call from a subframe whose commit wasn't told to the extension (its hello came before WebKit said its
    // top document was new, which forgot the frame): its commit goes first, as a Chromium frame's first message comes
    // after its commit.
    if frame.frameID > 0, !frame.committedFor.contains(extensionID) {
      let kind = registered ? "frame known" : "frame not known (forgotten at a new top document)"
      frameCallOrder["call before its frame's commit was told, \(kind)", default: 0] += 1
      reportFrame(standIn, extensionID, frame, "committed")
    }
    if op == "storageListen" {
      let listens = body["on"] as? Bool != false
      if listens, !frame.listensToStorage, let since = (body["since"] as? NSNumber)?.doubleValue {
        replayStorage(standIn, extensionID, frame, since: since)
      }
      frame.listensToStorage = listens
      return replyHandler(nil, nil)
    }
    if op == "frameEvent" {
      if let event = body["event"] as? String, ["domContentLoaded", "completed", "removed"].contains(event) {
        reportFrame(standIn, extensionID, frame, event)
        // Its document gone (unloaded, or its page put another document in its frame): forgotten, so nothing is sent to it,
        // or run in its frame, under the address it had. A content script's frame and an extension's own frame alike.
        if event == "removed", !Self.keepsRemovedFrames { forget(standIn, frame.token) }
      }
      return replyHandler(nil, nil)
    }
    if standIn.unserved { return replyHandler(nil, "This page isn't connected to its extensions.") }
    // Its stand-in isn't made yet (the page's first moments): the call waits for it.
    guard standIn.ready else {
      standIn.waiting.append((run: { [weak self, weak standIn] in
        guard let self, let standIn else { return replyHandler(nil, "This page isn't connected to its extensions.") }
        self.handle(op, body, standIn, extensionID, frame, replyHandler)
      }, fail: { replyHandler(nil, "This page isn't connected to its extensions.") }))
      return
    }
    // The stand-in's placeholder for the page's new document still loading: the call waits for it, behind the frame
    // reports held for it, as Chromium's own frames' first messages come after their commits. Sent now, it would reach
    // the extension before it was told of its frame, and Chromium would close its channel at the placeholder's commit.
    // Its renderer ended and it's waiting its turn to come back: this page goes first, and the call waits for it.
    if standIn.crashed, !standIn.down, !standIn.reviving {
      revivals.removeAll { $0 === standIn }
      revivals.insert(standIn, at: 0)
      reviveNext()
    }
    if standIn.placeholderLoading || (standIn.crashed && !standIn.down) {
      frameCallOrder["held for the placeholder, \(frame.frameID > 0 ? "subframe" : "top")", default: 0] += 1
      standIn.placeholderWaiters.append { [weak self, weak standIn] in
        guard let self, let standIn, self.standIns.values.contains(where: { $0 === standIn }) else {
          return replyHandler(nil, "This page isn't connected to its extensions.")
        }
        self.handle(op, body, standIn, extensionID, frame, replyHandler)
      }
      return
    }
    handle(op, body, standIn, extensionID, frame, replyHandler)
  }

  private func handle(_ op: String, _ body: [String: Any], _ standIn: StandIn, _ extensionID: String, _ frame: Frame,
                      _ replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
    if op == "send" || op == "connect" { trace(standIn, "\(op) from frame \(frame.frameID)") }
    switch op {
    case "send":
      retrying(standIn, attempt: { self.open(standIn, extensionID, frame, connect: false, name: "") }) { [weak self] key in
        guard let self, let key else { return replyHandler(nil, "Could not establish connection. Receiving end does not exist.") }
        let route = Route(standIn: standIn, extensionID: extensionID, pageKey: key, frames: [frame.token])
        self.noteRoute("send opened \(key.prefix(8))")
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
        let route = Route(standIn: standIn, extensionID: extensionID, pageKey: pageKey, frames: [frame.token])
        self.routes[key] = route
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
      storage(standIn, extensionID, area: area, method: method, args: body["args"] as? String, fromContentScript: frame.ownExtension == nil,
              replyHandler)
    case "currentTab" where frame.ownExtension != nil:
      // tabs.getCurrent from an extension's frame: the tab Chromium's copy sees the page as.
      let tab = DewExtensionBridge.tabID(ofBrowser: standIn.browserID)
      replyHandler(tab >= 0 ? "{\"id\":\(tab)}" : "null", nil)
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
  private func storage(_ standIn: StandIn, _ extensionID: String, area: String, method: String, args: String?, fromContentScript: Bool,
                       _ replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
    let started = DewExtensionBridge.storage(inBrowser: standIn.browserID, extension: extensionID, area: area, operation: method,
                                            argumentsJSON: args, fromContentScript: fromContentScript) { [weak self, weak standIn] ok, json in
      MainActor.assumeIsolated {
        if ok { return replyHandler(json, nil) }
        guard let self, let standIn, Self.errorText(json) == Self.notInProfile,
              Date().timeIntervalSince(standIn.documentStarted) < Self.startupRetry.window,
              self.standIns.values.contains(where: { $0 === standIn }) else { return replyHandler(nil, Self.errorText(json)) }
        Task { @MainActor [weak self, weak standIn] in
          try? await Task.sleep(for: Self.startupRetry.every)
          guard let self, let standIn else { return replyHandler(nil, Self.errorText(json)) }
          self.storage(standIn, extensionID, area: area, method: method, args: args, fromContentScript: fromContentScript, replyHandler)
        }
      }
    }
    if !started { replyHandler(nil, "Storage isn't available on this page.") }
  }

  private func register(_ standIn: StandIn, token: String, body: [String: Any], info: WKFrameInfo, extensionID: String) -> Frame {
    // A frame's address and origin are WebKit's (`WKFrameInfo`), never what the script says; its token only names it.
    // A subframe WebKit gives no address (one a page made and wrote itself) is `about:blank`, as Chromium names it.
    let given = info.request.url?.absoluteString ?? ""
    let url = given.isEmpty && !info.isMainFrame ? "about:blank" : given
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
      } else {
        frameID = self.frameID(standIn, key)
      }
      frame = Frame(token: token, frameID: frameID, webKitFrame: info.isMainFrame ? AnyHashable(0) : key, info: info, url: url,
                    origin: origin, parentTop: body["parentTop"] as? Bool == true)
      if !info.isMainFrame {
        // Its parent: the top, or the frame WebKit names as its parent, with the id that frame has or will have (a
        // parent whose own scripts haven't started yet, or never do, gets its id now).
        if frame.parentTop {
          frame.parentFrameID = 0
          parentLookups["top", default: 0] += 1
        } else if let parent = Self.parentHandle(info) {
          if let known = standIn.frameIDs[parent] {
            frame.parentFrameID = known
            parentLookups["named, known", default: 0] += 1
          } else {
            frame.parentFrameID = standIn.nextFrameID
            standIn.frameIDs[parent] = standIn.nextFrameID
            standIn.nextFrameID += 1
            parentLookups["named, not started", default: 0] += 1
          }
        } else {
          parentLookups["not named", default: 0] += 1
        }
      }
      if !info.isMainFrame {
        // A WebKit frame has one document at a time: its earlier one in this extension's world (the initial
        // about:blank before the address it loads, with `match_about_blank`) is gone, and off the channels it was on.
        for (old, earlier) in standIn.frames where old != token && earlier.webKitFrame == frame.webKitFrame
          && earlier.extensions.contains(extensionID) {
          forget(standIn, old)
        }
      }
      standIn.frames[token] = frame
    }
    frame.extensions.insert(extensionID)
    return frame
  }

  /// A frame's document that's gone (`token`): off the stand-in and the channels it was on, each closing when it was the
  /// last frame there.
  private func forget(_ standIn: StandIn, _ token: String) {
    standIn.frames[token] = nil
    for (key, route) in routes where route.standIn === standIn && route.frames.contains(token) {
      route.frames.removeAll { $0 == token }
      if route.frames.isEmpty { close(key) }
    }
  }

  /// A subframe's document as `extensionID`'s content scripts there name it (`committed` as they start, then
  /// `domContentLoaded`, `completed`, `removed`), told to Chromium: the extension's webNavigation lists the frame and
  /// gets its events. In order with the frame's calls; a new top document's subframes, told while its placeholder loads,
  /// reach extensions after its top frame's commit (patch 0077 holds them till then).
  private func reportFrame(_ standIn: StandIn, _ extensionID: String, _ frame: Frame, _ event: String) {
    guard frame.frameID > 0 else { return }
    if event == "committed" { frame.committedFor.insert(extensionID) }
    let run: @MainActor () -> Void = { [weak standIn] in
      guard let standIn else { return }
      var reported = standIn.reportedFrames[extensionID] ?? [:]
      if event == "committed" {
        reported[frame.frameID] = frame.token
      } else if reported[frame.frameID] != frame.token {
        return
      } else if event == "removed" {
        reported[frame.frameID] = nil
      }
      standIn.reportedFrames[extensionID] = reported
      var body: [String: Any] = ["event": event, "frameId": frame.frameID, "parentFrameId": frame.parentFrameID,
                                 "url": frame.url, "documentId": frame.token]
      if frame.parentFrameID > 0, let parent = reported[frame.parentFrameID] { body["parentDocumentId"] = parent }
      guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
      let taken = DewExtensionBridge.reportFrame(inBrowser: standIn.browserID, extension: extensionID, event: String(decoding: data, as: UTF8.self))
      self.trace(standIn, "told \(event) frame \(frame.frameID) parent \(frame.parentFrameID)\(taken ? "" : " (refused)")")
      // Kinds only (a test's count): the event, the address's scheme, whether the parent is known, and whether Chromium
      // took it.
      let scheme = frame.url.isEmpty ? "empty" : (URL(string: frame.url)?.scheme ?? "unreadable")
      let parent = frame.parentFrameID == 0 ? "top" : frame.parentFrameID > 0 ? "frame" : "unknown"
      self.frameReports["\(event) \(scheme) parent \(parent) \(taken ? "taken" : "refused")", default: 0] += 1
    }
    // While a placeholder loads it goes at once: patch 0077 holds it and sends it right after Chromium's onCommitted for
    // the stand-in's new top document, in that task, so extensions get the top frame's commit first.
    if !standIn.ready {
      trace(standIn, "\(event) frame \(frame.frameID) held (not ready)")
      standIn.waiting.append((run: run, fail: {}))
    } else {
      run()
    }
  }

  /// A channel from `frame` (the stand-in's top frame for the page's own, a named frame otherwise).
  private func open(_ standIn: StandIn, _ extensionID: String, _ frame: Frame, connect: Bool, name: String) -> String? {
    let named: [String: Any]? = frame.frameID == 0 ? nil : [
      "frameId": frame.frameID, "parentFrameId": frame.parentFrameID, "documentId": frame.token,
      "url": frame.url, "origin": frame.origin,
    ]
    return DewExtensionBridge.openPort(inBrowser: standIn.browserID, extension: extensionID, frame: named,
                                      extensionFrame: frame.ownExtension == extensionID,
                                      connect: connect, name: name)
  }

  // MARK: From Chromium

  private func event(_ event: [String: Any]) {
    // E2E: a held channel's later events (its message, its close) wait with it, in order.
    if let held = heldConnects, TestLaunch.isE2E(), let key = event["port"] as? String,
       event["event"] as? String == "connect" || held.contains(where: { $0["port"] as? String == key }) {
      heldConnects?.append(event)
      return
    }
    switch event["event"] as? String {
    case "message": message(event)
    case "disconnect": disconnect(event)
    case "connect": connect(event)
    case "storageChanged": storageChanged(event)
    case "inject": inject(event)
    case "capture": capture(event)
    case "placeholderReady": placeholderReady(event)
    case "tabCall": tabCall(event)
    case "extensionStateChanged": extensionStateChanged(event)
    default: break
    }
  }

  /// The last 40 channel events (a failing test's look): sends opened, answers, messages for no channel, disconnects.
  private(set) var routeLog: [String] = []
  private func noteRoute(_ line: String) {
    routeLog.append(line)
    if routeLog.count > 40 { routeLog.removeFirst() }
  }

  private func message(_ event: [String: Any]) {
    guard let key = event["port"] as? String, let route = routes[key] else {
      noteRoute("message for no channel \((event["port"] as? String)?.prefix(8) ?? "-")")
      return
    }
    if route.reply != nil { noteRoute("answer on \(key.prefix(8))") }
    let data = event["data"] as? String ?? "null"
    if let reply = route.reply {
      // The answer to the page's one-time message: the channel's done.
      route.reply = nil
      routes[key] = nil
      reply(data, nil)
      DewExtensionBridge.closePort(key, error: nil)
      return
    }
    let encoded = Self.encode(["kind": "message", "port": route.pageKey, "data": data])
    route.enqueue { [weak self, weak route] in
      guard let self, let route, let json = await encoded.value else { return }
      for token in route.frames {
        // A frame gone meanwhile (its document replaced) is done with the channel.
        if await self.dispatchAwaiting(route.standIn, route.extensionID, token, json: json) == nil, self.routes[key] === route {
          route.frames.removeAll { $0 == token }
          if route.frames.isEmpty { self.close(key) }
        }
      }
    }
  }

  private func disconnect(_ event: [String: Any]) {
    noteRoute("disconnect \((event["port"] as? String)?.prefix(8) ?? "-") \(event["error"] as? String ?? "")")
    guard let key = event["port"] as? String, let route = routes.removeValue(forKey: key) else { return }
    pageKeys[route.pageKey] = nil
    let error = event["error"] as? String ?? ""
    if let reply = route.reply {
      // No answer: Chrome's promise has nothing (no listener answered), or the error (no receiver).
      error.isEmpty ? reply(nil, nil) : reply(nil, error)
      return
    }
    let encoded = Self.encode(["kind": "disconnect", "port": route.pageKey, "error": error])
    route.enqueue { [weak self, weak route] in
      guard let self, let route, let json = await encoded.value else { return }
      for token in route.frames { _ = await self.dispatchAwaiting(route.standIn, route.extensionID, token, json: json) }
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
    // Opened while the page still had an earlier document (before its latest placeholder): that document is gone, and
    // the channel with it, as in Chrome. Never the page's new document, whose frames may be here by now (events come on
    // a sequence of their own, so one can reach Dew after the page moved on).
    let loads = (event["placeholderLoads"] as? NSNumber)?.intValue ?? -1
    if loads != standIn.placeholderLoads {
      noteRoute("connect \(key.prefix(8)) for an earlier document (\(loads) of \(standIn.placeholderLoads))")
      DewExtensionBridge.closePort(key, error: "Could not establish connection. Receiving end does not exist.")
      return
    }
    let frameID = (event["frameId"] as? NSNumber)?.intValue ?? -1
    let documentID = event["documentId"] as? String ?? ""
    // Its content scripts' frames only: tabs.sendMessage and tabs.connect reach content scripts, never the extension's own
    // pages framed in the tab (as in Chrome).
    let frames = standIn.frames.values.filter { $0.extensions.contains(extensionID) && $0.ownExtension == nil }
    // A document id names a WebKit subframe by its token; any other is the stand-in's own document, which Chromium
    // checked: the page's top frame (`sender.documentId` of a message from it).
    let named = frames.filter { $0.token.caseInsensitiveCompare(documentID) == .orderedSame }
    // Every frame: the top, and the subframes whose document Chromium had when it opened (a subframe that has moved on
    // to another document since, or came after, isn't the one it was sent to).
    let listed = Set(((event["frameDocuments"] as? [String]) ?? []).map { $0.lowercased() })
    let targets = documentID.isEmpty
      ? frames.filter { frameID < 0 ? ($0.frameID == 0 || listed.contains($0.token.lowercased())) : $0.frameID == frameID }
      : !named.isEmpty ? named : frames.filter { $0.frameID == 0 && (frameID < 0 || frameID == 0) }
    let channelType = event["channelType"] as? String ?? "sendMessage"
    noteRoute("connect \(key.prefix(8)) frame \(frameID): \(targets.count) of \(frames.count) frames\(frameID < 0 ? ", \(listed.count) listed" : "")")
    guard !targets.isEmpty else {
      DewExtensionBridge.closePort(key, error: "Could not establish connection. Receiving end does not exist.")
      return
    }
    let route = Route(standIn: standIn, extensionID: extensionID, pageKey: key, frames: targets.map(\.token))
    route.oneTime = channelType == "sendMessage"
    routes[key] = route
    let connectEvent: [String: Any] = [
      "kind": "connect", "port": key, "channelType": channelType,
      "name": event["channelName"] as? String ?? "", "sender": event["sender"] as? [String: Any] ?? [:],
    ]
    // Told to each frame before any message (`enqueue`). Frames with no listener aren't on the channel (Chrome's
    // receiving end is the frames that listen); none at all: no receiving end.
    let encoded = Self.encode(connectEvent)
    route.enqueue { [weak self, weak route] in
      guard let self, let route else { return }
      let json = await encoded.value
      var listening: [String] = []
      for token in route.frames {
        let answer = json == nil ? nil : await self.dispatchAwaiting(standIn, extensionID, token, json: json!)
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
    // Its size: the engine's, which parsed the change off the main thread (a change can be megabytes).
    let size = (event["bytes"] as? NSNumber)?.intValue ?? 0
    keepStorageChange(extensionID, profile: profile, area: area, changes: changes, size: size)
    if sizesStorageChanges {
      let encoded = Self.encode(["kind": "storage", "area": area, "changes": changes])
      Task { @MainActor [weak self] in if let json = await encoded.value { self?.noteStorageSize(json.utf8.count) } }
    }
    for standIn in standIns.values where standIn.profileFolder == profile {
      let all = standIn.frames.values.filter { $0.extensions.contains(extensionID) }
      let tokens = all.filter(\.listensToStorage).map(\.token)
      storageSends.changes += 1
      storageSends.frames += all.count
      storageSends.listening += tokens.count
      guard !tokens.isEmpty else { continue }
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
    // Its access was checked for this address: elsewhere by now, it's refused. The script checks the same in the page
    // itself (its origin), for a navigation between now and when it runs.
    let checked = event["url"] as? String
    if let checked, page.webView.url?.absoluteString != checked {
      DewExtensionBridge.answerInjection(request, frames: nil, error: "The page has moved on.")
      return
    }
    let topOrigin = Self.origin(of: (checked.flatMap(URL.init(string:))) ?? page.webView.url)
    let kind = event["kind"] as? String ?? "script"
    let sources = event["sources"] as? [String] ?? []
    let files = event["files"] as? [String] ?? []
    let mainWorld = event["mainWorld"] as? Bool == true
    let userOrigin = event["userOrigin"] as? Bool == true
    let generation = standIn.documentGeneration
    let allFrames = event["allFrames"] as? Bool == true
    let frameIDs = Set((event["frameIds"] as? [NSNumber] ?? []).map(\.intValue))
    let documentIDs = Set((event["documentIds"] as? [String] ?? []).map { $0.uppercased() })
    // The frames it's for: the top frame by default, all with `allFrames`, or those named. The top frame goes at once.
    // The rest come from WebKit's list of the page's frames, asked for now and used once the top frame is done: the
    // extension's next call to the top frame can't run before this one, and a frame its script makes there isn't in it.
    let known = knownFrames(standIn, extensionID)
    var targets: [InjectionTarget] = []
    var listing: Task<[ListedFrame]?, Never>?
    if !documentIDs.isEmpty {
      targets = known.values.filter { $0.token.map { documentIDs.contains($0.uppercased()) } ?? false }
    } else if allFrames {
      targets = [known[0] ?? .top]
      listing = Self.listFrames(page.webView)
      if listing == nil { targets += known.values.filter { $0.id != 0 }.sorted { $0.id < $1.id } }
    } else {
      let ids = frameIDs.isEmpty ? [0] : frameIDs
      targets = ids.sorted().compactMap { id in id == 0 ? known[0] ?? .top : known[id] }
      // An id given for a frame no extension's script has spoken from yet (a call in the page's world gave it).
      let given = Set(standIn.frameIDs.values)
      if ids.contains(where: { $0 != 0 && known[$0] == nil && given.contains($0) }) { listing = Self.listFrames(page.webView) }
    }
    guard !targets.isEmpty || listing != nil else {
      DewExtensionBridge.answerInjection(request, frames: nil, error: "No frame with that id in the tab.")
      return
    }
    // Each subframe it runs in must be one the extension may access (the top frame was checked by Chromium).
    let mayAccess = { (target: InjectionTarget) in target.id == 0 || Self.canAccess(standIn, extensionID, target) }
    let found = targets.count
    targets = targets.filter(mayAccess)
    guard !targets.isEmpty || listing != nil else {
      DewExtensionBridge.answerInjection(request, frames: nil, error: "Cannot access contents of the page.")
      return
    }
    let queue = InjectionQueue(targets, found: found)
    if let listing {
      queue.more = { [weak self, weak standIn, weak page] in
        let listed = await listing.value
        if TestLaunch.isE2E(), let page, let hold = Self.testAfterFrameListing { await hold(page) }
        // The list is of the document that was checked; one the page has left since has nothing more to run in.
        guard let self, let standIn, let page, standIn.documentGeneration == generation else { return (0, []) }
        var subframes = self.subframes(standIn, extensionID, listed).filter { allFrames || (frameIDs.contains($0.id) && known[$0.id] == nil) }
        let webView = page.webView
        let asked = subframes.indices.filter { !Self.hasWebAddress(subframes[$0]) }.map { at in
          let info = subframes[at].info
          return (at, Task { @MainActor in
            (try? await webView.callAsyncJavaScript("return self.origin;", arguments: [:], in: info, contentWorld: WebKitPageScripts.world)) as? String
          })
        }
        for (at, own) in asked { subframes[at].origin = await own.value }
        return (subframes.count, subframes.filter(mayAccess))
      }
    }
    let world: WKContentWorld = mainWorld ? .page : Self.world(extensionID)
    let cssSources = kind == "removeCSS" && sources.isEmpty
      ? files.compactMap { file in self.cloneFolders[extensionID].flatMap { try? String(contentsOf: $0.appending(path: file), encoding: .utf8) } }
      : sources
    // Which sources for the page's world are one expression: decided here, before anything reaches the page, and in
    // this step, so calls still reach the page in the order they came.
    let expressions = mainWorld ? sources.map(Self.expression) : []
    // The page isn't kept while WebKit lists its frames: closed by then, there's nothing left to run in.
    Task { @MainActor [weak page] in
      var results: [[String: Any]] = []
      while let target = await queue.next() {
        guard let page else { break }
        var result: [String: Any] = ["frameId": target.id]
        if let token = target.token { result["documentId"] = token }
        // Access was checked for the document a subframe's content script said hello from, and for the top frame's address
        // when the request came; WebKit runs script in whatever document the frame holds when it runs. So the script
        // itself first checks, before anything else runs, that it's still that document: in a subframe in the extension's
        // world, Dew's bridge there with that document's token; in the page's world, in the top frame (whose bridge, if
        // any, Dew may put there below), and in a subframe where the extension has no bridge yet, the origin that was
        // checked. Unconfirmed, nothing runs (`Self.refused`).
        let byOrigin = mainWorld || target.id == 0 || !target.bridged
        let checkedOrigin = target.id == 0 ? topOrigin : target.origin
        var guardArguments: [String: Any] = byOrigin ? ["__dewOrigin": checkedOrigin ?? ""] : ["__dewToken": target.token ?? ""]
        var guardScript = !byOrigin ? Self.extensionWorldGuard : target.id == 0 || mainWorld ? Self.pageWorldGuard : Self.ownWorldGuard
        if byOrigin ? (checkedOrigin ?? "null") == "null" : target.token == nil {
          result["error"] = Self.refusedError
          results.append(result)
          continue
        }
        do {
          switch kind {
          case "insertCSS" where target.id == 0 && Self.userSheetsInTopFrame, "removeCSS" where target.id == 0 && Self.userSheetsInTopFrame:
            // The top frame's CSS is a user stylesheet of WebKit's on this page alone: the page doesn't see it, and it
            // cascades at the level the extension asked for, as in Chrome. Then a round trip into the frame, ordered after
            // it, checks it's still the document that was checked (else it comes off) and has it in before the answer.
            guard standIn.documentGeneration == generation else {
              result["error"] = Self.refusedError
              break
            }
            let changed = kind == "insertCSS"
              ? insertSheets(standIn, page, extensionID, cssSources, user: userOrigin)
              : removeSheets(standIn, page, extensionID, cssSources, user: userOrigin)
            let answer = try await page.webView.callAsyncJavaScript(guardScript + "return true;", arguments: guardArguments, in: nil,
                                                                    contentWorld: Self.world(extensionID))
            if answer as? String == Self.refused || standIn.documentGeneration != generation {
              if kind == "insertCSS" { removeSheets(standIn, page, changed) }
              result["error"] = Self.refusedError
            }
          case "insertCSS", "removeCSS":
            if kind == "insertCSS" { Self.e2eStyleElementInserts += 1 }
            let answer = try await page.webView.callAsyncJavaScript(guardScript + Self.styleScript,
                                                                    arguments: ["sheets": cssSources, "add": kind == "insertCSS", "user": userOrigin]
                                                                      .merging(guardArguments) { a, _ in a },
                                                                    in: target.info, contentWorld: Self.world(extensionID))
            if answer as? String == Self.refused { result["error"] = Self.refusedError }
          default:
            var value: Any?
            // Code run in the extension's world talks to the extension through Dew's shim, there already when the
            // extension's own content scripts ran in the frame, else put there first (an extension with none, whose
            // popup injects its script on a click). In a world WebKit never set up (the page was open before the
            // extension loaded), the shim stands on what WebKit's namespace would have given it; never in the page's
            // own world.
            // The shim goes only into the document that was checked. A subframe that takes it is known by its token from
            // then on, for this call's own scripts too.
            var refusedHere = false
            if !mainWorld, target.id == 0 || !target.bridged {
              let namespace = self.namespaceStandIn(extensionID, private: page.profile.isIncognito)
              let shimmed = try? await page.webView.callAsyncJavaScript(guardScript + WebKitExtensionShim.source + Self.bridgeToken,
                                                                       arguments: (namespace.map { ["__dewNamespace": $0] } ?? [:]).merging(guardArguments) { a, _ in a },
                                                                       in: target.info, contentWorld: world)
              refusedHere = shimmed as? String == Self.refused
              if !refusedHere, let token = shimmed as? String {
                result["documentId"] = token
                if target.id != 0 {
                  guardArguments = ["__dewToken": token]
                  guardScript = Self.extensionWorldGuard
                }
              }
            }
            for (index, source) in sources.enumerated() where !refusedHere {
              // In the page's own world the page's policy counts, and many refuse eval: never eval there. A script that
              // throws, or whose value can't come back, answers nothing and the next one still runs, as in Chrome.
              value = mainWorld
                ? try await Self.runInPageWorld(source, expression: expressions[index], origin: checkedOrigin ?? "", in: target.info, of: page.webView)
                : try await Self.caughtValue {
                  try await page.webView.callAsyncJavaScript(guardScript + Self.caught("(0, eval)(source)"),
                                                             arguments: ["source": source].merging(guardArguments) { a, _ in a },
                                                             in: target.info, contentWorld: world)
                }
              if value as? String == Self.refused { refusedHere = true }
            }
            if refusedHere {
              result["error"] = Self.refusedError
            } else if let value, JSONSerialization.isValidJSONObject([value]) {
              result["result"] = value
            }
          }
        } catch {
          result["error"] = String(describing: error)
        }
        results.append(result)
      }
      if results.isEmpty {
        let error = queue.found == 0 ? "No frame with that id in the tab." : "Cannot access contents of the page."
        DewExtensionBridge.answerInjection(request, frames: nil, error: error)
      } else {
        DewExtensionBridge.answerInjection(request, frames: results, error: nil)
      }
    }
  }

  // MARK: The frames an injection goes into

  /// A frame an extension's script or CSS is for.
  private struct InjectionTarget {
    let id: Int
    /// Its document, where the calling extension's script has said hello there: Dew's bridge is then in the extension's
    /// world, under that token. Another extension's token is never given to it.
    var token: String?
    var bridged = false
    /// nil for the top frame.
    var info: WKFrameInfo?
    var origin: String?
    static let top = InjectionTarget(id: 0)
  }

  /// The frames of one injection in the order it goes into them, and what's found of the rest once those are done.
  @MainActor private final class InjectionQueue {
    private var targets: ArraySlice<InjectionTarget>
    /// How many frames it was for, those the extension may not access included.
    private(set) var found: Int
    var more: (@MainActor () async -> (found: Int, targets: [InjectionTarget]))?

    init(_ targets: [InjectionTarget], found: Int) {
      self.targets = targets[...]
      self.found = found
    }

    func next() async -> InjectionTarget? {
      if targets.isEmpty, let more {
        self.more = nil
        let rest = await more()
        found += rest.found
        targets = rest.targets[...]
      }
      return targets.popFirst()
    }
  }

  /// A frame of a page as WebKit lists it, made and read on the main thread.
  private struct ListedFrame: @unchecked Sendable { let info: WKFrameInfo; let key: AnyHashable }

  /// WebKit's frame tree (`_frames:`, SPI, the same on macOS 15, 26 and 27; no public call names a page's frames), asked
  /// for at once: the subframes, each after the one it's in. nil without the call, or where its frames have no handle to
  /// tell them apart by; its answer nil when WebKit gave no tree.
  private static func listFrames(_ webView: WKWebView) -> Task<[ListedFrame]?, Never>? {
    let selector = NSSelectorFromString("_frames:")
    guard webView.responds(to: selector), WKFrameInfo.instancesRespond(to: NSSelectorFromString("_handle")) else { return nil }
    typealias Frames = @convention(c) (AnyObject, Selector, @escaping @convention(block) (NSObject?) -> Void) -> Void
    let (answers, answer) = AsyncStream.makeStream(of: FrameTree.self)
    unsafeBitCast(webView.method(for: selector), to: Frames.self)(webView, selector) {
      answer.yield(FrameTree(root: $0))
      answer.finish()
    }
    return Task { @MainActor in
      var listed: [ListedFrame] = []
      @MainActor func add(_ node: NSObject) {
        guard node.responds(to: NSSelectorFromString("childFrames")), let children = node.value(forKey: "childFrames") as? [NSObject] else { return }
        for child in children {
          guard child.responds(to: NSSelectorFromString("info")), let info = child.value(forKey: "info") as? WKFrameInfo else { continue }
          if let key = handle(info) { listed.append(ListedFrame(info: info, key: key)) }
          add(child)
        }
      }
      var tree: FrameTree?
      for await given in answers { tree = given }
      guard let root = tree?.root else { return nil }
      add(root)
      return listed
    }
  }

  /// WebKit's answer to `_frames:`, made and read on the main thread; it only passes through a stream.
  private struct FrameTree: @unchecked Sendable { let root: NSObject? }

  /// The frames extensions' scripts have said hello from, by id, each under `extensionID`'s own token, if it has one.
  private func knownFrames(_ standIn: StandIn, _ extensionID: String) -> [Int: InjectionTarget] {
    var known: [Int: InjectionTarget] = [:]
    for frame in standIn.frames.values {
      let bridged = frame.extensions.contains(extensionID)
      if let seen = known[frame.frameID], seen.bridged || !bridged { continue }
      known[frame.frameID] = InjectionTarget(id: frame.frameID, token: bridged ? frame.token : nil, bridged: bridged, info: frame.frameID == 0 ? nil : frame.info,
                                             origin: frame.frameID == 0 ? nil : Self.checkedOrigin(frame.info))
    }
    return known
  }

  /// The page's subframes as WebKit `listed` them, each with the id extensions know it by: one no extension's script has
  /// spoken from gets the id its first hello will find (`register`). Those known, when WebKit gave no list.
  private func subframes(_ standIn: StandIn, _ extensionID: String, _ listed: [ListedFrame]?) -> [InjectionTarget] {
    let known = knownFrames(standIn, extensionID)
    guard let listed else { return known.values.filter { $0.id != 0 }.sorted { $0.id < $1.id } }
    return listed.map { frame in
      let id = frameID(standIn, frame.key)
      return InjectionTarget(id: id, token: known[id]?.token, bridged: known[id]?.bridged ?? false, info: frame.info,
                             origin: Self.checkedOrigin(frame.info))
    }
  }

  /// The origin the script checks for in a subframe: a server's page's by its address, as its access is, since WebKit can
  /// give a sandboxed one none of its own (macOS 15); any other as WebKit has it.
  private static func checkedOrigin(_ info: WKFrameInfo) -> String {
    guard let url = info.request.url, ["http", "https"].contains(url.scheme?.lowercased()) else { return origin(info.securityOrigin) }
    return origin(of: url)
  }

  /// The id of the page's subframe `key`: the one it has, or the next.
  private func frameID(_ standIn: StandIn, _ key: AnyHashable) -> Int {
    if let known = standIn.frameIDs[key] { return known }
    defer { standIn.nextFrameID += 1 }
    standIn.frameIDs[key] = standIn.nextFrameID
    return standIn.nextFrameID
  }

  /// Whether the subframe `target` holds a page from a server or a file. That one is checked by its address, sandboxed or
  /// not, as in Chrome. Any other (a blank frame, a blob) goes by the origin its document has, none when it's sandboxed:
  /// WebKit's list can leave that out (macOS 26, a blank frame) or give the address's in its place, so it's asked for in
  /// Dew's own world, where the page can't answer for it.
  private static func hasWebAddress(_ target: InjectionTarget) -> Bool {
    ["http", "https", "file"].contains(target.info?.request.url?.scheme?.lowercased())
  }

  /// Whether `extensionID` may access the subframe `target`: by its address, or by its origin when that isn't one a
  /// server or a file gave (a frame the page wrote itself), as the engine checks a content script's frame. One with
  /// neither is left to the check in the script, which refuses it.
  private static func canAccess(_ standIn: StandIn, _ extensionID: String, _ target: InjectionTarget) -> Bool {
    var url = target.info?.request.url
    if !hasWebAddress(target), let origin = target.origin, origin != "null" { url = URL(string: origin) }
    guard let url, !url.absoluteString.isEmpty else { return true }
    return DewExtensionBridge.canAccess(inBrowser: standIn.browserID, extension: extensionID, url: url)
  }

  // MARK: Inserted CSS

  /// An extension's CSS in a page's top document, as a WebKit user stylesheet: what removeCSS matches it by (the
  /// extension, the text and the level, as Chrome does).
  struct InsertedSheet {
    let extensionID: String
    let css: String
    let user: Bool
    let sheet: NSObject
  }

  /// Whether the top frame's insertCSS goes in as WebKit user stylesheets (`UserSheets`): when this WebKit has them, and
  /// not in an E2E step that asks for style elements.
  static var userSheetsInTopFrame: Bool { UserSheets.available && !(testStyleElementsOnly && TestLaunch.isE2E()) }
  /// For an E2E step that sets it: insertCSS always as style elements (the path a WebKit without user stylesheets takes).
  static var testStyleElementsOnly = false
  /// How many insertCSS went in as style elements (a subframe's, or every one without user stylesheets), for E2E steps.
  static var e2eStyleElementInserts = 0

  /// Extension `extensionID`'s `sources` in the top document of `standIn`'s page, at user or author level: the sheets
  /// added.
  @discardableResult
  private func insertSheets(_ standIn: StandIn, _ page: WebKitBrowserHandle, _ extensionID: String, _ sources: [String],
                            user: Bool) -> [InsertedSheet] {
    let controller = page.webView.configuration.userContentController
    var added: [InsertedSheet] = []
    for css in sources {
      guard let sheet = UserSheets.make(css, for: page.webView, user: user, world: Self.sheetWorld(extensionID)) else { continue }
      _ = controller.perform(UserSheets.add, with: sheet)
      added.append(InsertedSheet(extensionID: extensionID, css: css, user: user, sheet: sheet))
    }
    standIn.insertedSheets += added
    trace(standIn, "\(extensionID.prefix(6)) inserted \(added.count) user stylesheets (\(user ? "user" : "author"))")
    return added
  }

  /// Extension `extensionID`'s sheets of the same text and level taken off (every one: Chrome keeps one per text).
  @discardableResult
  private func removeSheets(_ standIn: StandIn, _ page: WebKitBrowserHandle, _ extensionID: String, _ sources: [String],
                            user: Bool) -> [InsertedSheet] {
    let texts = Set(sources)
    let matching = standIn.insertedSheets.filter { $0.extensionID == extensionID && $0.user == user && texts.contains($0.css) }
    removeSheets(standIn, page, matching)
    return matching
  }

  private func removeSheets(_ standIn: StandIn, _ page: WebKitBrowserHandle, _ sheets: [InsertedSheet]) {
    guard !sheets.isEmpty else { return }
    let controller = page.webView.configuration.userContentController
    for item in sheets { _ = controller.perform(UserSheets.remove, with: item.sheet) }
    standIn.insertedSheets.removeAll { item in sheets.contains { $0.sheet === item.sheet } }
  }

  /// The page's top document went (a new one, or the page closed): every sheet inserted there comes off its content
  /// controller (WebKit stops applying them to a new document, but would keep them).
  private func dropInsertedSheets(_ standIn: StandIn, from page: WebKitBrowserHandle) {
    removeSheets(standIn, page, standIn.insertedSheets)
  }

  /// The world a sheet is grouped under: one of Dew's per extension, so nothing that takes off a world's sheets reaches
  /// WebKit's own for the extension's manifest CSS.
  static func sheetWorld(_ id: String) -> WKContentWorld { WKContentWorld.world(name: "DewInsertedCSS-\(id)") }

  /// For E2E steps: how many inserted sheets `page`'s top document has.
  func insertedSheetCount(for page: WebKitBrowserHandle) -> Int { standIns[ObjectIdentifier(page)]?.insertedSheets.count ?? 0 }

  /// WebKit's user stylesheets (`_WKUserStyleSheet`, SPI, the same on macOS 15, 26 and 27): one scoped to a web view's
  /// top frame, at user or author level, added to and taken off its content controller. Used only when the class, its
  /// initializer with the expected shape and both controller calls are there.
  enum UserSheets {
    static let initializer = NSSelectorFromString(
      "initWithSource:forWKWebView:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:baseURL:level:contentWorld:")
    static let add = NSSelectorFromString("_addUserStyleSheet:")
    static let remove = NSSelectorFromString("_removeUserStyleSheet:")
    /// The initializer's type encoding: the object arguments, a BOOL, and the level as an NSInteger.
    static let encoding = "@76@0:8@16@24B32@36@44@52q60@68"
    /// `_WKUserStyleLevel`.
    static let userLevel = 0, authorLevel = 1

    static let available: Bool = {
      guard let cls = NSClassFromString("_WKUserStyleSheet"), let method = class_getInstanceMethod(cls, initializer),
            let types = method_getTypeEncoding(method), String(cString: types) == encoding,
            WKUserContentController.instancesRespond(to: add), WKUserContentController.instancesRespond(to: remove) else { return false }
      return true
    }()

    private typealias Alloc = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
    private typealias Initialize = @convention(c) (UnsafeMutableRawPointer, Selector, NSString, WKWebView, Bool, NSArray?, NSArray?, NSURL?,
                                                   Int, WKContentWorld) -> UnsafeMutableRawPointer?

    /// A sheet of `css` for `view`'s top frame only. `alloc` and `init` hand back owned objects: taken as such.
    @MainActor static func make(_ css: String, for view: WKWebView, user: Bool, world: WKContentWorld) -> NSObject? {
      guard available, let cls = NSClassFromString("_WKUserStyleSheet"), let allocMethod = class_getClassMethod(cls, NSSelectorFromString("alloc")),
            let initMethod = class_getInstanceMethod(cls, initializer) else { return nil }
      let alloc = unsafeBitCast(method_getImplementation(allocMethod), to: Alloc.self)
      let initialize = unsafeBitCast(method_getImplementation(initMethod), to: Initialize.self)
      guard let blank = alloc(cls, NSSelectorFromString("alloc")),
            let made = initialize(blank, initializer, css as NSString, view, true, nil, nil, nil, user ? userLevel : authorLevel, world) else { return nil }
      return Unmanaged<NSObject>.fromOpaque(made).takeRetainedValue()
    }
  }

  /// insertCSS / removeCSS in a frame: style elements of the extension's, added or removed by their text.
  /// For an E2E step that sets it: frames are kept when their document says it's gone ("removed" doesn't arrive, as after
  /// a crash in the old document or a `document.open()`), so what injection then finds is checked only in the script
  /// itself. Ignored outside E2E.
  static var testKeepRemovedFrames = false
  /// For an E2E step: channels the extension opens, and what follows on them, are held here (non-nil) until
  /// `releaseHeldConnects`, as a busy events sequence holds them, so the page can move on to another document meanwhile.
  /// Ignored outside E2E.
  var heldConnects: [[String: Any]]?
  func releaseHeldConnects() {
    let held = heldConnects ?? []
    heldConnects = nil
    for held in held { event(held) }
  }
  /// For an E2E step: runs once a page's frames are listed for an extension's script or CSS, before it goes into them, so
  /// a frame can go elsewhere in between. Ignored outside E2E.
  static var testAfterFrameListing: (@MainActor (WebKitBrowserHandle) async -> Void)?
  static var keepsRemovedFrames: Bool { testKeepRemovedFrames && TestLaunch.isE2E() }

  /// What a guarded injection answers when its frame no longer holds the document that was checked (nothing else ran).
  static let refused = "__dewFrameMovedOn"
  /// What a page-world file throws, where the page sees it, in a frame that has moved on.
  static let movedOn = "The page has moved on"
  static let refusedError = "Cannot access contents of the frame: its document has changed."
  /// The first lines of a script run in an extension's world in a subframe: it goes on only in the document whose token
  /// was checked (Dew's bridge there, made by that document's content script).
  static let extensionWorldGuard = """
    if (!(globalThis.__dewBridge && globalThis.__dewBridge.frame === __dewToken)) return '\(refused)';

    """
  /// The same by origin (`world: 'MAIN'`, and the top frame in either world): the frame's document still on the origin
  /// that was checked.
  static let pageWorldGuard = """
    if (location.origin !== __dewOrigin) return '\(refused)';

    """
  /// The same in an extension's own world: a server's page by its address's origin, which a sandboxed one keeps there
  /// alone; any other document by its own (a blank frame's `location` has none), which the page can't touch in this world.
  static let ownWorldGuard = """
    if ((location.protocol === 'http:' || location.protocol === 'https:' ? location : self).origin !== __dewOrigin) return '\(refused)';

    """
  /// After the shim: the token of the bridge in this document.
  static let bridgeToken = "\nreturn globalThis.__dewBridge ? globalThis.__dewBridge.frame : null;"

  /// `expression` awaited as a function's body, answering `{ value }`, or `{}` when it throws or its promise rejects.
  static func caught(_ expression: String) -> String { "try { return { value: await (\n\(expression)\n) }; } catch { return {}; }" }

  /// What a `caught` script answers: its value, nothing when it threw or its value can't come back, else the guard's.
  static func caughtValue(_ run: () async throws -> Any?) async throws -> Any? {
    do {
      let answer = try await run()
      return (answer as? [String: Any]).map { $0["value"] } ?? answer
    } catch let error as WKError where error.code == .javaScriptResultTypeIsUnsupported {
      return nil
    }
  }

  /// `source` as the expression it is, when it's one (every `func` is: "(function)(arguments)"), else nil. JavaScriptCore's
  /// parser decides: it runs nothing. It reads the text as an async arrow's body, as the page will await it, inside
  /// brackets the page's wrapper doesn't use, so text that would close that wrapper isn't one.
  static func expression(_ source: String) -> String? {
    var expression = source.trimmingCharacters(in: .whitespacesAndNewlines)
    if expression.hasSuffix(";") { expression.removeLast() }
    guard expression.hasPrefix("(") else { return nil }
    let parser = Self.parser ?? JSGlobalContextCreate(nil)
    Self.parser = parser
    let text = Array("async () => [(\n\(expression)\n)]".utf16)
    let script = JSStringCreateWithCharacters(text, text.count)
    defer { JSStringRelease(script) }
    return JSCheckScriptSyntax(parser, script, nil, 0, nil) ? expression : nil
  }
  private static var parser: JSGlobalContextRef?

  /// `source` in the page's own world, never through eval (a page's policy can refuse it there), as WebKit's own
  /// extensions run theirs. An `expression` is a function's body, after the origin check, and is awaited, as in Chrome.
  /// Anything else is a program, so its declarations are global, and isn't awaited: one that ends in a promise, or in
  /// anything else that can't come back, answers nothing. A program's declarations are made before its check runs, so in
  /// a document that has moved on its function and var names are left there, and its let, const and class names too,
  /// unusable, though none of its code runs (WebKit's own extensions run the whole file there).
  private static func runInPageWorld(_ source: String, expression: String?, origin: String, in frame: WKFrameInfo?,
                                     of webView: WKWebView) async throws -> Any? {
    if let expression {
      return try await caughtValue {
        try await webView.callAsyncJavaScript(pageWorldGuard + caught(expression), arguments: ["__dewOrigin": origin], in: frame, contentWorld: .page)
      }
    }
    // The check goes first, so a file's own "use strict", after any comments, is said again ahead of it.
    let directive = #"^(?:\s++|//[^\n]*+|/\*(?:[^*]++|\*(?!/))*+\*/)*+(["'])use strict\1"#
    let strict = source.range(of: directive, options: .regularExpression) == nil ? "" : "'use strict'; "
    do {
      return try await webView.evaluateJavaScript("\(strict)if (location.origin !== \(jsonString(origin))) throw '\(movedOn)';\n\(source)",
                                                  in: frame, contentWorld: .page)
    } catch let error as NSError where error.userInfo["WKJavaScriptExceptionMessage"] as? String == movedOn {
      return refused  // a file that throws these words itself is taken as moved on too, which does no harm
    } catch let error as WKError where error.code == .javaScriptResultTypeIsUnsupported {
      return nil
    } catch let error as WKError where error.code == .javaScriptExceptionOccurred {
      // The file's own exception, unless it's WebKit refusing to run script at all (in a frame that refuses scripts, say).
      let message = error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? ""
      guard message.hasPrefix("Cannot execute JavaScript") || message.hasPrefix("Unable to execute JavaScript") else { return nil }
      throw error
    }
  }

  /// The style elements cascade as Chrome's inserted CSS does: ahead of the page's own style (the page wins a tie, and
  /// its !important wins), and at user level in the first cascade layer (any page rule wins, unless only ours is
  /// !important, or both are and ours wins), in the order inserted.
  static let styleScript = """
    const marker = 'data-dew-extension-style';
    const level = user ? 'user' : 'author';
    const text = (sheet) => (user ? '@layer dew-extension-user { ' + sheet + ' }' : sheet);
    const parent = document.head || document.documentElement;
    for (const sheet of sheets) {
      if (add) {
        const style = document.createElement('style');
        style.setAttribute(marker, level);
        style.textContent = text(sheet);
        let before = parent.firstChild;
        while (before && before.nodeName === 'STYLE' && before.hasAttribute(marker)) before = before.nextSibling;
        parent.insertBefore(style, before);
      } else {
        for (const style of document.querySelectorAll('style[' + marker + '="' + level + '"]')) {
          if (style.textContent === text(sheet)) { style.remove(); break; }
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

  /// The last of `dispatch`'s sends: each waits for the one before, so events reach pages in the order they came.
  private var dispatchChain: Task<Void, Never>?
  /// Steps on `dispatchChain` not yet done.
  private var dispatchesPending = 0

  /// `event` to each of `tokens`' frames, encoded once, after what was sent before it.
  private func dispatch(_ standIn: StandIn, _ extensionID: String, _ tokens: [String], _ event: [String: Any]) {
    let previous = dispatchChain
    let encoded = Self.encode(event)
    dispatchesPending += 1
    dispatchChain = Task { @MainActor [weak self] in
      await previous?.value
      defer { self?.dispatchesPending -= 1 }
      guard let json = await encoded.value else { return }
      for token in tokens { _ = await self?.dispatchAwaiting(standIn, extensionID, token, json: json) }
    }
  }

  /// `body` once what's on its way to pages (`dispatch`) has been handed over; at once when nothing is.
  private func afterDispatches(_ body: @escaping @MainActor () -> Void) {
    guard dispatchesPending > 0, let previous = dispatchChain else { return body() }
    dispatchesPending += 1
    dispatchChain = Task { @MainActor [weak self] in
      await previous.value
      self?.dispatchesPending -= 1
      body()
    }
  }

  /// `event` as the JSON a page's shim reads, made off the main thread: a storage change or a message can be megabytes,
  /// and the main thread is Chromium's UI thread too (encoding one there held every Chromium page and popup).
  private static func encode(_ event: [String: Any]) -> Task<String?, Never> {
    let box = JSONBox(value: event)
    return Task.detached(priority: .userInitiated) {
      guard let data = try? JSONSerialization.data(withJSONObject: box.value) else { return nil }
      return String(decoding: data, as: UTF8.self)
    }
  }

  /// A JSON object (made from JSON, so immutable) passed to `encode`'s task.
  struct JSONBox: @unchecked Sendable { let value: [String: Any] }

  private func dispatchAwaiting(_ standIn: StandIn, _ extensionID: String, _ token: String, _ event: [String: Any]) async -> [String: Any]? {
    guard let json = await Self.encode(event).value else { return nil }
    return await dispatchAwaiting(standIn, extensionID, token, json: json)
  }

  private func dispatchAwaiting(_ standIn: StandIn, _ extensionID: String, _ token: String, json: String) async -> [String: Any]? {
    guard let page = standIn.page, let frame = standIn.frames[token] else { return nil }
    let answer: Any?
    if frame.ownExtension != nil {
      answer = try? await page.webView.callAsyncJavaScript(Self.frameDispatch,
                                                           arguments: ["json": json, "token": token, "origin": "chrome-extension://\(extensionID)"],
                                                           in: frame.info, contentWorld: .page)
    } else {
      answer = try? await page.webView.callAsyncJavaScript("return globalThis.__dewBridge ? globalThis.__dewBridge.dispatch(json) : null;",
                                                           arguments: ["json": json], in: frame.frameID == 0 ? nil : frame.info,
                                                           contentWorld: Self.world(extensionID))
    }
    return answer as? [String: Any]
  }

  /// What Dew sends an extension's frame, handed to Dew's shim there only while the frame still holds that document: at
  /// the extension's origin (`location` can't be replaced) and with the token its shim made. Its page can load a document
  /// of its own into the frame and define `__dewBridge` there, but can take neither; then nothing is handed over and the
  /// answer is null, which ends the channel. Runs in the page world, where the frame's own scripts are.
  static let frameDispatch = """
    if (location.origin !== origin) return null;
    const bridge = globalThis.__dewBridge;
    if (!bridge || bridge.frame !== token || typeof bridge.dispatch !== 'function') return null;
    return bridge.dispatch(json);
    """

  // MARK: Helpers

  /// An origin as the page's `location.origin` writes it: an IPv6 host in brackets, no default port; "null" for none.
  static func origin(_ origin: WKSecurityOrigin) -> String {
    Self.origin(scheme: origin.protocol, host: origin.host, port: origin.port)
  }

  static func origin(of url: URL?) -> String {
    guard let url, let scheme = url.scheme, let host = url.host(percentEncoded: true) else { return "null" }
    return origin(scheme: scheme.lowercased(), host: host.lowercased(), port: url.port ?? 0)
  }

  static func origin(scheme: String, host: String, port: Int) -> String {
    guard !scheme.isEmpty, !host.isEmpty else { return "null" }
    let defaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80) || port == 0
    let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    return "\(scheme)://\(shownHost)" + (defaultPort ? "" : ":\(port)")
  }

  /// A WebKit frame's identity, the same in every content world (WebKit's frame handle, `-[WKFrameInfo _handle]`); the
  /// token alone (each world's frame apart) where this WebKit has none.
  /// The frame's parent as `frameKey` names it, where WebKit says (`_parentFrameHandle`).
  static func parentHandle(_ info: WKFrameInfo) -> AnyHashable? {
    let selector = NSSelectorFromString("_parentFrameHandle")
    guard info.responds(to: selector), let handle = info.perform(selector)?.takeUnretainedValue() as? NSObject else { return nil }
    return AnyHashable(handle)
  }

  static func frameKey(_ info: WKFrameInfo, token: String) -> AnyHashable {
    handle(info) ?? AnyHashable(token)
  }

  private static func handle(_ info: WKFrameInfo) -> AnyHashable? {
    let selector = NSSelectorFromString("_handle")
    guard info.responds(to: selector), let handle = info.perform(selector)?.takeUnretainedValue() as? NSObject else { return nil }
    return AnyHashable(handle)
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
