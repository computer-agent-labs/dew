#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// MARK: - Test window hosting engine browsers (engine-level suites; no Dew UI involved)

@MainActor
final class E2EBrowserWindow: NSObject, NSWindowDelegate {
  let window: NSWindow
  let container: NSView

  init(title: String, size: NSSize = NSSize(width: 1100, height: 760), origin: NSPoint? = nil) {
    window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                      backing: .buffered, defer: false)
    window.title = "E2E — \(title)"
    window.isReleasedWhenClosed = false
    window.collectionBehavior.insert(.fullScreenPrimary)
    container = NSView(frame: NSRect(origin: .zero, size: size))
    container.wantsLayer = true
    container.layer?.backgroundColor = NSColor(white: 0.85, alpha: 1).cgColor
    container.autoresizingMask = [.width, .height]
    window.contentView = container
    super.init()
    window.delegate = self
    if let origin { window.setFrameOrigin(origin) } else { window.center() }
  }

  /// Embeds `handle.view` (fills the container unless `frame` is given).
  func host(_ handle: any BrowserHandle, frame: NSRect? = nil) {
    let v = handle.view
    v.removeFromSuperview()
    v.frame = frame ?? container.bounds
    v.autoresizingMask = frame == nil ? [.width, .height] : []
    container.addSubview(v)
  }

  func show() {
    window.makeKeyAndOrderFront(nil)
    HostWindowShown.post(window)   // a plain window: its pages learn it's on screen as the app's windows tell theirs
  }
  func close() { window.orderOut(nil); window.close() }
}

// MARK: - Recording delegate with configurable policies

@MainActor
final class E2EBrowserProbe: BrowserHandleDelegate {
  struct StateEvent { var time: UInt64; var fields: BrowserState.Fields; var state: BrowserState }
  struct OpenRequest { var url: URL?; var disposition: OpenDisposition; var features: PopupFeatures; var userGesture: Bool }
  struct Child { var handle: any BrowserHandle; var disposition: OpenDisposition; var features: PopupFeatures }
  struct Dialog { var kind: JSDialogKind; var message: String; var defaultPrompt: String; var origin: URL?; var isReload = false }
  struct KeyRecord { var keyCode: UInt16; var characters: String; var modifiers: NSEvent.ModifierFlags; var type: NSEvent.EventType; var isPreDispatch: Bool }

  let name: String
  private(set) var stateEvents: [StateEvent] = []
  private(set) var faviconUpdates = 0
  private(set) var lastFavicon: NSImage?
  private(set) var openRequests: [OpenRequest] = []
  private(set) var children: [Child] = []
  private(set) var navigationRequests: [NavigationRequest] = []
  private(set) var closeRequests = 0
  private(set) var closed = 0
  private(set) var permissionRequests: [(origin: URL?, kinds: Set<PermissionKind>)] = []
  private(set) var mediaRequests: [(origin: URL?, kinds: Set<MediaCaptureKind>)] = []
  private(set) var authRequests: [(origin: URL?, realm: String)] = []
  private(set) var certificateRequests: [(url: URL?, code: Int, canProceed: Bool)] = []
  private(set) var externalProtocolRequests: [URL] = []
  private(set) var fileChooserRequests = 0
  private(set) var activationRequests: [ActivationReason] = []
  private(set) var hoveredLinks: [URL?] = []
  private(set) var renderTerminations: [String] = []
  /// "Not responding" reports (CEF's hang monitor), each with when it came; answered by the test.
  private(set) var unresponsive: [(at: Date, request: any UnresponsivePageRequest)] = []
  private(set) var responsiveReports = 0
  private(set) var dialogs: [Dialog] = []
  private(set) var findResults: [FindResult] = []
  private(set) var keyEvents: [KeyRecord] = []
  private(set) var focusChanges: [Bool] = []
  private(set) var scriptMessages: [(name: String, body: String, origin: URL?, isMainFrame: Bool)] = []
  /// Main documents committed (`browserDidStartMainDocument`: CEF's `OnLoadStart`; never an error page's).
  private(set) var mainDocumentStarts = 0

