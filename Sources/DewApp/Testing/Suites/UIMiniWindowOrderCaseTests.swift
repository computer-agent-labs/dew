#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// More of a mini-window opened from another app (`UIMiniWindowOrderTests`): two displays, an app-modal panel up, keys
/// typed as it opens reaching its page, a link that launches Dew, and closing it. Finder's window stands for the other
/// app's; the window server's order is read every 1 ms from before the link (`WindowOrderSampler`).
extension UISuites {
  func addMiniWindowOrderCaseTests(_ s: E2ESuite) {
    let needs: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]
    let name = "mini-window: one opened from another app comes forward alone"
    s.test("\(name): two displays (1x and 2x both ways) with Finder's window over the main window or on the link's display",
           timeout: 240, requires: needs) { ctx in try await OrderCase.make(ctx).twoDisplays() }
    s.test("\(name): an app-modal alert or open panel up: the link's mini-window opens in front with the keyboard while it stays up",
           timeout: 180, requires: needs) { ctx in try await OrderCase.make(ctx).modalPanel() }
    s.test("\(name): keys typed as it opens reach its page once it can take them (each once and in order; posted and real keys; a page that never loads gets them after the wait; Escape typed then doesn't wait; an agent's keys to the main window reach that window's page)",
           timeout: 240, requires: needs) { ctx in try await OrderCase.make(ctx).keysReachPage() }
    s.test("\(name): closing it gives the keyboard back to the app the link came from (the close light, ⌘W and its ✓, a page already open kept where it was), and for an open page picked in ⌥⌘N's bar; not a command closing it (a pinned one freed), a pop-out from a Dew window or Open in on a page already open",
           timeout: 180, requires: needs) { ctx in try await OrderCase.make(ctx).closeGoesBack() }
    s.test("\(name): a click on Dew's notification about its page's question brings that mini-window forward alone with the question's banner",
           timeout: 120, requires: needs) { ctx in try await OrderCase.make(ctx).notificationPage() }
    s.test("\(name): a link that launches Dew: the main window comes up behind the other app's window and never in front of it; closing the mini-window goes back to that app; ⌘-Tab brings every window forward",
           timeout: 240, requires: needs) { ctx in try await OrderCase.make(ctx).coldLaunch() }
  }
}

@MainActor final class OrderCase {
  let ctx: E2EContext
  let d: any E2EShellDriving
  let w: NSWindow
  let app: AppState
  let finder: NSRunningApplication
  let folder: URL
  let primary: NSScreen
  let sampler = WindowOrderSampler()
  let own = ProcessInfo.processInfo.processIdentifier
  let dew = Bundle.main.bundleURL.path
  var minis: [NSWindow] = []
  var extra: [Int: String] = [:]
  var t0 = ProcessInfo.processInfo.systemUptime
  var notes: [String] = []
  var standIns = 0
  var onStandIn: (() -> Void)?
  var modalAlert: NSAlert?
  var modalPanel: NSOpenPanel?
  var modalDone = false
  private var tokens: [NSObjectProtocol] = []

  init(ctx: E2EContext, d: any E2EShellDriving, w: NSWindow, app: AppState, finder: NSRunningApplication, folder: URL, primary: NSScreen) {
    self.ctx = ctx
    self.d = d
    self.w = w
    self.app = app
    self.finder = finder
    self.folder = folder
    self.primary = primary
  }

  static func make(_ ctx: E2EContext) async throws -> OrderCase {
    let (d, w) = try await ctx.shell()
    let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
    let app = try ctx.unwrap(delegate.appState, "app state")
    // Finder isn't always running on a test Mac: started as a person's Mac has it.
    if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty {
      try UISuites.launchServicesOpen(["-g", "-b", "com.apple.finder"])
      _ = await ctx.poll(timeout: 15) { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty }
      _ = await ctx.poll(timeout: 2) { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.isFinishedLaunching == true }
    }
    let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
    let primary = try ctx.unwrap(NSScreen.screens.first, "primary display")
    if OpenInWorkspaceUseCase.externalLinkPlan(for: try ctx.fixture("/theme/blue.html"), in: app.library).closePopOut {
      try ctx.skip("this profile opens links from other apps in the main window")
    }
    // Real keys and ⌘-Tab: posted to the window server; Finder's window moved through Accessibility.
    guard CGPreflightPostEventAccess() else { try ctx.envBlocked("no event-posting access: real keys and ⌘-Tab needed") }
    guard AXIsProcessTrusted() else { try ctx.envBlocked("no Accessibility access: Finder's window is moved through it") }
    // Finder's window: a folder only this test has.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Dew order \(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let c = OrderCase(ctx: ctx, d: d, w: w, app: app, finder: finder, folder: folder, primary: primary)
    let frame = w.frame, pointer = NSEvent.mouseLocation
    ctx.onCleanup {
      _ = c.sampler.stop()
      c.stopWatching()
      ActivationStandIn.onShowForTests = nil
      LinkSourceDisplay.windowsForTests = nil
      try? FileManager.default.removeItem(at: folder)
      w.setFrame(frame, display: true)
      c.warp(to: pointer)
      NSApp.activate()
      w.makeKeyAndOrderFront(nil)
    }
    LinkSourceDisplay.windowsForTests = []
    c.watch()
    ctx.log("displays: " + NSScreen.screens.map { "\($0.localizedName) \($0.frame) @\($0.backingScaleFactor)x" }.joined(separator: "; "))
    return c
  }

  // MARK: Watching

