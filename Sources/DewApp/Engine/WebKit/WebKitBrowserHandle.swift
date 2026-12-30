import AppKit
import DewCore
import DewEngine
import WebKit

/// One WebKit page (`WebKitBrowserEngine`) behind Dew's `BrowserHandle`: a `WKWebView` in a view of the page's color.
/// Loading, history and state come from WebKit's own properties; navigation policy (with the request's method and body),
/// popups (WebKit's configuration, so `window.opener` holds), dialogs and the media watcher (`WebKitPageScripts`) go to
/// the delegate as a Chromium page's do, and so do its prompts (`WebKitPrompts.swift`: location, camera, microphone,
/// screen sharing, file uploads, HTTP sign-in, certificate errors, other apps' links), its editable focus
/// (`WebKitFocusScript`), its keyboard focus (the web view becoming first responder) and its links clicked with ⌘, ⇧ or
/// the middle button (`OpenDisposition.forLinkClick`: WebKit asks them as navigations of the page, Chromium opens them
/// itself). Downloads save as Chromium's (`WebKitDownloadPolicy`, `WebKitDownload`). A site's notifications go through
/// Dew (`WebKitNotifications`). The DevTools protocol calls Dew makes are answered from WebKit's public API
/// (`WebKitDevTools`: `dew`'s page commands and Dew Agent's page tools), and Show inspector opens WebKit's own Web
/// Inspector (`showDevTools`); view source and printing do nothing. A hidden page can be freed in place (`discard`):
/// its web view goes, its
/// back/forward list kept (`interactionState`), and a new one restores it when it shows or navigates. No snapshot is
/// taken while it shows protected video. The web view stays transparent until its first document has drawn (`painted`), so the page's color
/// shows until then, never a white frame (transparent, not hidden: WebKit runs no animation frames for a hidden view,
/// so the paint check could never see one).
@MainActor
final class WebKitBrowserHandle: NSObject, BrowserHandle, AnnotatedPageReading {
  let id: BrowserID
  let profile: ProfileKind
  let view: NSView
  weak var delegate: (any BrowserHandleDelegate)?
  private(set) var state = BrowserState()
  var pageEngine: PageEngine { .webkit }
  /// DevTools calls (`WebKitDevTools`) and other-site frames' content (`WebKitPageContent`).
  var capabilities: PageCapabilities {
    // A page made for an opener is never freed in place (`hasOpener`): it says so. Its extensions run where WebKit pages
    // run Chromium's: macOS 15.4 and an engine with the extension bridge (`WebKitBrowserEngine.extensionHost`).
    var runsExtensions = false
    if #available(macOS 15.4, *) { runsExtensions = engine?.chromiumEngine != nil && WebKitExtensionBridge.shared.isAvailable }
    return PageCapabilities(canDiscard: !hasOpener, canKeepPopupsInPage: false, canReadPageContent: true, hasDevTools: true,
                            runsExtensions: runsExtensions)
  }
  /// The page's frames, for `dew snapshot`'s other-site frames (`annotatedPage`).
  private var pageContentReader: WebKitPageContent?
  /// The DevTools protocol calls Dew makes, answered here (`devToolsMethod`, `observeDevToolsEvents`).
  private(set) lazy var devTools = WebKitDevTools(page: self)

  private(set) var webView: DewWebView
  /// The configuration every web view of this page is made with (a discarded page's next one too).
  private let configuration: WKWebViewConfiguration
  /// A discarded page's history (`discard`), restored when it shows or navigates (`reloadIfDiscarded`).
  private var discardedInteraction: Any?
  /// Made for a page that opened it (`window.open`, a `target=_blank` link: WebKit's configuration with its opener's
  /// relation): never freed in place, since a new web view from that configuration can't stand for it.
  var hasOpener = false
  /// The Light / Dark it was given (`applyColorScheme`): a freed page's new web view gets it too.
  private var colorScheme: BrowserColorScheme?
  private(set) weak var engine: WebKitBrowserEngine?
  private var observations: [NSKeyValueObservation] = []
  private(set) var closed = false
  /// A document of this page drew (`showWhenPainted`); `commits` counts its documents, so a late answer is its own's.
  private var painted = false
  /// A focus ask came before the page showed. An explicit one (`focusContent`): the page takes the keyboard when it
  /// shows. An automatic one (`focusContent(unlessMovedFrom:)`, the displayed page's after a switch): only if the
  /// keyboard is still where it was at the ask, or nowhere (nobody moved it into Dew's UI meanwhile).
  private enum RevealFocus { case explicit, unlessMoved(ObjectIdentifier?) }
  private var focusAtReveal: RevealFocus?
  /// The paint check answered (`showWhenPainted`): the page shows once nothing covers it (`revealIfUncovered`).
  private var paintAnswered = false
  private var commits = 0
  /// The latest documents' paint checks (`showWhenPainted`): whether two frames drew, and how long the check took.
  private(set) var paintChecks: [(drew: Bool, ms: Int)] = []
  /// A main-frame load is under way and hasn't committed: a navigation action for it now is a server redirect.
  private(set) var provisional = false
  /// The page's alert / confirm / prompt waiting for an answer: answered "cancel" and taken down when the page closes.
  private var dialogs: [WebKitJSDialog] = []
  /// The page's questions waiting for an answer (`WebKitPrompts.swift`): each answered no when the page closes.
  var waitingPrompts: [UUID: @MainActor () -> Void] = [:]
  /// Main-frame loads started, and certificate warnings left: an answer about one load (a certificate error's) is for
  /// that load only.
  private(set) var loadGeneration = 0
  /// The page's notification questions on Dew's card: answered dismissed when the page closes.
  private var notificationQuestions: [WebKitNotificationPermissionRequest] = []
  /// Preferences › Advanced "From webpages" muted this page's document (`setNotificationsMuted`).
  private(set) var notificationsMuted = false
  private let messages: WebKitMessageProxy
  /// The documents' media sessions (the player card's), and the frame each document reported from: its play / pause
  /// go there.
  private var sessions = WebKitMediaSessions()
  private var sessionFrames: [String: WKFrameInfo] = [:]
  /// The last frame but the main one that said it plays a video, muted ones too (which have no session).
  private var embeddedVideoFrame: WKFrameInfo?
  /// The frames whose focused element is editable (their documents' keys, `WebKitFocusScript`): a field of any of them
  /// has the page's focus. A new main document starts them over, as a Chromium page's commit does.
  private var editableFrames: Set<String> = []
  /// Each frame that has said what its focus is (its document's key): where `runFocusScript` reaches a field in a frame.
  private var focusFrames: [String: WKFrameInfo] = [:]
  /// The frame each login / address script token reported from (`WebKitFieldScripts`): the app's answers go to that
  /// frame alone. A new main document starts them over.
  private var fieldTokens = FieldTokenBindings<WKFrameInfo>()
  /// The page's passkey requests (`WebKitPasskeyPage`).
  let passkeys: WebKitPasskeyPage
  /// Its word that its cookies may have changed (nil where the store reports that itself, and for a private page).
  private let cookiesHeard: WebKitPageCookies?
  /// The person clicked or typed in the page's document (`userInteracted`): only then does its beforeunload ask, as a
  /// Chromium page's (WebKit's own rule also counts Dew's scripts, which run with a user gesture). A new document starts
  /// over.
  private var personInteracted = false
  /// The main-frame navigation the page's beforeunload asks for is a reload ("Reload this page?").
  private var leavingForReload = false
  /// Dew's ask before leaving the page (`askBeforeUnloadNow`) while WebKit's close attempt runs: who hears its answer.
  private var leaveAsk: (@MainActor (Bool) -> Void)?

  init(id: BrowserID, profile: ProfileKind, configuration: WKWebViewConfiguration, engine: WebKitBrowserEngine) {
    self.id = id
    self.profile = profile
    self.engine = engine
    let messages = WebKitMessageProxy()
    self.messages = messages
    let controller = configuration.userContentController
    for script in WebKitPageScripts.userScripts { controller.addUserScript(script) }
    controller.add(messages, contentWorld: WebKitPageScripts.world, name: WebKitPageScripts.drmHandler)
    controller.add(messages, contentWorld: WebKitPageScripts.world, name: WebKitPageScripts.mediaHandler)
    controller.add(messages, contentWorld: WebKitPageScripts.world, name: WebKitPageScripts.editHandler)
    controller.add(messages, contentWorld: WebKitPageScripts.world, name: WebKitPageScripts.sessionHandler)
    controller.add(messages, contentWorld: WebKitPageScripts.world, name: WebKitPageScripts.focusHandler)
    controller.add(messages, contentWorld: WebKitPageScripts.world, name: WebKitFieldScripts.handlerName)
    // Dew's passkey script runs in the page's world (it stands in for the page's own WebAuthn functions) and reaches
    // this handler through Dew's world (`WebKitPasskeys.relay`): the page's world gets no handler, so no `window.webkit`.
    let passkeys = WebKitPasskeyPage()
    self.passkeys = passkeys
    controller.addScriptMessageHandler(passkeys, contentWorld: WebKitPageScripts.world, name: WebKitPasskeys.handlerName)
    controller.add(messages, contentWorld: WebKitPageScripts.world, name: WebKitPageScripts.iconHandler)
    controller.add(messages, contentWorld: WebKitPageScripts.world, name: WebKitPageScripts.fitHandler)
    if WebKitPageCookies.areNeeded, !profile.isIncognito {
      let cookies = WebKitPageCookies()
      controller.addUserScript(WKUserScript(source: WebKitPageCookies.script, injectionTime: .atDocumentStart,
                                            forMainFrameOnly: false, in: WebKitPageScripts.world))
      controller.addScriptMessageHandler(cookies, contentWorld: WebKitPageScripts.world, name: WebKitPageCookies.handler)
      cookiesHeard = cookies
    } else {
      cookiesHeard = nil
    }
    let container = WebKitPageContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    container.wantsLayer = true
    container.layer?.backgroundColor = NSColor.white.cgColor  // color: the page's white until it reports its own (`refresh`)
    self.configuration = configuration
    webView = Self.makeWebView(configuration, in: container)
    view = container
    super.init()
    messages.page = self
    passkeys.page = self
    cookiesHeard?.page = self
    passkeys.store = { [weak engine] in engine?.passkeyStore }
    container.page = self
    attach()
  }

  /// A web view of the page, in `container`, transparent until its document draws (`showWhenPainted`).
  private static func makeWebView(_ configuration: WKWebViewConfiguration, in container: NSView) -> DewWebView {
    let web = DewWebView(frame: container.bounds, configuration: configuration)
    web.autoresizingMask = [.width, .height]
    // `underPageBackgroundColor` is never set: WebKit derives it from each document (its root's or body's background,
    // a `color-scheme: dark` page's dark canvas, else white) and reports it here. Setting it pins it for the view's
    // life: every later page would report (and bounce over) that color, and pages that paint no background show it.
    web.allowsBackForwardNavigationGestures = true
    web.allowsMagnification = true
    web.alphaValue = 0
    container.addSubview(web)
    return web
  }

  /// The web view's delegates and observers are this page's.
  private func attach() {
    webView.page = self
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.shieldPointer(ignoresMouseMoves)
    fitViewportChanged()
    if webView.responds(to: Self.setFindDelegateSelector) { webView.perform(Self.setFindDelegateSelector, with: findAnswers) }
    // Its frames say they're there from the first document on (`WebKitDevTools.frames`); the page content reads them.
    devTools.prepare()
    pageContentReader = WebKitPageContent(webView: webView, devTools: devTools)
    observe()
  }

  // MARK: State

