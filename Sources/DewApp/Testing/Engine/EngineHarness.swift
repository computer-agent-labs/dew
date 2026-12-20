#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A bare AppKit window to exercise the engine without the Dew UI.
///   --engine-harness                                  interactive harness
///   --engine-harness --engine-selftest=<name|all>     scripted checks, JSON + captures to --e2e-output, then quit
///   --fixtures-dir=<path>                             fixture root (default: Tests/Fixtures/engine in E2ECheckout's checkout)
@MainActor
enum EngineHarness {
  static var controller: HarnessController?

  static func run(engine: any BrowserEngine, options: LaunchOptions) {
    let c = HarnessController(engine: engine, options: options)
    controller = c
    NSApp.delegate = c
  }

  /// The fixture folder: `--fixtures-dir`, else the checkout's `Tests/Fixtures/engine` (E2ECheckout), else
  /// `missingFixtures`.
  static func fixturesRoot(_ options: LaunchOptions) -> URL {
    if case let .some(.some(dir)) = options.passthroughSwitches["fixtures-dir"] {
      return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
    }
    return E2ECheckout.file(fixturesPath) ?? missingFixtures
  }

  static let fixturesPath = "Tests/Fixtures/engine"
  /// The fixture folder when no checkout has one: a path no file is at, which names the problem, so every load from it
  /// fails saying so rather than reading another folder's files. The harness logs why at launch.
  static let missingFixtures = URL(fileURLWithPath: "/no-checkout-found-set-DEW_E2E_CHECKOUT-or-fixtures-dir")
    .appendingPathComponent(fixturesPath)
}

/// One harness tab.
@MainActor
final class HarnessTab {
  let handle: any BrowserHandle
  let button: NSButton
  var popupWindow: NSWindow?
  var favicon: NSImage?
  init(handle: any BrowserHandle, button: NSButton) {
    self.handle = handle
    self.button = button
  }
}

@MainActor
final class HarnessController: NSObject, NSApplicationDelegate, NSWindowDelegate, BrowserHandleDelegate, BrowserEngineDelegate {
  let engine: any BrowserEngine
  let options: LaunchOptions
  var window: NSWindow!
  var contentHost: NSView!
  var address: NSTextField!
  var statusLabel: NSTextField!
  var tabStrip: NSStackView!
  private(set) var tabs: [HarnessTab] = []
  private(set) var current: HarnessTab?
  var fixtures: FixtureServer?
  var log: [String] = []

  // Test hooks (self-tests override these).
  var popupDecision: ((URL?, OpenDisposition, PopupFeatures, Bool) -> OpenDecision)?
  var navigationDecision: ((NavigationRequest) -> NavigationPolicy)?
  var permissionHandler: ((any PermissionRequest) -> Void)?
  var mediaHandler: ((any MediaCaptureRequest) -> Void)?
  var dialogHandler: ((any JSDialogRequest) -> Bool)?
  var authHandler: ((any HTTPAuthRequest) -> Void)?
  var certHandler: ((any CertificateErrorRequest) -> Void)?
  var fileHandler: ((any FileChooserRequest) -> Void)?
  var externalHandler: ((any ExternalProtocolRequest) -> Void)?
  var keyHandler: ((NSEvent, Bool) -> Bool)?
  var contextActions: [ContextMenuAction] = []
  var onEvent: ((String, any BrowserHandle) -> Void)?
  var findResults: [BrowserID: FindResult] = [:]
  var scriptMessages: [(browser: BrowserID, name: String, body: String, origin: URL?, main: Bool)] = []
  var activationRequests: [(BrowserID, ActivationReason)] = []
  var hoveredLinks: [URL?] = []
  var downloads: [Int: any DownloadItem] = [:]
  var downloadEvents: [String] = []
  var unparented: [any BrowserHandle] = []
  var lastUnparentedDisposition: OpenDisposition?
  var closedIDs: [BrowserID] = []
  var requestedCloseIDs: [BrowserID] = []
  var childOpens: [(parent: BrowserID, child: any BrowserHandle, disposition: OpenDisposition, features: PopupFeatures)] = []
  var permissionLog: [String] = []
  /// Download directory override (self-tests never write to ~/Downloads).
  var downloadDirectory: URL?
  var stateEvents = 0

  init(engine: any BrowserEngine, options: LaunchOptions) {
    self.engine = engine
    self.options = options
    super.init()
    engine.delegate = self
  }

  // MARK: App lifecycle

