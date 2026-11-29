#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The first real click into a page right after a reload, after closing the command bar and after a modal
/// goes away must reach the page and focus the clicked input — a single click, no harness retry. (Visible bug:
/// the click landed on the root NSHostingView and a second click was needed.) Each case clicks at several delays after
/// the trigger, like a fast and a slow user, and logs what AppKit would hit-test at the input (the view the window
/// delivers the mouse-down to) so a regression names the view that swallowed the click.
extension UISuites {
  func addFirstClickTests(_ s: E2ESuite) {
    let req: Set<E2ERequirement> = [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]
    /// Delays (s) between the trigger (page ready / modal gone from the model) and the click.
    let delays: [TimeInterval] = [0, 0.03, 0.08, 0.15, 0.3]

    s.test("first click: after a reload (⌘R) one click focuses the page's input", timeout: 120, requires: req) { ctx in
      let (w, br) = try await ctx.firstClickPage()
      for (i, delay) in delays.enumerated() {
        try await ctx.blurPage(br)
        _ = try await ctx.js(br, "(window.__beforeReload = true)")
        await E2EInput.press("r", modifiers: .command, in: w)
        try await ctx.waitForJS(br, "!window.__beforeReload && window.__ready === true && !!document.getElementById('text')", timeout: 15, poll: 0.01)
        await ctx.sleep(delay)
        try await ctx.expectFirstClickFocuses(br, w, "#text", "reload #\(i + 1), click \(Int(delay * 1000)) ms after the page was ready")
      }
      // The reported sequence (cmd suite, passwords): a command modal closed with ⏎, ⌘R at once, click when ready.
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      for i in 1...3 {
        try await ctx.blurPage(br)
        system.env.modals.present(.modalAlert(ModalContent(title: "First click", text: "E2E", buttons: [
          ModalButton(title: "OK", style: .mainAction) { system.env.modals.dismiss() },
        ]), large: false))
        try await ctx.waitUntil("alert shown", timeout: 3) { c.e2ePresentedModalID == "modalAlert" }
        await ctx.sleep(0.3)
        _ = try await ctx.js(br, "(window.__beforeReload = true)")
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("alert closed", timeout: 3, poll: 0.005) { c.e2ePresentedModalID == nil }
        await E2EInput.press("r", modifiers: .command, in: w)
        try await ctx.waitForJS(br, "!window.__beforeReload && window.__ready === true && !!document.getElementById('text')", timeout: 15, poll: 0.01)
        try await ctx.expectFirstClickFocuses(br, w, "#text", "alert ⏎ + reload #\(i), click as soon as the page was ready")
      }
    }

    s.test("first click: after closing the command bar (Esc) one click focuses the page's input", timeout: 120, requires: req) { ctx in
      let (w, br) = try await ctx.firstClickPage()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      for (i, delay) in delays.enumerated() {
        try await ctx.blurPage(br)
        await E2EInput.press(.space, in: w)
        try await ctx.waitUntil("command bar open", timeout: 3) { c.e2eIsCommandBarOpen }
        await ctx.sleep(0.25)
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("command bar closed", timeout: 3, poll: 0.005) { c.e2ePresentedModalID == nil }
        // The page has the keyboard back with no click: the bar's field lets go of it after the close
        // (`NavigableNSTextField.leave`), and the page then takes it, so keys typed next reach the page.
        if i == 0, NSApp.isActive, w.isKeyWindow {
          try await ctx.waitUntil("the page has the keyboard again after Esc", timeout: 0.5) {
            (w.firstResponder as? NSView)?.isDescendant(of: br.view) == true
          }
        }
        await ctx.sleep(delay)
        try await ctx.expectFirstClickFocuses(br, w, "#text", "command bar #\(i + 1), click \(Int(delay * 1000)) ms after it closed")
      }
    }

    s.test("first click: after a modal goes away (alert Esc, page alert ⏎, ⌘Q notice) one click focuses the page's input", timeout: 150, requires: req) { ctx in
      let (w, br) = try await ctx.firstClickPage()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let d = try ctx.unwrap(E2EDrivers.shell, "shell driver")
      for (i, delay) in delays.enumerated() {
        // Command-system alert, closed with Esc.
        try await ctx.blurPage(br)
        system.env.modals.present(.modalAlert(ModalContent(title: "First click", text: "E2E", buttons: [
          ModalButton(title: "OK", style: .cancelAction) { system.env.modals.dismiss() },
        ]), large: false))
        try await ctx.waitUntil("alert shown", timeout: 3) { c.e2ePresentedModalID == "modalAlert" }
        await ctx.sleep(0.3)
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("alert closed", timeout: 3, poll: 0.005) { c.e2ePresentedModalID == nil }
        await ctx.sleep(delay)
        try await ctx.expectFirstClickFocuses(br, w, "#text", "command alert #\(i + 1), click \(Int(delay * 1000)) ms after Esc closed it")

        // The page's own alert() (the window's modal layer), accepted with ⏎.
        try await ctx.blurPage(br)
        _ = try await ctx.js(br, "(setTimeout(function () { alert('first click'); }, 0), true)")
        try await ctx.waitUntil("page alert shown", timeout: 5) { d.e2ePresentedModalIDs().contains { $0.hasPrefix("js.") } }
        await ctx.sleep(0.3)
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("page alert closed", timeout: 3, poll: 0.005) { !d.e2ePresentedModalIDs().contains { $0.hasPrefix("js.") } }
        await ctx.sleep(delay)
        try await ctx.expectFirstClickFocuses(br, w, "#text", "page alert #\(i + 1), click \(Int(delay * 1000)) ms after ⏎ closed it")
      }
      // "Quitting Dew?" after a single ⌘Q dismisses itself after 1 s.
      try await ctx.blurPage(br)
      await E2EInput.press("q", modifiers: .command, in: w)
      try await ctx.waitUntil("quit notice shown", timeout: 2) { d.e2ePresentedModalIDs().contains { $0.contains("Quitting") } }
      try await ctx.waitUntil("quit notice gone", timeout: 3, poll: 0.005) { !d.e2ePresentedModalIDs().contains { $0.contains("Quitting") } }
      try await ctx.expectFirstClickFocuses(br, w, "#text", "quit notice, click right after it went away")
    }

    // Dew Agent's panel header (`.buttonStyle(.basic)` buttons; the AppKit app's `TwinBasicButton` and `TwinDewAgentBackButton`):
    // Dew Agent's panel buttons run on a click while Dew's window isn't key (Private/).
    s.addTests(at: "firstClick.dewAgent")

    // The sidebar's New Page row (today's a SwiftUI `Button`; the AppKit app's `TwinCreatePageRow`, its words a `TwinLabel`):
    // a click on its words while Dew's window isn't key adds the page. A stock label answers yes to the first click and
    // hands the press to its row, so a label kit that answered for its container instead would turn these words dead.
    s.test("first click: the sidebar's New Page words add a page on a click while Dew's window isn't key",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      // A loaded page, not a fresh New Page (the row stands aside for one).
      let t = try await ctx.workspace(d, "NewPageFirstClick", tree: [("a", [])], urls: [try ctx.fixture("/tab")])
      try await ctx.clickRow(d, w, t["a"])
      let decoy = ctx.keyDecoy(for: w)
      // The row has no E2E frame tag: its button found by identifier through the accessibility API (the pill;
      // foreground, as accessibility lists no other windows), clicked in its words ("New" just after the ＋ column).
      var found: NSRect?
      try await ctx.waitUntil("New Page on screen", timeout: 5) {
        found = Self.axFrame(identifier: "sidebar.newPage", in: w)
        return found != nil
      }
      let pill = try ctx.unwrap(found, "New Page's frame")
      let words = NSPoint(x: pill.minX + Metrics.tabContentInset + 25 + 12, y: pill.midY)
      let before = app.currentWorkspace?.tabs.count ?? 0
      try await ctx.unkey(w, decoy, before: "New Page")
      ctx.log("New Page words at \(words): hit \(ctx.hitViewName(w, words)), its answer \(ctx.hitView(w, words)?.acceptsFirstMouse(for: nil) ?? false)")
      await E2EInput.click(at: words, in: w)
      try await ctx.waitUntil("New Page's words added a page on the first click", timeout: 3) {
        (app.currentWorkspace?.tabs.count ?? 0) > before
      }
    }

    // Tap areas do nothing with the click that brings Dew's window forward (AppKit's no to the first click): the
    // Settings sheet's dim (closes the sheet) and a Settings search result's words (jumps to it); Dew Agent's in Private/.
    // The next click, with the window key, acts.
    s.test("first click: tap areas (the Settings sheet's dim, a search result's words) wait for Dew's window to be key",
           timeout: 150, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let decoy = ctx.keyDecoy(for: w)
      @MainActor func tap(_ area: String, at point: NSPoint, acted: @escaping @MainActor () -> Bool) async throws {
        try await ctx.unkey(w, decoy, before: area)
        ctx.log("tap first click \(area) at \(point): hit \(ctx.hitViewName(w, point)), its answer \(ctx.hitView(w, point)?.acceptsFirstMouse(for: nil) ?? false)")
        await E2EInput.click(at: point, in: w)
        let acts = await ctx.poll(timeout: 1.0, interval: 0.05) { acted() }
        ctx.expect(!acts, "\(area): the click into Dew's window while it isn't key does nothing, as today's `.onTapGesture`")
        // A synthetic click AppKit keeps for activation doesn't bring an inactive app forward: done here, as the real one would.
        try await ctx.env.ensureForeground(w)
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("Dew's window key after \(area)'s first click", timeout: 3) { w.isKeyWindow }
        await ctx.sleep(0.3)
        await E2EInput.click(at: point, in: w)
        try await ctx.waitUntil("\(area): the next click acts", timeout: 3) { acted() }
      }

      // The Settings sheet's dim, beside the sheet.
      let px = try await PixelSettings(ctx)
      // The window's size and Settings back for the next spec even when this one fails before `finish()` (first, so last).
      ctx.onCleanup { px.finish() }
      if await px.open(.agentAccess, waitFor: "preferences.sheet.dim"), let dim = UIAnchors.frame("preferences.sheet.dim", in: w) {
        await ctx.sleep(0.6)
        try await tap("settings dim", at: NSPoint(x: dim.minX + 12, y: dim.midY)) { UIAnchors.frame("preferences.sheet.dim", in: w) == nil }
      }
      // A Settings search result's words (Theme, for "dark"): the row's label, or a point on the row where it has none.
      px.env.modals.dismiss()
      await ctx.sleep(0.3)
      try await ctx.env.ensureForeground(w)
      px.env.modals.present(.accountPreferences(nil))
      try await ctx.waitUntil("Settings with its search field", timeout: 4) { E2EViewFrames.frame("preferences.search", in: w) != nil }
      await ctx.sleep(0.5)
      await E2EInput.type("dark", in: w)
      let resultID = "preferences.search.result.settings.theme"
      try await ctx.waitUntil("Theme is a result", timeout: 3) { E2EViewFrames.frame(resultID, in: w) != nil }
      await ctx.sleep(0.4)
      let result = try ctx.unwrap(E2EViewFrames.frame(resultID, in: w), "Theme's result")
      let rowView = ctx.hitView(w, NSPoint(x: result.minX + 60, y: result.midY))
      let words = rowView?.subviews.compactMap { $0 as? NSTextField }.first { !$0.stringValue.isEmpty }
        .map { $0.convert(NSPoint(x: min(20, $0.bounds.midX), y: $0.bounds.midY), to: nil) }
        ?? NSPoint(x: result.minX + 60, y: result.midY)
      try await tap("search result words", at: words) { E2EViewFrames.frame("preferences.search.page", in: w) == nil }
      SettingsJump.clear()
      px.finish()
    }
  }
}