  private func observe() {
    func watch<V>(_ path: KeyPath<DewWebView, V>, _ fields: BrowserState.Fields) {
      observations.append(webView.observe(path, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.refresh(fields) }
      })
    }
    watch(\.title, .title)
    watch(\.url, .url)
    watch(\.isLoading, .loading)
    watch(\.estimatedProgress, .loading)
    watch(\.canGoBack, .navigation)
    watch(\.canGoForward, .navigation)
    watch(\.hasOnlySecureContent, .url)
    watch(\.serverTrust, .url)
    watch(\.themeColor, .colors)
    watch(\.underPageBackgroundColor, .colors)   // color: the page's own color, read from WebKit
    watch(\.fullscreenState, .fullscreen)
    // The camera and microphone in use; the screen through WebKit's private UI delegate call (`mediaCaptureStateDidChange`).
    for path in [\DewWebView.cameraCaptureState, \DewWebView.microphoneCaptureState] {
      observations.append(webView.observe(path, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.refreshCapture() }
      })
    }
  }

  // MARK: Capture

  /// What the person picked in Dew's picker for the page's latest screen share (`displayCapturePermission`).
  var pickedDisplayKind: ScreenShareKind = .screen
  /// The screen shares WebKit pages ran, for each one's id.
  private static var screenShares: UInt64 = 0
  private static let displayCaptureStateSelector = NSSelectorFromString("_displayCaptureState")
  private static let setDisplayCaptureStateSelector = NSSelectorFromString("_setDisplayCaptureState:completionHandler:")
  private static let stopMediaCaptureSelector = NSSelectorFromString("_stopMediaCapture")

  /// WebKit's `WKDisplayCaptureState` for the page (private: none 0, active 1, muted 2), nil when this WebKit can't say.
  private var displayCaptureState: Int? {
    guard webView.responds(to: Self.displayCaptureStateSelector), let get = webView.method(for: Self.displayCaptureStateSelector) else { return nil }
    typealias Get = @convention(c) (AnyObject, Selector) -> Int
    return unsafeBitCast(get, to: Get.self)(webView, Self.displayCaptureStateSelector)
  }

  /// The page's camera, microphone and screen in use (muted counts: the page holds them), as a Chromium page reports
  /// them: its row's marks, and a screen share its row can stop.
  private func refreshCapture() {
    guard !closed, !state.isDiscarded else { return }
    var s = state
    s.isCapturingCamera = webView.cameraCaptureState != .none
    s.isCapturingMicrophone = webView.microphoneCaptureState != .none
    s.isCapturingScreen = (displayCaptureState ?? 0) != 0
    if !s.isCapturingScreen {
      s.screenShare = nil
    } else if s.screenShare == nil {
      Self.screenShares += 1
      s.screenShare = ScreenShareState(id: Self.screenShares, kind: pickedDisplayKind)
    }
    set(s, .capture)
  }

  /// Ends the page's screen share, as the page's own Stop would (WebKit's private display capture state set to none),
  /// leaving its camera and microphone; without it, all of the page's capture ends.
  func stopScreenShare() {
    guard !closed, state.screenShare != nil else { return }
    if webView.responds(to: Self.setDisplayCaptureStateSelector), let call = webView.method(for: Self.setDisplayCaptureStateSelector) {
      // WebKit keeps the completion block: escaping (a non-escaping one that escapes traps).
      typealias Set = @convention(c) (AnyObject, Selector, Int, @escaping @convention(block) () -> Void) -> Void
      unsafeBitCast(call, to: Set.self)(webView, Self.setDisplayCaptureStateSelector, 0, {})
    } else if webView.responds(to: Self.stopMediaCaptureSelector) {
      webView.perform(Self.stopMediaCaptureSelector)
    }
  }

  /// The page's trust and whether its certificate is one the person continued past (`WebKitSiteDecisions`), kept for the
  /// trust it was worked out for: the state is refreshed often.
  private var passedTrust: (trust: SecTrust, passed: Bool)?

  /// The shown page came through on a certificate the person let through past its error (Continue anyway).
  func passedCertificateError() -> Bool {
    guard let trust = webView.serverTrust, let host = webView.url?.host(), let engine,
          engine.siteDecisions.hasCertificateException(host: host, profile: profile) else { return false }
    if let kept = passedTrust, kept.trust === trust { return kept.passed }
    let passed = Self.leafCertificate(of: trust).map { engine.siteDecisions.allowsCertificate($0, host: host, profile: profile) } ?? false
    passedTrust = (trust, passed)
    return passed
  }

  /// The shown page's connection, from WebKit's own trust (`serverTrust`), which goes to Show certificate as it is.
  /// Nil while the certificate warning shows: that's the runtime's (`TabRuntime.shownCertificateWarning(on:)`).
  func connection() -> PageConnection? {
    guard certificateWarningURL == nil, let url = webView.url else { return nil }
    let trust = webView.serverTrust
    let encrypted = url.scheme?.lowercased() == "https" && trust != nil
    return PageConnection(encrypted: encrypted, certificateError: encrypted && passedCertificateError(),
                          mixedContent: encrypted && !webView.hasOnlySecureContent,
                          certificates: trust.map(Self.certificateChain(of:)) ?? [])
  }

  private func refresh(_ fields: BrowserState.Fields) {
    // A freed page's empty web view says nothing of the page: what Dew has of it stays until it's restored.
    guard !closed, !state.isDiscarded else { return }
    var s = state
    // Over a certificate warning, its address, and Back leaves it (`certificateWarningURL`).
    s.url = certificateWarningURL ?? webView.url ?? s.url
    // Over a warning, its host (the page under it has its own title).
    s.title = certificateWarningURL.map { $0.host() ?? "" } ?? webView.title ?? ""
    s.isLoading = webView.isLoading
    s.progress = webView.estimatedProgress
    if certificateWarningURL == nil {
      s.canGoBack = webView.canGoBack
      s.canGoForward = webView.canGoForward
    } else {
      s.canGoBack = warningHistoryTarget(-1) != nil
      s.canGoForward = warningHistoryTarget(1) != nil
    }
    s.isSecure = certificateWarningURL == nil && webView.url?.scheme == "https" && webView.hasOnlySecureContent
    s.passedCertificateError = certificateWarningURL == nil && webView.url?.scheme == "https" && passedCertificateError()
    s.themeColor = webView.themeColor.flatMap(Self.rgba)
    s.pageBackgroundColor = webView.underPageBackgroundColor.flatMap(Self.rgba)   // color: the page's own, from WebKit
    if fields.contains(.colors) { updateContainerBackground(s.pageBackgroundColor) }
    s.isFullscreen = webView.fullscreenState == .inFullscreen || webView.fullscreenState == .enteringFullscreen
    // WebKit presents fullscreen itself: the web view moves to its own window, in a Space of its own, and back.
    s.isInOwnFullscreenWindow = webView.fullscreenState != .notInFullscreen
    set(s, fields)
    // That window is named after the page (Mission Control, the Window menu), as the shell's fullscreen window is.
    if webView.fullscreenState == .inFullscreen, let window = ownFullscreenWindow, window.title != s.title { window.title = s.title }
    // A page driven while it doesn't show (`drive`) doesn't go full screen: WebKit's window for it would come up over the
    // person's screen.
    if agentHost != nil, webView.fullscreenState == .enteringFullscreen || webView.fullscreenState == .inFullscreen { exitFullscreen() }
  }

  private func set(_ next: BrowserState, _ fields: BrowserState.Fields) {
    guard next != state else { return }
    state = next
    delegate?.browserDidUpdateState(self, changed: fields)
    if !fields.isDisjoint(with: [.url, .navigation, .content, .loading, .fullscreen, .crash, .zoom]) { updateFitAvailability() }
  }

  /// What shows behind the web view where it hasn't drawn (before its first draw, a resize strip): the page's color as
  /// WebKit reports it, else white, as a Chromium page's host follows its canvas (`DewBrowser.updateHostBackground`).
  /// Not behind `set`'s equal-state check: a refresh with no change still brings the layer up to date. A view's own
  /// layer: no implicit animation.
  private func updateContainerBackground(_ color: RGBA?) {
    // color: the page's own color, else its white
    let opaque = color.flatMap { $0.a >= 1 ? $0 : nil } ?? RGBA(r: 1, g: 1, b: 1)
    view.layer?.backgroundColor = opaque.nsColor.cgColor
  }

  private static func rgba(_ color: NSColor) -> RGBA? {
    guard let c = color.usingColorSpace(.sRGB) else { return nil }
    // color: the page's own color, read from WebKit
    return RGBA(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent), a: Double(c.alphaComponent))
  }

  /// What the page is asked for (`prefers-color-scheme`, its form controls and dark canvas). `.system` is the Mac's
  /// own Light / Dark (the app's appearance, followed by `WebKitBrowserEngine`), never the window's: in Magic the window
  /// takes the page's color, so an inherited appearance asked the next pages for dark after a dark one on a light Mac,
  /// and a page that half supports dark drew its dark background under light-mode text. Chromium follows the Mac too.
  func applyColorScheme(_ scheme: BrowserColorScheme) {
    colorScheme = scheme
    switch scheme {
    case .system: webView.appearance = NSAppearance(named: NSApp.effectiveAppearance.name)
    case .light: webView.appearance = NSAppearance(named: .aqua)
    case .dark: webView.appearance = NSAppearance(named: .darkAqua)
    }
  }

  // MARK: Navigation

  func load(_ url: URL) {
    guard !closed else { return }
    // Lazy Search's spare, taken: the extensions see it now (`WebKitBrowserEngine.makePage`).
    if let taken = whenTaken {
      whenTaken = nil
      taken(url)
    }
    // A freed page's history comes back first, so the load goes on top of it (as on a Chromium page).
    reloadIfDiscarded()
    if url.scheme?.lowercased() == "javascript" {
      let source = String(url.absoluteString.dropFirst("javascript:".count)).removingPercentEncoding ?? ""
      webView.evaluateJavaScript(source, completionHandler: nil)
      return
    }
    // A load of Dew's own: never the redirect of one still under way (WebKit asks for both as `.other`).
    provisional = false
    leavingForReload = false
    pendingHistoryItem = nil
    webView.load(URLRequest(url: url))
  }
  // With no certificate warning, Back, Forward, the history menu and reload are WebKit's own: the entry they go to is
  // only noted, for a warning their load may end on (`pendingHistoryItem`).
  func goBack() {
    reloadIfDiscarded()
    if certificateWarningURL != nil { goFromWarning(-1); return }
    leavingForReload = false
    pendingHistoryItem = webView.backForwardList.backItem
    webView.goBack()
  }
  func goForward() {
    reloadIfDiscarded()
    if certificateWarningURL != nil { goFromWarning(1); return }
    leavingForReload = false
    pendingHistoryItem = webView.backForwardList.forwardItem
    webView.goForward()
  }
  func goToHistoryOffset(_ offset: Int) {
    reloadIfDiscarded()
    if certificateWarningURL != nil { goFromWarning(offset); return }
    guard let item = webView.backForwardList.item(at: offset) else { return }
    leavingForReload = false
    pendingHistoryItem = item
    webView.go(to: item)
  }
  /// Over a certificate warning, history counts from the warning's own place, as a Chromium page's committed error
  /// entry does (`warningHistoryTarget`): the page under it shows again, any other entry loads.
  private func goFromWarning(_ offset: Int) {
    guard let target = warningHistoryTarget(offset) else { return }
    if target == 0 { leaveCertificateWarning(); return }
    guard let item = webView.backForwardList.item(at: target) else { return }
    pendingHistoryItem = item
    webView.go(to: item)
  }
  /// Over a certificate warning, numbered from the warning's place (`warningPlace`), the warning itself at 0 under its
  /// address, as on a Chromium page, so the history menu, `goToHistoryOffset` and a switch's Back agree.
  func navigationHistory() async -> [NavigationEntry] {
    let list = webView.backForwardList
    var items: [(offset: Int, item: WKBackForwardListItem)] = list.backList.enumerated().map { ($0.offset - list.backList.count, $0.element) }
    if let current = list.currentItem { items.append((0, current)) }
    items += list.forwardList.enumerated().map { ($0.offset + 1, $0.element) }
    guard let warning = certificateWarningURL else {
      return items.map { NavigationEntry(offset: $0.offset, url: $0.item.url, title: $0.item.title ?? "") }
    }
    let place = warningPlace
    var entries = items.compactMap { entry -> NavigationEntry? in
      let offset = entry.offset - place.offset
      guard offset != 0, !(place.newEntry && offset > 0) else { return nil }  // its own entry; nothing after a new one
      return NavigationEntry(offset: offset, url: entry.item.url, title: entry.item.title ?? "")
    }
    entries.append(NavigationEntry(offset: 0, url: warning, title: warning.host() ?? ""))
    return entries.sorted { $0.offset < $1.offset }
  }
  func reload(ignoringCache: Bool) {
    // A freed page: its restore is the reload.
    if state.isDiscarded { reloadIfDiscarded(); return }
    // Over a certificate warning: its load again (the page under it isn't the one shown).
    if let url = certificateWarningURL { repeatWarningLoad(url, item: warningHistoryItem); return }
    pendingHistoryItem = webView.backForwardList.currentItem  // a failing reload's warning stands for this entry
    leavingForReload = true
    if ignoringCache { webView.reloadFromOrigin() } else { webView.reload() }
  }
  func retryFailedLoad() {
    if state.isDiscarded { reloadIfDiscarded(); return }
    if let url = certificateWarningURL { repeatWarningLoad(url, item: warningHistoryItem); return }
    guard let url = state.lastError?.failedURL ?? state.url else { return }
    // The card stays until the try commits or fails, as every load's does (`didStartProvisionalNavigation`), as
    // Chromium's (`ErrorAutoRetry`: no flashing card, and the try's failure counts, so the next gap is longer).
    load(url)
  }
  /// Loading this page again may lose something: a click or a key press in it since it opened, or a form opened it.
  var mayLoseWork: Bool { personInteracted || documentIsPost }
  /// The profile's connections went while the page may have been loading (`WebKitBrowserEngine.forgetClientCertificates`),
  /// and WebKit doesn't always say its load ended: it loads again. A form is never sent twice, and a page the person
  /// clicked or typed in is never replaced: those stop where they are, as with Stop.
  func connectionsClosed() {
    guard !closed, !state.isDiscarded, webView.isLoading else { return }
    if provisional {
      guard !pendingIsPost, let url = state.pendingNavigationURL else { webView.stopLoading(); return }
      guard let item = pendingHistoryItem, position(of: item) != nil else { load(url); return }
      if item === webView.backForwardList.currentItem { reload(ignoringCache: false) } else { webView.go(to: item) }
    } else if documentIsPost || personInteracted {
      webView.stopLoading()
    } else {
      reload(ignoringCache: false)
    }
  }
  func continueToInsecureSite(_ url: URL) {
    guard state.lastError?.httpsFirst == true, let host = url.host(), let decisions = engine?.siteDecisions else { return }
    decisions.allowHttp(host: host, profile: profile)
    if let warning = certificateWarningURL { repeatWarningLoad(warning, item: warningHistoryItem) } else { load(url) }
  }
  func stopLoading() {
    webView.stopLoading()
    // A navigation stopped before it started (macOS 15's WebKit then reports no end of it): a held pause's switch as the
    // page it shows has it.
    if #available(macOS 15.4, *), !webView.isLoading { extensionHost(of: webView)?.pageNavigationEnded(self, committed: false) }
  }

  // MARK: Showing

  /// Shown: a discarded page loads again (`reloadIfDiscarded`).
  func setVisible(_ visible: Bool) {
    if visible { reloadIfDiscarded() }
    picturesWhileShown(visible)
    fitShown = visible
    updateFitAvailability()
    if visible { printHeld() }
  }

  // MARK: Driven while it doesn't show (`WebKitAgentHost`)

  /// How long a page an agent drives stays lent after the last call (`DewCommands.awakeFor`'s time too).
  static let drivenFor: Duration = .seconds(30)
  /// The window the page is lent to while an agent drives it (`drive`), nil otherwise.
  private(set) var agentHost: WebKitAgentHost?
  /// The page's last picture, in its place in the window it was lent from (one that can show again: covered,
  /// minimized, on another desktop, or Dew hidden), until it comes back.
  private var stillPicture: NSImageView?
  /// The web view had the keyboard in the window it was lent from: it gets it back there.
  private var hadKeyboard = false
  private var driveEnds: Task<Void, Never>?
  private var lendWatchers: [NSObjectProtocol] = []
  /// The check, 150 ms after the lent page's window last changed, that it still shows there (`lend`).
  private var showsAgainCheck: Task<Void, Never>?
  /// The page is leaving or rejoining its container for a drive: what its web view says of the keyboard meanwhile
  /// isn't the person's doing.
  private var moving = false

  /// The page shows where it is: in a window on screen that isn't covered, minimized or on another desktop, in a Dew
  /// that isn't hidden. WebKit runs such a page as shown.
  var showsInPlace: Bool {
    guard let window = view.window, !view.isHiddenOrHasHiddenAncestor, !NSApp.isHidden, window.isVisible,
          !window.isMiniaturized, window.occlusionState.contains(.visible) else { return false }
    return true
  }

  /// An agent drives the page (`WebKitDevTools`: focus emulation, or input or a picture of a page that doesn't show).
  /// One that doesn't show where it is goes to a window of its own nobody sees (`WebKitAgentHost`), where WebKit runs it
  /// as a shown page, until `endDrive`, `drivenFor` after the last call, or until it shows where it was (its
  /// container joins a window, its window comes back). Nil when the page runs as shown now (or is lent and on its way);
  /// else what holds it, at once (`WebKitDrivePlace.Held`). It runs as a page in a window that isn't in front: no focus
  /// (`WebKitAgentHost`). Not while it's in fullscreen or Picture in Picture (WebKit's own windows hold it), showing its
  /// Web Inspector (docked, it sizes the web view), out of its container for any other reason, where Dew keeps its
  /// windows on a desktop of their own, or while the screen is locked or asleep (no window shows then).
  @discardableResult func drive() async -> WebKitDrivePlace.Held? {
    guard !closed else { return nil }
    if agentHost != nil {
      keepDriving()
      if Self.screenOff { return .screenOff }
      await untilRunning()
      return nil
    }
    let place = WebKitDrivePlace(showsInPlace: showsInPlace, inWindow: view.window != nil, inItsView: webView.superview === view,
                                 inWebKitsOwnWindow: webView.fullscreenState != .notInFullscreen || state.isInPictureInPicture,
                                 inspectorShown: inspectorShown, ownDesktop: TestLaunch.keepsOwnDesktop, screenOff: Self.screenOff)
    let still: Bool
    switch place {
    case .inPlace: return nil
    case .stays(let held): return held
    case .lent(let stillPicture): still = stillPicture
    }
    let from = view.window
    var picture: NSImage?
    if still {
      picture = try? await webView.takeSnapshot(configuration: nil)
      // The page may have moved, shown or closed during the picture.
      guard !closed, agentHost == nil, !showsInPlace, webView.superview === view, view.window === from else { return nil }
    }
    lend(from: from, picture: picture)
    await untilRunning()
    return nil
  }

  /// The screen is locked, or every display is asleep: no window shows then, wherever it is.
  static var screenOff: Bool {
    if let session = CGSessionCopyCurrentDictionary() as? [String: Any], session["CGSSessionScreenIsLocked"] as? Bool == true { return true }
    let displays = NSScreen.screens.compactMap { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
    return !displays.isEmpty && displays.allSatisfy { CGDisplayIsAsleep($0) != 0 }
  }

  /// Until WebKit tells the lent page it shows, and a page that never showed has drawn (so it takes clicks and keys); at
  /// most 2 s.
  private func untilRunning() async {
    let started = ContinuousClock.now
    while agentHost != nil, ContinuousClock.now - started < .seconds(2), !Self.screenOff {
      let hidden = try? await webView.callAsyncJavaScript("return document.hidden", arguments: [:], in: nil,
                                                          contentWorld: WebKitPageScripts.world) as? Bool
      if hidden == false, webView.revealed { return }
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  private func lend(from window: NSWindow?, picture: NSImage?) {
    let size = view.bounds.size
    let host = WebKitAgentHost(size: size, on: WebKitAgentHost.screen(for: window))
    agentHost = host
    hadKeyboard = window.map { ($0.firstResponder as? NSView)?.isDescendant(of: webView) == true } ?? false
    if let picture {
      let still = NSImageView(frame: view.bounds)
      still.image = picture
      still.imageScaling = .scaleAxesIndependently
      still.autoresizingMask = [.width, .height]
      view.addSubview(still, positioned: .above, relativeTo: webView)
      stillPicture = still
    }
    // Not full screen or Picture in Picture meanwhile: WebKit would move the page, or its video, to a window of its own
    // over the person's screen (and switch desktops for full screen) before Dew could say no (`refresh`). An agent's click
    // counts as a gesture of the person's.
    configuration.preferences.isElementFullscreenEnabled = false
    WebKitBrowserEngine.setPrivatePreference("allowsPictureInPictureMediaPlayback", false, in: configuration.preferences)
    moving = true
    host.contentView?.addSubview(webView)
    moving = false
    webView.frame = host.contentView?.bounds ?? NSRect(origin: .zero, size: size)
    host.orderFront(nil)
    // Its window coming back shows the page there again: once it still shows 150 ms after the window's last change. A
    // covered window can read as uncovered for an instant, again and again, while windows over it change (this page's
    // own host coming and going among them): each change starts the wait over, so only a window that stays shown counts.
    if let window {
      let center = NotificationCenter.default
      let lent = ObjectIdentifier(host)
      let check: @Sendable (Notification) -> Void = { [weak self] note in
        let what = note.name.rawValue
        Task { @MainActor [weak self] in
          // Still this lend: a step queued before the drive ended leaves a later lend's wait alone.
          guard let self, agentHost.map(ObjectIdentifier.init) == lent else { return }
          showsAgainCheck?.cancel()
          showsAgainCheck = nil
          guard showsInPlace else { return }
          showsAgainCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, agentHost.map(ObjectIdentifier.init) == lent, showsInPlace else { return }
            endDrive(because: "its window shows again (\(what))")
          }
        }
      }
      lendWatchers = [
        center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main, using: check),
        center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main, using: check),
        center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main, using: check),
      ]
    }
    keepDriving()
  }

  /// Another call of the drive: it goes on `drivenFor` from now.
  func keepDriving() {
    guard agentHost != nil else { return }
    driveEnds?.cancel()
    driveEnds = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.drivenFor)
      guard !Task.isCancelled else { return }
      self?.endDrive(because: "no call for \(Self.drivenFor)")
    }
  }

  /// Why the last drive ended, for tests and the debugger.
  private(set) var driveEndedBecause: String?

  /// The drive is over: the page goes back to its container (it's hidden there again, or shows where it is), and the
  /// window it was lent to goes.
  func endDrive(because why: String) {
    guard let host = agentHost else { return }
    driveEndedBecause = why
    driveEnds?.cancel()
    driveEnds = nil
    for watcher in lendWatchers { NotificationCenter.default.removeObserver(watcher) }
    lendWatchers.removeAll()
    showsAgainCheck?.cancel()
    showsAgainCheck = nil
    agentHost = nil
    moving = true
    if !closed {
      view.addSubview(webView, positioned: .below, relativeTo: nil)
      webView.frame = view.bounds
    }
    moving = false
    if !closed {
      configuration.preferences.isElementFullscreenEnabled = true
      WebKitBrowserEngine.setPrivatePreference("allowsPictureInPictureMediaPlayback", true, in: configuration.preferences)
    }
    stillPicture?.removeFromSuperview()
    stillPicture = nil
    host.orderOut(nil)
    host.close()
    if hadKeyboard, !closed, let window = webView.window, window.firstResponder === window {
      moving = true
      window.makeFirstResponder(webView)
      moving = false
    }
    hadKeyboard = false
    // A focus ask that came while it was lent is for where it shows.
    if !closed { applyRevealFocus() }
  }

  // MARK: Freeing in place

  /// Frees the hidden page in place (`TabRuntime.discard`): its web view (its document, and its web process once
  /// nothing else uses it) goes, and a new, empty one takes its place; its back/forward list stays (`interactionState`, as
  /// Safari keeps a tab it unloads) and its page loads again when it shows. What was typed
  /// and not sent is lost, as with a Chromium page's discard. False when it's shown, driven by an agent (`drive`), loading,
  /// in fullscreen or Picture in Picture, showing its Web Inspector (as Chrome keeps a tab with DevTools open) or waiting on an answer (a dialog, a
  /// prompt, a download's question, a leave-page ask): nothing changed.
  func discard() -> Bool {
    guard !closed, !state.isDiscarded, !hasOpener, !webView.isLoading, agentHost == nil,
          view.window == nil || view.isHiddenOrHasHiddenAncestor,
          webView.fullscreenState == .notInFullscreen, !state.isInPictureInPicture, dialogs.isEmpty, waitingPrompts.isEmpty,
          notificationQuestions.isEmpty, downloadQuestion == nil, leaveAsk == nil,
          !inspectorShown, let interaction = webView.interactionState else { return false }
    discardedInteraction = interaction
    // The new web view's document is one nobody has used yet.
    personInteracted = false
    // Its stand-in's document goes with this one (what extensions had open in it closes, as a tab Chrome discards keeps
    // its address but not its document): told while the web view still has the address.
    if #available(macOS 15.4, *) { WebKitExtensionBridge.shared.pageChanged(self, newDocument: true) }
    observations.removeAll()
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.removeFromSuperview()
    // What the old documents told (their frames, media sessions, focus) goes with them, as at a new document.
    sessions = WebKitMediaSessions()
    sessionFrames.removeAll()
    embeddedVideoFrame = nil
    editableFrames.removeAll()
    focusFrames.removeAll()
    // Its passkey requests end (Dew's passkey card with them) and its fields' tokens go, as at a new document.
    fieldTokens.removeAll()
    passkeys.documentEnded()
    documentEndsForPrint()
    painted = false
    paintAnswered = false
    commits &+= 1  // a paint check under way is the old document's
    // Its fit goes first: the zoom kept is the page's own.
    fitDocumentChanged()
    let zoom = webView.pageZoom
    webView = Self.makeWebView(configuration, in: view)
    webView.pageZoom = zoom  // the page's zoom (`setZoomLevel`), kept in Dew's state too
    attach()
    if #available(macOS 15.4, *) { extensionHost(of: webView)?.pageViewReplaced(self) }
    if let colorScheme { applyColorScheme(colorScheme) }
    // What the old document had going goes with it, as a Chromium page's freeing clears it.
    state.isDiscarded = true
    state.isLoading = false
    state.isAudible = false
    state.hasVideo = false
    state.hasProtectedVideo = false
    state.isInPictureInPicture = false
    state.isEditableFocused = false
    state.mediaSession = nil
    state.mainContentLoadedAt = nil
    state.navigationPendingSince = nil
    delegate?.browserDidUpdateState(self, changed: [.discard, .loading, .audio, .media, .mediaSession, .focus, .content])
    engine?.visitsChanged()
    return true
  }

  /// Frozen for Back after an engine switch, the page is no tab for extensions: its stand-in goes (a hidden Chromium page
  /// with its own renderer, which extensions would list beside the page that replaced it). Brought back, it gets a new
  /// one, as a page that opens.
  func setKeptForBack(_ kept: Bool) {
    guard !closed, kept != keptForBack else { return }
    keptForBack = kept
    guard #available(macOS 15.4, *) else { return }
    if kept {
      WebKitExtensionBridge.shared.pageKeptForBack(self)
    } else {
      extensionHost(of: webView)?.pageBack(self)
    }
  }

  /// Kept for Back after an engine switch (`setKeptForBack`): no stand-in is made for it meanwhile, whatever an extension
  /// loading asks.
  private(set) var keptForBack = false

  /// A discarded page's history comes back in a new web view, which loads its current entry.
  func reloadIfDiscarded() {
    guard !closed, state.isDiscarded, let interaction = discardedInteraction else { return }
    discardedInteraction = nil
    state.isDiscarded = false
    delegate?.browserDidUpdateState(self, changed: .discard)
    webView.interactionState = interaction
  }
  /// Its stand-in becomes Chrome's last-active browser, so an extension asking for the current window's active tab gets
  /// this page's (as with a Chromium page in front).
  func activate() {
    if #available(macOS 15.4, *) { WebKitExtensionBridge.shared.pageActivated(self) }
  }
  /// Before the page shows (`showWhenPainted`) it takes no keyboard: it gets it when it shows.
  func focusContent() {
    guard certificateWarningURL == nil else { return }  // the page under a warning takes no keys
    guard webView.revealed else { focusAtReveal = .explicit; return }
    webView.window?.makeFirstResponder(webView)
  }
  /// The automatic ask (`responder`: the window's first responder at the ask). An explicit ask before the reveal wins.
  func focusContent(unlessMovedFrom responder: NSResponder?) {
    guard certificateWarningURL == nil else { return }
    guard webView.revealed else {
      if case .explicit? = focusAtReveal { return }
      focusAtReveal = .unlessMoved(responder.map(ObjectIdentifier.init))
      return
    }
    webView.window?.makeFirstResponder(webView)
  }
  /// Whether the page's main document says it has the keyboard (`document.hasFocus()`, read in Dew's world).
  func documentHasFocus() async -> Bool {
    guard !closed else { return false }
    return (try? await webView.evaluateJavaScript("document.hasFocus()", in: nil, contentWorld: WebKitPageScripts.world)) as? Bool == true
  }
  /// The floating sidebar, a card or a mini-window over the page: the page hears no pointer moves meanwhile, as a
  /// Chromium page under Dew's shield. What the page lit under the pointer before stays lit until the pointer is back:
  /// WebKit keeps an element's hover when the pointer leaves the page (as Safari does), where Chromium clears it.
  func setIgnoresMouseMoves(_ ignore: Bool) {
    guard !closed, ignore != ignoresMouseMoves else { return }
    ignoresMouseMoves = ignore
    let window = webView.window
    let inWindow = window.map { $0.convertPoint(fromScreen: NSEvent.mouseLocation) } ?? .zero
    let pointerOnPage = window != nil && webView.visibleRect.contains(webView.convert(inWindow, from: nil))
    webView.shieldPointer(ignore)
    // Covered under a still pointer: the page's pointer gives way to the arrow at once; what covers it sets its own.
    if ignore, pointerOnPage, window?.isKeyWindow == true { NSCursor.arrow.set() }
  }

  /// The pointer shield is up (`setIgnoresMouseMoves`): a freed page's new web view gets it too.
  private var ignoresMouseMoves = false
  /// Only while the web view is out of the page's container: entering, WebKit says so before it moves the view, and
  /// leaving, it puts the view back and waits for a paint before it says it's out. Its window then is the browser
  /// window (or the mini-window), never the video window.
  var ownFullscreenWindow: NSWindow? {
    webView.fullscreenState == .notInFullscreen || webView.superview === view ? nil : webView.window
  }
  func exitFullscreen() {
    guard webView.fullscreenState != .notInFullscreen else { return }
    webView.evaluateJavaScript("document.exitFullscreen && document.exitFullscreen()", in: nil, in: .page) { _ in }
  }

  // MARK: Find, zoom, media

  /// The search under way (its text and case) until `stopFinding`, and its last answer.
  private var finding: (text: String, matchCase: Bool)?
  private var lastFind: FindResult?
  /// WebKit's private find delegate's answers (`WebKitFindAnswers`), set on each web view (`attach`).
  private lazy var findAnswers = WebKitFindAnswers(page: self)

  /// Find, as Chromium's find bar: WebKit's private find (`_findString:options:maxCount:`) highlights every match,
  /// shows the current one, and says how many there are (to 1001: "More than 1000") and where the current one is
  /// (`WebKitFindAnswers`). A new search starts from the top of the page (the selection, the last search's match, is
  /// let go first); the same search asked again changes nothing. Without the private find, public `find` says only
  /// whether there's a match ("Found").
  func find(_ text: String, forward: Bool, matchCase: Bool, findNext: Bool) {
    guard !closed else { return }
    let newSearch = finding.map { $0.text != text || $0.matchCase != matchCase } ?? true
    if !findNext, !newSearch, let lastFind {
      delegate?.browser(self, findResult: lastFind)
      return
    }
    finding = (text, matchCase)
    if newSearch {
      lastFind = nil
      webView.evaluateJavaScript("getSelection().removeAllRanges()", in: nil, in: WebKitPageScripts.world) { _ in }
    }
    guard let findString = Self.privateFind(on: webView) else { return publicFind(text, forward: forward, matchCase: matchCase) }
    var options = WebKitFindAnswers.Option.wrapAround.union([.showFindIndicator, .showHighlight, .determineMatchIndex])
    if !matchCase { options.insert(.caseInsensitive) }
    if !forward { options.insert(.backwards) }
    findString(webView, Self.findStringSelector, text as NSString, options.rawValue, UInt(WebKitFindResults.maxCount))
  }

  /// WebKit's answer for the search (`WebKitFindAnswers`); one for an earlier text is dropped.
  fileprivate func findAnswered(_ result: FindResult, for text: String) {
    guard !closed, finding?.text == text else { return }
    lastFind = result
    delegate?.browser(self, findResult: result)
  }

  private func publicFind(_ text: String, forward: Bool, matchCase: Bool) {
    let configuration = WKFindConfiguration()
    configuration.backwards = !forward
    configuration.caseSensitive = matchCase
    configuration.wraps = true
    webView.find(text, configuration: configuration) { [weak self] result in
      MainActor.assumeIsolated { self?.findAnswered(WebKitFindResults.uncounted(found: result.matchFound), for: text) }
    }
  }

  private static let findStringSelector = NSSelectorFromString("_findString:options:maxCount:")
  private static let hideFindSelector = NSSelectorFromString("_hideFindUI")
  private static let setFindDelegateSelector = NSSelectorFromString("_setFindDelegate:")
  private typealias FindString = @convention(c) (AnyObject, Selector, NSString, UInt, UInt) -> Void

  /// WebKit's private find, when this WebKit has it and its delegate.
  private static func privateFind(on view: WKWebView) -> FindString? {
    guard view.responds(to: findStringSelector), view.responds(to: setFindDelegateSelector),
          let imp = view.method(for: findStringSelector) else { return nil }
    return unsafeBitCast(imp, to: FindString.self)
  }

  func stopFinding(clearSelection: Bool) {
    finding = nil
    lastFind = nil
    // The highlights and the current match's indicator go.
    if webView.responds(to: Self.hideFindSelector) { webView.perform(Self.hideFindSelector) }
    if clearSelection { webView.evaluateJavaScript("getSelection().removeAllRanges()", in: nil, in: WebKitPageScripts.world) { _ in } }
  }

  /// Chromium's zoom level (each step about 20%) as WebKit's page zoom.
  func setZoomLevel(_ level: Double) {
    // A zoom of the person's own ends the fit (Actual Size opts the document out of the automatic one).
    _ = cancelPageWidthFit()
    webView.pageZoom = pow(1.2, level)
    var s = state
    s.zoomLevel = level
    set(s, .zoom)
  }
  /// The page's sound off or on, as a Chromium page's mute: WebKit's private page mute silences the whole page (its
  /// frames, Web Audio, and media it adds later) and holds across its documents; it leaves the capture devices' mute as
  /// it is. Without it, the media elements in the page's document now, by script.
  func setAudioMuted(_ muted: Bool) {
    if !applyPageMuted(muted) {
      webView.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(e => { e.muted = \(muted) })", in: nil,
                                 in: WebKitPageScripts.world) { _ in }
    }
    var s = state
    s.isMuted = muted
    set(s, .audio)
    // Its stand-in follows, so an extension's `mutedInfo` agrees (one extension, Chromium's).
    if #available(macOS 15.4, *) { WebKitExtensionBridge.shared.pageMuted(self, muted) }
  }
  private static let mutedStateSelector = NSSelectorFromString("_mediaMutedState")
  private static let setPageMutedSelector = NSSelectorFromString("_setPageMuted:")
  /// `_WKMediaMutedState`'s audio bit.
  private static let audioMutedBit: UInt = 1 << 0

  /// WebKit's page mute set to `muted` for its audio, its other bits (capture devices) kept. False when this WebKit has
  /// none.
  @discardableResult
  private func applyPageMuted(_ muted: Bool) -> Bool {
    guard webView.responds(to: Self.mutedStateSelector), webView.responds(to: Self.setPageMutedSelector),
          let get = webView.method(for: Self.mutedStateSelector), let set = webView.method(for: Self.setPageMutedSelector) else { return false }
    typealias Get = @convention(c) (AnyObject, Selector) -> UInt
    typealias Set = @convention(c) (AnyObject, Selector, UInt) -> Void
    let now = unsafeBitCast(get, to: Get.self)(webView, Self.mutedStateSelector)
    let next = muted ? now | Self.audioMutedBit : now & ~Self.audioMutedBit
    if next != now { unsafeBitCast(set, to: Set.self)(webView, Self.setPageMutedSelector, next) }
    return true
  }

  func mediaControl(_ action: MediaControlAction) {
    // The session's own document (a frame's too): the page's handler for it, else its element's play / pause.
    if let document = sessions.current?.document, let frame = sessionFrames[document] {
      webView.evaluateJavaScript(WebKitPageScripts.mediaControl(action.rawValue, document: document), in: frame,
                                 in: WebKitPageScripts.world) { _ in }
      return
    }
    let call: String
    switch action {
    case .play: call = "play()"
    case .pause: call = "pause()"
    case .next, .previous: return  // only a session's page handles them
    }
    webView.evaluateJavaScript("(() => { const e = document.querySelector('video,audio'); e && e.\(call); })()", in: nil,
                               in: WebKitPageScripts.world) { _ in }
  }
  /// The frame of the page's session, when it isn't the page's own document: a player embedded from another site (YouTube's
  /// in an article), whose video only a script in that frame reaches.
  private var embeddedPlayerFrame: WKFrameInfo? {
    guard let document = sessions.current?.document, let frame = sessionFrames[document], !frame.isMainFrame else { return nil }
    return frame
  }

  /// Runs a Picture in Picture script (`WebKitPageScripts`) in the embedded player's frame if the page's session is one's,
  /// else, or when no video of that frame can go, in the page's own document, and for a page with no video of its own in
  /// the frame that plays one muted: what it did.
  private func runPictureInPicture(_ script: String) async -> String? {
    func run(in frame: WKFrameInfo?) async -> String? {
      guard !closed else { return nil }
      return try? await webView.callAsyncJavaScript(script, arguments: [:], in: frame, contentWorld: WebKitPageScripts.world) as? String
    }
    if let frame = embeddedPlayerFrame, let answer = await run(in: frame), answer == "entered" || answer == "exited" { return answer }
    let answer = await run(in: nil)
    guard answer == "no-video", let frame = embeddedVideoFrame else { return answer }
    return await run(in: frame)
  }

  /// Out of the page's Picture in Picture when it has one, else the largest playing video into it (as a Chromium page's
  /// toggle chooses, `DewBrowser -togglePictureInPicture`). WebKit gives Dew's scripts a user gesture.
  func togglePictureInPicture() {
    guard !closed else { return }
    if state.isInPictureInPicture { return exitPictureInPicture() }
    // A frame's video in Picture in Picture is the page's too (`isInPictureInPicture`): out above, whatever frame.
    Task { @MainActor [weak self] in _ = await self?.runPictureInPicture(WebKitPageScripts.togglePictureInPicture) }
  }

  /// Automatic Picture in Picture, the page left playing: its heard video floats, an embedded player's too
  /// (`WebKitPageScripts.enterPictureInPictureAutomatically`). WebKit gives Dew's scripts a user gesture.
  func enterPictureInPictureAutomatically(completion: @escaping @MainActor (Bool) -> Void) {
    guard !closed, !state.isInPictureInPicture else { return completion(false) }
    Task { @MainActor [weak self] in
      guard let self, !self.closed else { return completion(false) }
      completion(await self.runPictureInPicture(WebKitPageScripts.enterPictureInPictureAutomatically) == "entered")
    }
  }

  /// Closes the page's Picture in Picture, in any frame, and never opens one (the player card's ✕). Not while the page is
  /// in fullscreen: WebKit's call would end that too. `closeAllMediaPresentations` never gets a completion here: macOS
  /// 15's WebKit calls it off the main thread, and a closure written in this main-actor class traps there.
  func exitPictureInPicture() {
    guard !closed, state.isInPictureInPicture else { return }
    if webView.fullscreenState == .notInFullscreen {
      webView.closeAllMediaPresentations(completionHandler: nil)
    } else {
      webView.evaluateJavaScript(WebKitPageScripts.leavePictureInPicture, in: nil, in: WebKitPageScripts.world) { _ in }
    }
  }

  // MARK: Scripts

  func evaluateJavaScript(_ script: String) async throws -> String? { try await evaluateJavaScript(script, userGesture: false) }

  /// The result's JSON, as a Chromium page gives it (nil for undefined), in the page's own world and never through
  /// `eval` (`WebKitScriptSource.evaluate`), which the page's policy may refuse and the page may replace. What it threw
  /// is said as a Chromium page says it (`EngineError.javaScript`). WebKit gives every script a user gesture.
  func evaluateJavaScript(_ script: String, userGesture: Bool) async throws -> String? {
    if refusesAppScripts { throw RefusedWithoutDew(description: DeveloperMode.refusedWithoutDew) }
    do {
      return try await WebKitScriptSource.evaluate(script, in: .page, of: webView)
    } catch let error as WKError where error.code == .javaScriptExceptionOccurred {
      throw EngineError.javaScript((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
    }
  }

  /// An app script call on a page running without Dew (`refusesAppScripts`).
  struct RefusedWithoutDew: Error, CustomStringConvertible { let description: String }

  /// The calls that run a script in the page, refused while it runs without Dew.
  private static let scriptMethods: Set<String> = ["Runtime.evaluate", "Runtime.callFunctionOn", "Runtime.compileScript", "Runtime.runScript",
                                                   "Page.createIsolatedWorld", "Page.addScriptToEvaluateOnNewDocument"]

  /// The main frame, and unless `mainFrameOnly` each frame that said what its focus is (a frame that never had a field
  /// focused has none to leave). In the page's world, as the function's body, not an `eval`: a page's Content Security
  /// Policy has nothing to refuse.
  func runFocusScript(_ script: String, mainFrameOnly: Bool) {
    guard !closed, !refusesAppScripts else { return }
    let frames: [WKFrameInfo?] = [nil] + (mainFrameOnly ? [] : focusFrames.values.filter { !$0.isMainFrame })
    for frame in frames {
      webView.callAsyncJavaScript(script, arguments: [:], in: frame, in: .page) { _ in }
    }
  }

  func devToolsMethod(_ method: String, params: [String: any Sendable]) async throws -> String {
    if refusesAppScripts, Self.scriptMethods.contains(method) { throw RefusedWithoutDew(description: "\(method): \(DeveloperMode.refusedWithoutDew)") }
    return try await devTools.call(method, params)
  }

  func observeDevToolsEvents(_ handler: @escaping @MainActor (_ method: String, _ params: [String: Any]) -> Void) -> AnyObject? {
    devTools.observe(handler)
  }

  /// `dew snapshot`'s other-site frames (`WebKitPageContent`).
  func annotatedPage(all: Bool) async throws -> AnnotatedPage {
    guard let pageContentReader, !closed else { throw PageContentUnavailable() }
    return try await pageContentReader.annotatedPage(all: all)
  }


  // MARK: Web Inspector

  /// WebKit's own Web Inspector for the page (Show inspector, Show console), through WebKit's private `_inspector`, as
  /// Safari's Develop menu opens it. WebKit shows it where it last was: docked in the page's view (beside the web view,
  /// `dockedDevToolsContains`) or in a window of its own. Each call is checked first: a WebKit without it does nothing.
  private var inspector: NSObject? {
    let get = NSSelectorFromString("_inspector")
    guard !closed, webView.responds(to: get) else { return nil }
    return webView.perform(get)?.takeUnretainedValue() as? NSObject
  }

  /// Opens the inspector (`show`, or `showConsole` on its Console). Its developer extras go on first, for this page
  /// only (its own preferences, `WebKitBrowserEngine.makePage`): WebKit opens no inspector without them, and a page
  /// never inspected keeps them off, with no Inspect Element in its menu.
  private func openInspector(_ action: String) {
    guard let inspector, inspector.responds(to: NSSelectorFromString(action)) else { return }
    WebKitBrowserEngine.setPrivatePreference("developerExtrasEnabled", true, in: configuration.preferences)
    inspector.perform(NSSelectorFromString(action))
  }

  /// The inspector is open (`isVisible`).
  var inspectorShown: Bool {
    guard let inspector, inspector.responds(to: NSSelectorFromString("isVisible")) else { return false }
    return inspector.value(forKey: "visible") as? Bool == true
  }

  /// Its developer extras are on (it was asked for an inspector).
  var inspectingAllowed: Bool {
    guard configuration.preferences.responds(to: NSSelectorFromString("_developerExtrasEnabled")) else { return false }
    return configuration.preferences.value(forKey: "developerExtrasEnabled") as? Bool == true
  }

  func showDevTools() { openInspector("show") }

  /// Chrome's ⌥⌘I: closes an inspector docked in the page's view; else opens it, or brings its window forward.
  func toggleDevTools() {
    if inspectorShown, view.subviews.contains(where: Self.isInspectorView), let inspector,
       inspector.responds(to: NSSelectorFromString("close")) {
      inspector.perform(NSSelectorFromString("close"))
      return
    }
    showDevTools()
  }

  func showDevToolsConsole() { openInspector("showConsole") }

  /// `responder` is in the page's inspector docked in its view: keys typed there are the inspector's.
  func dockedDevToolsContains(_ responder: NSResponder) -> Bool {
    guard let responder = responder as? NSView, responder.isDescendant(of: view) else { return false }
    return Self.isInspectorView(responder)
  }

  /// `responder` is, or is in, WebKit's Web Inspector (its own web view, `WKInspectorWKWebView`, and the views around
  /// it).
  static func isInspectorView(_ responder: NSResponder) -> Bool {
    var current = responder as? NSView
    while let v = current {
      if NSStringFromClass(type(of: v)).hasPrefix("WKInspector") { return true }
      current = v.superview
    }
    return false
  }

  // MARK: Printing and source

  /// File › Print (⌘P): macOS's print panel for the page, a sheet on its window, as Safari's (`printOperation(with:)`:
  /// WebKit lays out the pages and draws the preview).
  func printPage() { runPrint(frame: nil, done: nil) }

  /// A print sheet of this page's is up (`runPrint`).
  private var printing = false
  /// The page's own `print()` calls, throttled as Chromium's are, for the page's whole life: a page that reloads itself
  /// or moves on doesn't start again (Chromium's count is its frame's print helper's, which navigation doesn't reset).
  private var pagePrints = ScriptedPrintThrottle()
  /// A hidden page's own `print()`, held until the page shows, as a Chromium page's (engine patch 0056): the call
  /// returns at once, and the sheet comes when the page shows, if its document is still there (the last call held; the
  /// frame it named, nil the whole page).
  private var heldPrint: AnyObject??
  /// Moves with each document that goes (`documentEndsForPrint`): a held print runs only for the document that held it.
  private var printDocument = 0

  /// The page's document goes (a new one, a freeze, a crash, a close): its held print with it.
  private func documentEndsForPrint() {
    heldPrint = nil
    printDocument &+= 1
  }

  /// The print panel for the page, or for `frame` (the page's own `window.print()` from a frame: that frame alone, as
  /// Chromium prints it, through WebKit's private `_printOperationWithPrintInfo:forFrame:`, else the whole page). One at
  /// a time, and not over another sheet on the window (a question, another page's print): nothing then. `done` runs
  /// once the sheet is gone, printed or not (the page's `print()` returns then). `frameOnly`: a held print that named a
  /// frame prints that frame or nothing (one gone meanwhile has no operation: never the whole page instead).
  private func runPrint(frame: AnyObject?, frameOnly: Bool = false, done: (@MainActor () -> Void)?) {
    // Not while an agent drives it out of sight (`WebKitAgentHost`, a window nobody sees): the page's print() returns.
    guard !closed, !printing, agentHost == nil, let window = webView.window, window.attachedSheet == nil else { done?(); return }
    let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
    let framed = frame.flatMap { framePrintOperation(info, frame: $0) }
    if frameOnly, frame != nil, framed == nil { done?(); return }
    let operation = framed ?? webView.printOperation(with: info)
    // WebKit's printing view starts with no size, and prints blank pages until it has one.
    operation.view?.frame = webView.bounds
    operation.showsPrintPanel = true
    operation.showsProgressPanel = true
    printing = true
    let ended = WebKitPrintEnded { [weak self] in
      self?.printing = false
      done?()
    }
    // The sheet's delegate isn't held by the operation: the context holds it until the sheet ends.
    operation.runModal(for: window, delegate: ended, didRun: #selector(WebKitPrintEnded.printOperationDidRun(_:success:contextInfo:)),
                       contextInfo: Unmanaged.passRetained(ended).toOpaque())
  }

  private static let framePrintSelector = NSSelectorFromString("_printOperationWithPrintInfo:forFrame:")

  private func framePrintOperation(_ info: NSPrintInfo, frame: AnyObject) -> NSPrintOperation? {
    guard webView.responds(to: Self.framePrintSelector) else { return nil }
    return webView.perform(Self.framePrintSelector, with: info, with: frame)?.takeUnretainedValue() as? NSPrintOperation
  }

  /// The page's source, as Chromium shows it: `view-source:` and the page's address in a new page in front, which
  /// opens in Chromium (WebKit has no source view; routing keeps an address that isn't http(s) in Chromium). Chromium
  /// fetches the address again, with its own cookies, and a page that was a form's answer comes back as a plain load.
  func viewSource() {
    guard !closed, let delegate, let address = committedURL ?? state.url, EngineRouter.isWeb(address) || address.isFileURL,
          let source = URL(string: "view-source:" + address.absoluteString) else { return }
    switch delegate.browser(self, willOpen: source, disposition: .newForegroundTab, features: PopupFeatures(), userGesture: true) {
    case .handled, .block: return
    case .allow: break
    }
    _ = delegate.browser(self, opensLinkInNewPage: source, disposition: .newForegroundTab)
  }

  /// Nil while the page shows protected video (a capture would make it blink on screen).
  func captureSnapshot() async -> NSImage? {
    guard !state.hasProtectedVideo, !closed else { return nil }
    return try? await webView.takeSnapshot(configuration: nil)
  }

  // MARK: Processes

  private static let webProcessSelector = NSSelectorFromString("_webProcessIdentifier")
  static let gpuProcessSelector = NSSelectorFromString("_gpuProcessIdentifier")
  static let networkProcessSelector = NSSelectorFromString("_networkProcessIdentifier")
  private static let killProcessSelector = NSSelectorFromString("_killWebContentProcessAndResetState")

  /// A process id WebKit's private web view call gives (`pid_t`), nil without the call or with no process.
  private func processID(_ selector: Selector) -> Int32? {
    guard !closed, webView.responds(to: selector), let get = webView.method(for: selector) else { return nil }
    let pid = unsafeBitCast(get, to: (@convention(c) (AnyObject, Selector) -> Int32).self)(webView, selector)
    return pid > 0 ? pid : nil
  }

  /// The page's web content process (Task Manager's row: its memory, CPU and End process). Pages a page opened share
  /// their opener's.
  var mainRendererProcessID: Int32? { state.isDiscarded ? nil : processID(Self.webProcessSelector) }
  func rendererProcessIDs() async -> [Int32] { mainRendererProcessID.map { [$0] } ?? [] }

  /// One of WebKit's shared processes, GPU or network (`gpuProcessSelector`, `networkProcessSelector`).
  func sharedProcessID(_ selector: Selector) -> Int32? { processID(selector) }

  /// Its process is being ended on purpose (`WebKitBrowserEngine.endRendererProcess`).
  var endsOnPurpose = false

  /// Ends the page's web content process (and with it every page in it): WebKit's private reset, which ends it and
  /// leaves the web view ready to load again, else SIGKILL. False when neither could be done.
  func endWebContentProcess(_ pid: Int32) -> Bool {
    guard !closed else { return false }
    if webView.responds(to: Self.killProcessSelector) {
      webView.perform(Self.killProcessSelector)
      return true
    }
    return kill(pid, SIGKILL) == 0
  }

  // MARK: Developer mode

  /// Dew's scripts for new documents, out of the page while it runs without Dew (`setRunsWithoutDew`).
  private var heldScripts: [WKUserScript] = []
  /// The scripts WebKit kept in the page at the last rebuild (`rebuildUserScripts`): the extensions' content scripts.
  private(set) var keptScripts: [WKUserScript] = []
  /// Slow motion's script for new documents (`setAnimationRate`); nil at Normal.
  private var slowScript: WKUserScript?
  private var animationRate: Double = 1

  var runsWithoutDewPressed: Bool { state.runsWithoutDewSite != nil }

  /// The app's script calls are refused while the page runs without Dew, but developer mode's own
  /// (`DeveloperMode.bypassesNoDewGate`), as on a Chromium page.
  private var refusesAppScripts: Bool { state.runsWithoutDewSite != nil && !DeveloperMode.bypassesNoDewGate }

  /// On: Dew's scripts come out for the page's site of now (its documents in every frame get none, its own script calls are
  /// refused) and the page reloads. Off, or a main-frame navigation to another site (`leavingNoDewSite`): they're back.
  /// Dew's message handlers stay: nothing of Dew's in the page posts to them.
  func setRunsWithoutDew(_ on: Bool) {
    guard !closed else { return }
    var site: String?
    if on {
      guard let host = (committedURL ?? state.url)?.host(), !host.isEmpty else { return }
      site = DeveloperMode.site(of: host)
    }
    guard site != state.runsWithoutDewSite else { return }
    runWithoutDew(site)
    reload(ignoringCache: false)
  }

  private func runWithoutDew(_ site: String?) {
    var s = state
    s.runsWithoutDewSite = site
    s.runsWithoutDew = site != nil
    set(s, .developer)
    rebuildUserScripts()
    updateFitAvailability()
  }

  /// A main-frame navigation the page will take, to another site than the one it runs without Dew for: Dew's scripts are
  /// back before its document starts.
  private func leavingNoDewSite(to url: URL) {
    guard let site = state.runsWithoutDewSite, let host = url.host(), !host.isEmpty, DeveloperMode.site(of: host) != site else { return }
    runWithoutDew(nil)
  }

  /// Developer mode's Slow motion, by script: each frame's Web Animations (CSS animations and transitions too) play at
  /// `rate` of their own rate, set again every animation frame, from Dew's world, in this document's main frame now and in
  /// every frame of the documents after. An approximation of a Chromium page's: a frame's document from before keeps the
  /// rate it had, and the page's own later rate changes are overruled. 1 sets them back.
  func setAnimationRate(_ rate: Double) {
    guard !closed, rate != animationRate else { return }
    animationRate = rate
    rebuildUserScripts()
    webView.evaluateJavaScript(Self.slowMotionScript(rate: rate), in: nil, in: WebKitPageScripts.world) { _ in }
  }

  /// WebKit takes out user scripts only all together: the page's, minus Dew's while it runs without Dew, plus Slow motion's.
  /// The extensions' content scripts (WebKit's extension controller's) don't go: they're neither held nor put back, or
  /// they'd be in the page twice.
  private func rebuildUserScripts() {
    let controller = webView.configuration.userContentController
    let before = controller.userScripts.filter { $0 !== slowScript } + heldScripts
    controller.removeAllUserScripts()
    // A copy: `userScripts` follows the controller's later changes.
    let kept = controller.userScripts.map { $0 }
    keptScripts = kept
    let dew = before.filter { script in !kept.contains { $0 === script } }
    heldScripts = []
    if state.runsWithoutDewSite != nil { heldScripts = dew } else { for script in dew { controller.addUserScript(script) } }
    slowScript = animationRate == 1 ? nil : WKUserScript(source: Self.slowMotionScript(rate: animationRate), injectionTime: .atDocumentStart,
                                                        forMainFrameOnly: false, in: WebKitPageScripts.world)
    if let slowScript { controller.addUserScript(slowScript) }
  }

  static func slowMotionScript(rate: Double) -> String {
    """
    (() => {
      const rate = \(rate);
      const s = window.__dewSlow || (window.__dewSlow = { rate: 1, base: new WeakMap(), running: false });
      s.rate = rate;
      const tick = () => {
        for (const a of document.getAnimations()) {
          if (!s.base.has(a)) s.base.set(a, a.playbackRate);
          const want = s.base.get(a) * s.rate;
          if (a.playbackRate !== want) a.playbackRate = want;
        }
        s.running = s.rate !== 1;
        if (s.running) requestAnimationFrame(tick);
      };
      if (!s.running) { s.running = true; requestAnimationFrame(tick); }
    })()
    """
  }

  // MARK: Spare

  /// Lazy Search's spare: what it waits for until it's taken, at its first load (`WebKitBrowserEngine.makePage`).
  var whenTaken: (@MainActor (URL) -> Void)?

  /// Starts the empty page's web content process (a script in its empty document), so the page it becomes needn't wait
  /// for one.
  func warmUp() {
    webView.evaluateJavaScript("1", in: nil, in: WebKitPageScripts.world) { _ in }
  }

  // MARK: Page width fit

  /// Fit page width, as a Chromium page's: Chromium's own measuring script (`PageWidthFitScript`), run in Dew's world,
  /// and the fit applied as WebKit's page zoom (a relayout, as Chromium's temporary zoom), never saved as the site's
  /// zoom. Its rules are `PageWidthFit`'s: at Actual Size, a web page at most 48 px (and 5 %) wider than its pane.
  private lazy var widthFit: PageWidthFit = PageWidthFit(
    dragging: { [weak self] in self?.webView.inLiveResize == true || NSEvent.pressedMouseButtons != 0 },
    screenScale: { [weak self] in self?.view.window.map { Double($0.backingScaleFactor) } },
    measure: { [weak self] _, size, widthQueries, fitted, reply in
      guard let self else { reply?(.unavailable); return }
      self.sampleWidth(size, actualWidth: widthQueries?.actualSize ?? 0, previousWidth: widthQueries?.previousFitted ?? 0,
                       fitted: fitted, reply: reply)
    },
    stopObservingLayout: { [weak self] in self?.stopWidthObservation() },
    resizeWaitChanged: { [weak self] waiting in self?.waitForMouseUp(waiting) },
    apply: { [weak self] factor in
      guard let self, !self.closed else { return false }
      self.webView.pageZoom = pow(1.2, self.state.zoomLevel) * factor
      return true
    },
    changed: { [weak self] in
      guard let self else { return }
      var s = self.state
      s.pageWidthFitFactor = self.widthFit.fittedFactor
      self.set(s, .zoom)
    })
  /// Each document the main frame commits; the measuring script's instance is one document's (`fitDocument`).
  private var documents = 0
  private var fitDocument: Int?
  private var fitTicket = 0
  private var fitQuery = 0
  private var fitReply: (@MainActor (PageWidthFit.Reading) -> Void)?
  private var fitTimeout: Timer?
  private var fitTimedOut = false
  private var fitShown = false
  private var fitLoadFinished = false
  private var fitMouseUp: Any?

  var supportsPageWidthFit: Bool { true }
  var canFitPageWidth: Bool { widthFit.canRequest }
  func setAutomaticPageWidthFit(_ enabled: Bool) {
    fitViewportChanged()
    widthFit.setAutomatic(enabled)
  }
  func fitPageWidth() {
    guard canFitPageWidth else { return }
    widthFit.request()
  }
  func cancelPageWidthFit() -> Bool { widthFit.cancelForManualZoom() }

  /// The pane's size, in points (`DewWebView.setFrameSize`).
  func fitViewportChanged() {
    guard !closed else { return }
    widthFit.viewportChanged(width: Int(webView.bounds.width), height: Int(webView.bounds.height))
    updateFitAvailability()
  }

  /// A window's or a divider's drag ended (`DewWebView.viewDidEndLiveResize`, the mouse-up wait).
  func fitResizeEnded() {
    if !closed { widthFit.resizeInputEnded() }
  }

  private func updateFitAvailability() {
    guard !closed else { return }
    let scheme = state.url?.scheme?.lowercased()
    if state.isFullscreen || abs(state.zoomLevel) > 0.0001 || state.isCrashed || state.isDiscarded || state.lastError != nil
      || (scheme != "http" && scheme != "https") || state.runsWithoutDew {
      widthFit.setAvailability(.suspended)
    } else {
      // Later loads in its frames don't take it away.
      if !state.isLoading { fitLoadFinished = true }
      widthFit.setAvailability(fitShown && fitLoadFinished && state.pendingNavigationURL == nil ? .ready : .hidden)
    }
  }

  /// A new document (or a freed page): its fit is its own, from Actual Size.
  private func fitDocumentChanged() {
    documents &+= 1
    fitLoadFinished = false
    widthFit.setAvailability(.hidden)
    widthFit.documentChanged()
  }

  /// One reading of the document (`PageWidthFit.Measure`): the script's action for this document, made once, in Dew's
  /// world (where the page can't see it), told the size the pane should have at the fit being tried. A reply comes as
  /// its report (`fitReported`), or a second's wait says it's late, and a second more that there's none.
  private func sampleWidth(_ size: (width: Double, height: Double), actualWidth: Int, previousWidth: Int, fitted: Bool,
                           reply: (@MainActor (PageWidthFit.Reading) -> Void)?) {
    guard !closed, !state.isDiscarded, fitShown, state.pendingNavigationURL == nil else {
      if state.pendingNavigationURL == nil { reply?(.unavailable) }
      return
    }
    if fitDocument != documents {
      stopWidthObservation()
      fitDocument = documents
      fitTicket += 1
    }
    clearFitReply()
    fitQuery += 1
    let query = fitQuery, ticket = fitTicket
    fitReply = reply
    // WebKit without `requestIdleCallback`: the script's idle waits are a timer's, in Dew's world only.
    let script = """
      (() => {
        if (typeof requestIdleCallback !== 'function') {
          window.requestIdleCallback = f => setTimeout(() => f({didTimeout: false, timeRemaining: () => 0}), 1);
          window.cancelIdleCallback = clearTimeout;
        }
        if (window.__dewFitTicket !== \(ticket)) {
          if (window.__dewFit) window.__dewFit(0);
          const h = window.webkit.messageHandlers.\(WebKitPageScripts.fitHandler);
          window.__dewFit = (\(PageWidthFitScript.script))((...a) => h.postMessage(JSON.stringify([\(ticket), ...a])));
          window.__dewFitTicket = \(ticket);
        }
        window.__dewFit(\(query), 0, \(size.width), \(size.height), \(actualWidth), \(fitted), \(previousWidth));
        return 1;
      })()
      """
    webView.evaluateJavaScript(script, in: nil, in: WebKitPageScripts.world) { [weak self] result in
      guard let self, case .failure = result, self.fitQuery == query, let reply = self.fitReply else { return }
      self.clearFitReply()
      reply(.unavailable)
    }
    // A reading with no one waiting for it (a baseline) stays silent, even late.
    guard reply != nil else { return }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.fitTimerFired(query) }
    }
    RunLoop.main.add(timer, forMode: .common)
    fitTimeout = timer
  }

  private func fitTimerFired(_ query: Int) {
    guard fitQuery == query, let reply = fitReply else { return }
    if fitDocument != documents {
      clearFitReply()
    } else if fitTimedOut {
      clearFitReply()
      reply(.unavailable)
    } else {
      fitTimedOut = true
      reply(.timedOut)
    }
  }

  private func clearFitReply() {
    fitTimeout?.invalidate()
    fitTimeout = nil
    fitReply = nil
    fitTimedOut = false
  }

  /// The script stops watching the layout, and the next reading makes a new instance.
  private func stopWidthObservation() {
    clearFitReply()
    guard fitDocument != nil else { return }
    fitDocument = nil
    guard !closed else { return }
    webView.evaluateJavaScript("(window.__dewFitTicket === \(fitTicket) && window.__dewFit && window.__dewFit(0), 1)", in: nil,
                               in: WebKitPageScripts.world) { _ in }
  }

  /// The script's report: `[ticket, query, status, client, content, scale, responsive, observing, cssWidth]`. A query's
  /// answers it; query 0 says the layout changed (or, not observing, that the page went away).
  private func fitReported(_ body: String) {
    guard let list = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [Any], list.count == 9,
          let numbers = list as? [NSNumber], numbers[0].intValue == fitTicket, fitDocument == documents else { return }
    let query = numbers[1].intValue, observing = numbers[7].boolValue
    if query == 0 {
      if observing {
        widthFit.layoutChanged()
      } else {
        clearFitReply()
        fitDocument = nil
      }
      return
    }
    guard query == fitQuery else { return }
    let reply = fitReply
    clearFitReply()
    if !observing { fitDocument = nil }
    switch numbers[2].intValue {
    case 2:
      reply?(.measured(.init(viewport: numbers[3].intValue, content: numbers[4].intValue, deviceScale: numbers[5].doubleValue,
                             cssViewport: numbers[8].intValue, actualSizeChangesWidthQuery: numbers[6].boolValue)))
    case 1:
      reply?(.locked)
    default:
      reply?(.unavailable)
    }
  }

  /// While a drag holds the fit, the mouse's release ends the wait (a divider's drag; a window's ends its live resize).
  private func waitForMouseUp(_ waiting: Bool) {
    if let monitor = fitMouseUp {
      NSEvent.removeMonitor(monitor)
      fitMouseUp = nil
    }
    guard waiting, !closed else { return }
    // Pointer action: none — the fit waits for a drag to end; the event goes on as it was
    fitMouseUp = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.fitResizeEnded() } }
      return event
    }
  }

  // MARK: Pictures

  /// The page's last small picture (256 px wide) and its address then, shown behind the frost if its process crashes
  /// (`TabRuntime.picture(of:)`), as a Chromium page's: taken once its document has loaded and drawn, after a person's
  /// click, key or scroll on it while it's shown (a second after, at most every 15 s), and as it's hidden. A page left
  /// alone takes none. Never while it has protected video (a capture would make it blink).
  private(set) var lastPicture: PagePicture?
  private var lastPictureAt: Date?
  private var takingPicture = false
  /// A picture after a person's input, waiting (`pictureAfterInput`).
  private var pictureAfterInputPending: DispatchWorkItem?
  static let pictureWidth: CGFloat = 256
  static let pictureInterval: TimeInterval = 15

  /// `image` at most `pictureWidth` pixels wide. WebKit's snapshot width is in points, so its bitmap can come back at
  /// twice that (or more), four times the memory a picture behind the frost needs.
  static func small(_ image: CGImage) -> CGImage {
    let width = Int(pictureWidth)
    guard image.width > width else { return image }
    let height = max(1, Int((CGFloat(image.height) * CGFloat(width) / CGFloat(image.width)).rounded()))
    guard let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return image }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage() ?? image
  }

  /// A new picture when the page has none of its address, or its last is 15 s old (`force`: whatever its age).
  private func takePictureIfDue(force: Bool = false) {
    guard !closed, !state.isDiscarded, !state.isCrashed, !state.hasProtectedVideo, !takingPicture, painted, !webView.isLoading,
          let url = committedURL ?? state.url else { return }
    if !force, lastPicture?.url == url, let at = lastPictureAt, Date().timeIntervalSince(at) < Self.pictureInterval { return }
    takingPicture = true
    let configuration = WKSnapshotConfiguration()
    configuration.snapshotWidth = NSNumber(value: Double(Self.pictureWidth))
    configuration.afterScreenUpdates = false
    let shot = webView
    Task { @MainActor [weak self] in
      let image = try? await shot.takeSnapshot(configuration: configuration)
      guard let self else { return }
      self.takingPicture = false
      // Still of that page, in that web view (not freed or crashed meanwhile), and no protected video came.
      guard !self.closed, shot === self.webView, !self.state.isCrashed, !self.state.hasProtectedVideo,
            (self.committedURL ?? self.state.url) == url, let image,
            let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
      self.lastPicture = PagePicture(image: Self.small(bitmap), url: url)
      self.lastPictureAt = Date()
    }
  }

  /// Shown, as `setVisible` last said (it says hidden again to a page already hidden).
  private var shownForPictures = false

  /// Shown: a picture now if one is due; hidden: one last picture.
  private func picturesWhileShown(_ shown: Bool) {
    guard shown != shownForPictures else { return }
    shownForPictures = shown
    pictureAfterInputPending?.cancel()
    pictureAfterInputPending = nil
    takePictureIfDue(force: !shown)
  }

  /// A person clicked, typed or scrolled on the shown page: what shows may have changed, so a picture a second later,
  /// or once the last is 15 s old. One waits at a time; input meanwhile is in it.
  fileprivate func pictureAfterInput() {
    guard shownForPictures, !closed, pictureAfterInputPending == nil else { return }
    let age = lastPictureAt.map { Date().timeIntervalSince($0) } ?? Self.pictureInterval
    let item = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.pictureAfterInputPending = nil
        self?.takePictureIfDue()
      }
    }
    pictureAfterInputPending = item
    DispatchQueue.main.asyncAfter(deadline: .now() + max(1, Self.pictureInterval - age), execute: item)
  }

  // MARK: Closing

  func close(force: Bool) {
    guard !closed else { return }
    // Its Web Inspector goes with it: undocked, it's a window of its own, which would stay on a page that's gone.
    if inspectorShown, let inspector, inspector.responds(to: NSSelectorFromString("close")) {
      inspector.perform(NSSelectorFromString("close"))
    }
    // Its fullscreen window or Picture in Picture goes with it (WebKit's own windows, which hold the web view).
    if webView.fullscreenState != .notInFullscreen || state.isInPictureInPicture { webView.closeAllMediaPresentations(completionHandler: nil) }
    closed = true
    cookiesHeard?.closed()
    endDrive(because: "the page closed")
    passkeys.documentEnded()
    documentEndsForPrint()
    observations.removeAll()
    pictureAfterInputPending?.cancel()
    pictureAfterInputPending = nil
    lastPicture = nil
    clearFitReply()
    waitForMouseUp(false)
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    devTools.close()
    pageContentReader = nil
    let controller = webView.configuration.userContentController
    controller.removeAllScriptMessageHandlers()
    for dialog in dialogs {
      dialog.onEngineCancel?()
      dialog.respond(accept: false, text: nil)
    }
    dialogs.removeAll()
    answerWaitingQuestions()
    WebKitNotifications.shared.pageClosed(self)
    view.removeFromSuperview()
    engine?.pageClosed(self)
    delegate?.browserDidClose(self)
    // Asked before leaving and gone first: it leaves.
    answerLeaveAsk(true)
  }

  /// The page's questions still waiting (a site's permission, the camera, a file chooser, a sign-in, notifications,
  /// more downloads) answered no: its document is gone (closed, or its process ended).
  private func answerWaitingQuestions() {
    downloadQuestion?.respond(.dismiss, remember: false)
    let waiting = waitingPrompts.values
    waitingPrompts.removeAll()
    for answerNo in waiting { answerNo() }
    for question in notificationQuestions { question.respond(.dismiss, remember: false) }
    notificationQuestions.removeAll()
  }

  // MARK: Notifications (`WebKitNotifications`)

  /// WebKit's handle for this page in its C calls (a notification's page).
  var pageRef: UnsafeRawPointer? {
    let selector = NSSelectorFromString("_pageRefForTransitionToWKWebView")
    guard webView.responds(to: selector), let imp = webView.method(for: selector) else { return nil }
    typealias Getter = @convention(c) (AnyObject, Selector) -> UnsafeRawPointer?
    return unsafeBitCast(imp, to: Getter.self)(webView, selector)
  }

  func setNotificationsMuted(_ muted: Bool) { notificationsMuted = muted }

  /// A notification dropped while muted: reported as a Chromium page's filter reports it (its workspace's badge).
  func reportBlockedNotification() {
    delegate?.browser(self, didReceiveScriptMessage: WebNotificationFilter.messageName, body: "", origin: state.url, isMainFrame: true)
  }

  /// Its notification was clicked: the page shows (as a Chromium page's `focus()` from its click handler would).
  func notificationClicked() {
    guard !closed else { return }
    delegate?.browser(self, requestsActivation: .notificationClick)
  }

  /// The site's notification question on Dew's card; with no delegate (or closed), dismissed.
  func ask(_ question: WebKitNotificationPermissionRequest) {
    guard !closed, let delegate else { question.respond(.dismiss, remember: false); return }
    notificationQuestions.append(question)
    delegate.browser(self, requestsPermission: question)
    notificationQuestions.removeAll { $0.isAnswered }
  }

  // MARK: Dew's field scripts (`WebKitFieldScripts`)

  /// `script`, an expression, in Dew's world (`WebKitPageScripts.world`, where the field scripts run) in the main frame:
  /// the result's JSON (nil for undefined). For checks of what those scripts see; the page's world can't see them.
  func evaluateInDewWorld(_ script: String) async throws -> String? {
    let value = try await webView.callAsyncJavaScript("const v = await (\n\(script)\n); return v === undefined ? null : JSON.stringify(v);",
                                                      arguments: [:], in: nil, contentWorld: WebKitPageScripts.world)
    return value as? String
  }

  /// The field scripts `setPageScripts` last gave this page.
  private var fieldScripts: [WKUserScript] = []

  /// Dew's field and passkey scripts for this page's next documents, in place of the last ones. WebKit can't take out
  /// one user script, so all go and come back, Dew's first and then the others (`WebKitPageScripts`', DevTools') in their
  /// order (`WebKitFieldScripts.pageScripts`). The extensions' content scripts never go: they stay ahead of Dew's new
  /// ones and aren't added again (`WebKitFieldScripts.toAdd`).
  func setPageScripts(_ scripts: [WKUserScript]) {
    guard !closed else { return }
    // Running without Dew: Dew's scripts are held out of the page (`rebuildUserScripts`), the new ones with them.
    if state.runsWithoutDewSite != nil {
      heldScripts = WebKitFieldScripts.pageScripts(heldScripts, replacing: fieldScripts, with: scripts)
      fieldScripts = scripts
      return
    }
    let controller = webView.configuration.userContentController
    let all = WebKitFieldScripts.pageScripts(controller.userScripts, replacing: fieldScripts, with: scripts)
    fieldScripts = scripts
    controller.removeAllUserScripts()
    for script in WebKitFieldScripts.toAdd(all, kept: controller.userScripts) { controller.addUserScript(script) }
  }

  /// A login or address script's message (`[name, body]`): passed on when it fits its frame's token
  /// (`FieldTokenBindings`), with the origin WebKit gives the frame, never what the page says.
  private func receivedFieldMessage(_ message: WKScriptMessage) {
    guard !closed, let parts = message.body as? [Any], parts.count == 2, let name = parts[0] as? String, let body = parts[1] as? String,
          let channel = FieldTokenBindings<WKFrameInfo>.Channel(messageName: name), !body.isEmpty,
          body.utf8.count <= 8192 else { return }
    let frame = message.frameInfo
    guard let originURL = Self.url(of: frame.securityOrigin), let origin = WebKitFieldScripts.origin(of: originURL) else { return }
    let admitted = fieldTokens.admit(channel, body: body, frame: frame, frameKey: Self.frameKey(frame), origin: origin,
                                     isMainFrame: frame.isMainFrame)
    for reset in admitted.resets {
      delegate?.browser(self, didReceiveScriptMessage: reset.channel.messageName, body: reset.body, origin: URL(string: reset.origin),
                        isMainFrame: reset.isMainFrame)
    }
    guard admitted.forward, !closed else { return }
    let backing = webView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    let placed = WebKitFieldScripts.withPageZoom(body, pageZoom: Double(webView.pageZoom), backingScale: Double(backing))
    delegate?.browser(self, didReceiveScriptMessage: name, body: placed, origin: originURL, isMainFrame: frame.isMainFrame)
  }

  /// The frame's own id (`_WKFrameHandle.frameID`, private: a frame's tokens then replace each other as Chromium's
  /// do); nil where this macOS's WebKit has none, and each token stands for its own frame.
  static func frameKey(_ frame: WKFrameInfo) -> String? {
    guard frame.responds(to: NSSelectorFromString("_handle")), let handle = frame.value(forKey: "_handle") as? NSObject,
          handle.responds(to: NSSelectorFromString("frameID")), let id = handle.value(forKey: "frameID") as? NSNumber else { return nil }
    return id.stringValue
  }

  /// The main frame's origin now, as the payloads say it.
  private var mainFrameOrigin: String? { WebKitFieldScripts.origin(of: webView.url) }

  /// The frame a payload for `token` goes to (nil token: the main frame), when it still fits: bound to that token from
  /// `frameOrigin`, and the main frame still at `pageOrigin` (when given). Nil: nothing is sent.
  private func fieldTarget(_ channel: FieldTokenBindings<WKFrameInfo>.Channel, token: String, frameOrigin: String,
                           pageOrigin: String) -> (frame: WKFrameInfo?, ok: Bool) {
    guard !closed else { return (nil, false) }
    if !pageOrigin.isEmpty, mainFrameOrigin != pageOrigin { return (nil, false) }
    if token.isEmpty {
      return (nil, mainFrameOrigin == frameOrigin)
    }
    guard let bound = fieldTokens.binding(channel, token: token), bound.origin == frameOrigin else { return (nil, false) }
    return (bound.frame, true)
  }

  private func runFieldDispatch(_ body: String, payloadJSON: String, token: String, frame: WKFrameInfo?,
                                wait: Bool = false) async -> Any? {
    var arguments: [String: Any] = ["json": payloadJSON, "token": token, "ms": WebKitFieldScripts.deadlineMilliseconds]
    if wait { arguments["wait"] = WebKitFieldScripts.submitWaitMilliseconds }
    do {
      return try await webView.callAsyncJavaScript(body, arguments: arguments, in: frame, contentWorld: WebKitPageScripts.world)
    } catch {
      return "n"
    }
  }

  func installPasswordScript(_ script: UserScript) async {
    guard !closed, let source = WebKitFieldScripts.installSource(script) else { return }
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      webView.evaluateJavaScript(source + "\n0", in: nil, in: WebKitPageScripts.world) { _ in done.resume() }
    }
  }

  func probePasswordStream() async -> String? {
    guard !closed, mainFrameOrigin != nil else { return nil }
    let value = try? await webView.callAsyncJavaScript(WebKitFieldScripts.agentStream, arguments: [:], in: nil,
                                                       contentWorld: WebKitPageScripts.world)
    guard let stream = value as? String, !stream.isEmpty else { return nil }
    return stream
  }

  func dispatchPasswordPayloadJSON(_ payloadJSON: String, token: String, frameOrigin: String, pageOrigin: String) async -> String? {
    let target = fieldTarget(.passwords, token: token, frameOrigin: frameOrigin, pageOrigin: pageOrigin)
    guard target.ok else { return PasswordsPageScript.notDispatchedJSON }
    return WebKitFieldScripts.passwordAnswer(await runFieldDispatch(WebKitFieldScripts.passwordDispatch, payloadJSON: payloadJSON,
                                                                    token: token, frame: target.frame, wait: true))
  }

  func dispatchPasswordPayloadFireAndForgetJSON(_ payloadJSON: String, token: String, frameOrigin: String, pageOrigin: String) {
    let target = fieldTarget(.passwords, token: token, frameOrigin: frameOrigin, pageOrigin: pageOrigin)
    guard target.ok else { return }
    webView.callAsyncJavaScript(WebKitFieldScripts.passwordDispatch,
                                arguments: ["json": payloadJSON, "token": token, "ms": WebKitFieldScripts.deadlineMilliseconds,
                                            "wait": WebKitFieldScripts.submitWaitMilliseconds],
                                in: target.frame, in: WebKitPageScripts.world) { _ in }
  }

  func dispatchAutofillPayloadJSON(_ payloadJSON: String, token: String, frameOrigin: String, pageOrigin: String) {
    guard !token.isEmpty else { return }
    let target = fieldTarget(.autofill, token: token, frameOrigin: frameOrigin, pageOrigin: pageOrigin)
    guard target.ok else { return }
    webView.callAsyncJavaScript(WebKitFieldScripts.autofillDispatch,
                                arguments: ["json": payloadJSON, "token": token, "ms": WebKitFieldScripts.deadlineMilliseconds],
                                in: target.frame, in: WebKitPageScripts.world) { _ in }
  }

  func dispatchAutofillPayloadConfirmingJSON(_ payloadJSON: String, token: String, frameOrigin: String,
                                             pageOrigin: String) async -> AutofillPageScript.DispatchResult {
    guard !token.isEmpty else { return AutofillPageScript.DispatchResult(accepted: false, wrote: false) }
    let target = fieldTarget(.autofill, token: token, frameOrigin: frameOrigin, pageOrigin: pageOrigin)
    guard target.ok else { return AutofillPageScript.DispatchResult(accepted: false, wrote: false) }
    return WebKitFieldScripts.autofillAnswer(await runFieldDispatch(WebKitFieldScripts.autofillDispatch, payloadJSON: payloadJSON,
                                                                    token: token, frame: target.frame))
  }

  // MARK: Messages from the page's watcher

  fileprivate func received(_ message: WKScriptMessage) {
    if message.name == WebKitFieldScripts.handlerName { receivedFieldMessage(message); return }
    guard !closed, let body = message.body as? String else { return }
    let frame = message.frameInfo
    let origin = Self.url(of: frame.securityOrigin)
    switch message.name {
    case WebKitPageScripts.drmHandler:
      delegate?.browser(self, didReceiveScriptMessage: ProtectedPlaybackReport.messageName, body: body, origin: origin ?? frame.request.url,
                        isMainFrame: frame.isMainFrame)
    case WebKitPageScripts.mediaHandler:
      guard let data = body.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Bool] else { return }
      // The main frame says what plays; a frame (a player in an iframe) can only add to it.
      var s = state
      let main = frame.isMainFrame
      if !main, o["v"] == true { embeddedVideoFrame = frame }
      s.hasVideo = (o["v"] ?? false) || (!main && s.hasVideo)
      s.hasProtectedVideo = (o["p"] ?? false) || (!main && s.hasProtectedVideo)
      s.isAudible = (o["a"] ?? false) || (!main && s.isAudible)
      set(s, [.media, .audio])
    case WebKitPageScripts.sessionHandler:
      guard let document = WebKitMediaSessions.document(in: body) else { return }
      sessionFrames[document] = frame
      guard sessions.apply(body, isMainFrame: frame.isMainFrame) else { return }
      var s = state
      s.mediaSession = sessions.current?.session
      set(s, .mediaSession)
    case WebKitPageScripts.fitHandler:
      if frame.isMainFrame { fitReported(body) }
    case WebKitPageScripts.iconHandler:
      // The page's own icon, as a Chromium page's (its links, else its site's /favicon.ico), which Dew's loader fetches.
      guard frame.isMainFrame, let links = WebKitFavicon.links(in: body) else { return }
      var s = state
      s.faviconURL = WebKitFavicon.pick(links, page: committedURL ?? state.url)
      set(s, .favicon)
    case WebKitPageScripts.editHandler:
      // Something typed into a field: a reload would lose it (the funnel's unsaved-input check).
      delegate?.browserUserDidEdit(self)
    case WebKitPageScripts.focusHandler:
      guard let data = body.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let key = o["f"] as? String, let editable = o["e"] as? Bool else { return }
      focusFrames[key] = frame
      if editable { editableFrames.insert(key) } else { editableFrames.remove(key) }
      setEditableFocused(!editableFrames.isEmpty)
    default: break
    }
  }

  private func setEditableFocused(_ focused: Bool) {
    var s = state
    s.isEditableFocused = focused
    set(s, .focus)
  }

  /// The web view took or gave up the keyboard (`DewWebView`): a click into the page makes its pane the focused one, as
  /// a Chromium page's does. Said every time, never only on a change: AppKit tells a view taken out of its window (a
  /// page switched away, moved to another pane) nothing as the window takes the keyboard back, so a remembered "has it"
  /// would swallow the next click's.
  /// Not while it's lent for a drive (`drive`): the agent's keyboard in a window nobody sees isn't the person's focus.
  fileprivate func keyboardFocusChanged(_ focused: Bool) {
    guard !closed, !moving, agentHost == nil else { return }
    delegate?.browser(self, didChangeFocus: focused)
  }

  /// A frame's origin as a URL, nil for an opaque one (a sandboxed frame's, a `data:` document's), whose protocol is
  /// empty. `URLComponents` traps on a scheme that isn't one (RFC 3986: a letter, then letters, digits, `+`, `-`, `.`)
  /// and on a negative port, so neither is handed to it.
  static func url(of origin: WKSecurityOrigin) -> URL? {
    let scheme = origin.protocol
    guard isValidScheme(scheme) else { return nil }
    var c = URLComponents()
    c.scheme = scheme
    c.host = origin.host
    if origin.port > 0 { c.port = origin.port }
    return c.url
  }

  /// A scheme `URLComponents` takes (it traps on any other): a letter, then letters, digits, `+`, `-` or `.`.
  static func isValidScheme(_ scheme: String) -> Bool {
    guard let first = scheme.first, first.isASCII, first.isLetter else { return false }
    return scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
  }

  /// The view shows once its first document drew (two animation frames after the commit). When that can't be known
  /// (the script failed: the document went, or no world; or it timed out with no frame drawn), it shows anyway, and the page an engine switch left stays
  /// until its backstop (`TabRuntime.engineSwitchCoverLimit`) or the next document's draw: only a document that drew
  /// counts as painted, and only for itself.
  private func showWhenPainted() {
    guard !painted else { return }
    commits &+= 1
    let document = commits
    let started = Date()
    // The completion form, not `await`: the call doesn't hold the page while the script waits, which for a page that
    // hasn't shown yet lasts until it shows. A page closed before then goes, and WebKit fails the call. Nor does it hold
    // the web view (which holds the pending call): one freed before it shows (`discard`) goes too.
    webView.callAsyncJavaScript(WebKitPageScripts.twoFrames, arguments: [:], in: nil, in: WebKitPageScripts.world) { [weak self, weak checked = webView] result in
      // `false` is the script's 1.5 s timeout: no frame drew, so it isn't a draw.
      let drew = ((try? result.get()) as? Bool) == true
      // Freed meanwhile (`discard`): the check was the old web view's.
      guard let self, let checked, checked === self.webView else { return }
      self.paintCheckAnswered(drew: drew, document: document, started: started)
    }
  }

  private func paintCheckAnswered(drew: Bool, document: Int, started: Date) {
    guard !closed else { return }
    paintChecks = Array((paintChecks + [(drew, Int(Date().timeIntervalSince(started) * 1000))]).suffix(8))
    webView.alphaValue = 1
    paintAnswered = true
    revealIfUncovered()
    guard drew, document == commits else { return }
    painted = true
    takePictureIfDue()
    guard state.awaitsFirstDraw else { return }
    var s = state
    s.awaitsFirstDraw = false
    set(s, .content)
  }

  /// The page takes clicks, keys and accessibility only once it really shows: its paint check answered and the page an
  /// engine switch is leaving (`TabRuntime.switchEngine`'s cover, inside `view`) is gone, never from the paint answer
  /// alone (a failed check while the cover is up waits for the cover's backstop). An explicit `focusContent` made
  /// before then gets the keyboard now; an automatic one only if nobody moved the keyboard since (`RevealFocus`).
  fileprivate func revealIfUncovered(removing leaving: NSView? = nil) {
    guard paintAnswered, !webView.revealed, !closed else { return }
    guard !view.subviews.contains(where: { $0 !== webView && $0 !== leaving && $0 !== stillPicture && !Self.isInspectorView($0) })
    else { return }
    webView.revealed = true
    applyRevealFocus()
  }

  /// The focus ask made before the page showed, now that it does. One lent for a drive (`drive`) keeps it for where it
  /// shows (`endDrive`).
  private func applyRevealFocus() {
    guard agentHost == nil, webView.revealed else { return }
    if let ask = focusAtReveal, let window = webView.window {
      switch ask {
      case .explicit: window.makeFirstResponder(webView)
      case .unlessMoved(let from):
        let now = window.firstResponder
        if now == nil || now === window || now.map(ObjectIdentifier.init) == from { window.makeFirstResponder(webView) }
      }
    }
    focusAtReveal = nil
  }

  // MARK: Downloads the page starts

  /// Chrome's limit on downloads the page starts by itself (`AutomaticDownloadLimit`), for the site of its document.
  private var downloadLimit = AutomaticDownloadLimit()
  private var downloadLimitHost: String?
  /// Dew's "Download multiple files" question while it's up: downloads started meanwhile wait for its answer too.
  private var downloadQuestion: WebKitDownloadsQuestion?

  /// The page's document now: WebKit's own committed address (`_committedURL`, private): set at a commit and moved only
  /// by an in-page change (`pushState`, `replaceState`, a fragment, a Back within the document). Neither `url` nor the
  /// back-forward list's current entry: WebKit moves both to where a load or a Back is going before it commits, so a
  /// download meanwhile, or an in-page change then, would name the page being gone to. Where this macOS's WebKit hasn't
  /// it, the last commit's (`documentURL`).
  var committedURL: URL? {
    (webView.responds(to: Self.committedURLSelector) ? webView.value(forKey: "_committedURL") as? URL : nil) ?? state.documentURL
  }
  private static let committedURLSelector = NSSelectorFromString("_committedURL")

  /// A click or key press on the page (`DewWebView`): it may start one more download, and its beforeunload may ask.
  fileprivate func userInteracted() {
    downloadLimit.userInteracted()
    personInteracted = true
    pictureAfterInput()
  }

  /// Whether a download the page started may go on, asking Dew's question where Chrome's limit would. The site's kept
  /// answer (Remember for this site) is the engine's, for this run.
  func mayStartDownload() async -> Bool {
    guard !closed else { return false }
    let host = committedURL?.host?.lowercased()
    if host != downloadLimitHost {
      downloadLimitHost = host
      downloadLimit.leftSite()
    }
    let remembered = host.flatMap { engine?.rememberedAutomaticDownloads(host: $0, profile: profile) }
    switch downloadLimit.downloadStarting(remembered: remembered) {
    case .allow: return true
    case .refuse: return false
    case .ask: break
    }
    if let asking = downloadQuestion { return await asking.answer() }
    let question = WebKitDownloadsQuestion(origin: committedURL)
    downloadQuestion = question
    question.onAnswer = { [weak self] decision, remember in
      guard let self else { return }
      self.downloadQuestion = nil
      let allow: Bool? = decision == .allow ? true : decision == .deny ? false : nil
      // The page may have gone to another site meanwhile: the answer is the asking site's.
      if host == self.downloadLimitHost { self.downloadLimit.answered(allow: allow) }
      if remember, let allow, let host { self.engine?.rememberAutomaticDownloads(allow, host: host, profile: self.profile) }
    }
    if let delegate { delegate.browser(self, requestsPermission: question) } else { question.respond(.deny, remember: false) }
    return await question.answer()
  }

  // MARK: Errors

  /// A WebKit (NSURL) error as Chromium's net error the error page knows.
  static func loadError(_ error: Error, url: URL?, isPost: Bool) -> LoadError? {
    let e = error as NSError
    if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled { return nil }
    // "Frame load interrupted" (a navigation the policy canceled or handed to the app) and a plug-in's handling.
    if e.domain == "WebKitErrorDomain", [102, 204].contains(e.code) { return nil }
    let net: (Int, String)
    switch (e.domain, e.code) {
    case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed): net = (-105, "ERR_NAME_NOT_RESOLVED")
    case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet): net = (-106, "ERR_INTERNET_DISCONNECTED")
    case (NSURLErrorDomain, NSURLErrorTimedOut): net = (-118, "ERR_CONNECTION_TIMED_OUT")
    case (NSURLErrorDomain, NSURLErrorCannotConnectToHost): net = (-102, "ERR_CONNECTION_REFUSED")
    case (NSURLErrorDomain, NSURLErrorNetworkConnectionLost): net = (-101, "ERR_CONNECTION_RESET")
    case (NSURLErrorDomain, NSURLErrorSecureConnectionFailed): net = (-107, "ERR_SSL_PROTOCOL_ERROR")
    case (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted), (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot):
      net = (-202, "ERR_CERT_AUTHORITY_INVALID")
    case (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate), (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid):
      net = (-201, "ERR_CERT_DATE_INVALID")
    case (NSURLErrorDomain, NSURLErrorClientCertificateRejected): net = (-117, "ERR_BAD_SSL_CLIENT_AUTH_CERT")
    case (NSURLErrorDomain, NSURLErrorClientCertificateRequired): net = (-110, "ERR_SSL_CLIENT_AUTH_CERT_NEEDED")
    case (NSURLErrorDomain, NSURLErrorBadURL), (NSURLErrorDomain, NSURLErrorUnsupportedURL): net = (-300, "ERR_INVALID_URL")
    default: net = (-2, "ERR_FAILED")
    }
    return LoadError(code: net.0, description: net.1, failedURL: url, isPost: isPost)
  }

  private var pendingIsPost = false
  /// The document on the page came from a sent form.
  private var documentIsPost = false

  /// The http address of the main-frame load being tried over https first (`tryHttpsFirst`), until it commits or fails.
  private var httpsUpgrade: URL?

  /// The address of the certificate warning shown, while it shows (Chrome's committed interstitial): the load never
  /// committed, so the page that was there is still under it. The address bar says the warning's address, Back leaves the
  /// warning for that page (`leaveCertificateWarning`), reload asks for the address again, and nothing is forward.
  private var certificateWarningURL: URL?

  /// The history entry a load goes to (Back, Forward, the history menu's, a reload's own), or nil for a new navigation.
  /// Only noted on the way: it's read only when the load fails on a certificate (`didFailProvisionalNavigation` →
  /// `certificateError`), whose warning keeps it (`warningHistoryItem`): the failed load never committed, but the
  /// warning stands for that entry, as Chrome commits its interstitial there. The entry, not an offset: where it sits
  /// is found at each use (`position(of:)`), whatever WebKit makes its current entry after the failure. Everything
  /// that reads `warningHistoryItem` runs only while a warning shows (`certificateWarningURL`).
  var pendingHistoryItem: WKBackForwardListItem?
  private var warningHistoryItem: WKBackForwardListItem?

  /// Where `item` is in the history now, as an offset from its current entry; nil when it's gone from it.
  private func position(of item: WKBackForwardListItem) -> Int? {
    let list = webView.backForwardList
    if item === list.currentItem { return 0 }
    if let i = list.backList.lastIndex(where: { $0 === item }) { return i - list.backList.count }
    if let i = list.forwardList.firstIndex(where: { $0 === item }) { return i + 1 }
    return nil
  }

  /// The warning's place, as an offset from WebKit's current entry: its entry's, or (a new navigation's, or one whose
  /// entry is gone) right after the current one, with nothing after it.
  private var warningPlace: (offset: Int, newEntry: Bool) {
    if let item = warningHistoryItem, let offset = position(of: item) { return (offset, false) }
    return (1, true)
  }

  /// The entry `offset` from the warning's place, as an offset from WebKit's current entry (0: the page under it), if
  /// there is one.
  private func warningHistoryTarget(_ offset: Int) -> Int? {
    let place = warningPlace
    let target = place.offset + offset
    if offset == 0 || place.newEntry && target > 0 { return nil }
    if target == 0 { return hasPageUnderWarning ? 0 : nil }
    return webView.backForwardList.item(at: target) != nil ? target : nil
  }

  /// A load of the warning's own entry again (reload, Continue anyway): the warning stays until it commits or fails.
  private var repeatsWarningLoad = false

  /// The warning's load again: its history entry (reloaded when it's the current one), or its address as a new
  /// navigation.
  func repeatWarningLoad(_ url: URL, item: WKBackForwardListItem?) {
    repeatsWarningLoad = true
    guard let item, position(of: item) != nil else { load(url); return }
    pendingHistoryItem = item
    if item === webView.backForwardList.currentItem { webView.reload() } else { webView.go(to: item) }
  }

  /// The page under a warning is still running (the load never committed): it's hidden, takes no keys and plays
  /// nothing while a warning covers it, as Chrome's interstitial replaces the page, so another site's page never shows
  /// with the warning's address (a mini-window, Peek or pop-up draws the warning over the view; a pane replaces it).
  /// Left by navigating, it stays hidden until the next page commits.
  private var pageUnderWarningCovered = false

  private func coverPageUnderWarning() {
    guard hasPageUnderWarning, !pageUnderWarningCovered else { return }
    pageUnderWarningCovered = true
    if let window = webView.window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: webView) {
      window.makeFirstResponder(nil)
    }
    webView.isHidden = true
    webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
  }

  private func uncoverPageUnderWarning() {
    guard pageUnderWarningCovered else { return }
    pageUnderWarningCovered = false
    webView.isHidden = false
    webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
  }

  /// A page was there under the warning (not a first load).
  private var hasPageUnderWarning: Bool { state.documentURL.map { $0.absoluteString != "about:blank" } ?? false }

  /// The failed load is the warning, at its address.
  private func showCertificateWarning(_ error: Error, url: URL?, item: WKBackForwardListItem?) {
    failed(error, keepsWarning: true)
    certificateWarningURL = url
    warningHistoryItem = item
    coverPageUnderWarning()
    refresh([.url, .title, .navigation])
  }

  /// How the https try (`tryHttpsFirst`) of the failed load ended, at the http address it was for: the insecure-site
  /// warning (`warns`) for any failure but one that says nothing about the site (`HttpsFirst.warns`), else that failure's
  /// own card. Nil for a cancel, or a failure that isn't that try's.
  private func httpsTryFailure(_ error: Error) -> (http: URL, warns: Bool, error: LoadError)? {
    guard let upgrade = httpsUpgrade else { return nil }
    httpsUpgrade = nil
    let failing = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
    if let failing, failing.scheme?.lowercased() != "https" || failing.host()?.lowercased() != upgrade.host()?.lowercased() {
      return nil
    }
    guard let failure = Self.loadError(error, url: upgrade, isPost: false) else { return nil }
    return (upgrade, HttpsFirst.warns(afterFailure: failure.code), failure)
  }

  /// WebKit's https try of the http address the try is for (`httpsUpgrade`), which it asks about again.
  private func isHttpsTry(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let upgrade = httpsUpgrade else { return false }
    return upgrade.host()?.lowercased() == url.host()?.lowercased()
  }

  /// The insecure-site warning, at the http address, as a certificate warning shows (the load never committed, so the
  /// page that was there stays under it): `LoadError.httpsFirst`, with Chromium's code for its block.
  private func showInsecureSiteWarning(_ url: URL, item: WKBackForwardListItem?) {
    let blocked = LoadError(code: -20, description: "ERR_BLOCKED_BY_CLIENT", failedURL: url, httpsFirst: true)
    failed(URLError(.cancelled, userInfo: [NSURLErrorFailingURLErrorKey: url]), keepsWarning: true, as: blocked)
    certificateWarningURL = url
    warningHistoryItem = item
    coverPageUnderWarning()
    refresh([.url, .title, .navigation])
  }

  /// Back over a certificate warning: it goes (with a load of its address still under way), and the page that was
  /// there shows as it was.
  private func leaveCertificateWarning() {
    certificateWarningURL = nil
    warningHistoryItem = nil
    uncoverPageUnderWarning()
    if webView.isLoading { webView.stopLoading() }
    // Its load is gone: a certificate answer still to come for it (its reload's) doesn't show the warning again.
    loadGeneration &+= 1
    var s = state
    s.lastError = nil
    s.isLoading = webView.isLoading
    s.navigationPendingSince = nil
    s.pendingNavigationURL = nil
    set(s, [.loading, .content])
    refresh([.url, .title, .navigation])
    delegate?.browserDidCancelMainFrameNavigation(self)
  }

  /// `keepsWarning`: a certificate warning shows again (`showCertificateWarning`): the page under it stays covered.
  /// `blocked`: the error to show instead of `error`'s (the insecure-site warning's).
  private func failed(_ error: Error, keepsWarning: Bool = false, as blocked: LoadError? = nil) {
    provisional = false
    cookiesHeard?.loadEnded()
    pendingHistoryItem = nil
    let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? state.pendingNavigationURL ?? state.url
    let loadError = blocked ?? Self.loadError(error, url: url, isPost: pendingIsPost)
    // A load stopped or turned into a download leaves the card shown as it was, a warning's with it.
    if !keepsWarning, loadError != nil || state.lastError == nil {
      certificateWarningURL = nil
      warningHistoryItem = nil
      uncoverPageUnderWarning()
    }
    var s = state
    s.isLoading = webView.isLoading
    s.navigationPendingSince = nil
    s.pendingNavigationURL = nil
    if let loadError {
      s.lastError = loadError
      s.loadFailureCount += 1
      set(s, [.loading, .content])
    } else {
      set(s, [.loading, .content])
      delegate?.browserDidCancelMainFrameNavigation(self)
    }
  }
}

