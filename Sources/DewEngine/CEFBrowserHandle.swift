import AppKit
import ImageIO
import DewCore

/// `BrowserHandle` over one `DewBrowser` (Chrome-style CEF browser reparented into `view`).
@MainActor
final class CEFBrowserHandle: NSObject, BrowserHandle, DewBrowserDelegate {
  let core: DewBrowser
  private weak var engine: CEFBrowserEngine?
  /// `core.topEdge` converted once per measurement (state is read on every engine notification).
  private var topEdgeCache: (source: DewTopEdge, edge: PageTopEdge?)?
  /// Identity-keyed `NSColor -> RGBA` caches so `usingColorSpace(.sRGB)` never reruns on unchanged colors.
  private var themeColorCache: (source: NSColor, rgba: RGBA?)?
  private var pageTopColorCache: (source: NSColor, rgba: RGBA?)?
  private var underBarColorCache: (source: NSColor, rgba: RGBA?)?
  private var sampleTopColorCache: (source: NSColor, rgba: RGBA?)?
  private var sampleThemeColorCache: (source: NSColor, rgba: RGBA?)?
  private var sampleBackgroundColorCache: (source: NSColor, rgba: RGBA?)?
  private var pageBackgroundColorCache: (source: NSColor, rgba: RGBA?)?
  weak var delegate: (any BrowserHandleDelegate)? {
    didSet {
      core.skipsSimpleSubframePolicy = !(delegate?.wantsSubframeNavigationPolicy ?? true)
    }
  }
  /// `observeDevToolsEvents`' handlers, by their token.
  private var devToolsObservers: [ObjectIdentifier: @MainActor (String, [String: Any]) -> Void] = [:]

  init(core: DewBrowser, engine: CEFBrowserEngine) {
    self.core = core
    self.engine = engine
    super.init()
    core.delegate = self
  }

  /// Equals the extension API tabId (CefBrowser::GetIdentifier()).
  var id: BrowserID { BrowserID(core.cefIdentifier != 0 ? core.cefIdentifier : -core.handleIdentifier) }
  var profile: ProfileKind { CEFBrowserEngine.profileKind(core.profileKind, core.profileIdentifier) }
  var view: NSView { core.hostView }

  var state: BrowserState {
    var s = BrowserState()
    // The engine never has a page at Dew's own address (`load` turns `dew://extensions` into `chrome://`, the rest is
    // cancelled): one it names is a page's attempt (`window.open`, a `target=_blank` link, a child it hasn't committed),
    // reported as the document it shows, if any, so no page keeps an address a web page chose.
    s.url = EnginePages.appURL(BrowserTab.isInternal(core.url) ? core.documentURL : core.url)
    s.title = core.title
    s.titleURL = core.titleURL.flatMap { EnginePages.appURL($0) }
    s.isLoading = core.isLoading
    s.progress = core.progress
    s.canGoBack = core.canGoBack
    s.canGoForward = core.canGoForward
    s.faviconURL = core.faviconURL
    s.isAudible = core.isAudible
    s.isMuted = core.isMuted
    s.isFullscreen = core.isFullscreen
    s.themeColor = Self.cachedRGBA(core.themeColor, cache: &themeColorCache)
    s.pageTopColor = Self.cachedRGBA(core.pageTopColor, cache: &pageTopColorCache)
    s.pageTopEdge = topEdge
    s.topEdgeSampled = core.topEdgeSampled
    s.topEdgeIsProvisional = core.topEdgeIsProvisional
    s.documentURL = core.documentURL
    s.pageScrolledFromTop = core.pageScrolledFromTop
    s.scrollSettles = Int(core.scrollSettles)
    s.pageUnderBar = core.underBarShowsTop ? .top : Self.cachedRGBA(core.underBarColor, cache: &underBarColorCache).map { .color($0) }
    if core.topEdgeSampleSerial > 0 {
      s.topEdgeSample = TopEdgeSample(serial: Int(core.topEdgeSampleSerial), pageURL: core.topEdgePageURL,
                                      colors: PageColors(sampledTop: Self.cachedRGBA(core.topEdgeSampleTopColor, cache: &sampleTopColorCache),
                                                         themeColor: Self.cachedRGBA(core.topEdgeSampleThemeColor, cache: &sampleThemeColorCache),
                                                         background: Self.cachedRGBA(core.topEdgeSampleBackgroundColor, cache: &sampleBackgroundColorCache)))
    }
    s.pageBackgroundColor = Self.cachedRGBA(core.pageBackgroundColor, cache: &pageBackgroundColorCache)
    s.pageBackgroundIsDefault = core.pageBackgroundIsDefault
    s.zoomLevel = core.zoomLevel
    s.isCrashed = core.isCrashed
    s.isDiscarded = core.isDiscarded
    if core.errorCode != 0, !isLeaving(core.failedURL) {
      s.lastError = LoadError(code: core.errorCode, description: core.errorDescription ?? "", failedURL: core.failedURL,
                              isPost: core.failedLoadWasPost)
    }
    s.mainContentLoadedAt = core.mainContentLoadedAt
    s.navigationPendingSince = core.navigationPendingSince
    s.pendingNavigationURL = core.pendingNavigationURL
    s.loadFailureCount = core.loadFailureCount
    s.hasVideo = core.hasVideo
    s.hasProtectedVideo = core.hasProtectedVideo
    s.isInPictureInPicture = core.isInPictureInPicture
    if core.hasMediaSession {
      s.mediaSession = PageMediaSession(isPlaying: core.mediaSessionPlaying, title: core.mediaSessionTitle,
                                        artist: core.mediaSessionArtist, canGoNext: core.mediaSessionCanGoNext,
                                        canGoPrevious: core.mediaSessionCanGoPrevious, hasVideo: core.mediaSessionHasVideo)
    }
    s.isSecure = core.isSecure
    s.isEditableFocused = core.isEditableFocused
    s.isCapturingCamera = core.isCapturingCamera
    s.isCapturingMicrophone = core.isCapturingMicrophone
    s.isCapturingScreen = core.isCapturingScreen
    s.contentMIMEType = core.contentMIMEType
    let auto = core.autoSize
    s.preferredContentSize = auto.width > 0 && auto.height > 0 ? auto : nil
    return s
  }