extension UISuites {
  /// The window frame (bottom-left origin, as `E2EInput` takes points) of the element with accessibility identifier
  /// `identifier` in this app's tree as an assistive app reads it (foreground: accessibility lists no other windows).
  @MainActor static func axFrame(identifier: String, in window: NSWindow) -> NSRect? {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
      guard depth < 80 else { return nil }
      if attr(e, kAXIdentifierAttribute) as? String == identifier { return e }
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        if let hit = find(child, depth + 1) { return hit }
      }
      return nil
    }
    guard let e = find(AXUIElementCreateApplication(getpid()), 0),
          let p = attr(e, kAXPositionAttribute), let z = attr(e, kAXSizeAttribute) else { return nil }
    var origin = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(z as! AXValue, .cgSize, &size) else { return nil }
    // Accessibility's screen points run from the main screen's top-left, y down.
    let mainHeight = NSScreen.screens.first?.frame.height ?? 0
    let screen = NSRect(x: origin.x, y: mainHeight - origin.y - size.height, width: size.width, height: size.height)
    return window.convertFromScreen(screen)
  }
}

extension E2EContext {
  /// Another window of the app's, to hold key while a click lands in `w` (`unkey`); ordered out at cleanup.
  func keyDecoy(for w: NSWindow) -> NSWindow {
    let decoy = NSWindow(contentRect: NSRect(x: w.frame.minX, y: w.frame.minY, width: 60, height: 40), styleMask: [.titled],
                         backing: .buffered, defer: false)
    decoy.isReleasedWhenClosed = false
    onCleanup { decoy.orderOut(nil) }
    return decoy
  }