// MARK: Navigation delegate

extension WebKitBrowserHandle: WKNavigationDelegate {
  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
    let policy = await decidePolicy(for: navigationAction)
    if policy == .allow, navigationAction.targetFrame?.isMainFrame ?? true, let url = navigationAction.request.url {
      tryHttpsFirst(url, method: navigationAction.request.httpMethod ?? "GET", preferences: preferences)
      if let delegate { applySiteSettings(delegate.browser(self, siteSettingsFor: url), to: preferences) }
      engine?.storageAccess.sweep()  // a grant that ran out: WebKit's own yes goes before the page's frames ask
    }
    // A site an extension is pausing while WebKit compiles the pause: its list comes off this page before the load, once
    // WebKit loads it here (not one canceled, moved to Chromium or saved).
    if #available(macOS 15.4, *), policy == .allow, navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url {
      extensionHost(of: webView)?.pageNavigating(self, to: url)
    }
    if policy == .allow, navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url { leavingNoDewSite(to: url) }
    return (policy, preferences)
  }

  /// The site's "User agent" and "Auto-Play" for this navigation, as Safari applies its per-site settings: in the
  /// navigation's own preferences (`_customUserAgent`, `_autoplayPolicy`; private, set only where this macOS's WebKit has
  /// them). Without `_customUserAgent`, the page's own custom user agent instead, which its later loads send.
  private func applySiteSettings(_ settings: PageSiteSettings, to preferences: WKWebpagePreferences) {
    if preferences.responds(to: NSSelectorFromString("_setCustomUserAgent:")) {
      if let agent = settings.userAgent { preferences.setValue(agent, forKey: "customUserAgent") }
    } else {
      webView.customUserAgent = settings.userAgent
    }
    if let policy = settings.webKitAutoplayPolicy, preferences.responds(to: NSSelectorFromString("_setAutoplayPolicy:")) {
      preferences.setValue(policy, forKey: "autoplayPolicy")
    }
  }

  /// A content rule list acted on one of this page's requests (WebKit's private delegate call): an extension's list on a
  /// site Dew holds paused for it comes off at once (WebKit put it back with no word to Dew, as it loaded the extension).
  @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
  func _webView(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String, performedAction action: NSObject, forURL url: URL) {
    if #available(macOS 15.4, *), let host = extensionHost(of: webView) {
      host.noteListAction(action, list: identifier, url: url)
      host.listActed(on: self, identifier: identifier)
    }
  }

  /// The extension host whose controller this page's WebKit view runs, if any.
  @available(macOS 15.4, *)
  private func extensionHost(of webView: WKWebView) -> WebKitExtensionHost? {
    guard let controller = webView.configuration.webExtensionController else { return nil }
    return engine?.extensionHosts.first { $0.controller === controller }
  }

  /// HTTPS-First, as on a Chromium page (`HttpsFirst`): an http address is tried over https first, and a site whose https
  /// address fails is the warning for an insecure site (`httpsTryFailure`). Not for a host the person let through
  /// (Continue to site, on either engine's page: `WebKitSiteDecisions.httpAllowed`), whose visit keeps it for its full
  /// time again, as Chromium does. WebKit asks again for the https address it tries: that try keeps the policy. macOS
  /// 15.2 and later (`preferredHTTPSNavigationPolicy`); before, http loads as asked.
  private func tryHttpsFirst(_ url: URL, method: String, preferences: WKWebpagePreferences) {
    guard #available(macOS 15.2, *) else { return }
    if isHttpsTry(url) {
      preferences.preferredHTTPSNavigationPolicy = .errorOnFailure
      return
    }
    httpsUpgrade = nil
    guard HttpsFirst.upgrades(url, method: method), let host = url.host(), let decisions = engine?.siteDecisions else { return }
    if decisions.httpAllowed(host: host, profile: profile) {
      decisions.allowHttp(host: host, profile: profile)
      return
    }
    preferences.preferredHTTPSNavigationPolicy = .errorOnFailure
    httpsUpgrade = url
  }

  private func decidePolicy(for navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = navigationAction.request.url, let delegate else { return .allow }
    if Self.isSideButtonLink(navigationAction) { return .cancel }
    if navigationAction.targetFrame?.isMainFrame == true {
      // The page's beforeunload runs after this decision, for this navigation.
      leavingForReload = navigationAction.navigationType == .reload
      switch navigationAction.navigationType {
      case .backForward where pendingHistoryItem?.url != url:
        // One Dew didn't start (a swipe, the page's own history.back()): the entry it goes to.
        let list = webView.backForwardList
        pendingHistoryItem = list.backItem?.url == url ? list.backItem : list.forwardItem?.url == url ? list.forwardItem : nil
      case .backForward: break
      case .reload: pendingHistoryItem = webView.backForwardList.currentItem
      case .other where provisional: break  // a redirect of the load under way: still its step
      default: pendingHistoryItem = nil  // a new navigation (a link, a form, the page's own)
      }
    }
    // `<a download>`, a blob: or data: export, a ⌥-click: saved, the page stays (a download, not a navigation: no
    // link rule or routing asks about it). A page that never downloads refuses it as it starts (`WebKitDownload`).
    let flags = navigationAction.modifierFlags
    if WebKitDownloadPolicy.actionSaves(shouldPerformDownload: navigationAction.shouldPerformDownload,
                                        isLinkClick: navigationAction.navigationType == .linkActivated, button: navigationAction.buttonNumber,
                                        option: flags.contains(.option), command: flags.contains(.command), shift: flags.contains(.shift),
                                        control: flags.contains(.control)) {
      return .download
    }
    if opensLinkClickElsewhere(navigationAction, url: url) { return .cancel }
    let transition: String
    switch navigationAction.navigationType {
    case .linkActivated: transition = "link"
    case .formSubmitted, .formResubmitted: transition = "form_submit"
    case .backForward: transition = "back_forward"
    case .reload: transition = "reload"
    case .other: transition = navigationAction.targetFrame?.isMainFrame == false ? "auto_subframe" : "link"
    @unknown default: transition = "link"
    }
    let request = navigationAction.request
    let isMain = navigationAction.targetFrame?.isMainFrame ?? true
    // WebKit asks again for a server redirect of the load under way (as `.other`): it's that load's redirect.
    let isRedirect = isMain && provisional && navigationAction.navigationType == .other
    let navigation = NavigationRequest(url: url, isMainFrame: isMain, userGesture: navigationAction.navigationType == .linkActivated,
                                       isRedirect: isRedirect, transition: transition, method: request.httpMethod?.uppercased() ?? "GET",
                                       hasBody: request.httpBody != nil || request.httpBodyStream != nil)
    if isMain { pendingIsPost = navigation.method == "POST" }
    switch delegate.browser(self, decidePolicyFor: navigation) {
    case .allow:
      // Another app's link (mailto:, zoommtg:): WebKit can't show it; the app asks and opens it.
      if WebKitLinkSchemes.opensAnotherApp(url) {
        openInAnotherApp(url, from: navigationAction.sourceFrame, userGesture: Self.isUserInitiated(navigationAction),
                         mainFrame: isMain)
        return .cancel
      }
      // What has to be ready before the request goes (the site's cookies in this page's store): the answer waits for it.
      if isMain, let work = delegate.browser(self, workBeforeRequestOf: navigation), !(await work()) { return .cancel }
      // Its origin's notification permission, in WebKit before the document exists.
      WebKitNotifications.shared.navigating(to: url, profile: profile)
      return .allow
    case .cancel, .handledByApp: return .cancel
    }
  }

  /// A link WebKit activates on a mouse's Back or Forward side button (its button number is the pressed-buttons mask:
  /// 8 Back, 16 Forward): Chromium follows no link on those, so it neither loads here nor opens elsewhere. In Dew's
  /// windows the press never reaches WebKit (`MouseSideButtons` keeps it and moves the page); this covers the others.
  static func isSideButtonLink(_ action: WKNavigationAction) -> Bool {
    // Pointer action: mouse-back-forward
    action.navigationType == .linkActivated && MouseSideButton(pressedButtons: action.buttonNumber) != nil
  }

  /// A link clicked with ⌘, ⇧ or the middle button: WebKit asks it as a navigation (of this page, or a new one for
  /// target=_blank) and leaves where it opens to the app. Where it goes is Chromium's (`OpenDisposition.forLinkClick`),
  /// asked of the delegate as a page the page opens (`willOpen`). It has no `window.opener`, so the delegate opens it
  /// as a page of its own (`opensLinkInNewPage`: its engine by routing); a delegate that doesn't leaves it to navigate
  /// this page, as before. True: it isn't this page's navigation (opened elsewhere, or refused).
  private func opensLinkClickElsewhere(_ action: WKNavigationAction, url: URL) -> Bool {
    // Pointer action: link-command-click, link-shift-click, link-peek
    // WebKit's button number is the pressed-buttons mask (`NSEvent.pressedMouseButtons`): 1 left, 2 right, 4 middle.
    guard action.navigationType == .linkActivated, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? ""),
          let disposition = OpenDisposition.forLinkClick(modifiers: action.modifierFlags, middleButton: action.buttonNumber == 4),
          let delegate else { return false }
    switch delegate.browser(self, willOpen: url, disposition: disposition, features: PopupFeatures(), userGesture: true) {
    case .handled, .block: return true
    case .allow: break
    }
    return delegate.browser(self, opensLinkInNewPage: url, disposition: disposition)
  }

  /// An attachment, or what WebKit can't show, saves as on a Chromium page (`WebKitDownloadPolicy.response`).
  func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
    let response = navigationResponse.response
    let http = response as? HTTPURLResponse
    switch WebKitDownloadPolicy.response(canShowMIMEType: navigationResponse.canShowMIMEType, mimeType: response.mimeType,
                                         contentDisposition: http?.value(forHTTPHeaderField: "Content-Disposition"), statusCode: http?.statusCode) {
    case .show: return .allow
    case .download: return .download
    case .cancel: return .cancel
    }
  }

  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    if #available(macOS 15.4, *), navigationAction.targetFrame?.isMainFrame == true {
      extensionHost(of: webView)?.pageNavigationEnded(self, committed: false, becameDownload: true)
    }
    engine?.adopt(download, from: self)
  }

  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
    if #available(macOS 15.4, *), navigationResponse.isForMainFrame {
      extensionHost(of: webView)?.pageNavigationEnded(self, committed: false, becameDownload: true)
    }
    // The page stays where it was, as a Chromium page does, before the download is reported (WebKit's `url` still says
    // the load's address until its provisional load ends). A new page with no document yet is the download's.
    if navigationResponse.isForMainFrame, let document = committedURL, state.url != document {
      var s = state
      s.url = document
      set(s, .url)
    }
    engine?.adopt(download, from: self)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    provisional = true
    loadGeneration &+= 1
    cookiesHeard?.wentTo(webView.url)
    var s = state
    s.isLoading = true
    s.navigationPendingSince = s.navigationPendingSince ?? Date()
    s.pendingNavigationURL = webView.url
    // The last load's error card stays until this load commits (`didCommit`) or fails too (`failed`), as on a Chromium
    // page (`keepsErrorUntilCommit`): cleared now, the page left under the card would show until the next one came. A
    // certificate warning's state stays with it, so its address, Back, Reload and Continue keep working over it while a
    // load away is under way, and after one that's stopped or becomes a download.
    repeatsWarningLoad = false
    set(s, [.loading, .content])
  }

  func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
    cookiesHeard?.wentTo(webView.url)
    var s = state
    s.pendingNavigationURL = webView.url
    state = s
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    provisional = false
    documentIsPost = pendingIsPost
    cookiesHeard?.documentChanged()
    if #available(macOS 15.4, *) { extensionHost(of: webView)?.pageNavigationEnded(self, committed: true) }
    // A new document: its stand-in loads the placeholder at its address (one extension, Chromium's).
    if #available(macOS 15.4, *) { WebKitExtensionBridge.shared.pageChanged(self, newDocument: true) }
    var s = state
    // The first document stays hidden (the page's color shows) until it drew; an engine switch keeps the old page
    // on screen until then.
    s.awaitsFirstDraw = !painted
    certificateWarningURL = nil
    warningHistoryItem = nil
    pendingHistoryItem = nil
    httpsUpgrade = nil
    uncoverPageUnderWarning()
    s.url = webView.url
    s.documentURL = webView.url
    s.lastError = nil
    s.navigationPendingSince = nil
    s.pendingNavigationURL = nil
    s.mainContentLoadedAt = nil
    s.hasVideo = false
    s.hasProtectedVideo = false
    s.isAudible = false
    s.isCrashed = false
    // Its icon is the new document's, once it says (`iconHandler`).
    s.faviconURL = nil
    fitDocumentChanged()
    // The old document's sessions, its frames' too, went with it.
    sessions.reset()
    sessionFrames.removeAll()
    embeddedVideoFrame = nil
    s.mediaSession = nil
    // A main-frame commit: the documents that had a field focused are gone (one back from the cache says so again).
    editableFrames.removeAll()
    focusFrames.removeAll()
    fieldTokens.removeAll()
    passkeys.documentEnded()
    documentEndsForPrint()
    s.isEditableFocused = false
    personInteracted = false
    leavingForReload = false
    // A new document starts unmuted (as a Chromium page's filter script does); the app sends the mute again.
    notificationsMuted = false
    // The page's sound mute holds across documents, a process swap included (said again in case one lost it).
    if state.isMuted { applyPageMuted(true) }
    notificationQuestions.removeAll { $0.isAnswered }
    set(s, [.url, .loading, .content, .media, .crash, .mediaSession, .focus])
    delegate?.browserDidStartMainDocument(self)
    devTools.documentCommitted()
    showWhenPainted()
    engine?.observeWebKitToken(webView)
    engine?.visitsChanged()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    var s = state
    s.isLoading = webView.isLoading
    s.progress = 1
    s.mainContentLoadedAt = Date()
    set(s, [.loading, .content])
    refresh(.all)
    takePictureIfDue()
    cookiesHeard?.loadEnded()
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    if #available(macOS 15.4, *) { extensionHost(of: webView)?.pageNavigationEnded(self, committed: false) }
    if let tried = httpsTryFailure(error) {
      // A failure that says nothing about the site (offline, a name that doesn't resolve) is its own card, at the http
      // address the person asked for: its Try Again and the retry when the network is back try https first again.
      if tried.warns { showInsecureSiteWarning(tried.http, item: pendingHistoryItem) } else { failed(error, as: tried.error) }
      return
    }
    let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? state.pendingNavigationURL
    // A certificate error asks first (as a Chromium page's): no shows the warning at its address.
    let item = pendingHistoryItem
    if certificateError(error, url: url, item: item,
                        show: { [weak self] in self?.showCertificateWarning(error, url: url, item: item) }) {
      provisional = false
      var s = state
      s.isLoading = webView.isLoading
      s.navigationPendingSince = nil
      set(s, [.loading, .content])
      return
    }
    failed(error)
  }

  func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
               completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
      let (disposition, credential) = serverTrust(challenge)
      completionHandler(disposition, credential)
      return
    }
    Task { @MainActor in
      let (disposition, credential) = await self.challenge(challenge)
      completionHandler(disposition, credential)
    }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    // Task Manager ended it (`endWebContentProcess`): not a crash, for this page or another in that process.
    let reason = endsOnPurpose ? RenderTermination.endedStuck : "crashed"
    endsOnPurpose = false
    // A question about leaving it goes with its document: the page left by itself.
    answerLeaveAsk(true)
    // Its dialogs go with its process, taken down and answered cancel, as a Chromium page's when its renderer goes; a
    // question about leaving it, leave.
    let pending = dialogs
    dialogs.removeAll()
    for dialog in pending where !dialog.isAnswered {
      dialog.onEngineCancel?()
      dialog.respond(accept: dialog.kind == .beforeUnload, text: nil)
    }
    // Its other questions too: nothing goes on to macOS's camera prompt or a download from a page that's gone.
    answerWaitingQuestions()
    personInteracted = false
    var s = state
    s.isCrashed = true
    s.isLoading = false
    editableFrames.removeAll()
    focusFrames.removeAll()
    fieldTokens.removeAll()
    passkeys.documentEnded()
    documentEndsForPrint()
    s.isEditableFocused = false
    // Its sound, video and player went with its process (as a Chromium page's when its renderer goes).
    s.hasVideo = false
    s.hasProtectedVideo = false
    s.isAudible = false
    s.isInPictureInPicture = false
    sessions.reset()
    sessionFrames.removeAll()
    embeddedVideoFrame = nil
    s.mediaSession = nil
    set(s, [.crash, .loading, .focus, .media, .audio, .mediaSession])
    delegate?.browser(self, renderProcessTerminated: reason)
  }
}