  func applicationDidFinishLaunching(_ notification: Notification) {
    installMenu()
    buildWindow()
    let root = EngineHarness.fixturesRoot(options)
    if root == EngineHarness.missingFixtures { record("fixtures: \(E2ECheckout.missing(EngineHarness.fixturesPath))") }
    let server = FixtureServer(root: root)
    do {
      try server.start()
      fixtures = server
      record("fixtures \(server.baseURL.absoluteString) root=\(server.root.path)")
    } catch {
      record("fixture server failed: \(error)")
    }
    AppActivation.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    if case let .some(.some(name)) = options.passthroughSwitches["engine-selftest"] {
      let runner = SelfTestRunner(harness: self, suite: name, output: options.e2eOutput ?? URL(fileURLWithPath: NSTemporaryDirectory()))
      Task { @MainActor in
        await runner.run()
        // A just-dismissed Chrome sheet can make AppKit ignore terminate before consulting our delegate.
        // The harness has finished its work: start the same bounded shutdown directly, then terminate after CEF.
        beginShutdown()
      }
    } else {
      var start = fixtures.map { $0.baseURL.appendingPathComponent("index.html") } ?? URL(string: "about:blank")!
      if case let .some(.some(u)) = options.passthroughSwitches["harness-url"], let url = URL(string: u) { start = url }
      newTab(url: start)
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  private var terminating = false
  private var engineShutDown = false
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if engineShutDown { return .terminateNow }
    beginShutdown()
    return .terminateCancel
  }

  private func beginShutdown() {
    guard !terminating else { return }
    terminating = true
    // Keep the normal run loop alive while CEF drains, as the full app does. AppKit's terminateLater loop can
    // prevent the MainActor task from starting after a Chrome sheet has just closed.
    let forcedExitMarker = options.e2eOutput?.appendingPathComponent("shutdown-forced")
    Thread.detachNewThread {
      Thread.sleep(forTimeInterval: AppDelegate.quitDeadline)
      if let forcedExitMarker { try? "harness quit watchdog\n".write(to: forcedExitMarker, atomically: true, encoding: .utf8) }
      _exit(70)
    }
    Task { @MainActor in
      await engine.shutdown()
      engineShutDown = true
      NSApp.terminate(nil)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    fixtures?.stop()
    DewEngineBootstrap.shutdownNow(engine)  // no-op after the asynchronous shutdown path
  }

  private func installMenu() {
    let main = NSMenu()
    let appItem = NSMenuItem()
    main.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "Quit Engine Harness", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    let editItem = NSMenuItem()
    main.addItem(editItem)
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = edit
    NSApp.mainMenu = main
  }

  private func buildWindow() {
    let w = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
                     styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    w.title = "Dew Engine Harness"
    w.delegate = self
    w.isReleasedWhenClosed = false
    let root = NSView(frame: w.contentLayoutRect)
    root.autoresizingMask = [.width, .height]
    w.contentView = root

    let bar = NSStackView(frame: NSRect(x: 8, y: root.bounds.height - 36, width: root.bounds.width - 16, height: 28))
    bar.autoresizingMask = [.width, .minYMargin]
    bar.orientation = .horizontal
    bar.spacing = 6
    let back = NSButton(title: "‹", target: self, action: #selector(goBack))
    let fwd = NSButton(title: "›", target: self, action: #selector(goForward))
    let reload = NSButton(title: "↻", target: self, action: #selector(reloadPage))
    let newTabButton = NSButton(title: "+ Tab", target: self, action: #selector(newTabAction))
    let closeTabButton = NSButton(title: "Close", target: self, action: #selector(closeTabAction))
    address = NSTextField(string: "")
    address.placeholderString = "Enter URL"
    address.target = self
    address.action = #selector(navigate)
    address.setContentHuggingPriority(.defaultLow, for: .horizontal)
    for v in [back, fwd, reload, address!, newTabButton, closeTabButton] as [NSView] { bar.addArrangedSubview(v) }
    root.addSubview(bar)

    tabStrip = NSStackView(frame: NSRect(x: 8, y: root.bounds.height - 66, width: root.bounds.width - 16, height: 24))
    tabStrip.autoresizingMask = [.width, .minYMargin]
    tabStrip.orientation = .horizontal
    tabStrip.spacing = 4
    tabStrip.alignment = .centerY
    // Many tabs must not widen the window (a 120-tab strip grew it past the GPU's max texture size).
    tabStrip.setClippingResistancePriority(.defaultLow, for: .horizontal)
    tabStrip.setHuggingPriority(.defaultLow, for: .horizontal)
    tabStrip.detachesHiddenViews = true
    root.addSubview(tabStrip)

    statusLabel = NSTextField(labelWithString: "")
    statusLabel.frame = NSRect(x: 8, y: 4, width: root.bounds.width - 16, height: 18)
    statusLabel.autoresizingMask = [.width, .maxYMargin]
    statusLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    root.addSubview(statusLabel)

    contentHost = NSView(frame: NSRect(x: 8, y: 26, width: root.bounds.width - 16, height: root.bounds.height - 26 - 72))
    contentHost.autoresizingMask = [.width, .height]
    contentHost.wantsLayer = true
    contentHost.layer?.cornerRadius = 10
    contentHost.layer?.masksToBounds = true
    contentHost.layer?.backgroundColor = NSColor.systemGray.withAlphaComponent(0.2).cgColor
    root.addSubview(contentHost)
    window = w
  }

  func record(_ s: String) {
    let line = String(format: "%.3f ", Date().timeIntervalSince1970) + s
    log.append(line)
    if log.count > 4000 { log.removeFirst(1000) }
  }

  // MARK: Tabs

  @discardableResult
  func newTab(url: URL?, profile: ProfileKind = .shared, select: Bool = true) -> HarnessTab {
    let handle = engine.createBrowser(BrowserConfig(initialURL: url, profile: profile, startsHidden: !select))
    return adopt(handle, select: select)
  }

  @discardableResult
  func adopt(_ handle: any BrowserHandle, select: Bool) -> HarnessTab {
    if let existing = tab(for: handle) { return existing }
    handle.delegate = self
    let button = NSButton(title: "tab", target: self, action: #selector(tabButton(_:)))
    button.bezelStyle = .push
    button.setButtonType(.pushOnPushOff)
    let tab = HarnessTab(handle: handle, button: button)
    tabs.append(tab)
    tabStrip.addArrangedSubview(button)
    if select { selectTab(tab) } else { handle.setVisible(false) }
    return tab
  }

  func selectTab(_ tab: HarnessTab) {
    if let cur = current, cur !== tab, cur.popupWindow == nil {
      cur.handle.setVisible(false)
      cur.handle.view.removeFromSuperview()
      cur.button.state = .off
    }
    current = tab
    tab.button.state = .on
    if tab.popupWindow == nil {
      let v = tab.handle.view
      v.frame = contentHost.bounds
      v.autoresizingMask = [.width, .height]
      contentHost.addSubview(v)
    }
    tab.handle.setVisible(true)
    tab.handle.activate()
    tab.handle.focusContent()
    refreshChrome()
  }

  func closeTab(_ tab: HarnessTab, force: Bool = true) {
    tab.handle.close(force: force)
  }

  private func removeTab(_ tab: HarnessTab) {
    tab.handle.view.removeFromSuperview()
    tab.button.removeFromSuperview()
    tab.popupWindow?.orderOut(nil)
    tab.popupWindow = nil
    tabs.removeAll { $0 === tab }
    if current === tab {
      current = nil
      if let next = tabs.last { selectTab(next) }
    }
  }

  func tab(for browser: any BrowserHandle) -> HarnessTab? { tabs.first { $0.handle === browser } }

  func refreshChrome() {
    for t in tabs {
      let s = t.handle.state
      var title = s.title.isEmpty ? (s.url?.host() ?? "New Tab") : s.title
      if title.count > 22 { title = String(title.prefix(22)) + "…" }
      t.button.title = (s.isAudible ? "🔊 " : "") + title
    }
    if let cur = current {
      let s = cur.handle.state
      if address.currentEditor() == nil { address.stringValue = s.url?.absoluteString ?? "" }
      statusLabel.stringValue = "\(cur.handle.id) loading=\(s.isLoading) \(Int(s.progress * 100))% back=\(s.canGoBack) fwd=\(s.canGoForward) editable=\(s.isEditableFocused) err=\(s.lastError?.description ?? "-")"
    }
  }

  @objc func tabButton(_ sender: NSButton) {
    if let t = tabs.first(where: { $0.button === sender }) { selectTab(t) }
  }
  @objc func navigate() {
    var text = address.stringValue.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, NSApp.currentEvent?.type == .keyDown else { return }
    if !text.contains("://") && !text.hasPrefix("about:") { text = "https://" + text }
    if let url = URL(string: text) { current?.handle.load(url) }
  }
  @objc func goBack() { current?.handle.goBack() }
  @objc func goForward() { current?.handle.goForward() }
  @objc func reloadPage() { current?.handle.reload(ignoringCache: false) }
  @objc func newTabAction() { newTab(url: fixtures?.baseURL.appendingPathComponent("index.html")) }
  @objc func closeTabAction() { if let c = current { closeTab(c) } }

  /// Hosts a popup child in its own window (the app would use its 548×548 modal).
  func presentInPopupWindow(_ tab: HarnessTab, size: NSSize) {
    let pw = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    pw.title = "Popup"
    pw.isReleasedWhenClosed = false
    pw.center()
    let v = tab.handle.view
    v.frame = pw.contentView!.bounds
    v.autoresizingMask = [.width, .height]
    pw.contentView!.addSubview(v)
    tab.popupWindow = pw
    pw.makeKeyAndOrderFront(nil)
    tab.handle.setVisible(true)
    tab.handle.activate()
  }

  // MARK: BrowserHandleDelegate

  func browserDidUpdateState(_ browser: any BrowserHandle, changed: BrowserState.Fields) {
    stateEvents += 1
    refreshChrome()
    onEvent?("state:\(changed.rawValue)", browser)
  }

  func browser(_ browser: any BrowserHandle, didUpdateFavicon image: NSImage?) {
    tab(for: browser)?.favicon = image
    onEvent?("favicon", browser)
  }

  func browser(_ browser: any BrowserHandle, willOpen url: URL?, disposition: OpenDisposition, features: PopupFeatures, userGesture: Bool) -> OpenDecision {
    record("willOpen \(url?.absoluteString ?? "nil") \(disposition) gesture=\(userGesture) w=\(features.width ?? -1)")
    return popupDecision?(url, disposition, features, userGesture) ?? .allow
  }

  func browser(_ browser: any BrowserHandle, didOpenChild child: any BrowserHandle, disposition: OpenDisposition, features: PopupFeatures) {
    record("didOpenChild \(child.id) \(disposition)")
    childOpens.append((browser.id, child, disposition, features))
    if disposition == .newPopup || features.width != nil || features.height != nil {
      let t = adopt(child, select: false)
      presentInPopupWindow(t, size: NSSize(width: CGFloat(features.width ?? 548), height: CGFloat(features.height ?? 548)))
    } else {
      adopt(child, select: disposition != .newBackgroundTab)
    }
    onEvent?("child", child)
  }

  func browser(_ browser: any BrowserHandle, decidePolicyFor request: NavigationRequest) -> NavigationPolicy {
    navigationDecision?(request) ?? .allow
  }

  func browserDidRequestClose(_ browser: any BrowserHandle) {
    requestedCloseIDs.append(browser.id)
    record("requestClose \(browser.id)")
  }

  func browserDidClose(_ browser: any BrowserHandle) {
    closedIDs.append(browser.id)
    record("closed \(browser.id)")
    if let t = tab(for: browser) { removeTab(t) }
    onEvent?("closed", browser)
  }

  /// Passkey requests the app was handed (Chromium patch 0029): canceled, as an app with no card for them would.
  private(set) var passkeyRequests = 0
  func browser(_ browser: any BrowserHandle, requestsPasskey request: any PasskeyRequest) {
    passkeyRequests += 1
    record("passkey \(request.state.step.rawValue) \(request.state.rpID)")
    request.perform(.cancel)
  }

  /// Refused requestStorageAccess() calls and login pop-up grants the engine reported (pending patch 0054).
  private(set) var storageAccessRefusals: [(site: String, topLevelSite: String, reason: StorageAccessRefusal)] = []
  private(set) var storageAccessGrantSignals: [(site: String, topLevelSite: String)] = []
  func browser(_ browser: any BrowserHandle, storageAccessRefusedFor site: String, on topLevelSite: String,
               reason: StorageAccessRefusal) {
    storageAccessRefusals.append((site, topLevelSite, reason))
    record("storageAccessRefused \(site) on \(topLevelSite) \(reason)")
  }
  func browser(_ browser: any BrowserHandle, storageAccessGrantedTo site: String, on topLevelSite: String) {
    storageAccessGrantSignals.append((site, topLevelSite))
    record("storageAccessGranted \(site) on \(topLevelSite)")
  }

  func browser(_ browser: any BrowserHandle, requestsPermission request: any PermissionRequest) {
    permissionLog.append("permission \(request.kinds.map(\.rawValue).sorted())")
    record("permission \(request.kinds) \(request.origin?.absoluteString ?? "")")
    if let permissionHandler { permissionHandler(request) } else { request.respond(.deny, remember: false) }
  }

  func browser(_ browser: any BrowserHandle, requestsMediaCapture request: any MediaCaptureRequest) {
    permissionLog.append("media \(request.kinds.map(\.rawValue).sorted())")
    record("media \(request.kinds) \(request.origin?.absoluteString ?? "")")
    if let mediaHandler { mediaHandler(request) } else { request.respond(allowed: [], remember: false) }
  }

  func browser(_ browser: any BrowserHandle, requestsHTTPAuth request: any HTTPAuthRequest) {
    record("auth realm=\(request.realm)")
    if let authHandler { authHandler(request) } else { request.respond(username: nil, password: nil) }
  }

  func browser(_ browser: any BrowserHandle, requestsCertificateDecision request: any CertificateErrorRequest) {
    record("cert \(request.errorDescription)")
    if let certHandler { certHandler(request) } else { request.respond(proceed: false) }
  }

  func browser(_ browser: any BrowserHandle, requestsClientCertificate request: any ClientCertificateRequest) {
    request.respond(selectedIndex: nil)
  }

  func browser(_ browser: any BrowserHandle, requestsFileChooser request: any FileChooserRequest) {
    record("file chooser \(request.mode)")
    if let fileHandler { fileHandler(request); return }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = request.mode == .openMultiple
    panel.canChooseDirectories = request.mode == .openFolder
    panel.canChooseFiles = request.mode != .openFolder
    panel.beginSheetModal(for: browser.view.window ?? window) { r in
      MainActor.assumeIsolated { request.respond(urls: r == .OK ? panel.urls : nil) }
    }
  }

  func browser(_ browser: any BrowserHandle, requestsExternalProtocol request: any ExternalProtocolRequest) {
    record("external \(request.url.absoluteString)")
    if let externalHandler { externalHandler(request) } else { request.respond(open: false, remember: false) }
  }

  func browser(_ browser: any BrowserHandle, requestsActivation reason: ActivationReason) {
    record("activation \(browser.id) \(reason)")
    activationRequests.append((browser.id, reason))
    if let t = tab(for: browser), t.popupWindow == nil { selectTab(t) }
  }

  func browser(_ browser: any BrowserHandle, didHoverLink url: URL?) {
    hoveredLinks.append(url)
  }

  func browser(_ browser: any BrowserHandle, renderProcessTerminated reason: String) {
    record("renderProcessTerminated \(browser.id) \(reason)")
    onEvent?("crash:\(reason)", browser)
  }

  func browser(_ browser: any BrowserHandle, requestsJSDialog request: any JSDialogRequest) -> Bool {
    record("dialog \(request.kind) \(request.message)")
    if let dialogHandler { return dialogHandler(request) }
    request.respond(accept: true, text: request.defaultPrompt)
    return true
  }

  func browser(_ browser: any BrowserHandle, findResult: FindResult) {
    findResults[browser.id] = findResult
  }

  func browser(_ browser: any BrowserHandle, handleKeyEvent event: NSEvent, isPreDispatch: Bool) -> Bool {
    keyHandler?(event, isPreDispatch) ?? false
  }

  func browser(_ browser: any BrowserHandle, didChangeFocus focused: Bool) {
    record("focus \(browser.id) \(focused)")
  }

  func browser(_ browser: any BrowserHandle, contextMenuActionsFor context: ContextMenuContext) -> [ContextMenuAction] {
    contextActions
  }

  func browser(_ browser: any BrowserHandle, didSelectContextMenuAction id: String, context: ContextMenuContext) {
    record("contextAction \(id)")
  }

  func browser(_ browser: any BrowserHandle, didReceiveScriptMessage name: String, body: String, origin: URL?, isMainFrame: Bool) {
    scriptMessages.append((browser.id, name, body, origin, isMainFrame))
    onEvent?("msg:\(name)", browser)
  }

  // MARK: BrowserEngineDelegate

  func engine(_ engine: any BrowserEngine, destinationFor suggestedFilename: String, mimeType: String) -> URL? {
    downloadDirectory  // a directory URL: the engine picks a de-duplicated "name (n).ext" inside it
  }

  func engine(_ engine: any BrowserEngine, didStartDownload item: any DownloadItem) {
    downloads[item.id] = item
    downloadEvents.append("start \(item.suggestedFilename)")
    record("download start \(item.suggestedFilename) -> \(item.destination?.path ?? "")")
  }

  func engine(_ engine: any BrowserEngine, downloadDidUpdate item: any DownloadItem) {
    downloads[item.id] = item
    switch item.state {
    case .completed: downloadEvents.append("complete \(item.suggestedFilename)")
    case .cancelled: downloadEvents.append("canceled \(item.suggestedFilename)")
    case .failed: downloadEvents.append("failed \(item.suggestedFilename)")
    default: break
    }
  }

  func engine(_ engine: any BrowserEngine, didCreateUnparentedBrowser browser: any BrowserHandle, disposition: OpenDisposition) {
    record("unparented \(browser.id)")
    lastUnparentedDisposition = disposition
    unparented.append(browser)
    adopt(browser, select: true)
  }
}