  // Policies (tests tweak these).
  var openDecision: (OpenRequest) -> OpenDecision = { _ in .allow }
  /// Child browsers are handed here (default: kept alive by the probe; tests host them in a window).
  var onChild: ((Child) -> Void)?
  var navigationPolicy: (NavigationRequest) -> NavigationPolicy = { _ in .allow }
  var permissionDecision: (Set<PermissionKind>) -> PermissionDecision = { _ in .deny }
  var mediaDecision: (Set<MediaCaptureKind>) -> Set<MediaCaptureKind> = { _ in [] }
  /// A screen share picker's request (`MediaCaptureRequest.screenShare`) answered with this source instead of
  /// `mediaDecision`; nil: `mediaDecision`. Each request's picker offer is kept in `screenShareOffers`.
  var screenShareChoice: ScreenShareSource?
  private(set) var screenShareOffers: [ScreenShareOptions?] = []
  /// The "Remember for this site" permission and camera answers are given with.
  var remembers = false
  /// `canAllowOnce` of each permission and camera question, in order.
  private(set) var allowOnceOffered: [Bool] = []
  var dialogResponse: (Dialog) -> (accept: Bool, text: String?)? = { d in (true, d.kind == .prompt ? "typed by Dew E2E" : nil) }
  /// On: dialogs are taken and left unanswered (`heldDialogs`), as a modal still on screen.
  var holdsDialogs = false
  private(set) var heldDialogs: [any JSDialogRequest] = []
  var httpAuthCredentials: (username: String, password: String)?
  var certificateProceed = false
  private(set) var clientCertificateRequests: [any ClientCertificateRequest] = []
  /// What each question for a certificate is answered (nil: none).
  var clientCertificateAnswer: (any ClientCertificateRequest) -> Int? = { _ in nil }
  /// On: certificate questions are taken and left unanswered (`heldCertificateDecisions`), as a card still on screen.
  var holdsCertificateDecisions = false
  private(set) var heldCertificateDecisions: [any CertificateErrorRequest] = []
  /// What file choosers are answered with (nil cancels them).
  var fileChooserAnswer: [URL]?
  /// The mode each file chooser asked the app for, in order.
  private(set) var fileChooserModes: [FileChooserMode] = []
  /// Device choosers and file access questions (patch 0018) are handed here; unset → dismissed.
  var onDeviceChooser: ((any DeviceChooserRequest) -> Void)?
  var onFileAccess: ((any FileAccessQuestion) -> Void)?
  /// Passkey requests (patch 0029) are handed here; unset → canceled.
  var onPasskey: ((any PasskeyRequest) -> Void)?
  private(set) var passkeyRequests: [any PasskeyRequest] = []
  private(set) var deviceChoosers: [any DeviceChooserRequest] = []
  private(set) var fileAccessQuestions: [any FileAccessQuestion] = []
  var handleKeys: (KeyRecord) -> Bool = { _ in false }
  var onClose: (() -> Void)?
  var onCloseRequest: (() -> Void)?

  init(name: String) { self.name = name }

  func changes(_ field: BrowserState.Fields) -> Int { stateEvents.filter { $0.fields.contains(field) }.count }