// MARK: Asking before leaving

/// Before Dew closes the page or opens it again in other cookies (`TabRuntime.askBeforeLeaving`), the page's beforeunload
/// handlers run without closing it: WebKit's close attempt (`_tryClose`, private, as a Safari tab's close), whose
/// question comes as the page's beforeunload panel and whose leave comes as `webViewDidClose`; the page closes only if
/// Dew's action closes it. WebKit doesn't say whether a page has a handler, so a page the person clicked or typed in is
/// asked (one without a handler answers at once), and one they haven't never is (it can't ask). WebKit gives a page that
/// doesn't answer its close attempt within a moment up for leaving, without asking.
extension WebKitBrowserHandle: BeforeUnloadAskingHandle {
  private static let tryCloseSelector = NSSelectorFromString("_tryClose")
  private static let canTryClose = WKWebView.instancesRespond(to: tryCloseSelector)

  var hasBeforeUnloadHandlerNow: Bool { !closed && personInteracted && Self.canTryClose }

  func askBeforeUnloadNow(_ done: @escaping @MainActor (Bool) -> Void) -> Bool {
    // One attempt at a time: the last one's answer is still on its way back. Nor while the page's own question is up:
    // its process waits for that answer, so WebKit's attempt would time out and give the page up unasked. Asked again
    // shortly (`mayAskBeforeLeaving` stays true), as a Chromium page still running its beforeunload is.
    guard hasBeforeUnloadHandlerNow, leaveAsk == nil, !dialogs.contains(where: { $0.kind == .beforeUnload && !$0.isAnswered }),
          let imp = webView.method(for: Self.tryCloseSelector) else { return false }
    leaveAsk = done
    typealias TryClose = @convention(c) (AnyObject, Selector) -> Bool
    // True: nothing in the page to run (WebKit would close it at once).
    if unsafeBitCast(imp, to: TryClose.self)(webView, Self.tryCloseSelector) { answerLeaveAsk(true) }
    return true
  }

