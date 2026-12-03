
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Peek, the pages' questions and pop-ups are drawn in a layer of their own
/// beside the root (`ModalLayer.install`), so a change in a modal doesn't lay out the whole shell. The same Peek as before: Esc and a click
/// beside it close it, the first click after it closed reaches the page, an assistive app finds its buttons, a prompt()
/// card takes the keys. `DEW_PEEK_IN_ROOT=1` (or `DEW_DROP_FRAMES_ALWAYS=1` and the switches below it, the ladder)
/// keeps the layer in the root as before: run both arms. Counters are a provisional diagnostic, never a
/// score: the root's bodies and layout passes and the layer's own layout passes per step.
extension UISuites {
  func addModalLayerHostTests(_ s: E2ESuite) {
    s.test("modal layer: Peek opens and closes in its own layer; Esc and a click beside close it, the next click reaches the page, VoiceOver finds its buttons, prompt() takes the keys",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let inRoot = AppState.peekInRoot
      ctx.log(inRoot ? "DEW_PEEK_IN_ROOT=1 (or a later switch of the ladder): the modals are drawn in the root"
                     : "own layer: the modals are drawn in their layer beside the root")
      let content = try ctx.unwrap(w.contentView, "the window's content view")
      let frameView = content.superview ?? content
      // Where the layer is: in the root (`expectModalLayerPlaced`, below).
      try Self.expectModalLayerPlaced(ctx, content: content, frameView: frameView, inRoot: inRoot)

      let t = try await ctx.workspace(d, "Modal layer", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        tab.pinned = false
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
        while app.cards.top != nil { app.cards.topList.dismiss() }
      }
      system.env.setMappingMode(.modern)
      // Every mouse-down the page gets (the first click after a Peek closes must be one of them).
      _ = try await ctx.js(b, "(window.__downs = 0, document.addEventListener('mousedown', () => { window.__downs++ }, true), true)")

      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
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
      // The same Peek in an inactive window (another window key): dimmed as before (the dim is over the modal layer).
      let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      other.makeKeyAndOrderFront(nil)
      let resigned = await ctx.poll(timeout: 3) { !app.isKeyWindow }
      await ctx.sleep(0.6)   // the dim's 0.2 s fade
      ctx.log("Peek in an inactive window: inactive \(resigned), Peek still shown \(peek() != nil)")
      ctx.capture(w, "modal-layer-peek-inactive")
      other.orderOut(nil)
      w.makeKeyAndOrderFront(nil)
      _ = await ctx.poll(timeout: 3) { app.isKeyWindow }
      await ctx.sleep(0.4)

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
        Self.expectFindBarInModalLayer(ctx, window: w, layerLayouts: finding.hostLayouts, rootLayouts: finding.layouts)
      }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc: the Peek's bar closes", timeout: 3) { !find.isFinding }
      await ctx.sleep(0.3)
      ctx.expect(peek() != nil, "Esc in the find field: the Peek stays")

      // 2b. While it's open, its page loads again (the Peek's load bar, its title): the root's share of that.
      start = counts()
      // A fixture reload can start and finish between two polls: the new document's own origin time tells it reloaded.
      let origin = try await ctx.js(first, "String(performance.timeOrigin)").string
      _ = try await ctx.js(first, "(setTimeout(() => location.reload(), 0), true)")
      try await ctx.waitUntil("the Peek's page has loaded again", timeout: 10) {
        guard !first.state.isLoading else { return false }
        return (try? await ctx.js(first, "String(performance.timeOrigin)").string).map { $0 != origin } ?? false
      }
      await ctx.sleep(0.5)
      _ = report("peek_load", since: start)

      // 3. Esc closes it; the first click after reaches the page.
      start = counts()
      let downs = try await ctx.js(b, "window.__downs").int ?? -1
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes the Peek", timeout: 3) { peek() == nil && app.cards.top == nil }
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
      try await ctx.waitUntil("a click beside closes the Peek", timeout: 3) { peek() == nil && app.cards.top == nil }
      await ctx.sleep(0.5)
      _ = report("close_click_beside", since: start)

      // 5. An assistive app (VoiceOver) finds the Peek's buttons: the layer's hosting view is in the app's tree. Its
      // page isn't read here: Chromium builds a page's accessibility tree only for a running VoiceOver (or Switch
      // Control), which a test can't start, and an in-process client gets none in either arm. The page is drawn in its
      // own window (the ghost), which neither the root nor the layer holds.
      _ = try await open("VoiceOver")
      for id in ["peek.close", "peek.keep", "peek.popOut"] {
        try await ctx.waitUntil("an assistive app finds \(id)", timeout: 5) { Self.axFindsIdentifier(id) }
      }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes the Peek (VoiceOver step)", timeout: 3) { peek() == nil }

      // 5b. A pop-up with a size (window.open with features), shown as the layer's pop-up card: counts only.
      try await ctx.waitUntil("the page is whole (pop-up)", timeout: 3) { whole() }
      @MainActor func popup() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, !app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      start = counts()
      await E2EInput.click(at: try await ctx.windowPoint(for: "#wopen-features", handle: b), in: w)
      if await ctx.poll(timeout: 6, { popup() != nil }), let handle = popup() {
        _ = await ctx.poll(timeout: 10) { !handle.state.isLoading }
        await ctx.sleep(0.6)
        _ = report("popup", since: start)
        app.runtime.closePopup(handle)
        app.cards.topList.dismissPopup(browserID: handle.id)
        try await ctx.waitUntil("the pop-up card closes", timeout: 3) { app.cards.top == nil }
      } else {
        ctx.log("no pop-up card for window.open with features (\(String(describing: app.cards.top))): no pop-up counts")
      }

      // 6. A page's prompt() card in the same layer takes the keys from the page.
      try await ctx.waitUntil("the page is whole (prompt)", timeout: 3) { whole() }
      tab.pinned = false
      b.focusContent()
      _ = try await ctx.js(b, "setTimeout(function () { var a = prompt('Name?', ''); document.title = 'Answered ' + a; }, 0), true")
      start = counts()
      try await ctx.waitUntil("prompt()'s card shows", timeout: 10) {
        if case .jsDialog? = app.cards.top { return true } else { return false }
      }
      await ctx.sleep(0.5)
      _ = report("prompt_shown", since: start)
      start = counts()
      await E2EInput.type("dew", in: w)
      await ctx.sleep(0.3)
      _ = report("prompt_typing", since: start)
      await E2EInput.type("\n", in: w)
      try await ctx.waitUntil("the page got the answer", timeout: 10) { tab.title == "Answered dew" }
    }
  }

  /// Whether an assistive app finds an element with this identifier in this app's tree (`AXUIElementCreateApplication`;
  /// `UISuites` has its own `axHasIdentifier`).
  @MainActor static func axFindsIdentifier(_ identifier: String) -> Bool {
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
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// UIModalLayerHostTests' placement and find bar checks: the Peek's find bar (`FindBar`) is a view inside the modal
// layer (`ModalLayerHostingView`) that slides in on its own layer in Core Animation (`Peek.updateFind`), so the layer
// needn't lay out for it (0 layer layouts is right here). The checks: the slide lays out no root (0
// root layouts), and the bar is drawn in the modal layer, slid in: shown, at the top of its clip (y 0), and on screen
// where its frame is (the slide over).
extension UISuites {
  /// The app's modal layer (`ModalLayerHostingView`, an AppKit view whose layout never lays out the root): in its root,
  /// not beside it in the frame view (a frame-view layer), and under the command layer (`ModalLayer`) when one is
  /// up; none of its own with `DEW_PEEK_IN_ROOT=1` (`inRoot`).
  @MainActor
  static func expectModalLayerPlaced(_ ctx: E2EContext, content: NSView, frameView: NSView, inRoot: Bool) throws {
    let layer = ModalLayerHostingView.find(in: content)
    ctx.expect((layer != nil) == !inRoot, inRoot ? "no modal layer of its own in the root arm" : "the modal layer has its own view in the root")
    ctx.expect(!frameView.subviews.contains { $0 !== content && ModalLayerHostingView.find(in: $0) != nil },
               "no modal layer beside the root")
    // Compared in the root: the modal layer is in the root's shell views (`RootView.ShellViews`), the command layer
    // beside them, over the shell.
    if let layer, let command = content.subviews.first(where: { $0 is ModalLayer }) {
      let holder = content.subviews.first { layer.isDescendant(of: $0) }
      let l = holder.flatMap { content.subviews.firstIndex(of: $0) }, c = content.subviews.firstIndex(of: command)
      ctx.expect(l != nil && c != nil && l! < c!, "the modal layer is under the command layer",
                 "\(String(describing: l)) vs \(String(describing: c))")
    }
  }

  @MainActor
  static func expectFindBarInModalLayer(_ ctx: E2EContext, window: NSWindow, layerLayouts: Int, rootLayouts: Int) {
    ctx.expect(rootLayouts == 0, "the Peek's find bar doesn't lay out the root",
               "\(rootLayouts) root layouts, \(layerLayouts) layer layouts")
    func findBar(in view: NSView) -> FindBar? {
      if let found = view as? FindBar { return found }
      for subview in view.subviews {
        if let found = findBar(in: subview) { return found }
      }
      return nil
    }
    let layer = window.contentView.flatMap { ModalLayerHostingView.find(in: $0) }
    let bar = layer.flatMap { findBar(in: $0) }
    let shown = bar.map { !$0.isHiddenOrHasHiddenAncestor } ?? false
    ctx.expect(shown, "the find bar is drawn in the modal layer",
               "\(layer == nil ? "no modal layer" : bar == nil ? "no find bar in it" : "bar hidden"), \(layerLayouts) layer layouts")
    guard let bar else { return }
    // On screen where its frame is: the slide's additive motion is over (its presentation at its model position).
    let behind = bar.layer.map { abs(($0.presentation() ?? $0).position.y - $0.position.y) } ?? .nan
    ctx.expect(bar.frame.minY == 0 && behind < 0.5, "the find bar slid in to the top of its clip",
               "frame y \(bar.frame.minY), drawn \(behind) pt from it")
  }
}