  func browserDidUpdateState(_ browser: any BrowserHandle, changed: BrowserState.Fields) {
    stateEvents.append(StateEvent(time: e2eNowNs(), fields: changed, state: browser.state))
    if stateEvents.count > 20_000 { stateEvents.removeFirst(5_000) }
  }
  func browser(_ browser: any BrowserHandle, didUpdateFavicon image: NSImage?) { faviconUpdates += 1; lastFavicon = image }
  func browserDidStartMainDocument(_ browser: any BrowserHandle) { mainDocumentStarts += 1 }
  func browser(_ browser: any BrowserHandle, willOpen url: URL?, disposition: OpenDisposition, features: PopupFeatures, userGesture: Bool) -> OpenDecision {
    let r = OpenRequest(url: url, disposition: disposition, features: features, userGesture: userGesture)
    openRequests.append(r)
    return openDecision(r)
  }
  func browser(_ browser: any BrowserHandle, didOpenChild child: any BrowserHandle, disposition: OpenDisposition, features: PopupFeatures) {
    let c = Child(handle: child, disposition: disposition, features: features)
    children.append(c)
    onChild?(c)
  }
  func browser(_ browser: any BrowserHandle, decidePolicyFor request: NavigationRequest) -> NavigationPolicy {
    navigationRequests.append(request)
    return navigationPolicy(request)
  }
  func browserDidRequestClose(_ browser: any BrowserHandle) { closeRequests += 1; onCloseRequest?() }
  func browserDidClose(_ browser: any BrowserHandle) { closed += 1; onClose?() }
  func browser(_ browser: any BrowserHandle, requestsPermission request: any PermissionRequest) {
    permissionRequests.append((request.origin, request.kinds))
    allowOnceOffered.append(request.canAllowOnce)
    request.respond(permissionDecision(request.kinds), remember: remembers)
  }
  func browser(_ browser: any BrowserHandle, requestsMediaCapture request: any MediaCaptureRequest) {
    mediaRequests.append((request.origin, request.kinds))
    allowOnceOffered.append(request.canAllowOnce)
    screenShareOffers.append(request.screenShare)
    if let choice = screenShareChoice, request.screenShare != nil {
      request.share(choice, sound: false)
      return
    }
    request.respond(allowed: mediaDecision(request.kinds), remember: remembers)
  }
  func browser(_ browser: any BrowserHandle, requestsHTTPAuth request: any HTTPAuthRequest) {
    authRequests.append((request.origin, request.realm))
    request.respond(username: httpAuthCredentials?.username, password: httpAuthCredentials?.password)
  }
  func browser(_ browser: any BrowserHandle, requestsCertificateDecision request: any CertificateErrorRequest) {
    certificateRequests.append((request.url, request.errorCode, request.canProceed))
    if holdsCertificateDecisions { heldCertificateDecisions.append(request); return }
    request.respond(proceed: certificateProceed)
  }
  func browser(_ browser: any BrowserHandle, requestsClientCertificate request: any ClientCertificateRequest) {
    clientCertificateRequests.append(request)
    request.respond(selectedIndex: clientCertificateAnswer(request))
  }
  func browser(_ browser: any BrowserHandle, requestsFileChooser request: any FileChooserRequest) {
    fileChooserRequests += 1
    fileChooserModes.append(request.mode)
    request.respond(urls: fileChooserAnswer)
  }
  func browser(_ browser: any BrowserHandle, requestsDeviceChooser request: any DeviceChooserRequest) {
    deviceChoosers.append(request)
    if let onDeviceChooser { onDeviceChooser(request) } else { request.dismiss() }
  }
  func browser(_ browser: any BrowserHandle, asksFileAccess question: any FileAccessQuestion) {
    fileAccessQuestions.append(question)
    if let onFileAccess { onFileAccess(question) } else { question.respond(.dismiss) }
  }
  func browser(_ browser: any BrowserHandle, requestsPasskey request: any PasskeyRequest) {
    passkeyRequests.append(request)
    if let onPasskey { onPasskey(request) } else { request.perform(.cancel) }
  }
  func browser(_ browser: any BrowserHandle, requestsExternalProtocol request: any ExternalProtocolRequest) {
    externalProtocolRequests.append(request.url)
    request.respond(open: false, remember: false)
  }
  func browser(_ browser: any BrowserHandle, requestsActivation reason: ActivationReason) { activationRequests.append(reason) }
  func browser(_ browser: any BrowserHandle, didHoverLink url: URL?) { hoveredLinks.append(url) }
  func browser(_ browser: any BrowserHandle, renderProcessTerminated reason: String) { renderTerminations.append(reason) }
  func browser(_ browser: any BrowserHandle, becameUnresponsive request: any UnresponsivePageRequest) {
    unresponsive.append((Date(), request))
  }
  func browserBecameResponsive(_ browser: any BrowserHandle) { responsiveReports += 1 }
  func browser(_ browser: any BrowserHandle, requestsJSDialog request: any JSDialogRequest) -> Bool {
    let d = Dialog(kind: request.kind, message: request.message, defaultPrompt: request.defaultPrompt, origin: request.origin,
                   isReload: request.isReload)
    dialogs.append(d)
    if holdsDialogs {
      heldDialogs.append(request)
      return true
    }
    guard let answer = dialogResponse(d) else { return false }
    // Answer on the next turn, like a real modal would.
    Task { @MainActor in request.respond(accept: answer.accept, text: answer.text) }
    return true
  }
  func browser(_ browser: any BrowserHandle, findResult: FindResult) { findResults.append(findResult) }
  func browser(_ browser: any BrowserHandle, handleKeyEvent event: NSEvent, isPreDispatch: Bool) -> Bool {
    let chars = (event.type == .keyDown || event.type == .keyUp) ? (event.charactersIgnoringModifiers ?? "") : ""
    let r = KeyRecord(keyCode: event.keyCode, characters: chars, modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask),
                      type: event.type, isPreDispatch: isPreDispatch)
    keyEvents.append(r)
    return handleKeys(r)
  }
  func browser(_ browser: any BrowserHandle, didChangeFocus focused: Bool) { focusChanges.append(focused) }
  func browser(_ browser: any BrowserHandle, didReceiveScriptMessage name: String, body: String, origin: URL?, isMainFrame: Bool) {
    scriptMessages.append((name, body, origin, isMainFrame))
  }
}