  /// Dew's ask has its answer, once.
  func answerLeaveAsk(_ leave: Bool) {
    guard let done = leaveAsk else { return }
    leaveAsk = nil
    done(leave)
  }

  /// Stay, for Dew's ask: the page's own answer reaches WebKit after the panel's. Dew hears Stay once the page has had a
  /// round trip, so another close attempt never starts before it's back (WebKit would lose that attempt's answer).
  fileprivate func stayed() {
    guard leaveAsk != nil else { return }
    webView.evaluateJavaScript("0", in: nil, in: WebKitPageScripts.world) { [weak self] _ in
      MainActor.assumeIsolated { self?.answerLeaveAsk(false) }
    }
  }
}

// MARK: Capture and Picture in Picture

extension WebKitBrowserHandle {
  /// WebKit's private UI delegate call: the page's capture changed (its camera, microphone or screen; the flags it
  /// gives leave the screen out, so all three are read again).
  @objc(_webView:mediaCaptureStateDidChange:)
  func webView(_ webView: WKWebView, mediaCaptureStateDidChange flags: UInt) {
    refreshCapture()
  }

  /// WebKit's private UI delegate call (`WKUIDelegatePrivate`, macOS 10.13 on): a video of the page, in any frame, went
  /// into Picture in Picture or came back, whoever asked (Dew's toggle, the page's own button, WebKit's controls).
  @objc(_webView:hasVideoInPictureInPictureDidChange:)
  func webView(_ webView: WKWebView, hasVideoInPictureInPictureDidChange inPictureInPicture: Bool) {
    guard !closed, state.isInPictureInPicture != inPictureInPicture else { return }
    var s = state
    s.isInPictureInPicture = inPictureInPicture
    set(s, .media)
  }
}