  /// As `state` has them, without building the rest.
  var addresses: BrowserAddresses {
    BrowserAddresses(url: EnginePages.appURL(BrowserTab.isInternal(core.url) ? core.documentURL : core.url), document: core.documentURL,
                     pending: core.pendingNavigationURL)
  }

  private var topEdge: PageTopEdge? {
    guard let source = core.topEdge else { return nil }
    if let cache = topEdgeCache, cache.source === source { return cache.edge }
    let edge = Self.pageTopEdge(source)
    topEdgeCache = (source, edge)
    return edge
  }

  /// `DewTopEdge`'s packed floats (see DewTypes.h) as the engine contract's `PageTopEdge`.
  static func pageTopEdge(_ e: DewTopEdge) -> PageTopEdge? {
    let count = e.columnCount, perColumn = 11
    guard count > 0, e.columns.count == count * perColumn * MemoryLayout<Float>.size,
          e.ends.count == 6 * MemoryLayout<Float>.size else { return nil }
    let v = e.columns.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    let ends = e.ends.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    func color(_ f: [Float], _ i: Int) -> RGBA { RGBA(r: Double(f[i]), g: Double(f[i + 1]), b: Double(f[i + 2])) }
    let columns = (0..<count).map { c in
      let o = c * perColumn
      return PageTopEdge.Column(mean: color(v, o), top: color(v, o + 3), bottom: color(v, o + 6),
                                deviation: Double(v[o + 9]), withinTolerance: Double(v[o + 10]))
    }
    return PageTopEdge(columns: columns, leading: color(ends, 0), trailing: color(ends, 3), start: e.start, end: e.end)
  }

  private static func cachedRGBA(_ color: NSColor?, cache: inout (source: NSColor, rgba: RGBA?)?) -> RGBA? {
    guard let color else { cache = nil; return nil }
    if let existing = cache, existing.source === color { return existing.rgba }
    let converted = rgba(color)
    cache = (color, converted)
    return converted
  }

  static func rgba(_ c: NSColor) -> RGBA? {
    guard let s = c.usingColorSpace(.sRGB) else { return nil }
    return RGBA(r: s.redComponent, g: s.greenComponent, b: s.blueComponent, a: s.alphaComponent)
  }

  // MARK: Navigation