// MARK: - Engine delegate recorder (downloads, unparented browsers)

@MainActor
final class E2EEngineProbe: BrowserEngineDelegate {
  let downloadDirectory: URL
  private(set) var started: [any DownloadItem] = []
  private(set) var updates = 0
  private(set) var unparented: [(any BrowserHandle, OpenDisposition)] = []
  private(set) var destinationRequests: [(String, String)] = []
  weak var forward: (any BrowserEngineDelegate)?

  init(downloadDirectory: URL) {
    self.downloadDirectory = downloadDirectory
    try? FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
  }

  func engine(_ engine: any BrowserEngine, destinationFor suggestedFilename: String, mimeType: String) -> URL? {
    destinationRequests.append((suggestedFilename, mimeType))
    var url = downloadDirectory.appendingPathComponent(suggestedFilename)
    var n = 1
    let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
    while FileManager.default.fileExists(atPath: url.path) {
      url = downloadDirectory.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
      n += 1
    }
    return url
  }
  func engine(_ engine: any BrowserEngine, didStartDownload item: any DownloadItem) {
    started.append(item)
    forward?.engine(engine, didStartDownload: item)
  }
  func engine(_ engine: any BrowserEngine, downloadDidUpdate item: any DownloadItem) {
    updates += 1
    forward?.engine(engine, downloadDidUpdate: item)
  }
  func engine(_ engine: any BrowserEngine, didCreateUnparentedBrowser browser: any BrowserHandle, disposition: OpenDisposition) {
    unparented.append((browser, disposition))
    forward?.engine(engine, didCreateUnparentedBrowser: browser, disposition: disposition)
  }
  func download(named name: String) -> (any DownloadItem)? { started.last { $0.suggestedFilename == name } }
}

// MARK: - Browser under test = handle + probe + window