// MARK: UI delegate

extension WebKitBrowserHandle: WKUIDelegate {
  /// A popup or `target=_blank`: asked of the delegate as a Chromium page's; allowed, the child is made from WebKit's
  /// configuration (it keeps `window.opener` and this page's store) and handed over on the next turn.
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
               windowFeatures: WKWindowFeatures) -> WKWebView? {
    guard let delegate, let engine, !Self.isSideButtonLink(navigationAction) else { return nil }
    let features = PopupFeatures(x: windowFeatures.x?.intValue, y: windowFeatures.y?.intValue, width: windowFeatures.width?.intValue,
                                 height: windowFeatures.height?.intValue, isPopup: windowFeatures.width != nil || windowFeatures.height != nil)
    let disposition: OpenDisposition = features.isPopup ? .newPopup : .newForegroundTab
    let gesture = navigationAction.navigationType == .linkActivated
    switch delegate.browser(self, willOpen: navigationAction.request.url, disposition: disposition, features: features, userGesture: gesture) {
    case .handled, .block: return nil
    case .allow: break
    }
    let child = engine.makePage(configuration: configuration,
                                config: BrowserConfig(initialURL: nil, profile: profile), opener: self)
    // Held here until Dew adopts it (the engine keeps its pages weakly); closed when its opener went meanwhile.
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.closed, let delegate = self.delegate else { child.close(force: true); return }
        delegate.browser(self, didOpenChild: child, disposition: disposition, features: features)
      }
    }
    return child.webView
  }

  /// The page's `window.close()`; or, while Dew asks before leaving it (`askBeforeUnloadNow`), WebKit's close attempt
  /// ending in leave: Dew's action goes ahead, and the page closes only if the action closes it.
  func webViewDidClose(_ webView: WKWebView) {
    if leaveAsk != nil { answerLeaveAsk(true); return }
    delegate?.browserDidRequestClose(self)
  }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
    _ = await dialog(.alert, message: message, frame: frame)
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
    await dialog(.confirm, message: message, frame: frame).accept
  }

  func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
               initiatedByFrame frame: WKFrameInfo) async -> String? {
    let answer = await dialog(.prompt, message: prompt, defaultText: defaultText ?? "", frame: frame)
    return answer.accept ? answer.text ?? "" : nil
  }

  /// Dew's dialog for the page's alert / confirm / prompt; without one (the delegate declines), the page's call is
  /// answered as dismissed.
  private func dialog(_ kind: JSDialogKind, message: String, defaultText: String = "", isReload: Bool = false,
                      frame: WKFrameInfo) async -> (accept: Bool, text: String?) {
    let answer = await withCheckedContinuation { continuation in
      let request = WebKitJSDialog(kind: kind, origin: Self.url(of: frame.securityOrigin), message: message, defaultPrompt: defaultText,
                                   isReload: isReload, continuation: continuation)
      guard !closed else { request.respond(accept: false, text: nil); return }
      dialogs.append(request)
      if delegate?.browser(self, requestsJSDialog: request) != true { request.respond(accept: kind == .alert, text: nil) }
    }
    dialogs.removeAll { $0.isAnswered }
    return answer
  }

  /// The page's beforeunload asks (WebKit's private UI-delegate call, `WKUIDelegatePrivate`; without it WebKit never
  /// asks): Dew's question, as a Chromium page's. For Dew's own ask (`askBeforeUnloadNow`) it's held for the action's one
  /// question (`isReload` false); for the page's own reload or navigation it shows over the page. Asked without the
  /// person's click or key on the document, it leaves, as in Chrome.
  @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
  func webKitRunBeforeUnloadPanel(_ webView: WKWebView, message: String, frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
    guard !closed, personInteracted else { completionHandler(true); return }
    let forDew = leaveAsk != nil
    // One question per navigation (WebKit shows no second): a later one, such as a frame's own, isn't this reload's.
    let isReload = !forDew && leavingForReload
    if !forDew { leavingForReload = false }
    Task { @MainActor in
      let leave = await self.dialog(.beforeUnload, message: message, isReload: isReload, frame: frame).accept
      completionHandler(leave)
      // Leave: WebKit's close attempt goes on (`webViewDidClose`). Stay ends it with no word back to Dew.
      if forDew, !leave { self.stayed() }
    }
  }

  /// A site's `Notification.requestPermission()` (WebKit's private UI-delegate call; WebKit asks only with a user
  /// gesture).
  @objc(_webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:)
  func webView(_ webView: WKWebView, requestNotificationPermissionFor origin: WKSecurityOrigin, decisionHandler: @escaping (Bool) -> Void) {
    WebKitNotifications.shared.requestPermission(from: self, origin: Self.url(of: origin), decide: decisionHandler)
  }

  /// A service worker's `client.focus()` for this page (from its `notificationclick`): the page shows.
  @objc(_focusWebViewFromServiceWorker:)
  func focusFromServiceWorker(_ webView: WKWebView) {
    guard !closed else { return }
    delegate?.browser(self, requestsActivation: .notificationClick)
  }

  func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
               type: WKMediaCaptureType) async -> WKPermissionDecision {
    await mediaCapturePermission(type)
  }

  func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
    await fileChooser(parameters)
  }

  /// The context menu's Download Linked File, Download Image and Download Video (WebKit's private UI delegate call:
  /// without it WebKit's download has no delegate and never starts).
  @objc(_webView:contextMenuDidCreateDownload:)
  func webView(_ webView: WKWebView, contextMenuDidCreateDownload download: WKDownload) {
    engine?.adopt(download, from: self, startedByPage: false)
  }

  /// The page's own `window.print()` (WebKit's private UI delegate call; without it WebKit prints nothing): the print
  /// panel for its frame, as ⌘P's (`runPrint`). The page's call returns once the sheet is gone, as in Chromium and
  /// Safari (`afterprint` then); WebKit still lets the panel lay out the pages of the page that waits.
  @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
  func webView(_ webView: WKWebView, printFrame frame: AnyObject?, pdfFirstPageSize: CGSize, completionHandler: @escaping @MainActor @Sendable () -> Void) {
    if holdsPrint(frame) { completionHandler(); return }
    // Too soon after its last one (`ScriptedPrintThrottle`): ignored, and `print()` returns at once.
    guard pagePrints.allows(at: Date()) else { completionHandler(); return }
    runPrint(frame: frame, done: completionHandler)
  }

  /// The same call from a WebKit that has no completion for it.
  @objc(_webView:printFrame:)
  func webView(_ webView: WKWebView, printFrame frame: AnyObject?) {
    if holdsPrint(frame) { return }
    guard pagePrints.allows(at: Date()) else { return }
    runPrint(frame: frame, done: nil)
  }

  /// The page doesn't show (`setVisible`): `frame`'s print is held.
  private func holdsPrint(_ frame: AnyObject?) -> Bool {
    guard !fitShown else { return false }
    heldPrint = .some(frame)
    return true
  }

  /// Shown: a held print runs, after the turn that showed it, as if the page called `print()` again then.
  private func printHeld() {
    guard let held = heldPrint else { return }
    heldPrint = nil
    let document = printDocument
    DispatchQueue.main.async { [weak self] in
      // Its document gone meanwhile: dropped, as a Chromium page's (the same window and document, or nothing).
      guard let self, !self.closed, self.printDocument == document else { return }
      // Hidden again meanwhile: held again, as a Chromium page's.
      if self.holdsPrint(held) { return }
      guard self.pagePrints.allows(at: Date()) else { return }
      self.runPrint(frame: held, frameOnly: true, done: nil)
    }
  }

  /// The PDF viewer's save button (WebKit's private UI delegate call): its data saves as a download.
  @objc(_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:)
  func webView(_ webView: WKWebView, saveDataToFile data: Data, suggestedFilename: String, mimeType: String, originatingURL url: URL?) {
    engine?.save(data, suggestedFilename: suggestedFilename, mimeType: mimeType, url: url, from: self)
  }
}