  /// `dew://extensions` is Chromium's `chrome://extensions` (`EnginePages`): loaded as that, reported back as Dew's.
  func load(_ url: URL) { core.load(EnginePages.engineURL(url)) }
  func goBack() { core.goBack() }
  func goForward() { core.goForward() }
  func goToHistoryOffset(_ offset: Int) { core.go(toHistoryOffset: offset) }
  func navigationHistory() async -> [NavigationEntry] {
    await withCheckedContinuation { c in
      core.navigationHistory { entries in
        c.resume(returning: entries.map { NavigationEntry(offset: $0.offset, url: EnginePages.appURL($0.url), title: $0.title) })
      }
    }
  }
  func rendererProcessIDs() async -> [Int32] {
    await withCheckedContinuation { c in
      core.rendererProcessIDs { pids in c.resume(returning: pids.map(\.int32Value)) }
    }
  }
  func reload(ignoringCache: Bool) { core.reloadIgnoringCache(ignoringCache) }
  func retryFailedLoad() { core.retryFailedLoad() }
  func stopLoading() { core.stopLoading() }

  // MARK: Visibility / focus

  func setVisible(_ visible: Bool) { core.setVisible(visible) }
  func activate() { core.activate() }
  func focusContent() { core.focusContent() }
  func setIgnoresMouseMoves(_ ignore: Bool) { core.setIgnoresMouseMoves(ignore) }
  func exitFullscreen() { core.exitFullscreen() }

  // MARK: Page actions

  func find(_ text: String, forward: Bool, matchCase: Bool, findNext: Bool) {
    core.find(text, forward: forward, matchCase: matchCase, findNext: findNext)
  }
  func stopFinding(clearSelection: Bool) { core.stopFindingClearSelection(clearSelection) }
  func setZoomLevel(_ level: Double) { core.setZoomLevel(level) }
  func setAutoResize(minimum: CGSize, maximum: CGSize) { core.enableAutoResizeMin(minimum, max: maximum) }
  func setAudioMuted(_ muted: Bool) { core.setAudioMuted(muted) }

  func evaluateJavaScript(_ script: String) async throws -> String? {
    try await evaluateJavaScript(script, userGesture: false)
  }

  func evaluateJavaScript(_ script: String, userGesture: Bool) async throws -> String? {
    let (json, error): (String?, String?) = await withCheckedContinuation { c in
      core.evaluateJavaScript(script, userGesture: userGesture) { j, e in c.resume(returning: (j, e)) }
    }
    if let error { throw EngineError.javaScript(error) }
    return json
  }

  @discardableResult
  func runScript(_ script: String, inFramesWhere match: @escaping (URL) -> Bool) -> Int {
    core.executeJavaScript(script, inFramesMatching: { match($0) })
  }

  func sampleLanguageText() async -> String? {
    let sampled: String? = await withCheckedContinuation { c in
      core.sampleLanguageText { text in c.resume(returning: text) }
    }
    if let sampled { return sampled }
    // Fall back to CDP Runtime.evaluate only when renderer IPC eval could not run (e.g. site JS disabled).
    guard !core.isClosed, !state.isDiscarded else { return nil }
    guard let json = try? await evaluateJavaScript(PageTextScript.pageText),
          let data = json.data(using: .utf8),
          let decoded = try? JSONDecoder().decode(String.self, from: data) else { return nil }
    return decoded
  }

  func devToolsMethod(_ method: String, params: [String: any Sendable]) async throws -> String {
    let paramsJSON = params.isEmpty ? nil
      : (try? JSONSerialization.data(withJSONObject: params)).flatMap { String(data: $0, encoding: .utf8) }
    let (json, error): (String?, String?) = await withCheckedContinuation { c in
      core.executeDevToolsMethod(method, paramsJSON: paramsJSON) { j, e in c.resume(returning: (j, e)) }
    }
    if let error { throw EngineError.failed("\(method): \(error)") }
    return json ?? "{}"
  }

  /// Keeps one handler on the core while anyone observes; events are parsed once for all of them.
  func observeDevToolsEvents(_ handler: @escaping @MainActor (_ method: String, _ params: [String: Any]) -> Void) -> AnyObject? {
    if devToolsObservers.isEmpty {
      core.setDevToolsEventHandler { [weak self] method, params in
        MainActor.assumeIsolated {
          guard let self, !self.devToolsObservers.isEmpty else { return }
          let parsed = (try? JSONSerialization.jsonObject(with: Data(params.utf8))) as? [String: Any] ?? [:]
          for observer in Array(self.devToolsObservers.values) { observer(method, parsed) }
        }
      }
    }
    let token = DevToolsObservation()
    let key = ObjectIdentifier(token)
    devToolsObservers[key] = handler
    token.end = { [weak self] in
      guard let self else { return }
      devToolsObservers[key] = nil
      if devToolsObservers.isEmpty { core.setDevToolsEventHandler(nil) }
    }
    return token
  }