@MainActor
final class E2EBrowser {
  let handle: any BrowserHandle
  let probe: E2EBrowserProbe
  let host: E2EBrowserWindow
  init(handle: any BrowserHandle, probe: E2EBrowserProbe, host: E2EBrowserWindow) {
    self.handle = handle; self.probe = probe; self.host = host
  }
  var window: NSWindow { host.window }
  var state: BrowserState { handle.state }
}

private final class Box: @unchecked Sendable { var raw: String?; var error: Error? }

extension E2EContext {
  var engine: any BrowserEngine { runner.engine }

  /// Forgets the fixture site's camera / microphone answer (an Allow stays for the site), so getUserMedia prompts.
  func forgetMediaPermission(profile: ProfileKind = .shared) throws {
    try forgetSitePermissions([.camera, .microphone], profile: profile)
  }

  /// Forgets the fixture site's answers for `kinds`. Every fixture shares one site, and an Allow Chromium keeps for it
  /// (notifications can't be allowed for one visit: `respond(.allow, remember: false)` still saves it) outranks Dew's
  /// default for every site, so a later test's Never read "granted".
  func forgetSitePermissions(_ kinds: [ContentSettingKind], profile: ProfileKind = .shared) throws {
    let site = try fixture("/")
    for kind in kinds { engine.setContentSetting(kind, origin: site, value: .default, profile: profile) }
  }

  /// Creates a browser in a (new or given) test window, makes it visible/active and optionally waits for load.
  func openBrowser(_ url: URL?, in host: E2EBrowserWindow? = nil, name: String? = nil, frame: NSRect? = nil,
                   profile: ProfileKind = .shared, waitForLoad: Bool = true, foreground: Bool = true,
                   pageEngine: PageEngine = .chromium) async throws -> E2EBrowser {
    let win = host ?? {
      let w = E2EBrowserWindow(title: "\(suite)/\(test)")
      env.registerOwnWindow(w.window)
      onCleanup { w.close() }
      return w
    }()
    let probe = E2EBrowserProbe(name: name ?? "b\(runner.browserCounter)")
    runner.browserCounter += 1
    // Like the app: the host window is on screen (and key) before a browser view is embedded in it.
    win.show()
    if foreground {
      try await env.ensureForeground(win.window)
      guardWindow = win.window
    } else {
      await E2EInput.settle(0.05)
    }
    // A WebKit page through the app's engine (`RoutingEngine`), as WebKit routing makes one.
    let handle = engine.createBrowser(BrowserConfig(initialURL: nil, profile: profile, engine: pageEngine))
    handle.delegate = probe
    win.host(handle, frame: frame)
    handle.setVisible(true)
    handle.activate()
    let b = E2EBrowser(handle: handle, probe: probe, host: win)
    runner.retain(b)
    onCleanup { [weak runner] in
      if b.probe.closed == 0 { b.handle.close(force: true) }
      runner?.release(b)
    }
    if let url {
      handle.load(url)
      if waitForLoad { try await self.waitForLoad(b, url: url, firstDocument: true) }
    }
    return b
  }

  /// Waits for the main-frame load of `url` to finish (state not loading, committed URL matches path) and the fixture's
  /// `window.__ready` (when the page is a fixture). `firstDocument`: a new browser's first load, which ends only with a
  /// document (or an error): the empty one a browser starts with isn't the page, and a first load that ended without
  /// one (aborted) didn't load it.
  func waitForLoad(_ b: E2EBrowser, url: URL? = nil, timeout: TimeInterval = 20, fixtureReady: Bool = true,
                   firstDocument: Bool = false) async throws {
    try await waitUntil("load \(url?.path ?? "page") finished\(firstDocument ? " with its document" : "")", timeout: timeout) {
      let s = b.handle.state
      guard !s.isLoading, s.url != nil else { return false }
      if let url, s.url?.path != url.path { return false }
      if firstDocument, s.lastError == nil, b.probe.mainDocumentStarts == 0, url == nil || s.documentURL?.path != url?.path {
        return false
      }
      return true
    }
    if fixtureReady, let url, url.host == fixtures?.baseURL.host || url.host == fixtures?.altOrigin?.host {
      _ = try? await waitForJS(b.handle, "window.__ready === true || !window.F", timeout: 10)
    }
  }