/// The page's view, holding its web view and, during an engine switch to it, the page being left on top
/// (`TabRuntime.switchEngine`): when that goes, the page may show (`WebKitBrowserHandle.revealIfUncovered`).
@MainActor
final class WebKitPageContainer: NSView {
  weak var page: WebKitBrowserHandle?
  override func willRemoveSubview(_ subview: NSView) {
    super.willRemoveSubview(subview)
    page?.revealIfUncovered(removing: subview)
  }
  /// Shown in a pane, or unhidden: a page lent for a drive comes back first (`WebKitBrowserHandle.endDrive`), so it
  /// shows here at once, driven or not.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow != nil { page?.endDrive(because: "its place joined a window") }
  }
  override func viewDidUnhide() {
    super.viewDidUnhide()
    page?.endDrive(because: "its place shows again")
  }
}

/// The page's web view: its context menu gets the app's items for the page (`BrowserHandleDelegate.contextMenuActionsFor`,
/// as a Chromium page's), after WebKit's own; on a selection, Dew's "Search <engine> for" in place of WebKit's "Search
/// With <engine>" (which hands the words to macOS's Services: Safari's engine, in the default browser).
@MainActor
final class DewWebView: WKWebView {
  weak var page: WebKitBrowserHandle?
  /// It shows (`WebKitBrowserHandle.showWhenPainted`). Until then, transparent, it takes no click, no keyboard and no
  /// accessibility query: what shows is its color, or the page an engine switch is leaving.
  var revealed = false