  func openDevToolsSession(receive: @escaping @MainActor (Data) -> Void) async throws -> any PageDevToolsSession {
    func object(_ json: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:] }
    let info = object(try await devToolsMethod("Target.getTargetInfo", params: [:]))["targetInfo"] as? [String: Any] ?? [:]
    guard let target = info["targetId"] as? String else { throw EngineError.failed("Target.getTargetInfo: no target") }
    // The page's own session may attach to its own target: a second, flat session on the same page.
    let attached = object(try await devToolsMethod("Target.attachToTarget", params: ["targetId": target, "flatten": true]))
    guard let id = attached["sessionId"] as? String else { throw EngineError.failed("Target.attachToTarget: no session") }
    core.routeDevToolsSession(id) { message in MainActor.assumeIsolated { receive(message) } }
    return CEFPageDevToolsSession(core: core, sessionID: id, targetInfo: info)
  }

  /// CDP `Emulation.setUserAgentOverride` on the page's own DevTools session (kept for the browser's life, so it holds
  /// across navigations); an empty user agent removes the override.
  func setUserAgentOverride(_ userAgent: String?, completion: @escaping @MainActor () -> Void) {
    let params = (try? JSONSerialization.data(withJSONObject: ["userAgent": userAgent ?? ""])).flatMap { String(data: $0, encoding: .utf8) }
    core.executeDevToolsMethod("Emulation.setUserAgentOverride", paramsJSON: params) { _, _ in
      MainActor.assumeIsolated { completion() }
    }
  }

  func showDevTools() { core.showDevTools() }
  func printPage() { core.printPage() }
  func viewSource() { core.viewSource() }
  func togglePictureInPicture() { core.togglePictureInPicture() }
  func exitPictureInPicture() { core.exitPictureInPicture() }
  func mediaControl(_ action: MediaControlAction) { core.mediaControl(action.rawValue) }

  func captureSnapshot() async -> NSImage? {
    await withCheckedContinuation { c in core.captureSnapshot { c.resume(returning: $0) } }
  }

  var lastPicture: PagePicture? {
    guard let data = core.lastPictureData, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return PagePicture(image: image, url: core.lastPictureURL)
  }
  func discard() -> Bool { core.discard() }
  func reloadIfDiscarded() { core.reloadIfDiscarded() }
  func keepPopupsInPage(_ on: Bool) -> Bool { core.setPopupsInPage(on) }

  /// Actionable (geometry, what takes input), now (not at the page's next frame), node ids only where they're needed.
  func pageContent() async throws -> PageContentReply {
    let flags: Int32 = 1 | 2 | 4
    let began = Date()
    let reply: Result<PageContentReply, Error> = await withCheckedContinuation { c in
      let started = core.pageContent(withFlags: flags) { proto, ms, error in
        if let proto, error == nil {
          c.resume(returning: .success(PageContentReply(proto: proto, engineMilliseconds: ms, milliseconds: Date().timeIntervalSince(began) * 1000)))
        } else {
          c.resume(returning: .failure(EngineError.failed("page content: \(error ?? "no answer")")))
        }
      }
      if !started { c.resume(returning: .failure(PageContentUnavailable())) }
    }
    return try reply.get()
  }

  func close(force: Bool) { core.close(force) }

  // MARK: DewBrowserDelegate

  func browserDidStartMainDocument(_ browser: DewBrowser) {
    for question in fileAccessQuestions.allObjects { question.pageDidCommit(core.documentURL) }
    delegate?.browserDidStartMainDocument(self)
  }

  /// File access questions still up, withdrawn when the page goes to another site.
  private let fileAccessQuestions = NSHashTable<CEFFileAccessQuestion>.weakObjects()
  func browserDidCancelMainFrameNavigation(_ browser: DewBrowser) {
    delegate?.browserDidCancelMainFrameNavigation(self)
  }

  func browser(_ browser: DewBrowser, didChangeState fields: DewStateFields) {
    // A failed main-frame load puts an error page in the document's place (CEF reports no commit for it).
    if fields.contains(.loading), core.loadFailureCount != seenLoadFailures {
      seenLoadFailures = core.loadFailureCount
      for question in fileAccessQuestions.allObjects { question.withdraw() }
    }
    leaveDeniedLoadIfCommitted()
    delegate?.browserDidUpdateState(self, changed: BrowserState.Fields(rawValue: Int(fields.rawValue)))
  }
  private var seenLoadFailures = 0

  /// A certificate card's Go back on a page that was there: the failed address, until the error page Chromium commits
  /// for the deny is left (Chrome's "Back to safety": back from the error page's entry, the failed address a forward
  /// entry; for a failing Back or reload that's one page further back, as in Chrome). Its error is never shown meanwhile.
  private var leavingDeniedLoad: URL?

  private func isLeaving(_ failed: URL?) -> Bool {
    guard let leaving = leavingDeniedLoad else { return false }
    return Self.sameAddress(failed, leaving)
  }

  static func sameAddress(_ a: URL?, _ b: URL) -> Bool {
    guard let a else { return false }
    return a.host() == b.host() && a.path() == b.path()
  }

  private func leaveDeniedLoadIfCommitted() {
    guard leavingDeniedLoad != nil else { return }
    if core.errorCode == 0 {
      // Still loading: the error page isn't in yet. Stopped with no error (the load ended some other way): done.
      if !core.isLoading { leavingDeniedLoad = nil }
      return
    }
    guard isLeaving(core.failedURL) else { leavingDeniedLoad = nil; return }  // another load's error
    // CEF reports the history with the end of loading (OnLoadingStateChange): until then `canGoBack` can still be the
    // old page's own, and going back would skip that page.
    guard !core.isLoading else { return }
    leavingDeniedLoad = nil
    if core.canGoBack { core.goBack() }  // else nowhere to go after all: the error card shows
  }

  func browser(_ browser: DewBrowser, didUpdateFavicon image: NSImage?) {
    delegate?.browser(self, didUpdateFavicon: image)
  }

  static func disposition(_ d: DewDisposition) -> OpenDisposition {
    switch d {
    case .currentTab: return .currentTab
    case .newForegroundTab: return .newForegroundTab
    case .newBackgroundTab: return .newBackgroundTab
    case .newPopup: return .newPopup
    case .newWindow: return .newWindow
    case .pictureInPicture: return .newPictureInPicture
    case .saveToDisk: return .saveToDisk
    case .offTheRecord: return .offTheRecord
    default: return .other
    }
  }

  static func features(_ f: DewPopupFeatures) -> PopupFeatures {
    PopupFeatures(x: f.hasX ? f.x : nil, y: f.hasY ? f.y : nil, width: f.hasWidth ? f.width : nil,
                  height: f.hasHeight ? f.height : nil, isPopup: f.isPopup)
  }

  func browser(_ browser: DewBrowser, willOpen url: URL?, disposition: DewDisposition, features: DewPopupFeatures,
               userGesture: Bool) -> DewOpenDecision {
    guard let delegate else { return .block }
    switch delegate.browser(self, willOpen: url, disposition: Self.disposition(disposition), features: Self.features(features), userGesture: userGesture) {
    case .allow: return .allow
    case .handled: return .handled
    case .block: return .block
    }
  }

  func browser(_ browser: DewBrowser, didOpenChild child: DewBrowser, disposition: DewDisposition, features: DewPopupFeatures) {
    guard let engine else { return }
    let h = engine.handle(for: child)
    delegate?.browser(self, didOpenChild: h, disposition: Self.disposition(disposition), features: Self.features(features))
  }

  func browser(_ browser: DewBrowser, opensURLInNewPage url: URL, disposition: DewDisposition) -> Bool {
    delegate?.browser(self, opensLinkInNewPage: url, disposition: Self.disposition(disposition)) ?? false
  }

  func browser(_ browser: DewBrowser, decidePolicyFor url: URL, isMainFrame: Bool, userGesture: Bool, isRedirect: Bool,
               transition: String) -> DewNavigationPolicy {
    guard let delegate else { return .allow }
    let request = NavigationRequest(url: url, isMainFrame: isMainFrame, userGesture: userGesture, isRedirect: isRedirect, transition: transition,
                                    method: browser.policyMethod, hasBody: browser.policyHasBody)
    switch delegate.browser(self, decidePolicyFor: request) {
    case .allow: return .allow
    case .cancel: return .cancel
    case .handledByApp: return .handledByApp
    }
  }

  func browserDidRequestClose(_ browser: DewBrowser) { delegate?.browserDidRequestClose(self) }

  func browserDidClose(_ browser: DewBrowser) {
    delegate?.browserDidClose(self)
    engine?.handleClosed(self)
  }

  func browser(_ browser: DewBrowser, requestsPermission request: DewPermissionRequest) {
    guard let delegate else { request.respond(with: .deny, remember: false); return }
    delegate.browser(self, requestsPermission: CEFPermissionRequest(core: request))
  }

  @objc(browser:requestsDeviceChooser:)
  func browser(_ browser: DewBrowser, requestsDeviceChooser request: DewDeviceChooserRequest) {
    guard let delegate else { request.dismiss(); return }
    delegate.browser(self, requestsDeviceChooser: CEFDeviceChooserRequest(core: request))
  }

  @objc(browser:requestsPasskey:)
  func browser(_ browser: DewBrowser, requestsPasskey request: DewPasskeyRequest) {
    guard let delegate else { request.performAction(0, index: 0); return }
    delegate.browser(self, requestsPasskey: CEFPasskeyRequest(core: request))
  }

  @objc(browser:asksSiteQuestion:)
  func browser(_ browser: DewBrowser, asksSiteQuestion question: DewSiteQuestion) {
    guard let delegate, let fileAccess = CEFFileAccessQuestion(core: question) else { question.answer(-1); return }
    fileAccessQuestions.add(fileAccess)
    delegate.browser(self, asksFileAccess: fileAccess)
  }

  func browser(_ browser: DewBrowser, requestsPrompt request: DewPromptRequest) {
    guard let delegate else { request.cancel(); return }
    switch request.kind {
    case .httpAuth: delegate.browser(self, requestsHTTPAuth: CEFHTTPAuthRequest(core: request))
    case .certificateError:
      // A page was there (a committed document): Go back leaves the failed load and goes back.
      let returnsToPage = core.documentURL.map { $0.absoluteString != "about:blank" } ?? false
      let failed = request.url
      delegate.browser(self, requestsCertificateDecision: CEFCertificateErrorRequest(core: request, returnsToPage: returnsToPage) { [weak self] in
        self?.leavingDeniedLoad = failed
      })
    case .clientCertificate: delegate.browser(self, requestsClientCertificate: CEFClientCertificateRequest(core: request))
    case .fileChooser: delegate.browser(self, requestsFileChooser: CEFFileChooserRequest(core: request))
    case .externalProtocol: delegate.browser(self, requestsExternalProtocol: CEFExternalProtocolRequest(core: request))
    case .mediaCapture:
      let capture = CEFMediaCaptureRequest(core: request)
      // The site already allows it (an earlier "Allow", Website settings): no prompt; macOS still has to allow Dew.
      // Where macOS has turned the camera / microphone off for Dew, the app's prompt says so first: System Settings
      // opens only after a click there, never by itself as a page loads.
      func answerPreapproved() {
        if capture.macOSTurnedOff.isEmpty {
          capture.respond(allowed: capture.kinds, remember: true)
        } else {
          capture.askAboutTurnedOff()
          delegate.browser(self, requestsMediaCapture: capture)
        }
      }
      if request.mediaPreapproved { answerPreapproved(); return }
      // The app's own settings for the site first (an origin Chrome hasn't had them for, a default's block)…
      if delegate.browser(self, answersMediaCaptureFromSiteSettings: capture) { return }
      request.refreshMediaFromSettings()
      if request.mediaBlocked {
        capture.respond(allowed: [], remember: false)  // …then blocked: refused without a prompt
      } else if request.mediaPreapproved {
        answerPreapproved()
      } else {
        capture.noteAskedInApp()
        delegate.browser(self, requestsMediaCapture: capture)  // …else asked for what is still undecided
      }
    @unknown default: request.cancel()
    }
  }

  func browser(_ browser: DewBrowser, requestsActivation reason: DewActivationReason, detail: String) {
    let r: ActivationReason
    switch reason {
    case .pageFocus: r = .pageFocus
    case .pictureInPictureReturn: r = .pictureInPictureReturn
    case .notificationClick: r = .notificationClick
    case .extensionRequest: r = .extensionRequest
    default: r = .other(detail)
    }
    delegate?.browser(self, requestsActivation: r)
  }

  func browser(_ browser: DewBrowser, didHoverLink url: URL?) { delegate?.browser(self, didHoverLink: url) }

  func browser(_ browser: DewBrowser, becameUnresponsive request: DewUnresponsiveRequest) {
    delegate?.browser(self, becameUnresponsive: CEFUnresponsiveRequest(core: request))
  }
  func browserBecameResponsive(_ browser: DewBrowser) {
    delegate?.browserBecameResponsive(self)
  }
  func browser(_ browser: DewBrowser, renderProcessTerminated reason: String) {
    delegate?.browser(self, renderProcessTerminated: reason)
  }

  func browserUserDidEdit(_ browser: DewBrowser) { delegate?.browserUserDidEdit(self) }

  func browser(_ browser: DewBrowser, requestsJSDialog request: DewJSDialogRequest) -> Bool {
    guard let delegate else { return false }
    return delegate.browser(self, requestsJSDialog: CEFJSDialogRequest(core: request))
  }

  func browser(_ browser: DewBrowser, findResultCount count: Int, activeOrdinal ordinal: Int, final isFinal: Bool) {
    delegate?.browser(self, findResult: FindResult(matchCount: count, activeMatchOrdinal: ordinal, isFinal: isFinal))
  }

  func browser(_ browser: DewBrowser, handleKeyEvent event: NSEvent, preDispatch: Bool) -> Bool {
    delegate?.browser(self, handleKeyEvent: event, isPreDispatch: preDispatch) ?? false
  }

  func browser(_ browser: DewBrowser, didChangeFocus focused: Bool) { delegate?.browser(self, didChangeFocus: focused) }

  static func context(_ c: DewContextMenuContext) -> ContextMenuContext {
    ContextMenuContext(linkURL: c.linkURL, imageURL: c.imageURL, selectionText: c.selectionText, isEditable: c.isEditable, pageURL: c.pageURL, point: c.point)
  }

  func browser(_ browser: DewBrowser, contextMenuActionsFor context: DewContextMenuContext) -> [DewContextMenuAction] {
    guard let delegate else { return [] }
    return delegate.browser(self, contextMenuActionsFor: Self.context(context)).map { DewContextMenuAction(identifier: $0.id, title: $0.title) }
  }

  func browser(_ browser: DewBrowser, didSelectContextMenuAction identifier: String, context: DewContextMenuContext) {
    delegate?.browser(self, didSelectContextMenuAction: identifier, context: Self.context(context))
  }

  func browser(_ browser: DewBrowser, didReceiveScriptMessage name: String, body: String, origin: URL?, isMainFrame: Bool) {
    delegate?.browser(self, didReceiveScriptMessage: name, body: body, origin: origin, isMainFrame: isMainFrame)
  }
}

