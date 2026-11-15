import AppKit
import DewCore

/// Peek, the pages' questions and pop-ups are drawn in a layer of their own
/// (`ModalLayerHost`), so a change in a modal doesn't lay out the whole shell. The same Peek as before: Esc and a click
/// beside it close it, the first click after it closed reaches the page, an assistive app reads its page and buttons, a
/// prompt() card takes the keys. `DEW_PEEK_IN_ROOT=1` (or `DEW_DROP_FRAMES_ALWAYS=1` and the switches below it, the
/// ladder) keeps the layer in the root as before: run both arms. Counters are a provisional diagnostic, never a
/// score: the root's bodies and layout passes and the layer's own layout passes per step.
extension UISuites {
  func addModalLayerHostTests(_ s: E2ESuite) {
    s.test("modal layer: Peek opens and closes in its own layer; Esc and a click beside close it, the next click reaches the page, VoiceOver reads it, prompt() takes the keys",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let inRoot = AppState.peekInRoot
      ctx.log(inRoot ? "DEW_PEEK_IN_ROOT=1 (or a later switch of the ladder): the modals are drawn in the root"
                     : "own layer: the modals are drawn in ModalLayerHost")
      let content = try ctx.unwrap(w.contentView, "the window's content view")
      ctx.expect((ModalLayerHostingView.find(in: content) != nil) == !inRoot,
                 inRoot ? "no modal layer of its own in the root arm" : "the modal layer has its own hosting view")

      let t = try await ctx.workspace(d, "Modal layer", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.locked = true
      tab.lockedURL = tab.url
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        tab.locked = false
        if case .popup(let handle, _)? = app.modals.current { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
        while app.modals.current != nil { app.modals.dismiss() }
      }
      system.env.setMappingMode(.modern)
      // Every mouse-down the page gets (the first click after a Peek closes must be one of them).
      _ = try await ctx.js(b, "(window.__downs = 0, document.addEventListener('mousedown', () => { window.__downs++ }, true), true)")

      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }
      @MainActor func counts() -> (bodies: Int, layouts: Int, hostLayouts: Int) {
        (RootView.bodies, SidebarCellCounters.rootLayouts, ModalLayerHostingView.layouts)
      }
      @MainActor func report(_ step: String, since start: (bodies: Int, layouts: Int, hostLayouts: Int)) -> (bodies: Int, layouts: Int, hostLayouts: Int) {
        let now = counts()
        let delta = (bodies: now.bodies - start.bodies, layouts: now.layouts - start.layouts, hostLayouts: now.hostLayouts - start.hostLayouts)
        ctx.metric("modal_layer.\(step).root_bodies", Double(delta.bodies), unit: "count")
        ctx.metric("modal_layer.\(step).root_layouts", Double(delta.layouts), unit: "count")
        ctx.metric("modal_layer.\(step).layer_layouts", Double(delta.hostLayouts), unit: "count")
        ctx.log("\(step) (\(inRoot ? "in the root" : "own layer")): \(delta.bodies) root bodies, \(delta.layouts) root layouts, "
                + "\(delta.hostLayouts) modal layer layouts")
        return delta
      }
      @MainActor func open(_ step: String) async throws -> any BrowserHandle {
        // A Peek just closed: the page grows back first, else the link isn't where it's clicked yet.
        try await ctx.waitUntil("\(step): the page is whole", timeout: 3) { whole() }
        await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
        try await ctx.waitUntil("\(step): Peek shows", timeout: 6) { peek() != nil }
        let p = try ctx.unwrap(peek(), "peek")
        try await ctx.waitUntil("\(step): its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
        try await ctx.waitUntil("\(step): its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: w) != nil }
        try await ctx.waitUntil("\(step): it opened like an eye", timeout: 3) { p.view.superview?.layer?.mask == nil }
        return p
      }

      // 1. Open: the eye's spring runs in the layer; the root lays out the cards shrinking behind it.
      try await ctx.waitUntil("the page is whole", timeout: 3) { whole() }
      await ctx.sleep(0.5)
      var start = counts()
      let first = try await open("open")
      await ctx.sleep(0.6)   // the buttons' slide and the cards' shrink settle
      let opened = report("open", since: start)
      if !inRoot {
        ctx.expect(opened.hostLayouts >= 1, "the Peek is laid out in its own layer", "\(opened.hostLayouts) layer layouts")
      }
      ctx.capture(w, "modal-layer-peek-open")

      // 2. At rest, a change in the Peek only (its find bar): in its own layer, the root doesn't re-render.
      let find = try ctx.unwrap(app.runtime.peekFind(for: first), "the Peek's find")
      start = counts()
      await E2EInput.press("f", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘F: the Peek is finding", timeout: 3) { find.isFinding }
      try await ctx.waitUntil("⌘F: its field has the keyboard", timeout: 3) {
        (w.firstResponder as? NSTextView).map { ($0.delegate as? NSTextField) != nil } ?? false
      }
      await ctx.sleep(0.4)   // the bar's 0.2 s slide
      let finding = report("find_bar", since: start)
      if !inRoot {
        ctx.expect(finding.bodies == 0, "the Peek's find bar doesn't re-render the root", "\(finding.bodies) root bodies")
        ctx.expect(finding.hostLayouts >= 1, "the find bar is laid out in the modal layer", "\(finding.hostLayouts) layer layouts")
      }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc: the Peek's bar closes", timeout: 3) { !find.isFinding }
      await ctx.sleep(0.3)
      ctx.expect(peek() != nil, "Esc in the find field: the Peek stays")

      // 3. Esc closes it; the first click after reaches the page.
      start = counts()
      let downs = try await ctx.js(b, "window.__downs").int ?? -1
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes the Peek", timeout: 3) { peek() == nil && app.modals.current == nil }
      let pageRect = b.view.convert(b.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: pageRect.minX + 24, y: pageRect.minY + 24), in: w)
      try await ctx.waitUntil("the first click after the Peek closed reaches the page", timeout: 3) {
        (try? await ctx.js(b, "window.__downs").int) == downs + 1
      }
      await ctx.sleep(0.5)   // the cards grow back
      _ = report("close_esc", since: start)

      // 4. A click beside it closes it, no "Close pop-up?".
      let again = try await open("click beside")
      let shown = again.view.convert(again.view.bounds, to: nil)
      start = counts()
      await E2EInput.click(at: NSPoint(x: shown.minX - 14, y: shown.midY), in: w)
      try await ctx.waitUntil("a click beside closes the Peek", timeout: 3) { peek() == nil && app.modals.current == nil }
      await ctx.sleep(0.5)
      _ = report("close_click_beside", since: start)

      // 5. An assistive app (VoiceOver) reads the Peek's buttons and its page.
      let read = try await open("VoiceOver")
      let card = w.convertToScreen(read.view.convert(read.view.bounds, to: nil))
      try await ctx.waitUntil("an assistive app finds the Peek's close button", timeout: 5) { Self.axHasIdentifier("peek.close") }
      try await ctx.waitUntil("an assistive app reads the Peek's page", timeout: 8) {
        Self.axWebAreaReads("Child page", inScreenRect: card)
      }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes the Peek (VoiceOver step)", timeout: 3) { peek() == nil }

      // 6. A page's prompt() card in the same layer takes the keys from the page.
      try await ctx.waitUntil("the page is whole (prompt)", timeout: 3) { whole() }
      tab.locked = false
      b.focusContent()
      _ = try await ctx.js(b, "setTimeout(function () { var a = prompt('Name?', ''); document.title = 'Answered ' + a; }, 0), true")
      try await ctx.waitUntil("prompt()'s card shows", timeout: 10) {
        if case .jsDialog? = app.modals.current { return true } else { return false }
      }
      await ctx.sleep(0.5)
      await E2EInput.type("dew\n", in: w)
      try await ctx.waitUntil("the page got the answer", timeout: 10) { tab.title == "Answered dew" }
    }
  }

  /// Whether this app's accessibility tree, as an assistive app reads it (`AXUIElementCreateApplication`), holds an
  /// element with accessibility identifier `identifier`.
  @MainActor static func axHasIdentifier(_ identifier: String) -> Bool {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func find(_ e: AXUIElement, _ depth: Int) -> Bool {
      guard depth < 80 else { return false }
      if attr(e, kAXIdentifierAttribute) as? String == identifier { return true }
      return ((attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).contains { find($0, depth + 1) }
    }
    return find(AXUIElementCreateApplication(getpid()), 0)
  }

  /// Whether an `AXWebArea` centred in `rect` (screen coordinates, AppKit's bottom-left origin) holds a text reading
  /// `text`, as an assistive app reads this app's tree (`AXUIElementCreateApplication`).
  @MainActor static func axWebAreaReads(_ text: String, inScreenRect rect: CGRect) -> Bool {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    // AX frames are top-left, from the primary screen's top.
    let primary = NSScreen.screens.first?.frame.height ?? 0
    let target = CGRect(x: rect.minX, y: primary - rect.maxY, width: rect.width, height: rect.height)
    func frame(_ e: AXUIElement) -> CGRect? {
      guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute),
            CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
      var origin = CGPoint.zero, size = CGSize.zero
      // swiftlint:disable:next force_cast
      AXValueGetValue(p as! AXValue, .cgPoint, &origin)
      // swiftlint:disable:next force_cast
      AXValueGetValue(s as! AXValue, .cgSize, &size)
      return CGRect(origin: origin, size: size)
    }
    var visited = 0
    func reads(_ e: AXUIElement, _ depth: Int) -> Bool {
      visited += 1
      guard depth < 60, visited < 20_000 else { return false }
      for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
        if let s = attr(e, key) as? String, s.contains(text) { return true }
      }
      return children(e).contains { reads($0, depth + 1) }
    }
    func find(_ e: AXUIElement, _ depth: Int) -> Bool {
      visited += 1
      guard depth < 80, visited < 20_000 else { return false }
      if attr(e, kAXRoleAttribute) as? String == "AXWebArea", let f = frame(e), target.contains(CGPoint(x: f.midX, y: f.midY)) {
        return reads(e, 0)
      }
      return children(e).contains { find($0, depth + 1) }
    }
    return find(AXUIElementCreateApplication(getpid()), 0)
  }
}