  // MARK: JavaScript

  /// On a Mac in Europe Google shows its consent page ("Before you continue", consent.google.com)
  /// before a Google site such as the Web Store, in a profile that hasn't answered it: "Reject all", as a person
  /// would, and the site follows. True when this page was the consent page and it was answered.
  func rejectGoogleConsent(_ handle: any BrowserHandle) async -> Bool {
    let reject = "(() => { if (location.hostname !== 'consent.google.com') return false; "
      + "const b = [...document.querySelectorAll('button')].find(b => /^\\s*Reject all\\s*$/i.test(b.innerText || '')); "
      + "if (b) { b.click(); return true; } "
      + "const f = [...document.querySelectorAll('form')].find(f => f.querySelector('input[name=set_eom][value=true]')); "
      + "if (f) { f.submit(); return true; } return false; })()"
    guard (try? await js(handle, reject).bool) == true else { return false }
    log("Google's consent page came first; rejected all")
    return true
  }

  /// Evaluates an expression in the main frame and returns its JSON value.
  /// Evaluates in the main frame with a timeout (a page that closed itself or hung must not hang the test).
  func js(_ handle: any BrowserHandle, _ expression: String, userGesture: Bool = false, timeout: TimeInterval = 10) async throws -> JSONValue {
    let script = "(function(){ return (\(await withDewWorldChecks(handle, expression))); })()"
    let box = Box()
    let outcome = await withTimeout(timeout) {
      do { box.raw = userGesture ? try await handle.evaluateJavaScript(script, userGesture: true) : try await handle.evaluateJavaScript(script) }
      catch { box.error = error }
    }
    if case .timedOut = outcome { throw E2EFailure(description: "JS evaluation timed out after \(Int(timeout)) s: \(expression.prefix(80))") }
    if let e = box.error { throw e }
    return JSONValue.parse(box.raw)
  }

