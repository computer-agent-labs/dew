import AppKit
import ApplicationServices
import DewCore

/// The main window's command modals (⌘K, Lazy Search, the ⌘T card) are drawn in a layer the window's
/// controller puts beside the root (`CommandLayer`), so the bar's updates (each key typed in it) don't lay out the whole
/// shell. The same look: over a page and over a Peek, in the active window and dimmed in an inactive one (the captures
/// are compared with a `DEW_COMMAND_LAYER_IN_ROOT=1` run's). A click beside the card closes it and the next click reaches
/// the page; an assistive app finds the bar's field. `DEW_COMMAND_LAYER_IN_ROOT=1` (or `DEW_TOASTS_IN_ROOT=1` and the
/// switches that turn it on, the ladder) keeps the layer in the root: run both arms. Counters are a provisional
/// diagnostic, never a score: the root's layout passes and the command layer's own, per step.
extension UISuites {
  func addCommandLayerTests(_ s: E2ESuite) {
    s.test("command layer: ⌘K, Lazy Search and the ⌘T card in their own layer; typing doesn't lay out the root; the same look over a page and a Peek, active and inactive; a click beside closes, the next reaches the page",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine, .commandDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let inRoot = AppState.commandLayerInRoot
      let arm = inRoot ? "in the root" : "own layer"
      ctx.log(inRoot ? "DEW_COMMAND_LAYER_IN_ROOT=1 (or a later switch of the ladder): the command modals are drawn in the root"
                     : "own layer: the command modals are drawn in CommandLayer, beside the root")
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "the window's content view")
      let frameView = try ctx.unwrap(content.superview, "the window's frame view")
      let layer = frameView.subviews.first { $0 is CommandLayerHostingView }
      ctx.expect(inRoot ? layer == nil : layer != nil, inRoot ? "no command layer beside the root" : "the command modals have their own layer beside the root")
      if let layer, let toasts = frameView.subviews.first(where: { $0 is ToastHostingView }),
         let l = frameView.subviews.firstIndex(of: layer), let t = frameView.subviews.firstIndex(of: toasts) {
        ctx.expect(l < t, "the command layer is under the toasts' layer")
      }
      ctx.expect(system.modalHostingView == nil || inRoot || system.modalHostingView === layer, "the bar's layout-at-once goes to this window's layer")

      let t = try await ctx.workspace(d, "Command layer", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.modals.dismiss()
        system.env.setMappingMode(mode)
        tab.locked = false
        if case .popup(let handle, _)? = app.modals.current { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
        while app.modals.current != nil { app.modals.dismiss() }
      }
      system.env.setMappingMode(.modern)
      _ = try await ctx.js(b, "(window.__downs = 0, document.addEventListener('mousedown', () => { window.__downs++ }, true), true)")

      @MainActor func counts() -> (layouts: Int, layer: Int) { (SidebarCellCounters.rootLayouts, CommandModalHostingView.layouts) }
      @MainActor @discardableResult
      func report(_ step: String, since start: (layouts: Int, layer: Int), per: Int = 1) -> (layouts: Int, layer: Int) {
        let now = counts()
        let delta = (layouts: now.layouts - start.layouts, layer: now.layer - start.layer)
        ctx.metric("command_layer.\(step).root_layouts", Double(delta.layouts), unit: "count")
        ctx.metric("command_layer.\(step).layer_layouts", Double(delta.layer), unit: "count")
        let each = per > 1 ? String(format: " (%.2f root, %.2f layer per key)", Double(delta.layouts) / Double(per), Double(delta.layer) / Double(per)) : ""
        ctx.log("\(step) (\(arm)): \(delta.layouts) root layouts, \(delta.layer) command layer layouts\(each)")
        return delta
      }
      @MainActor func showing() -> Bool { CommandModalLayer.showsContent(system.env.modals) }
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }

      /// Each way in: ⌘K (the command bar), Space (Lazy Search; run as its command, so a page that takes Space can't
      /// have it) and ⌘T (the new page card).
      struct Way { let name: String; let key: Character?; let command: CommandID }
      let ways = [Way(name: "cmdK", key: "k", command: .lazySearchCommands),
                  Way(name: "space", key: nil, command: .lazySearch),
                  Way(name: "cmdT", key: "t", command: .newPage)]
      @MainActor func open(_ way: Way, _ step: String) async throws {
        if let key = way.key { await E2EInput.press(key, modifiers: .command, in: w) } else { system.run(way.command) }
        try await ctx.waitUntil("\(step): \(way.name) shows its card", timeout: 4) { showing() }
        try await ctx.waitUntil("\(step): its field has the keys", timeout: 3) { w.firstResponder is NSTextView }
      }
      @MainActor func close(_ step: String) async throws {
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("\(step): Esc closes the card", timeout: 3) { !showing() }
      }

      // 1. Open, type, close, for each way in, over the page: the root's layouts per key typed (expected ~1 in the root).
      let typed = "dewcommandla"
      for way in ways {
        await ctx.sleep(0.5)
        var start = counts()
        try await open(way, way.name)
        await ctx.sleep(0.6)   // the card's and backdrop's fade settle
        report("\(way.name).open", since: start)
        start = counts()
        await E2EInput.type(typed, in: w, interval: 0.1)
        await ctx.sleep(0.4)
        let typing = report("\(way.name).typing", since: start, per: typed.count)
        if !inRoot {
          ctx.expect(typing.layouts <= 3, "\(way.name): typing in the card doesn't lay out the root", "\(typing.layouts) root layouts for \(typed.count) keys")
          ctx.expect(typing.layer >= 1, "\(way.name): the command layer does", "\(typing.layer) layer layouts")
        }
        start = counts()
        try await close(way.name)
        await ctx.sleep(0.5)
        report("\(way.name).close", since: start)
      }

      // 2. A click beside the card closes it (its backdrop, in the layer) and the next click reaches the page.
      try await open(ways[0], "click beside")
      await ctx.sleep(0.5)
      let pageRect = b.view.convert(b.view.bounds, to: nil)
      let beside = NSPoint(x: pageRect.minX + 24, y: pageRect.minY + 24)   // bottom left of the page: not the card
      await E2EInput.click(at: beside, in: w)
      try await ctx.waitUntil("a click beside the card closes it", timeout: 3) { !showing() }
      let downs = try await ctx.js(b, "window.__downs").int ?? -1
      await ctx.sleep(0.4)   // the backdrop's fade out
      await E2EInput.click(at: beside, in: w)
      try await ctx.waitUntil("the next click reaches the page", timeout: 3) { (try? await ctx.js(b, "window.__downs").int) == downs + 1 }

      // 3. An assistive app (VoiceOver) finds the bar's field with what's typed in it: the layer is in the app's tree.
      try await open(ways[0], "VoiceOver")
      await E2EInput.type("axprobe", in: w)
      try await ctx.waitUntil("an assistive app finds the bar's field", timeout: 5) { Self.axFindsTextField(value: "axprobe") }
      try await close("VoiceOver")

      // 4. The look: each way in, over the page and over a Peek, in the active window and in an inactive one (another
      // window key: the dim over it all). Compared with the other arm's captures, not checked here.
      tab.locked = true
      tab.lockedURL = tab.url
      let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      ctx.onCleanup { other.orderOut(nil) }
      for over in ["page", "peek"] {
        if over == "peek" {
          try await ctx.waitUntil("the page is whole", timeout: 3) { whole() }
          await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
          try await ctx.waitUntil("Peek shows", timeout: 6) { peek() != nil }
          let p = try ctx.unwrap(peek(), "peek")
          try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
          try await ctx.waitUntil("it opened like an eye", timeout: 3) { p.view.superview?.layer?.mask == nil }
          await ctx.sleep(0.6)
        }
        for way in ways {
          w.makeKeyAndOrderFront(nil)
          if !(await ctx.poll(timeout: 3) { app.isKeyWindow }) { ctx.log("\(over) \(way.name): the window isn't key (\(String(describing: NSApp.keyWindow)))") }
          let start = counts()
          if over == "peek", way.command == .newPage {
            // ⌘T over a Peek: whatever it does there (no card in the own-layer arm's first run), captured in both arms.
            if let key = way.key { await E2EInput.press(key, modifiers: .command, in: w) }
            let shown = await ctx.poll(timeout: 2) { showing() }
            ctx.log("peek \(way.name): card shown \(shown), Peek \(peek() != nil)")
          } else {
            try await open(way, "\(over) \(way.name)")
          }
          await ctx.sleep(0.8)
          report("over_\(over).\(way.name).open", since: start)
          ctx.capture(w, "command-layer-\(over)-\(way.name)-active")
          other.makeKeyAndOrderFront(nil)
          let resigned = await ctx.poll(timeout: 3) { !app.isKeyWindow }
          await ctx.sleep(0.6)   // the dim's 0.2 s fade
          ctx.log("\(over) \(way.name): inactive \(resigned), card still shown \(showing())")
          ctx.capture(w, "command-layer-\(over)-\(way.name)-inactive")
          other.orderOut(nil)
          w.makeKeyAndOrderFront(nil)
          _ = await ctx.poll(timeout: 3) { app.isKeyWindow }
          if showing() { try await close("\(over) \(way.name)") }
          await ctx.sleep(0.4)
          if over == "peek", peek() == nil { ctx.log("\(over) \(way.name): the Peek closed with the card") }
        }
      }
    }
  }

  /// Whether an assistive app finds a text field holding `value` in this app's tree (`AXUIElementCreateApplication`).
  @MainActor static func axFindsTextField(value: String) -> Bool {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func find(_ e: AXUIElement, _ depth: Int) -> Bool {
      guard depth < 80 else { return false }
      if (attr(e, kAXRoleAttribute) as? String).map({ $0 == kAXTextFieldRole || $0 == kAXTextAreaRole }) == true,
         attr(e, kAXValueAttribute) as? String == value { return true }
      return ((attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).contains { find($0, depth + 1) }
    }
    return find(AXUIElementCreateApplication(getpid()), 0)
  }
}