  /// `w` not key before a click on `what`: Dew put behind when it's in front, `decoy` made key under `w` if `w` still is.
  func unkey(_ w: NSWindow, _ decoy: NSWindow, before what: String) async throws {
    if NSApp.isActive { await ActivationWatch.putBehind() }
    if w.isKeyWindow {
      decoy.makeKey()
      decoy.order(.below, relativeTo: w.windowNumber)
    }
    try await waitUntil("Dew's window isn't key before \(what)'s click", timeout: 3) { !w.isKeyWindow }
  }

  /// The view AppKit delivers a mouse-down at `point` (window coordinates) to.
  func hitView(_ window: NSWindow, _ point: NSPoint) -> NSView? { window.contentView?.superview?.hitTest(point) }
}

extension E2EContext {
  /// A fresh workspace showing the editable fixture, displayed and ready, with the main window key.
  fileprivate func firstClickPage() async throws -> (NSWindow, any BrowserHandle) {
    let (d, w) = try await shell()
    let t = try await workspace(d, "FirstClick", tree: [("a", [])], urls: [try fixture("/focus/editable.html")])
    try await clickRow(d, w, t["a"])
    let br = try await readyBrowser(d, w, t["a"])
    return (w, br)
  }

  /// Nothing focused in the page (so Space opens the command bar and the click has something to change).
  fileprivate func blurPage(_ br: any BrowserHandle) async throws {
    _ = try await js(br, "(document.activeElement && document.activeElement.blur(), true)")
    try await waitUntil("page input blurred", timeout: 4) { !br.state.isEditableFocused }
    await sleep(0.1)
  }