  /// On a WebKit page Dew's login and address scripts run in Dew's own world (`WebKitFieldScripts`), not the page's: a
  /// spec's check that they're there (`!!window.__dewFields`, `typeof window.__dewPasswords`) is read in that world and
  /// put into the page's expression as its value.
  private func withDewWorldChecks(_ handle: any BrowserHandle, _ expression: String) async -> String {
    guard expression.contains("window.__dew"), let dew = handle as? WebKitBrowserHandle else { return expression }
    var out = expression
    for name in ["__dewFields", "__dewPasswords", "__dewAutofill"] where out.contains("window.\(name)") {
      let raw = (try? await dew.evaluateInDewWorld("typeof window.\(name)")) ?? nil
      let type = raw.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) } ?? "undefined"
      out = out.replacingOccurrences(of: "!!window.\(name)", with: type == "undefined" ? "false" : "true")
      out = out.replacingOccurrences(of: "typeof window.\(name)", with: "'\(type)'")
    }
    return out
  }

  /// Polls `expression` until it is truthy; returns the last value.
  @discardableResult
  func waitForJS(_ handle: any BrowserHandle, _ expression: String, timeout: TimeInterval = 10, poll: TimeInterval = 0.05) async throws -> JSONValue {
    var last: JSONValue = .null
    try await waitUntil("JS \(expression.prefix(120))", timeout: timeout, poll: poll) {
      last = try await self.js(handle, expression)
      return last.truthy
    }
    return last
  }

  func pageResult(_ handle: any BrowserHandle) async throws -> JSONValue { try await js(handle, "window.__result || null") }

  /// Viewport-relative CSS rect of `selector` → point in the browser view's window coordinates.
  func windowPoint(for selector: String, in b: E2EBrowser) async throws -> NSPoint {
    let r = try await js(b.handle, "F.rect(\(jsString(selector)))")
    guard let cx = r["cx"].double, let cy = r["cy"].double else { try fail("element \(selector) not found (\(r.brief()))") }
    let zoom = pow(1.2, b.handle.state.zoomLevel)
    let v = b.handle.view
    let yInView = v.isFlipped ? cy * zoom : v.bounds.height - cy * zoom
    return v.convert(NSPoint(x: cx * zoom, y: yInView), to: nil)
  }

  /// Real synthetic click (posted NSEvents) on a page element: gives the page genuine user activation.
  /// Real synthetic click (posted NSEvents) on a page element (scrolled into view first) — gives the page genuine
  /// user activation. Delivery is verified through the page's last trusted mousedown; a click the page never saw is
  /// retried once after 300 ms and counted (`input.lost_clicks`) so lost first clicks stay visible without masking
  /// the behavior under test. `engine/input: first click` asserts the no-retry case.
  func click(_ selector: String, in b: E2EBrowser, button: E2EInput.Button = .left, modifiers: NSEvent.ModifierFlags = [],
             retryLost: Bool = true) async throws {
    _ = try? await js(b.handle, "(function(){const e=document.querySelector(\(jsString(selector)));if(!e)return false;const r=e.getBoundingClientRect();if(r.top<0||r.bottom>innerHeight||r.left<0||r.right>innerWidth)e.scrollIntoView({block:'center',inline:'center'});return true})()")
    // A user clicks into the window first when another of our windows (e.g. an adopted popup) is key.
    if !b.window.isKeyWindow { try await env.ensureForeground(b.window) }
    for attempt in 0..<(retryLost ? 2 : 1) {
      let p = try await windowPoint(for: selector, in: b)
      if let w = guardWindow { try env.checkForeground(w, context: "before clicking \(selector)") }
      let before = (try? await js(b.handle, "window.__last_mousedown ? window.__last_mousedown.t : -1"))?.double ?? -1
      // A click into an iframe fires its mousedown in the frame's document, which the top document's recorder never
      // sees (such clicks were counted as lost); for a frame, delivery = focus moved into it.
      let frameFocus = "(function(){const e=document.querySelector(\(jsString(selector)));return !e||e.tagName!=='IFRAME'?null:document.activeElement===e})()"
      let frameWasFocused = (try? await js(b.handle, frameFocus))?.bool
      await E2EInput.click(at: p, in: b.window, button: button, modifiers: modifiers)
      var seen: JSONValue = .null
      var focusedFrame = false
      let delivered = await poll(timeout: 0.6, interval: 0.03) {
        seen = (try? await self.js(b.handle, "window.__last_mousedown || null")) ?? .null
        if frameWasFocused == false { focusedFrame = (try? await self.js(b.handle, frameFocus).bool) == true }
        return (seen["t"].double ?? -1) > before || focusedFrame
      }
      if delivered {
        let what = focusedFrame ? "focus moved into the frame" : "page mousedown on \(seen["target"].string ?? "?") trusted=\(seen["trusted"].brief())"
        log("click \(selector) → \(what)\(attempt > 0 ? " (after retry)" : "")")
        return
      }
      // The page may have navigated away because of the click (links): then nothing to verify.
      if (try? await js(b.handle, "!!document.querySelector(\(jsString(selector)))").bool) != true { return }
      runner.lostClicks += 1
      let rect = (try? await js(b.handle, "F.rect(\(jsString(selector)))")) ?? .null
      log("click \(selector) at window \(p) rect \(rect.brief(160)) view \(b.handle.view.frame) scrollY \((try? await js(b.handle, "scrollY"))?.brief() ?? "?")")
      log("click \(selector) → NOT seen by the page (key window: \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil"), app active: \(NSApp.isActive))\(attempt == 0 && retryLost ? " — retrying once" : "")")
      await sleep(0.3)
    }
  }

  func jsString(_ s: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: [s], options: [])
    let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
    return String(arr.dropFirst().dropLast())
  }
}