  func watch() {
    let center = NotificationCenter.default
    tokens.append(center.addObserver(forName: NSApplication.willBecomeActiveNotification, object: nil, queue: .main) { [unowned self] _ in
      MainActor.assumeIsolated {
        let event = NSApp.currentEvent
        let bits = event.map { $0.type == .appKitDefined && $0.subtype == .applicationActivated ? String(format: "data2 0x%lx", $0.data2) : "event type \($0.type.rawValue)" } ?? "no event"
        self.note("willBecomeActive: \(bits) → \(DewActivation.of(event)), stand-in \(ActivationStandIn.isUp)")
      }
    })
    for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
      tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [unowned self] _ in
        MainActor.assumeIsolated { self.note(name.rawValue.replacingOccurrences(of: "NSApplication", with: "").replacingOccurrences(of: "Notification", with: "")) }
      })
    }
    tokens.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [unowned self] notification in
      nonisolated(unsafe) let object = notification.object
      MainActor.assumeIsolated { if let window = object as? NSWindow { self.note("key: \(self.name(window.windowNumber))") } }
    })
    ActivationStandIn.onShowForTests = { [unowned self] in
      self.standIns += 1
      self.note("stand-in up")
      self.onStandIn?()
    }
  }

  func stopWatching() {
    for token in tokens { NotificationCenter.default.removeObserver(token) }
    tokens = []
  }

  func name(_ number: Int, pid: pid_t? = nil) -> String {
    if number == w.windowNumber { return "main" }
    if let at = minis.firstIndex(where: { $0.windowNumber == number }) { return minis.count == 1 ? "mini" : "mini\(at + 1)" }
    if number == ActivationStandIn.windowForTests?.windowNumber { return "stand-in" }
    if let named = extra[number] { return named }
    if let pid, pid == finder.processIdentifier { return "Finder" }
    if let pid, pid != own { return "pid \(pid)#\(number)" }
    return "Dew#\(number)"
  }

  func note(_ text: String) {
    notes.append(String(format: "+%.1f ms %@", (ProcessInfo.processInfo.systemUptime - t0) * 1000, text))
  }

  func begin() {
    notes = []
    standIns = 0
    t0 = ProcessInfo.processInfo.systemUptime
    sampler.start()
  }

  @discardableResult
  func finish(_ label: String) -> [WindowOrderSampler.Sample] {
    let samples = sampler.stop()
    ctx.log("\(label) events: \(notes.joined(separator: "; "))")
    for sample in samples {
      ctx.log(String(format: "order[%@] +%.1f ms %@", label, sample.ms, sample.windows.prefix(8).map { name($0.number, pid: $0.pid) }.joined(separator: " > ")))
    }
    return samples
  }

  func order() -> [String] { WindowOrderSampler.showing().prefix(8).map { name($0.number, pid: $0.pid) } }

  /// When window `number` was in front of Finder's front window: from, to (ms; nil: still at the end).
  func overFinder(_ samples: [WindowOrderSampler.Sample], _ number: Int) -> [(from: Double, to: Double?)] {
    var stretches: [(from: Double, to: Double?)] = []
    for sample in samples {
      let finderAt = sample.windows.firstIndex { $0.pid == finder.processIdentifier }
      let ownAt = sample.windows.firstIndex { $0.number == number }
      let over = finderAt != nil && ownAt != nil && ownAt! < finderAt!
      if over, stretches.last.map({ $0.to != nil }) ?? true { stretches.append((sample.ms, nil)) }
      if !over, let last = stretches.last, last.to == nil { stretches[stretches.count - 1].to = sample.ms }
    }
    return stretches
  }

  func describe(_ stretches: [(from: Double, to: Double?)]) -> String {
    stretches.isEmpty ? "never" : stretches.map { String(format: "%.0f–%@ ms", $0.from, $0.to.map { String(format: "%.0f", $0) } ?? "end") }.joined(separator: ", ")
  }

  func warp(to point: NSPoint) { E2ERealInput.warp(CGPoint(x: point.x, y: primary.frame.maxY - point.y)) }

  /// The main window key (unless `activate` is false), then Finder in front with the folder's window.
  func finderInFront(_ label: String, activate: Bool = true) async throws {
    if activate {
      NSApp.activate()
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("Dew in front, the main window key (\(label))", timeout: 5) { NSApp.isActive && self.w.isKeyWindow }
    }
    try UISuites.launchServicesOpen(["-a", "Finder", folder.path])
    try await ctx.waitUntil("Finder in front (\(label))", timeout: 8) {
      !NSApp.isActive && NSWorkspace.shared.frontmostApplication == self.finder && self.finderFrame() != nil
    }
    try await ctx.waitUntilSteady("Finder's window settled (\(label))", timeout: 3) { self.finderFrame() }
  }

  /// Whether window `number` (the main window by default) is in front of Finder's front window now.
  func overFinderNow(_ number: Int? = nil) -> Bool {
    let now = WindowOrderSampler.showing()
    guard let finderAt = now.firstIndex(where: { $0.pid == finder.processIdentifier }),
          let at = now.firstIndex(where: { $0.number == (number ?? w.windowNumber) }) else { return false }
    return at < finderAt
  }

  /// `window` done opening: its frame steady and its layers at rest.
  func settled(_ label: String, _ window: NSWindow) async throws {
    try await ctx.waitUntilSteady("\(label): the mini-window at rest", timeout: 3) {
      window.contentView.flatMap { UISuites.layersAtRest(in: $0) ? window.frame : nil }
    }
  }

  /// Finder's front window (AppKit coordinates).
  func finderFrame() -> NSRect? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for info in list where info[kCGWindowOwnerPID as String] as? pid_t == finder.processIdentifier && (info[kCGWindowLayer as String] as? Int) == 0 {
      if let bounds = info[kCGWindowBounds as String], let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary) {
        return NSRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
      }
    }
    return nil
  }

  /// Moves Finder's folder window to `rect` (AppKit coordinates), through Accessibility.
  func moveFinderWindow(to rect: NSRect) {
    let axApp = AXUIElementCreateApplication(finder.processIdentifier)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success, let windows = value as? [AXUIElement] else { return }
    for window in windows {
      var title: CFTypeRef?
      AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
      guard (title as? String) == folder.lastPathComponent else { continue }
      var origin = CGPoint(x: rect.minX, y: primary.frame.maxY - rect.maxY), size = rect.size
      for _ in 0..<2 {
        if let position = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) }
        if let extent = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent) }
      }
      return
    }
  }

  /// Opens `url` with `open`, waits for its mini-window: the window and its page.
  func openMini(_ label: String, _ url: URL, open: () async throws -> Void) async throws -> (NSWindow, BrowserTab) {
    try await open()
    try await ctx.waitUntil("\(label): its mini-window opens", timeout: 8) { self.app.effects.miniWindowTabs.contains { $0.url == url } }
    let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "\(label): its page")
    let app = self.app
    ctx.onCleanup { if app.library.allTabs.contains(where: { $0 === tab }) { app.actions.removeTab(tab, canUndo: false) } }
    let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "\(label): its mini-window")
    ctx.env.registerOwnWindow(mini)
    minis.append(mini)
    for child in mini.childWindows ?? [] { extra[child.windowNumber] = "mini's child" }
    return (mini, tab)
  }

  func close(_ label: String, _ tab: BrowserTab) async throws {
    app.actions.removeTab(tab, canUndo: false)
    try await ctx.waitUntil("\(label): its mini-window closes", timeout: 3) { self.d.e2eMiniWindow(tabID: tab.id.uuidString) == nil }
    minis = []
  }

  func link(_ tag: String, path: String = "/theme/blue.html") throws -> URL {
    try ctx.fixture(path, ["via": "order-\(tag)-\(UUID().uuidString.prefix(6))"])
  }

  /// A real key (down and up), through the window server.
  func hid(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
      event?.flags = flags
      E2ERealInput.post(event)
    }
  }

  /// A real ⌘-Tab: to the app used before the one in front.
  func commandTab() async {
    let source = CGEventSource(stateID: .hidSystemState)
    func key(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
      let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
      event?.flags = flags
      E2ERealInput.post(event)
    }
    // Real key timing: macOS's app switcher needs ⌘ held before Tab, and Tab up before ⌘ up.
    key(0x37, true, .maskCommand)
    await ctx.sleep(0.08)
    key(0x30, true, .maskCommand)
    await ctx.sleep(0.05)
    key(0x30, false, .maskCommand)
    await ctx.sleep(0.15)
    key(0x37, false, [])
  }

  // MARK: Two displays

  /// The report's case on both kinds of display, each way: the main window on one behind Finder's, the link on the other.
  func twoDisplays() async throws {
    let oneX = NSScreen.screens.first { $0.backingScaleFactor < 2 }
    var twoX = NSScreen.screens.first { $0.backingScaleFactor >= 2 }
    if twoX == nil, let made = E2EVirtualDisplay(width: 3200, height: 2000, name: "Dew E2E order 2x", hiDPI: true) {
      ctx.onCleanup {
        made.remove()
        _ = await self.ctx.poll(timeout: 5) { made.screen == nil }
      }
      _ = await ctx.poll(timeout: 5) { made.screen != nil }
      twoX = made.screen
    }
    guard let one = oneX, let two = twoX, !MiniWindowRegistry.isOn(one, two) else {
      try ctx.envBlocked("needs a 1x and a 2x display (macOS made no virtual one)")
    }
    ctx.log("1x: \(one.localizedName) \(one.frame); 2x: \(two.localizedName) \(two.frame)")
    for (label, mainOn, miniOn, finderOnMini) in [("main 1x, link on 2x, Finder over main", one, two, false), ("main 2x, link on 1x, Finder over main", two, one, false),
                                                  ("main 1x, link on 2x, Finder on the link's display", one, two, true),
                                                  ("main 2x, link on 1x, Finder on the link's display", two, one, true)] {
      NSApp.activate()
      w.setFrame(mainOn.visibleFrame.insetBy(dx: 80, dy: 60), display: true)
      try await ctx.waitUntil("\(label): the main window on its display", timeout: 3) { self.w.screen.map { MiniWindowRegistry.isOn(mainOn, $0) } ?? false }
      try await finderInFront(label)
      let target = finderOnMini ? miniOn.visibleFrame : w.frame
      moveFinderWindow(to: NSRect(x: (target.midX - 350).rounded(), y: (target.midY - 250).rounded(), width: 700, height: 500))
      func finderOn() -> NSScreen? {
        let finderAt = finderFrame()
        return NSScreen.screens.first { $0.frame.contains(NSPoint(x: finderAt?.midX ?? -1, y: finderAt?.midY ?? -1)) }
      }
      let wanted = finderOnMini ? miniOn : mainOn
      _ = await ctx.poll(timeout: 3) { finderOn().map { MiniWindowRegistry.isOn(wanted, $0) } ?? false }
      try await ctx.waitUntilSteady("\(label): Finder's window moved", timeout: 3) { self.finderFrame() }
      try ctx.require(finderOn().map { MiniWindowRegistry.isOn(wanted, $0) } ?? false, "\(label): Finder's window on its display")
      warp(to: NSPoint(x: miniOn.frame.midX, y: miniOn.frame.midY))
      try await ctx.waitUntil("\(label): the pointer on the link's display", timeout: 3) { NSMouseInRect(NSEvent.mouseLocation, miniOn.frame, false) }
      begin()
      let url = try link("display")
      let (mini, tab) = try await openMini(label, url) { try UISuites.launchServicesOpen(["-a", dew, url.absoluteString]) }
      _ = await ctx.poll(timeout: 1.5) { self.overFinderNow() }
      let samples = finish(label)
      let shown = overFinder(samples, w.windowNumber)
      ctx.expect(shown.isEmpty, "\(label): the main window never goes in front of Finder's window (1 ms sampling)", describe(shown))
      let now = order()
      ctx.expect(NSApp.isActive && mini.isKeyWindow && now.first == "mini", "\(label): the mini-window in front with the keyboard", now.joined(separator: " > "))
      ctx.expect(mini.screen.map { MiniWindowRegistry.isOn(miniOn, $0) } ?? false, "\(label): the mini-window on the link's display", mini.screen?.localizedName ?? "none")
      ctx.expect(w.screen.map { MiniWindowRegistry.isOn(mainOn, $0) } ?? false, "\(label): the main window stays on its display", w.screen?.localizedName ?? "none")
      ctx.expect(!ActivationStandIn.isUp, "\(label): the stand-in is gone")
      try await close(label, tab)
    }
  }

  // MARK: An app-modal panel

  /// Dew active with an alert or an open panel up (app-modal), Finder brought forward over it, then a link: the
  /// mini-window opens over Finder's window with the keyboard, the panel still up above it.
  func modalPanel() async throws {
    for kind in ["alert", "open panel"] {
      NSApp.activate()
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("\(kind): Dew in front", timeout: 5) { NSApp.isActive && self.w.isKeyWindow }
      modalDone = false
      if kind == "alert" {
        let alert = NSAlert()
        alert.messageText = "Dew order test alert"
        modalAlert = alert
      } else {
        modalPanel = NSOpenPanel()
      }
      // From a run loop block, not a main-queue one: inside a main-queue block the nested run loop never drains the main
      // queue, and this test (the main actor's jobs) would stop until the modal ends.
      RunLoop.main.perform(inModes: [.default]) { [unowned self] in
        MainActor.assumeIsolated {
          // However this test goes, the modal ends within 20 s.
          let guardTimer = Timer(timeInterval: 20, repeats: false) { _ in MainActor.assumeIsolated { if NSApp.modalWindow != nil { NSApp.abortModal() } } }
          RunLoop.main.add(guardTimer, forMode: .common)
          if let alert = self.modalAlert { _ = alert.runModal() } else if let panel = self.modalPanel { _ = panel.runModal() }
          guardTimer.invalidate()
          self.modalDone = true
        }
      }
      try await ctx.waitUntil("\(kind): app-modal", timeout: 10) { NSApp.modalWindow != nil }
      try await ctx.waitUntilSteady("\(kind): shown", timeout: 5) { NSApp.modalWindow.flatMap { $0.isVisible ? $0.frame : nil } }
      if let modal = NSApp.modalWindow { extra[modal.windowNumber] = kind }
      try await finderInFront(kind, activate: false)
      let url = try link("modal")
      begin()
      try UISuites.launchServicesOpen(["-a", dew, url.absoluteString])
      let opened = await ctx.poll(timeout: 4) { self.app.effects.miniWindowTabs.contains { $0.url == url } }
      if let tab = app.effects.miniWindowTabs.first(where: { $0.url == url }), let mini = d.e2eMiniWindow(tabID: tab.id.uuidString) { minis.append(mini) }
      _ = await ctx.poll(timeout: 1.5) { self.overFinderNow() }
      let samples = finish(kind)
      let mini = minis.first
      let now = order()
      let modalUp = NSApp.modalWindow != nil
      // The person ends the panel.
      if let alert = modalAlert { alert.window.orderOut(nil); NSApp.abortModal() }
      if let panel = modalPanel { panel.cancel(nil) }
      _ = await ctx.poll(timeout: 5) { self.modalDone }
      modalAlert = nil
      modalPanel = nil
      ctx.expect(overFinder(samples, w.windowNumber).isEmpty, "\(kind): the main window never goes in front of Finder's window (1 ms sampling)", describe(overFinder(samples, w.windowNumber)))
      ctx.expect(opened && modalUp && mini?.isKeyWindow == true && now.first == "mini",
                 "\(kind): with the panel still up, the link's mini-window opens in front of every normal window with the keyboard",
                 "opened \(opened), panel up \(modalUp), key \(NSApp.keyWindow.map { name($0.windowNumber) } ?? "none"), \(now.joined(separator: " > "))")
      ctx.expect(!ActivationStandIn.isUp, "\(kind): the stand-in is gone")
      if let tab = app.effects.miniWindowTabs.first(where: { $0.url == url }) { try await close(kind, tab) }
      minis = []
      _ = await ctx.poll(timeout: 0.5) { !NSApp.windows.contains { $0.isVisible && self.extra[$0.windowNumber] == kind } }
    }
  }

  // MARK: Keys reach the page

  /// Keys typed as the link opens, while the window standing in for the activation has the keyboard and before the page
  /// is in: they reach the page (its document's `keydown`), once each and in order, none to the main window. Posted
  /// (addressed to the main window, as macOS addresses keys typed that fast) and real (through the window server). A page
  /// that never loads: they go to the mini-window after `ActivationStandIn.pageWait`, not held for ever. An agent typing
  /// meanwhile into a page in the main window: its keys reach that page, not the stand-in that has the keyboard.
  func keysReachPage() async throws {
    let log = OrderCaseKeys()
    // Pointer action: none — the test watches which window keys reach
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      nonisolated(unsafe) let event = event
      MainActor.assumeIsolated { log.keys.append((event.charactersIgnoringModifiers ?? "", NSApp.keyWindow?.windowNumber ?? 0, ProcessInfo.processInfo.systemUptime)) }
      return event
    }
    ctx.onCleanup { if let monitor { NSEvent.removeMonitor(monitor) } }
    func posted(_ key: Character) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = E2EInput.keyEvent(type, key: .character(key)!, modifiers: [], in: w) { WindowInput.dispatch(event, via: .post) }
      }
    }
    func agents(_ key: Character) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = E2EInput.keyEvent(type, key: .character(key)!, modifiers: [], in: w) { WindowInput.asDew { WindowInput.dispatch(event, via: .post) } }
      }
    }
    func escape() {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = E2EInput.keyEvent(type, key: .escape, modifiers: [], in: w) { WindowInput.dispatch(event, via: .post) }
      }
    }
    let esc = "\u{1b}"
    // `keys`: what reaches the mini-window, in order. `shortcut`: Escape is among them: nothing waits for the page.
    let rounds: [(label: String, path: String, query: [String: String], type: @MainActor () -> Void, loads: Bool, agent: Bool, keys: [String])] = [
      ("posted keys", "/focus/autofocus.html", [:], { posted("x"); posted("z") }, true, false, ["x", "z"]),
      ("real keys", "/focus/autofocus.html", [:], { [unowned self] in self.hid(7); self.hid(6) }, true, false, ["x", "z"]),
      ("a page that never loads", "/slow", ["ms": "8000"], { posted("x"); posted("z") }, false, false, ["x", "z"]),
      ("Escape typed as it opens, a page that never loads", "/slow", ["ms": "8000"], { posted("x"); escape() }, false, false, ["x", esc]),
      ("an agent typing in the main window's page meanwhile", "/focus/autofocus.html", [:], { posted("x"); agents("d"); agents("e"); agents("w"); posted("z") }, true, true, ["x", "z"]),
    ]
    for round in rounds {
      // The agent's round: a page in the main window, its field focused, that the agent types into (d, e, w, sent to the
      // main window as the person's x and z are typed): its keys reach that page, not the mini-window's, and aren't held.
      var mainPage: (any BrowserHandle)?
      if round.agent {
        let previewMode = app.library.linkPreviewMode
        app.library.linkPreviewMode = .never
        let inMain = try link("agent-main", path: "/focus/autofocus.html")
        try await finderInFront("\(round.label): a page in the main window")
        try UISuites.launchServicesOpen(["-a", dew, inMain.absoluteString])
        try await ctx.waitUntil("\(round.label): the page opens in the main window", timeout: 8) { self.app.focusedTab?.url == inMain }
        app.library.linkPreviewMode = previewMode
        let tab = try ctx.unwrap(app.focusedTab, "\(round.label): the main window's page")
        let app = self.app
        ctx.onCleanup { if app.library.allTabs.contains(where: { $0 === tab }) { app.actions.removeTab(tab, canUndo: false) } }
        let handle = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "\(round.label): the main window's page")
        mainPage = handle
        _ = try await ctx.waitForJS(handle, "document.readyState === 'complete'", timeout: 10)
        _ = try await ctx.js(handle, "(document.getElementById('search').focus(), document.getElementById('search').value = '', window.__result && (window.__result.keys = []), true)")
      }
      let agentsBefore = ActivationStandIn.agentKeysPassedOn
      try await finderInFront(round.label)
      log.keys = []
      let sentBefore = ActivationStandIn.keysSentOn
      var standInGone: TimeInterval?
      var waited = false
      onStandIn = { [unowned self] in
        self.onStandIn = nil
        self.note("typing")
        round.type()
      }
      begin()
      let url = try ctx.fixture(round.path, round.query.merging(["via": "order-keys-\(UUID().uuidString.prefix(6))"]) { a, _ in a })
      let (mini, tab) = try await openMini(round.label, url) { try UISuites.launchServicesOpen(["-a", dew, url.absoluteString]) }
      // When the stand-in goes, and whether the keys then wait for the page.
      _ = await ctx.poll(timeout: 2, interval: 0.002) {
        if !ActivationStandIn.isUp, standInGone == nil { standInGone = ProcessInfo.processInfo.systemUptime }
        if ActivationStandIn.waitsForPage { waited = true }
        return standInGone != nil && (waited || ActivationStandIn.keysSentOn > sentBefore)
      }
      let typedTo = ActivationStandIn.keysSentOn
      let shortcut = round.keys.contains(esc)
      _ = await ctx.poll(timeout: ActivationStandIn.pageWait + 1.5) { log.keys.filter { round.keys.contains($0.key) }.count >= round.keys.count && !ActivationStandIn.waitsForPage }
      _ = await ctx.poll(timeout: 0.5) { log.keys.filter { round.keys.contains($0.key) }.count > round.keys.count }
      onStandIn = nil
      finish(round.label)
      let theirs = log.keys.filter { round.keys.contains($0.key) }
      let after = theirs.first.map { at in standInGone.map { (at.at - $0) * 1000 } ?? -1 } ?? -1
      var page = "not read"
      var pageKeys: [String]?
      if round.loads, let handle = d.e2eBrowser(tabID: tab.id.uuidString) {
        let value = (try? await ctx.js(handle, "JSON.stringify({keys: (window.__result || {}).keys || null, value: document.getElementById('search').value, active: document.activeElement && (document.activeElement.id || document.activeElement.tagName), sinceLoaded: Date.now() - performance.timing.domContentLoadedEventEnd})")) ?? .null
        page = value.string ?? "\(value)"
        pageKeys = (try? JSONSerialization.jsonObject(with: Data(page.utf8)) as? [String: Any])?["keys"] as? [String]
      }
      ctx.log(String(format: "%@: keys %@, the first %.0f ms after the stand-in went; waited for the page %@; sent on %d (%d by the stand-in's end); the page: %@", round.label,
                     theirs.map { "\($0.key)→\($0.window == mini.windowNumber ? "mini" : $0.window == w.windowNumber ? "main" : "#\($0.window)")" }.joined(separator: " "),
                     after, waited ? "yes" : "no", ActivationStandIn.keysSentOn - sentBefore, typedTo - sentBefore, page))
      let named = round.keys.map { $0 == esc ? "Escape" : $0.uppercased() }.joined(separator: " then ")
      ctx.expect(theirs.map(\.key) == round.keys && theirs.allSatisfy { $0.window == mini.windowNumber },
                 "\(round.label): \(named) reach the mini-window, once each, none elsewhere",
                 theirs.map { "\($0.key)→\($0.window == mini.windowNumber ? "mini" : "#\($0.window)")" }.joined(separator: " "))
      if shortcut {
        // A shortcut typed while the stand-in has the keyboard: they all go on as it goes, not after the page's wait.
        // (Sent as it goes: up to a poll's interval before it's seen gone.)
        ctx.expect(!waited && after > -100 && after < 1000, "\(round.label): they go on as the stand-in goes, without waiting for the page",
                   String(format: "waited %@, the first %.0f ms after", waited ? "yes" : "no", after))
      } else {
        ctx.expect(waited, "\(round.label): the keys wait for its page")
      }
      if shortcut {
        // Checked above.
      } else if round.loads {
        ctx.expect(pageKeys == ["x", "z"], "\(round.label): the page gets X then Z, once each", page)
      } else {
        ctx.expect(after >= ActivationStandIn.pageWait * 1000 - 100 && after < (ActivationStandIn.pageWait + 1) * 1000,
                   "\(round.label): they go on after \(ActivationStandIn.pageWait) s, not held for ever", String(format: "%.0f ms", after))
      }
      if let mainPage {
        let value = (try? await ctx.js(mainPage, "JSON.stringify({keys: (window.__result || {}).keys || null, value: document.getElementById('search').value})")) ?? .null
        let text = value.string ?? "\(value)"
        let keys = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["keys"] as? [String]
        ctx.log("\(round.label): the main window's page after: \(text); the agent's key events passed straight to it: \(ActivationStandIn.agentKeysPassedOn - agentsBefore)")
        ctx.expect(keys == ["d", "e", "w"], "\(round.label): the agent's D, E, W reach the main window's page, once each and in order", text)
        ctx.expect(!(pageKeys ?? []).contains { ["d", "e", "w"].contains($0) }, "\(round.label): none of the agent's keys reaches the mini-window's page", page)
      }
      ctx.expect(!ActivationStandIn.waitsForPage && !ActivationStandIn.isUp, "\(round.label): nothing held after")
      try await close(round.label, tab)
    }
  }

  // MARK: Closing it

  /// A link's mini-window over Finder's, closed by the person (its close light, ⌘W, a click on its ✓, on a new page and
  /// on one already open where the link went): Finder is the app in front again, with the keyboard, and the main window,
  /// behind Finder's window, never comes in front of it on the way. Done on the page already open keeps it where it was,
  /// and the main window stays on the workspace it showed.
  func closeGoesBack() async throws {
    let alreadyOpen = "its ✓ on a page already open"
    for label in ["the close light", "⌘W", "its ✓", alreadyOpen] {
      // After the first, Finder is in front already: macOS doesn't let Dew make itself active then.
      try await finderInFront(label, activate: label == "the close light")
      let url = try link("close")
      let shownBefore = app.currentWorkspace
      var kept: BrowserTab?
      if label == alreadyOpen {
        let plan = OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library)
        let target = plan.targetWorkspace ?? app.actions.workspaceForLoosePages()
        kept = try ctx.unwrap(app.actions.createTab(in: target, url: url, switchToTab: false), "\(label): the page already open")
      }
      let (mini, tab) = try await openMini(label, url) { try UISuites.launchServicesOpen(["-a", dew, url.absoluteString]) }
      try await ctx.waitUntil("\(label): the mini-window in front with the keyboard", timeout: 5) { NSApp.isActive && mini.isKeyWindow && !ActivationStandIn.isUp }
      try await settled(label, mini)
      ctx.log("\(label) before: \(order().joined(separator: " > "))")
      begin()
      if label == "⌘W" {
        hid(13, .maskCommand)
      } else if label == "its ✓" || label == alreadyOpen {
        // A real click on Done, as ⌘W marks the page done (or keeps the page already open): the same way back as its
        // close light.
        if let kept { try ctx.require(tab === kept && app.effects.miniWindows.showsAlreadyOpenPage(tab), "\(label): it previews the page already open") }
        try await E2EWindowHelpers.click(ctx, "miniWindow.done.\(tab.id.uuidString)", in: mini)
      } else {
        app.effects.closeMiniWindow(tab)
      }
      try await ctx.waitUntil("\(label): the mini-window closes", timeout: 3) { self.d.e2eMiniWindow(tabID: tab.id.uuidString) == nil }
      let back = await ctx.poll(timeout: 3) { !NSApp.isActive && NSWorkspace.shared.frontmostApplication == self.finder }
      _ = await ctx.poll(timeout: 1) { self.overFinderNow() }
      let samples = finish(label)
      minis = []
      let shown = overFinder(samples, w.windowNumber)
      ctx.expect(back, "\(label): Finder is the app in front again", "front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"), Dew active \(NSApp.isActive)")
      ctx.expect(shown.isEmpty, "\(label): the main window never goes in front of Finder's window (1 ms sampling)", describe(shown))
      if let kept {
        ctx.expect(!kept.liveState.pendingDeletion && app.library.allTabs.contains { $0 === kept }, "\(label): the page is kept, not marked done")
        ctx.expect(app.currentWorkspace === shownBefore, "\(label): the main window stays on the workspace it showed",
                   "\(shownBefore?.title ?? "none") → \(app.currentWorkspace?.title ?? "none")")
      }
      if app.library.allTabs.contains(where: { $0 === tab }) { app.actions.removeTab(tab, canUndo: false) }
    }
    try await closeStaysInDew()
  }

  /// Dew stays the app in front: a command or script closing a link's page (`dew tab close`) isn't the person leaving it,
  /// and on a pinned page it frees the page (its window closes, the page stays pinned and unloaded); a pop-out from a
  /// Dew window, brought in front of Finder's,
  /// closing leaves the keyboard to Dew's window behind it. An open page picked in ⌥⌘N's bar, though, goes back to Finder,
  /// as a link does. "Open in" › another workspace (its ⌄ list) on a link's page already open: the page stays where it
  /// was and a copy shows in the main window, key, with Finder never in front on the way, and keys typed then reach Dew.
  func closeStaysInDew() async throws {
    let popOut = "a pop-out from a Dew window", barPick = "an open page picked in ⌥⌘N's bar"
    let pinnedFreed = "a command closing a pinned page", openInKept = "Open in another workspace on a page already open"
    for label in [pinnedFreed, "a command closing it", popOut, barPick, openInKept] {
      // The first after `closeGoesBack`, and Open in after the bar's pick: Finder is in front already, and macOS doesn't let Dew
      // make itself active then.
      try await finderInFront(label, activate: label != pinnedFreed && label != openInKept)
      let opened: (NSWindow, BrowserTab)
      if label == popOut || label == barPick {
        let previewMode = app.library.linkPreviewMode
        app.library.linkPreviewMode = .never
        let url = try link("made")
        try UISuites.launchServicesOpen(["-a", dew, url.absoluteString])
        try await ctx.waitUntil("\(label): the page opens in the main window", timeout: 8) { self.app.focusedTab?.url == url }
        app.library.linkPreviewMode = previewMode
        let page = try ctx.unwrap(app.focusedTab, "\(label): the page")
        try await finderInFront(label)
        opened = try await openMini(label, url) {
          if label == barPick {
            self.app.effects.openInMiniWindow(page)
          } else {
            // Popped out (as its menu's Open in mini-window), then brought in front of Finder's window.
            self.app.effects.openMiniWindows(for: [page])
            self.app.effects.miniWindows.bringForward(tabID: page.id)
          }
        }
      } else if label == openInKept {
        let url = try link("open-in")
        let plan = OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library)
        let home = plan.targetWorkspace ?? app.actions.workspaceForLoosePages()
        let kept = try ctx.unwrap(app.actions.createTab(in: home, url: url, switchToTab: false), "\(label): the page already open")
        opened = try await openMini(label, url) { try UISuites.launchServicesOpen(["-a", dew, url.absoluteString]) }
        try ctx.require(opened.1 === kept && app.effects.miniWindows.showsAlreadyOpenPage(kept), "\(label): it previews the page already open")
      } else {
        let url = try link("stays")
        opened = try await openMini(label, url) { try UISuites.launchServicesOpen(["-a", dew, url.absoluteString]) }
      }
      let (mini, tab) = opened
      try await ctx.waitUntil("\(label): the mini-window in front with the keyboard", timeout: 5) { NSApp.isActive && mini.isKeyWindow && !ActivationStandIn.isUp }
      try await settled(label, mini)
      ctx.log("\(label) before: \(order().joined(separator: " > "))")
      switch label {
      case pinnedFreed:
        // As a link reusing a pinned page shows it here: the lock itself.
        // Its keys close the mini-window as its close light does (`closeGoesBack`); a command frees it.
        tab.pinned = true
        try ctx.require(tab.pinned, "\(label): the page is pinned")
        app.closeTab(tab.id, source: .commandLine, stackUndo: false, userInitiated: true, canUndo: true)
      case "a command closing it":
        app.closeTab(tab.id, source: .commandLine, stackUndo: false, userInitiated: true, canUndo: true)
      case openInKept:
        try await openIn(label, mini, tab)
      default:
        app.effects.closeMiniWindow(tab)
      }
      let left = await ctx.poll(timeout: 1.5) { !NSApp.isActive || NSWorkspace.shared.frontmostApplication == self.finder }
      let open = d.e2eMiniWindow(tabID: tab.id.uuidString) != nil
      let modals = app.commandSystem?.env.modals
      ctx.log("\(label) after: Dew active \(NSApp.isActive), mini-window open \(open), a question up \(modals?.modal != nil), key \(NSApp.keyWindow.map { name($0.windowNumber) } ?? "none"), \(order().joined(separator: " > "))")
      if label == barPick {
        ctx.expect(left, "\(label): Finder is the app in front again", "front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
      } else {
        ctx.expect(!left, "\(label): Dew stays the app in front", "front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
      }
      if label == pinnedFreed {
        ctx.expect(!open, "\(label): the mini-window closes")
        ctx.expect(modals?.modal == nil, "\(label): no question")
        ctx.expect(!tab.liveState.pendingDeletion && tab.pinned && app.library.allTabs.contains { $0 === tab },
                   "\(label): the page stays, pinned")
        let freed = await ctx.poll(timeout: 3) { self.app.runtime.browser(for: tab) == nil }
        ctx.expect(freed, "\(label): the page is unloaded")
        tab.pinned = false
      } else {
        ctx.expect(!open, "\(label): the mini-window closes")
      }
      if label == openInKept {
        let copy = app.focusedTab
        ctx.expect(copy !== tab && copy?.url == tab.url && copy?.workspace === openInTarget && w.isKeyWindow,
                   "\(label): the copy shows in the main window, key", "\(copy?.workspace?.title ?? "none"), main window key \(w.isKeyWindow)")
        ctx.expect(tab.workspace !== openInTarget && !tab.liveState.pendingDeletion, "\(label): the page stays where it was")
        // A real key (F13, which nothing in Dew or the page acts on): it comes to the main window.
        var keys = 0
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [w] e in
          MainActor.assumeIsolated { if e.window === w { keys += 1 } }
          return e
        }
        hid(105)
        let typed = await ctx.poll(timeout: 1.5) { keys > 0 }
        if let monitor { NSEvent.removeMonitor(monitor) }
        ctx.expect(typed, "\(label): keys typed then reach Dew's main window",
                   "front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"), key \(NSApp.keyWindow.map { name($0.windowNumber) } ?? "none")")
        if let copy, copy !== tab { app.actions.removeTab(copy, canUndo: false) }
      }
      minis = []
      if app.library.allTabs.contains(where: { $0 === tab }) { app.actions.removeTab(tab, canUndo: false) }
    }
  }

  /// The workspace "Open in" picks (`openIn`), made once.
  private var openInTarget: Workspace? { app.library.workspaces.first { $0.title == Self.openInTitle } }
  private static let openInTitle = "E2E Open in target"

  /// "Open in" › `openInTarget` on `mini`, as the person does it: ⌄, then its row, clicked.
  func openIn(_ label: String, _ mini: NSWindow, _ tab: BrowserTab) async throws {
    if openInTarget == nil {
      let made = app.actions.createWorkspace(title: Self.openInTitle, icon: "", goTo: false)
      let app = self.app
      ctx.onLateCleanup { app.actions.deleteWorkspace(made, undoable: false, userInitiated: false) }
    }
    let target = try ctx.unwrap(openInTarget, "\(label): the workspace to open it in")
    let list = try ctx.unwrap((mini.windowController as? MiniWindowController)?.workspaceList, "\(label): its ⌄ list")
    try await ctx.waitUntil("\(label): the list is built", timeout: 5) { list.isPrepared }
    try await E2EWindowHelpers.click(ctx, "miniWindow.openIn.list.\(tab.id.uuidString)", in: mini)
    try await ctx.waitUntil("\(label): the list shows", timeout: 3) { list.phase == .shown }
    let window = try ctx.unwrap(list.window, "\(label): the list's window")
    ctx.env.registerOwnWindow(window)
    func rows(in view: NSView) -> [WorkspaceList.Row] { view.subviews.flatMap { ($0 as? WorkspaceList.Row).map { [$0] } ?? rows(in: $0) } }
    let row = try ctx.unwrap(rows(in: try ctx.unwrap(window.contentView, "\(label): the list's view")).first { $0.workspaceID == target.id },
                             "\(label): the row of \(target.title ?? "the workspace")")
    row.scrollToVisible(row.bounds)
    let at = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
    await E2EInput.hover(to: at, in: window)
    await E2EInput.click(at: at, in: window)
  }

  // MARK: A notification's click

  /// A click on one of Dew's notifications about a page (a question's: `AgentNotifications`) while Finder is in front:
  /// macOS hands Dew the click (a plain activation, Dew's own), and Dew shows the page (`AgentPresence.showPage`, run
  /// here as the click runs it). A page open in a mini-window: that mini-window comes forward with the keyboard and its
  /// question's banner, the main window never in front of Finder's window, and Done there answers it. Not a page in the main window: run without the click, macOS refuses
  /// Dew's own activation (`NSApp.activate()`), which the click allows.
  func notificationPage() async throws {
    let showPage = try ctx.unwrap(AgentPresence.shared.showPage, "the notification click's hook")
    try await finderInFront("mini-window's page")
    let url = try link("note")
    let (mini, tab) = try await openMini("mini-window's page", url) { try UISuites.launchServicesOpen(["-a", dew, url.absoluteString]) }
    // The question the notification is about, put while Finder is in front.
    let presence = AgentPresence.shared
    let questionID = UUID()
    let asking = Task { @MainActor in
      await presence.ask(tabID: tab.id, message: "Sign in, then press Done", key: .agent("e2e-order"), label: "E2E Agent", color: nil,
                         allowsReply: false, questionID: questionID, timeout: 60)
    }
    ctx.onCleanup { presence.resolve(questionID, .withdrawn); asking.cancel() }
    try await ctx.waitUntil("mini-window's page: its question is up", timeout: 5) { presence.question(on: tab.id)?.id == questionID }
    // Its answer surface is the mini-window's banner: on screen (covered by Finder's window counts), so no needs-you card.
    ctx.expect(app.services.needsYou.pageAskOnScreen(tab.id, thread: nil, in: app), "mini-window's page: its question counts as on screen there")
    try await finderInFront("mini-window's page")
    ctx.log("mini-window's page before: \(order().joined(separator: " > "))")
    begin()
    showPage(tab.id)
    let came = await ctx.poll(timeout: 5) { NSApp.isActive && mini.isKeyWindow }
    _ = await ctx.poll(timeout: 1) { self.overFinderNow() }
    let samples = finish("mini-window's page")
    let shown = overFinder(samples, w.windowNumber)
    ctx.expect(came && overFinder(samples, mini.windowNumber).count > 0, "mini-window's page: its mini-window comes in front of Finder's with the keyboard",
               "key \(NSApp.keyWindow.map { name($0.windowNumber) } ?? "none"), now \(order().joined(separator: " > "))")
    ctx.expect(shown.isEmpty, "mini-window's page: the main window never goes in front of Finder's window (1 ms sampling)", describe(shown))
    // The question shows there, and Done there answers it; the mini-window stays.
    let done = E2EViewFrames.frame("agent.question.done", in: mini)
    ctx.expect(done != nil && E2EViewFrames.frame("agent.question", in: w) == nil, "mini-window's page: its question's banner is in the mini-window")
    if let done {
      await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: mini)
      let answered = await ctx.poll(timeout: 3) { presence.question(on: tab.id) == nil }
      ctx.expect(answered && app.services.miniWindows.window(for: tab.id) === mini, "mini-window's page: Done there answers it, the mini-window staying")
    }
    presence.resolve(questionID, .withdrawn)
    _ = await asking.value
    try await close("mini-window's page", tab)
  }

  // MARK: A link that launches Dew

  /// Another Dew (this build, its own profile, past setup: the real launch path, not a test run's) launched by a link
  /// while Finder is in front: its mini-window comes up in front with the keyboard, its main window behind Finder's
  /// window, never in front of it (1 ms sampling from before the launch). Closing the mini-window gives Finder the
  /// keyboard back, the main window still behind. ⌘-Tab brings every window forward. Again with a saved main window.
  func coldLaunch() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-order-cold-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var copy: NSRunningApplication?
    ctx.onCleanup {
      if let copy, !copy.isTerminated {
        copy.terminate()
        _ = await self.ctx.poll(timeout: 8) { copy.isTerminated }
        if !copy.isTerminated { copy.forceTerminate() }
      }
      try? FileManager.default.removeItem(at: root)
    }
    let args = ["--args", "-ApplePersistenceIgnoreState", "YES", "--use-mock-keychain", "--passwords-test-store",
                "--user-data-dir=\(root.appendingPathComponent("profile").path)", "--settings-in-profile", "--dew-api=http://127.0.0.1:9/mock-api",
                "--skip-onboarding", "--skip-intro"]
    func launched() -> NSRunningApplication? {
      NSWorkspace.shared.runningApplications.first { $0.processIdentifier != own && $0.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL }
    }
    /// The launched Dew's windows on screen at the normal level, front to back, with their sizes.
    func windows(_ pid: pid_t) -> [(number: Int, size: CGSize)] {
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
      return list.compactMap { info in
        guard info[kCGWindowOwnerPID as String] as? pid_t == pid, (info[kCGWindowLayer as String] as? Int) == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let number = info[kCGWindowNumber as String] as? Int, let bounds = info[kCGWindowBounds as String],
              let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary) else { return nil }
        return (number, rect.size)
      }
    }
    for (round, label) in ["first launch", "launch with a saved main window"].enumerated() {
      try await finderInFront(label, activate: round == 0)
      let url = try link("cold")
      begin()
      try UISuites.launchServicesOpen(["-n", "-a", dew, url.absoluteString] + args)
      _ = await ctx.poll(timeout: 15) { launched() != nil }
      let started = try ctx.unwrap(launched(), "\(label): the launched Dew")
      copy = started
      let pid = started.processIdentifier
      // Its main window: the one filling the display, once it's up (the mini-window, and its own child windows, are smaller).
      var main: Int?
      _ = await ctx.poll(timeout: 15) {
        main = windows(pid).first { $0.size.width >= 1000 && $0.size.height >= 700 }?.number
        return main != nil
      }
      _ = await ctx.poll(timeout: 1.5) { main.map { self.overFinderNow($0) } ?? false }
      let samples = finish(label)
      let mainNumber = try ctx.unwrap(main, "\(label): the launched Dew's main window")
      extra[mainNumber] = "launched main"
      let shown = overFinder(samples, mainNumber)
      ctx.log("\(label): the launched Dew's windows \(windows(pid).map { "#\($0.number) \(Int($0.size.width))×\(Int($0.size.height))" }); now \(order().joined(separator: " > "))")
      ctx.expect(shown.isEmpty, "\(label): its main window never goes in front of Finder's window (1 ms sampling from before the launch)", describe(shown))
      let now = WindowOrderSampler.showing()
      ctx.expect(started.isActive && now.first.map { $0.pid == pid && $0.number != mainNumber } == true,
                 "\(label): its mini-window in front, the launched Dew active", order().joined(separator: " > "))
      ctx.expect(now.contains { $0.number == mainNumber }, "\(label): its main window is on screen (in Mission Control), behind")
      // The person closes the mini-window (⇧⌘W, Close Window): back to Finder, the main window still behind.
      begin()
      hid(13, [.maskCommand, .maskShift])
      let back = await ctx.poll(timeout: 4) { NSWorkspace.shared.frontmostApplication == self.finder }
      _ = await ctx.poll(timeout: 1) { self.overFinderNow(mainNumber) }
      let closing = finish("\(label): close")
      ctx.expect(back, "\(label): closing the mini-window gives Finder the keyboard back", "front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
      ctx.expect(overFinder(closing, mainNumber).isEmpty, "\(label): its main window still never goes in front of Finder's window", describe(overFinder(closing, mainNumber)))
      if round == 0 {
        // ⌘-Tab back to it: every window comes forward.
        begin()
        await commandTab()
        _ = await ctx.poll(timeout: 4) { started.isActive }
        _ = await ctx.poll(timeout: 1) { self.overFinderNow(mainNumber) }
        finish("\(label): ⌘-Tab")
        let raised = WindowOrderSampler.showing()
        let finderAt = raised.firstIndex { $0.pid == finder.processIdentifier } ?? .max
        ctx.expect(started.isActive && (raised.firstIndex { $0.number == mainNumber } ?? .max) < finderAt,
                   "\(label): ⌘-Tab brings its main window in front of Finder's", order().joined(separator: " > "))
      }
      started.terminate()
      _ = await ctx.poll(timeout: 10) { started.isTerminated }
      if !started.isTerminated { started.forceTerminate() }
      copy = nil
      _ = await ctx.poll(timeout: 1) { launched() == nil }
    }
  }
}

/// Keys a local monitor saw: the key, the key window as it was handled, when.
@MainActor private final class OrderCaseKeys {
  var keys: [(key: String, window: Int, at: TimeInterval)] = []
}
