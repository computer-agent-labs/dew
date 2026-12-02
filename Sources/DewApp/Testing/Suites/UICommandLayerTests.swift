
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// Each way in: ⌘K (the command bar), Space (Lazy Search; run as its command, so a page that takes Space can't
/// have it) and ⌘T (the new page card).
private struct Way { let name: String; let key: Character?; let command: CommandID }

private struct Cover { let name: String; let open: @MainActor () -> Void; let close: @MainActor () -> Void }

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
      // Where the layer is: in the root (`expectCommandLayerPlaced`, below).
      Self.expectCommandLayerPlaced(ctx, content: content, frameView: frameView, system: system, inRoot: inRoot)

      let t = try await ctx.workspace(d, "Command layer", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      let mode = system.env.shortcuts.mappingMode
      let savedSingleKeys = system.env.settings.settings.enableSingleKeyShortcuts
      ctx.onCleanup {
        system.env.modals.dismiss()
        system.env.setMappingMode(mode)
        system.env.settings.settings.enableSingleKeyShortcuts = savedSingleKeys
        tab.pinned = false
        if case .popup(let handle, _)? = app.modals.current { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
        while !app.modals.all.isEmpty { app.modals.dismissNewest() }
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
      tab.pinned = true
      tab.pinnedURL = tab.url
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

    // The layers beside the root take the hover too, not only the clicks: AppKit sends the root's tracking area its
    // moves whatever covers it. A control's hover look is its capture's change, pointer on it vs away (mean per
    // channel, 0 = none; about 15-22 with nothing over it). In front: the gate is a local event monitor, and background
    // mode's tracking-area events go straight to their owners, past every monitor (`E2EVirtualPointer`).
    s.test("command layer: buttons under Settings or a question don't hover, nor one lit as it opens; they hover again once it closes; under a page's question the sidebar does",
           timeout: 150, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      try workspaceRowOn(ctx, app)
      let ids = try await ctx.workspace(d, "Hover under modals", tree: [("h", [])])
      await ctx.sleep(0.6)
      ctx.onCleanup {
        system.env.modals.dismiss()
        while !app.modals.all.isEmpty { app.modals.dismissNewest() }
      }
      let controls = [("All workspaces", try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "All workspaces")),
                      ("sidebar toggle", try await ctx.visibleControl("topbar.sidebarToggle", in: w, "sidebar toggle"))]
      let away = NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.45)

      @MainActor func pixels(_ frame: NSRect, _ name: String) -> [UInt8] {
        guard let image = ctx.capture(w, name) else { return [] }
        let scale = CGFloat(image.width) / w.frame.width
        let rect = CGRect(x: frame.minX * scale, y: (w.frame.height - frame.maxY) * scale, width: frame.width * scale,
                          height: frame.height * scale).integral
        guard let part = image.cropping(to: rect) else { return [] }
        var bytes = [UInt8](repeating: 0, count: part.width * part.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
          let c = CGContext(data: buffer.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8,
                            bytesPerRow: part.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
          c?.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        }
        return bytes
      }
      /// A control's hover look under `label`: the pointer brought to it from away, or (`nudged`) moved 3 pt while already
      /// on it (lit before a modal opened over it), against away. A pair whose window changed key state between its
      /// captures (the inactive look: grey lights and switches, the dim) is taken again.
      @MainActor func look(_ name: String, _ frame: NSRect, _ label: String, nudged: Bool = false) async -> Double {
        var value = -1.0
        for attempt in 1...3 {
          let key = app.isKeyWindow
          let onPixels: [UInt8], offPixels: [UInt8]
          if nudged {
            await E2EInput.hover(to: NSPoint(x: frame.midX + 3, y: frame.midY), in: w)
            await ctx.sleep(0.6)
            onPixels = pixels(frame, "\(label)-\(name)-on")
            await E2EInput.hover(to: away, in: w)
            await ctx.sleep(0.6)
            offPixels = pixels(frame, "\(label)-\(name)-off")
          } else {
            await E2EInput.hover(to: away, in: w)
            await ctx.sleep(0.6)
            offPixels = pixels(frame, "\(label)-\(name)-off")
            await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
            await ctx.sleep(0.6)
            onPixels = pixels(frame, "\(label)-\(name)-on")
          }
          value = offPixels.count == onPixels.count && !onPixels.isEmpty
            ? Double(zip(offPixels, onPixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(onPixels.count) : -1
          if app.isKeyWindow == key { break }
          ctx.log("\(label): \(name): the window's key state changed during the pair (attempt \(attempt)), taken again")
        }
        ctx.log("\(label): \(name) hover look \(String(format: "%.2f", value))")
        return value
      }
      @MainActor func expectHover(_ label: String, _ wanted: Bool) async {
        for (name, frame) in controls {
          let value = await look(name, frame, label)
          if wanted {
            ctx.expect(value > 5, "\(name) hovers \(label)", String(format: "%.2f", value))
          } else {
            ctx.expect(value >= 0 && value < 2, "\(name) doesn't hover \(label)", String(format: "%.2f", value))
          }
        }
      }

      await expectHover("with nothing over it", true)
      let covers = [
        Cover(name: "Settings", open: { system.env.modals.present(.accountPreferences(.general)) },
              close: { system.env.modals.dismiss() }),
        // The shell's own modals (a Peek, a page's question, a pop-up): the flag's other half.
        Cover(name: "a question", open: {
          app.modals.present(.confirmation(ConfirmationRequest(title: "Hover under modals", message: "A question over the shell.",
                                                               icon: "questionmark.circle", buttons: [.init(title: "OK", style: .main) {}])))
        }, close: { while !app.modals.all.isEmpty { app.modals.dismissNewest() } }),
      ]
      @MainActor func open(_ cover: Cover) async throws {
        cover.open()
        try await ctx.waitUntil("\(cover.name) shows", timeout: 5) { app.isAnyModalShowing }
        await ctx.sleep(0.8)
      }
      @MainActor func close(_ cover: Cover) async throws {
        cover.close()
        try await ctx.waitUntil("\(cover.name) closes", timeout: 5) { !app.isAnyModalShowing }
        await ctx.sleep(0.6)
      }
      for cover in covers {
        try await open(cover)
        await expectHover("under \(cover.name)", false)
        try await close(cover)
        await expectHover("once \(cover.name) closes", true)
      }
      // A page's question covers only its page (`PageCards`): the sidebar's buttons, the window's top bar and the page
      // rows hover as they take clicks.
      let tabID = try ctx.unwrap(UUID(uuidString: ids["h"]), "the page")
      let pageCards = PageCards.presenter(for: tabID)
      pageCards.present(.permission(LongHostPermission(origin: URL(string: "https://hover.example/")), tabTitle: nil), for: tabID)
      try await ctx.waitUntil("the page's question shows", timeout: 5) { PageCards.hasCard(tabID) }
      await ctx.sleep(0.8)
      ctx.expect(!app.isAnyModalShowing, "a page's question doesn't cover the window")
      for (name, frame) in controls {
        let lit = await look(name, frame, "under a page's question")
        ctx.expect(lit > 5, "\(name) hovers under a page's question", String(format: "%.2f", lit))
      }
      let row = try ctx.unwrap(await ctx.rowFrame(d, ids["h"]), "the page's row")
      await E2EInput.hover(to: away, in: w)
      await ctx.sleep(0.3)
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
      let rowLit = await ctx.poll(timeout: 2) { app.sidebar.hover.tab?.id == tabID }
      ctx.log("under a page's question: the page's row hovered \(rowLit)")
      ctx.expect(rowLit, "the page's row hovers under a page's question")
      while pageCards.current != nil { pageCards.dismiss() }
      try await ctx.waitUntil("the page's question closes", timeout: 5) { !PageCards.hasCard(tabID) }
      await ctx.sleep(0.6)

      // Lit as Settings opens over it: the next move (3 pt) ends the look, as the pointer leaving would.
      for (name, frame) in controls {
        await E2EInput.hover(to: away, in: w)
        await ctx.sleep(0.3)
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
        await ctx.sleep(0.6)
        try await open(covers[0])
        let value = await look(name, frame, "lit as Settings opens", nudged: true)
        ctx.expect(value >= 0 && value < 2, "\(name), lit as Settings opens over it, goes out on the next move", String(format: "%.2f", value))
        try await close(covers[0])
      }
    }

    // Back and forward hover through an AppKit tracking area of their own (`TopBarHistoryButtonNSView`): under a modal
    // they grew and showed the pointing hand. Foreground: in background mode AppKit never gives the button its tracking
    // area (the app isn't in front), so nothing there reaches its hover (its tooltip spec is foreground too).
    s.test("command layer: Back under Settings doesn't grow, show its tooltip or the pointing hand, nor once lit as Settings opens; it does once Settings closes",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let ids = try await ctx.workspace(d, "Back under modals", tree: [("b", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["b"], "page")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      _ = try await browser.evaluateJavaScript("history.pushState({}, '', '/theme/red.html?step=2')")
      try await ctx.waitUntil("back shows", timeout: 3) { E2EViewFrames.frame("topbar.back", in: w) != nil }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.6)   // the button scales in
      ctx.onCleanup { env.modals.dismiss() }
      let back = try ctx.unwrap(E2EViewFrames.frame("topbar.back", in: w), "back")
      let button = try ctx.unwrap(Self.historyButton(in: w, at: NSPoint(x: back.midX, y: back.midY)), "Back's tracking view")
      ctx.log("Back's tracking areas: \(button.trackingAreas.map { $0.options.rawValue })")
      let away = NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.45)

      @MainActor func tooltip() -> String? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }?.rows.first?.title
      }
      /// The real pointer to `p` in small steps, as a person's; then Back's hover, its tooltip (given `wait` to show) and
      /// the pointer's look.
      @MainActor func rest(at p: NSPoint, _ label: String, wait: TimeInterval) async -> (hovering: Bool, tip: String?, pointer: String) {
        for dx in [8.0, 4.0, 0.0] {
          await E2EInput.hover(to: NSPoint(x: p.x + dx, y: p.y), in: w)
          await ctx.sleep(0.03)
        }
        await ctx.sleep(0.3)
        _ = await ctx.poll(timeout: wait) { tooltip() != nil }
        let seen = (button.isHovering, tooltip(), Self.cursorName(NSCursor.currentSystem))
        ctx.log("\(label): hovering \(seen.0), tooltip \(seen.1 ?? "none"), pointer \(seen.2)")
        return seen
      }
      @MainActor func expectLit(_ label: String) async {
        _ = await rest(at: away, "\(label), away", wait: 0)
        let seen = await rest(at: NSPoint(x: back.midX, y: back.midY), label, wait: 3)
        ctx.expect(seen.hovering, "Back hovers \(label)")
        ctx.expectEqual(seen.tip, "Go back", "its tooltip shows \(label)")
        ctx.expectEqual(seen.pointer, "hand", "the pointing hand \(label)")
      }
      @MainActor func expectDark(_ seen: (hovering: Bool, tip: String?, pointer: String), _ what: String) {
        ctx.expect(!seen.hovering, "Back doesn't hover \(what)")
        ctx.expect(seen.tip == nil, "no tooltip \(what)", seen.tip ?? "")
        ctx.expect(seen.pointer != "hand", "no pointing hand \(what)", seen.pointer)
      }
      @MainActor func settings(_ shown: Bool) async throws {
        if shown { env.modals.present(.accountPreferences(.general)) } else { env.modals.dismiss() }
        try await ctx.waitUntil(shown ? "Settings shows" : "Settings closes", timeout: 5) { app.isAnyModalShowing == shown }
        await ctx.sleep(shown ? 0.8 : 0.5)
      }

      await expectLit("with nothing over it")
      // The title pill, whose pointer follows its own region (its title's hand): the hand there with nothing over it.
      let pill = try ctx.unwrap(E2EViewFrames.frame("topbar.titleBar", in: w), "the title pill")
      let pillAt = NSPoint(x: pill.midX, y: pill.midY)
      ctx.expectEqual(await rest(at: pillAt, "the title pill", wait: 0).pointer, "hand", "the pointing hand over the title pill")
      try await settings(true)
      _ = await rest(at: away, "under Settings, away", wait: 0)
      expectDark(await rest(at: NSPoint(x: back.midX, y: back.midY), "under Settings", wait: 1.5), "under Settings")
      // No hand there either.
      let pillUnder = await rest(at: pillAt, "the title pill under Settings", wait: 0).pointer
      ctx.expect(pillUnder != "hand", "no pointing hand over the title pill under Settings", pillUnder)
      try await settings(false)
      await expectLit("once Settings closes")
      // Lit (just above) as Settings opens over it: the next move, 3 pt, ends it.
      try await settings(true)
      expectDark(await rest(at: NSPoint(x: back.midX + 3, y: back.midY), "lit as Settings opens", wait: 1.5), "once lit as Settings opens, after a move")
      try await settings(false)
    }
  }

  /// The back or forward button's tracking view at `point` (window coordinates) in `window`.
  @MainActor static func historyButton(in window: NSWindow, at point: NSPoint) -> TopBarHistoryButtonNSView? {
    func find(_ view: NSView) -> TopBarHistoryButtonNSView? {
      if let button = view as? TopBarHistoryButtonNSView, !button.isHiddenOrHasHiddenAncestor,
         button.convert(button.bounds, to: nil).contains(point) { return button }
      for sub in view.subviews { if let found = find(sub) { return found } }
      return nil
    }
    return (window.contentView?.superview ?? window.contentView).flatMap(find)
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

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// UICommandLayerTests' placement check: the command modals and the not-key dim stay in the root (`ModalLayer`,
// `RootView.KeyDim`), AppKit views whose layout never lays out the root, so the point (typing in the bar lays out
// the layer, not the root) holds with no layer beside the root; the rest of the test (root and layer layouts per key, a
// click beside, VoiceOver, the captures) runs as the own-layer arm. `DEW_COMMAND_LAYER_IN_ROOT=1` changes nothing here.
extension UISuites {
  /// The app's command layer: in the root, not beside it in the frame view; under the toasts' layer; and the bar's
  /// layout-at-once going to it in either arm.
  @MainActor
  static func expectCommandLayerPlaced(_ ctx: E2EContext, content: NSView, frameView: NSView, system: CommandSystem, inRoot: Bool) {
    func find(in view: NSView) -> ModalLayer? {
      if let layer = view as? ModalLayer { return layer }
      for subview in view.subviews {
        if let found = find(in: subview) { return found }
      }
      return nil
    }
    let layer = find(in: content)
    ctx.expect(layer != nil, "the command modals have their own layer in the app's root")
    ctx.expect(!frameView.subviews.contains { $0 !== content && find(in: $0) != nil }, "no command layer beside the root")
    if let layer, let parent = layer.superview, let toasts = ToastHostingView.find(in: content), toasts.superview === parent,
       let l = parent.subviews.firstIndex(of: layer), let t = parent.subviews.firstIndex(of: toasts) {
      ctx.expect(l < t, "the command layer is under the toasts' layer")
    }
    ctx.expect(system.modalHostingView === layer, "the bar's layout-at-once goes to this window's layer")
  }
}