  override func hitTest(_ point: NSPoint) -> NSView? { revealed ? super.hitTest(point) : nil }

  // The page width fit's pane (`WebKitBrowserHandle.fitViewportChanged`).
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    page?.fitViewportChanged()
  }
  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    page?.fitResizeEnded()
  }

  // MARK: Pointer shield

  /// The page hears no pointer moves (`WebKitBrowserHandle.setIgnoresMouseMoves`). WebKit hears them two ways: its
  /// tracking areas' owner (WebKit's own object, not this view), taken out of the view while shielded and put back after;
  /// and, as first responder, the window's moves, dropped here. A WebKit with no tracking area on the view is told by its
  /// private call (`_setIgnoresMouseMoveEvents:`) instead.
  private(set) var pointerShielded = false
  private var heldTrackingAreas: [NSTrackingArea] = []
  private var privatelyIgnoring = false
  private static let ignoreMovesSelector = NSSelectorFromString("_setIgnoresMouseMoveEvents:")

  func shieldPointer(_ on: Bool) {
    guard on != pointerShielded else { return }
    pointerShielded = on
    if on {
      holdTrackingAreas()
      if heldTrackingAreas.isEmpty { ignoreMovesPrivately(true) }
    } else {
      for area in heldTrackingAreas { addTrackingArea(area) }
      heldTrackingAreas.removeAll()
      ignoreMovesPrivately(false)
    }
  }

  private func holdTrackingAreas() {
    for area in trackingAreas where !heldTrackingAreas.contains(where: { $0 === area }) {
      removeTrackingArea(area)
      heldTrackingAreas.append(area)
    }
  }

  private func ignoreMovesPrivately(_ on: Bool) {
    guard on != privatelyIgnoring, responds(to: Self.ignoreMovesSelector), let call = method(for: Self.ignoreMovesSelector) else { return }
    privatelyIgnoring = on
    unsafeBitCast(call, to: (@convention(c) (AnyObject, Selector, ObjCBool) -> Void).self)(self, Self.ignoreMovesSelector, ObjCBool(on))
  }

  // WebKit adding its areas again while shielded: out again.
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if pointerShielded { holdTrackingAreas() }
  }

  // Pointer action: none — drops pointer moves while Dew's shield covers the page
  override func mouseMoved(with event: NSEvent) {
    if pointerShielded { return }
    super.mouseMoved(with: event)
  }

  /// An agent's pointer move, a drag's too (`WebKitDevTools`): the page hears it under the shield, as a Chromium page
  /// under Dew's shield hears an agent's input. Only the person's pointer is shielded.
  func agentMouseMoved(with event: NSEvent) {
    let ignoring = privatelyIgnoring
    if ignoring { ignoreMovesPrivately(false) }
    if event.type == .mouseMoved { super.mouseMoved(with: event) } else { pointerMoved(with: event) }
    if ignoring { ignoreMovesPrivately(true) }
  }

  // A person's click or key press on the page (`WebKitBrowserHandle.mayStartDownload`); WebKit handles the event as before.
  // Pointer action: none — counts a person's click for the page's download limit
  override func mouseDown(with event: NSEvent) { page?.userInteracted(); super.mouseDown(with: event) }
  // Pointer action: none — counts a person's click for the page's download limit
  override func rightMouseDown(with event: NSEvent) { page?.userInteracted(); super.rightMouseDown(with: event) }
  // Pointer action: none — counts a person's click for the page's download limit
  override func otherMouseDown(with event: NSEvent) { page?.userInteracted(); super.otherMouseDown(with: event) }
  override func keyDown(with event: NSEvent) { page?.userInteracted(); super.keyDown(with: event) }
  // Pointer action: none — a scroll may change what the page shows: its crash picture is taken again soon
  override func scrollWheel(with event: NSEvent) { page?.pictureAfterInput(); super.scrollWheel(with: event) }
  override var acceptsFirstResponder: Bool { revealed && super.acceptsFirstResponder }
  override func becomeFirstResponder() -> Bool {
    let took = revealed && super.becomeFirstResponder()
    if took { page?.keyboardFocusChanged(true) }
    return took
  }
  override func resignFirstResponder() -> Bool {
    let gave = super.resignFirstResponder()
    if gave { page?.keyboardFocusChanged(false) }
    return gave
  }
  override func isAccessibilityElement() -> Bool { revealed && super.isAccessibilityElement() }
  override func accessibilityChildren() -> [Any]? { revealed ? super.accessibilityChildren() : [] }
  override func accessibilityHitTest(_ point: NSPoint) -> Any? { revealed ? super.accessibilityHitTest(point) : nil }

  /// WebKit's own items for a link, an image, media, a field or a selection: the click wasn't on the page itself.
  static let targetItemNames: Set<String> = [
    "OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile", "CopyLink", "OpenImageInNewWindow", "DownloadImage", "CopyImage",
    "OpenMediaInNewWindow", "DownloadMediaFile", "CopyMediaLink", "Copy", "Cut", "Paste", "LookUp", "SearchWeb",
  ]

  /// The context menu a WebKit page shows now, if any (a test closes the menu it opened).
  nonisolated(unsafe) static weak var shownMenu: NSMenu?

  override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
    super.didCloseMenu(menu, with: event)
    if Self.shownMenu === menu { Self.shownMenu = nil }
  }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    Self.shownMenu = menu
    guard let page, let delegate = page.delegate else { return }
    let point = convert(event.locationInWindow, from: nil)
    let at = CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    // Dew's page items are for a right-click in the page itself (as on a Chromium page).
    let prefix = "WKMenuItemIdentifier"
    if menu.items.contains(where: { item in
      guard let id = item.identifier?.rawValue, id.hasPrefix(prefix) else { return false }
      return Self.targetItemNames.contains(String(id.dropFirst(prefix.count)))
    }) {
      replaceSearchWeb(in: menu, page: page, delegate: delegate, at: at)
      return
    }
    let context = ContextMenuContext(pageURL: url, point: at)
    let actions = delegate.browser(page, contextMenuActionsFor: context).filter { $0.placement == .top }
    if !actions.isEmpty {
      menu.addItem(.separator())
      for action in actions {
        if action.isSeparator { menu.addItem(.separator()); continue }
        menu.addItem(item(for: action, context: context))
      }
    }
    addViewSource(to: menu)
  }

  /// "View page source", as on a Chromium page's menu: before WebKit's Inspect Element when it's there, else last. Only
  /// for a page with a web or file address (`WebKitBrowserHandle.viewSource`).
  private func addViewSource(to menu: NSMenu) {
    guard let url, EngineRouter.isWeb(url) || url.isFileURL else { return }
    let source = NSMenuItem(title: "View page source", action: #selector(viewPageSource(_:)), keyEquivalent: "")
    source.target = self
    source.identifier = NSUserInterfaceItemIdentifier(Self.viewSourceItemID)
    let inspect = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierInspectElement" }
    if let inspect {
      menu.insertItem(source, at: inspect)
    } else {
      if menu.items.last.map({ !$0.isSeparatorItem }) ?? false { menu.addItem(.separator()) }
      menu.addItem(source)
    }
  }

  static let viewSourceItemID = "DewViewPageSource"

  @objc private func viewPageSource(_ item: NSMenuItem) { page?.viewSource() }

  /// WebKit's "Search With <engine>" on a selection: Dew's selection items in its place once the selection reads, none
  /// when Dew offers none (`WebKitSearchWebItem`).
  private func replaceSearchWeb(in menu: NSMenu, page: WebKitBrowserHandle, delegate: any BrowserHandleDelegate, at point: CGPoint) {
    let pageURL = url
    func context(_ selection: String) -> ContextMenuContext { ContextMenuContext(selectionText: selection, pageURL: pageURL, point: point) }
    WebKitSearchWebItem.replace(in: menu, selection: { selectedText() },
                                items: { delegate.browser(page, contextMenuActionsFor: context($0)) },
                                make: { item(for: $0, context: context($1)) })
  }

  /// The page's selected words, as WebKit hands them to a Service (`NSServicesMenuRequestor`'s
  /// `writeSelectionToPasteboard:types:`, which `WKWebView` answers from the page), through a pasteboard of its own.
  /// WebKit writes words only for its string type (the legacy `NSStringPboardType`), and empty data for any other it is
  /// asked for, so each type is asked for alone.
  func selectedText() -> String? {
    let selector = NSSelectorFromString("writeSelectionToPasteboard:types:")
    guard responds(to: selector) else { return nil }
    typealias Write = @convention(c) (AnyObject, Selector, NSPasteboard, NSArray) -> Bool
    let write = unsafeBitCast(method(for: selector), to: Write.self)
    for type in [NSPasteboard.PasteboardType("NSStringPboardType"), .string] {
      let pasteboard = NSPasteboard.withUniqueName()
      defer { pasteboard.releaseGlobally() }
      if write(self, selector, pasteboard, [type] as NSArray), let text = pasteboard.string(forType: type) ?? pasteboard.string(forType: .string),
         !text.isEmpty {
        return text
      }
    }
    return nil
  }

  private func item(for action: ContextMenuAction, context: ContextMenuContext) -> NSMenuItem {
    let item = NSMenuItem(title: action.title, action: #selector(pick(_:)), keyEquivalent: "")
    item.target = self
    item.representedObject = MenuPick(id: action.id, context: context)
    return item
  }

  @objc private func pick(_ item: NSMenuItem) {
    guard let page, let pick = item.representedObject as? MenuPick else { return }
    page.delegate?.browser(page, didSelectContextMenuAction: pick.id, context: pick.context)
  }

  private final class MenuPick: NSObject {
    let id: String
    let context: ContextMenuContext
    init(id: String, context: ContextMenuContext) { self.id = id; self.context = context }
  }
}

/// WebKit's private find delegate for a page (`_WKFindDelegate`, held weakly by the web view): its answers to
/// `_findString:options:maxCount:` as the find bar's result (`WebKitFindResults`).
@MainActor
final class WebKitFindAnswers: NSObject {
  /// WebKit's find options (`_WKFindOptions`).
  struct Option: OptionSet {
    let rawValue: UInt
    static let caseInsensitive = Option(rawValue: 1 << 0)
    static let backwards = Option(rawValue: 1 << 3)
    static let wrapAround = Option(rawValue: 1 << 4)
    static let showFindIndicator = Option(rawValue: 1 << 6)
    static let showHighlight = Option(rawValue: 1 << 7)
    static let determineMatchIndex = Option(rawValue: 1 << 9)
  }

  private weak var page: WebKitBrowserHandle?
  init(page: WebKitBrowserHandle) { self.page = page }

  @objc(_webView:didFindMatches:forString:withMatchIndex:)
  func webView(_ webView: WKWebView, didFindMatches matches: UInt, forString string: String, withMatchIndex index: Int) {
    page?.findAnswered(WebKitFindResults.found(matches: matches, index: index), for: string)
  }

  @objc(_webView:didFailToFindString:)
  func webView(_ webView: WKWebView, didFailToFindString string: String) {
    page?.findAnswered(WebKitFindResults.notFound, for: string)
  }
}

/// The end of a WebKit page's print sheet (`WebKitBrowserHandle.runPrint`), told once.
@MainActor
final class WebKitPrintEnded: NSObject {
  private var ended: (@MainActor () -> Void)?
  init(_ ended: @escaping @MainActor () -> Void) { self.ended = ended }

  /// `NSPrintOperation`'s sheet ended, printed or not; `contextInfo` is this object, held for the sheet.
  @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
    defer { if let contextInfo { Unmanaged<WebKitPrintEnded>.fromOpaque(contextInfo).release() } }
    let ended = self.ended
    self.ended = nil
    ended?()
  }
}

/// The page's dialog, answered once (`JSDialogRequest`).
@MainActor
final class WebKitJSDialog: JSDialogRequest {
  let kind: JSDialogKind
  let origin: URL?
  let message: String
  let defaultPrompt: String
  let isReload: Bool
  var onEngineCancel: (@MainActor () -> Void)?
  private var continuation: CheckedContinuation<(accept: Bool, text: String?), Never>?

  init(kind: JSDialogKind, origin: URL?, message: String, defaultPrompt: String, isReload: Bool = false,
       continuation: CheckedContinuation<(accept: Bool, text: String?), Never>) {
    self.kind = kind; self.origin = origin; self.message = message; self.defaultPrompt = defaultPrompt; self.isReload = isReload
    self.continuation = continuation
  }

  var isAnswered: Bool { continuation == nil }

  func respond(accept: Bool, text: String?) {
    continuation?.resume(returning: (accept, text))
    continuation = nil
  }
}

/// Dew's "Download multiple files" question for a WebKit page (`WebKitBrowserHandle.mayStartDownload`), answered once:
/// every download waiting on it hears the answer.
@MainActor
final class WebKitDownloadsQuestion: PermissionRequest {
  let origin: URL?
  var kinds: Set<PermissionKind> { [.multipleDownloads] }
  var onAnswer: (@MainActor (PermissionDecision, Bool) -> Void)?
  private var allowed: Bool?
  private var waiting: [CheckedContinuation<Bool, Never>] = []

  init(origin: URL?) { self.origin = origin }

  func respond(_ decision: PermissionDecision, remember: Bool) {
    guard allowed == nil else { return }
    let allow = decision == .allow
    allowed = allow
    onAnswer?(decision, remember)
    onAnswer = nil
    for continuation in waiting { continuation.resume(returning: allow) }
    waiting.removeAll()
  }

  func answer() async -> Bool {
    if let allowed { return allowed }
    return await withCheckedContinuation { waiting.append($0) }
  }
}

/// The content world's message handlers, held weakly (the content controller keeps its handlers).
@MainActor
final class WebKitMessageProxy: NSObject, WKScriptMessageHandler {
  weak var page: WebKitBrowserHandle?
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    page?.received(message)
  }
}

// MARK: Comeback pictures

/// The picture a WebKit page freed to save memory shows while it comes back (`PageComebacks`), as a Chromium page's: the
/// page as it's shown, at the screen's pixels. None while it has protected video, nor of a freed or crashed page.
extension WebKitBrowserHandle: PagePictureCapturing {
  func capturePicture(quality: Int, timeout: TimeInterval) async -> PagePictureResult {
    guard !closed, !state.isDiscarded, !state.isCrashed, !state.hasProtectedVideo else { return .failed }
    let started = ProcessInfo.processInfo.systemUptime
    let shot = webView
    let configuration = WKSnapshotConfiguration()
    configuration.afterScreenUpdates = false
    guard let image = try? await shot.takeSnapshot(configuration: configuration), !closed, shot === webView, !state.hasProtectedVideo,
          let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .failed }
    let main = (ProcessInfo.processInfo.systemUptime - started) * 1000
    let factor = Double(max(1, min(100, quality))) / 100
    let jpeg = await Task.detached(priority: .utility) {
      NSBitmapImageRep(cgImage: picture).representation(using: .jpeg, properties: [.compressionFactor: factor])
    }.value
    guard let jpeg else { return .failed }
    return .picture(PagePictureCapture(jpeg: jpeg, pixelSize: CGSize(width: picture.width, height: picture.height),
                                       totalMillis: (ProcessInfo.processInfo.systemUptime - started) * 1000, mainMillis: main))
  }
}