  /// The class of the view AppKit delivers a mouse-down at `point` (window coordinates) to.
  func hitViewName(_ window: NSWindow, _ point: NSPoint) -> String {
    guard let frameView = window.contentView?.superview, let v = frameView.hitTest(point) else { return "nil" }
    return String(NSStringFromClass(type(of: v)).prefix(60))
  }

  /// One real click on `selector` (an input); asserts the page saw the mouse-down and the input took focus — no retry.
  fileprivate func expectFirstClickFocuses(_ br: any BrowserHandle, _ w: NSWindow, _ selector: String, _ label: String) async throws {
    let p = try await windowPoint(for: selector, handle: br)
    let hit = hitViewName(w, p)
    let before = (try? await js(br, "window.__last_mousedown ? window.__last_mousedown.t : -1"))?.double ?? -1
    await E2EInput.click(at: p, in: w)
    let id = String(selector.dropFirst())
    let focused = await poll(timeout: 1.0, interval: 0.02) {
      (try? await self.js(br, "document.activeElement && document.activeElement.id").string) == id
    }
    let seen = ((try? await js(br, "window.__last_mousedown ? window.__last_mousedown.t : -1"))?.double ?? -1) > before
    log("\(label): hit \(hit), page mousedown \(seen), focused \(focused), first responder \(w.firstResponder.map { String(NSStringFromClass(type(of: $0)).prefix(40)) } ?? "nil")")
    expect(seen && focused, "\(label): the first click reached the page and focused \(selector)", "hit \(hit), mousedown \(seen), focused \(focused)")
  }
}