public enum EngineError: Error, CustomStringConvertible {
  case javaScript(String)
  case unsupported(String)
  case failed(String)
  public var description: String {
    switch self {
    case .javaScript(let m): return "JavaScript error: \(m)"
    case .unsupported(let m): return "Unsupported: \(m)"
    case .failed(let m): return m
    }
  }
}

@MainActor
private final class CEFPageDevToolsSession: PageDevToolsSession {
  let sessionID: String
  let targetInfo: [String: Any]
  private weak var core: DewBrowser?
  private var closed = false

  init(core: DewBrowser, sessionID: String, targetInfo: [String: Any]) {
    self.core = core; self.sessionID = sessionID; self.targetInfo = targetInfo
  }

  func send(_ message: Data) -> Bool {
    guard !closed, let core else { return false }
    return core.sendDevToolsMessage(message)
  }

  func close() {
    guard !closed else { return }
    closed = true
    core?.routeDevToolsSession(sessionID, handler: nil)
    let params = (try? JSONSerialization.data(withJSONObject: ["sessionId": sessionID])).flatMap { String(data: $0, encoding: .utf8) }
    core?.executeDevToolsMethod("Target.detachFromTarget", paramsJSON: params) { _, _ in }
  }
}

/// Held by whoever observes a page's DevTools events; letting it go ends the observation.
private final class DevToolsObservation: @unchecked Sendable {
  var end: (@MainActor @Sendable () -> Void)?
  deinit {
    guard let end else { return }
    if Thread.isMainThread { MainActor.assumeIsolated { end() } } else { Task { @MainActor in end() } }
  }
}
