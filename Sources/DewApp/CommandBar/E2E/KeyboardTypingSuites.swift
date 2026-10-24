import AppKit
import ObjectiveC
import DewCore

/// Keyboard delivery end to end (part of the `cmd` suite): every typed key reaches a page field exactly once — in tabs
/// Dew creates and in tabs Chrome creates itself (`chrome.tabs.create`: Chromium re-dispatches the keys those pages
/// leave unhandled; report: Dashlane's web app typed every character twice) — and typing into an extension popup's
/// field is text, not Dew single-key shortcuts.
///
/// Input: real posted key events when the app is in front. Otherwise (background test mode, another app in front) the
/// same events go straight to the main window while it reports itself key, so Chromium re-dispatches exactly as it
/// does in the foreground; the log says which path ran.
extension CommandTrackSuites {
  static func keyboardTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

    s.test("typing: each key reaches the page once — Dew tab and Chrome-created tab (plain, login, custom, re-dispatching, beforeinput, IME)",
           timeout: 120, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let monitor = system.monitor
      _ = try await ctx.probeExtension()
      let url = try ctx.fixture("/keyboard/typing.html")
      let dewTab = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("Dew tab displayed", timeout: 10) { ctx.isDisplayed(d, w, dewTab) }
      let dew = try ctx.unwrap(d.e2eBrowser(tabID: dewTab), "Dew tab browser")
      try await ctx.waitForJS(dew, "window.__ready === true && document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)

      // A tab Chrome creates itself: the probe extension's chrome.tabs.create (page → content script → service worker).
      let chromeURL = try ctx.fixture("/keyboard/typing.html", ["via": "chrome-tabs-create"])
      let before = Set(d.e2eWorkspaces().flatMap(\.tabs).map(\.id))
      _ = try await ctx.js(dew, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: '\(chromeURL.absoluteString)'}, '*'), true)")
      try await ctx.waitUntil("Chrome-created tab adopted as a Dew tab", timeout: 15) {
        d.e2eWorkspaces().flatMap(\.tabs).contains { !before.contains($0.id) && $0.url?.query?.contains("chrome-tabs-create") == true }
      }
      let chromeTab = try ctx.unwrap(d.e2eWorkspaces().flatMap(\.tabs).first { !before.contains($0.id) && $0.url?.query?.contains("chrome-tabs-create") == true }?.id,
                                     "Chrome-created tab")

      let fields: [(id: String, text: String)] = [("plain", "hello"), ("email", "owner@dashlane.test"), ("area", "two words"),
                                                  ("ce", "editable"), ("custom", "custom"), ("redispatch", "again"),
                                                  ("beforeinput", "editor"), ("controlled", "react")]
      for (label, tabID) in [("Dew tab", dewTab), ("Chrome-created tab", chromeTab)] {
        try await ctx.step("\(label): exact text in every field") {
          await d.e2eSelectTab(id: tabID)
          try await ctx.waitUntil("\(label) displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
          let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "\(label) browser")
          try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
          let dropsBefore = monitor.droppedRedispatches
          for field in fields {
            try await ctx.focusField(field.id, in: b, window: w)
            await ctx.typeKeys(field.text, in: w)
            let value = try await ctx.waitForJS(b, "window.__fieldValue('\(field.id)') === '\(field.text)' || window.__fieldValue('\(field.id)').length >= \(field.text.count * 2) ? window.__fieldValue('\(field.id)') : null", timeout: 5)
            let events = try await ctx.js(b, "window.__typing['\(field.id)']")
            ctx.expectEqual(value.string, field.text, "\(label) #\(field.id): exact text")
            ctx.expectEqual(events["trustedKeydowns"].int, field.text.count, "\(label) #\(field.id): each key reached the page once")
          }
          let drops = monitor.droppedRedispatches - dropsBefore
          ctx.log("\(label): Chromium re-dispatches dropped: \(drops)")
          if tabID == dewTab { ctx.expectEqual(drops, 0, "Dew tabs are never re-dispatched") }
          else { ctx.expect(drops > 0, "the Chrome-created tab's unhandled keys were re-dispatched (and dropped)", "\(drops)") }

          // IME-style input: marked text then a commit, through the page view's NSTextInputClient (as an input method does).
          // Chromium routes IME text to the focused widget only, which needs the window really key: foreground only.
          guard NSApp.isActive && w.isKeyWindow else {
            ctx.log("\(label): IME composition check skipped (needs the app in front)")
            return
          }
          try await ctx.focusField("plain", in: b, window: w)
          _ = try await ctx.js(b, "(document.getElementById('plain').value = '', window.__typing.plain.composition = 0, true)")
          let view = try ctx.unwrap(ctx.pageView(in: b.view) as? NSTextInputClient, "page view (NSTextInputClient)")
          view.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
          view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
          view.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
          _ = await ctx.poll(timeout: 5) { (try? await ctx.js(b, "window.__fieldValue('plain')").string) == "日本" }
          let ime = try await ctx.js(b, "({ value: window.__fieldValue('plain'), composition: window.__typing.plain.composition, input: window.__typing.plain.input })")
          ctx.expectEqual(ime["value"].string, "日本", "\(label): IME composition committed once")
          ctx.expect((ime["composition"].int ?? 0) > 0, "\(label): the page saw the composition", ime.brief())
        }
      }
    }

    s.test("extension popup: typing into its field is text, not Dew single-key shortcuts", timeout: 120, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("probe in the extensions model", timeout: 10) { extensions.model.info(probe.id) != nil }
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let tabsBefore = d.e2eWorkspaces().flatMap(\.tabs).count

      // The popover hanging from its icon (the default) and the popup sent to the side panel.
      for (placement, label) in [(ExtensionsSystem.Placement.anchored, "popover"), (.side, "docked popup")] {
        try await ctx.step("\(label): open it, focus its field") {
          extensions.togglePopup(probe.id, placement: placement)
          try await ctx.waitUntil("\(label) open", timeout: 15) { extensions.popup?.placement == placement && extensions.popup?.handle != nil }
          let popup = try ctx.unwrap(extensions.popup?.handle, "popup browser")
          try await ctx.waitForJS(popup, "!!document.getElementById('q')", timeout: 10)
          try await ctx.focusField("q", in: popup, window: w)
          // Opening the docked popup shows the right panel, and the displayed-tabs refresh that follows (~150 ms) gave the
          // keyboard focus back to the page: typed keys then ran Dew shortcuts on the page (seen with a
          // password manager's popup; the earlier background-mode passes never had a key window, so no refocus happened).
          // The popover holds the sidebar open: the same settling must leave the focus in it.
          await ctx.sleep(0.5)
          ctx.expect((w.firstResponder as? NSView)?.isDescendant(of: popup.view) ?? false, "\(label): keeps the keyboard focus once the window settles",
                     w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil")
          try await ctx.waitUntil("engine reports the popup's field focused", timeout: 5) { popup.state.isEditableFocused }
          let snapshot = system.resolver.snapshot(for: w)
          ctx.expectEqual(snapshot.responder, .extensionPopup, "\(label): keyboard focus is the extension popup")
          ctx.expect(snapshot.editableFocused, "\(label): its field is being edited")
          ctx.expect(system.env.strictMappingState(snapshot) == nil, "\(label): no Dew shortcut mapping while typing in it")
        }

        try await ctx.step("\(label): type single-key shortcut letters (d = mark as done, t, x…) into it") {
          let popup = try ctx.unwrap(extensions.popup?.handle, "popup browser")
          let lastCommand = system.env.lastExecutedCommandID
          await ctx.typeKeys("dtxz", in: w)
          if extensions.popup?.handle !== popup || !((w.firstResponder as? NSView)?.isDescendant(of: popup.view) ?? false) {
            ctx.log("after typing: popup open \(extensions.popup?.handle === popup), first responder \(w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil"), last command \(system.env.lastExecutedCommandID?.rawValue ?? "nil")")
          }
          let value = try await ctx.waitForJS(popup, "document.getElementById('q').value.length >= 4 ? document.getElementById('q').value : null", timeout: 5)
          ctx.expectEqual(value.string, "dtxz", "\(label): its field got the text")
          ctx.expect(system.env.lastExecutedCommandID == lastCommand, "\(label): no Dew command ran",
                     system.env.lastExecutedCommandID?.rawValue ?? "nil")
          ctx.expectEqual(d.e2eWorkspaces().flatMap(\.tabs).count, tabsBefore, "\(label): no page was closed / opened")
          ctx.capture(w, "popup-typing-\(placement == .side ? "docked" : "popover")")
          // Esc while an input method composes cancels the composition and leaves the popover open (a real Esc: foreground only).
          if placement == .anchored, NSApp.isActive, w.isKeyWindow, let input = ctx.pageView(in: popup.view) as? NSTextInputClient {
            input.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            if input.hasMarkedText() {
              await E2EInput.press(.escape, in: w)
              await ctx.sleep(0.3)
              ctx.expect(extensions.popup?.handle === popup, "popover: Esc during a composition leaves it open")
              input.unmarkText()
            } else {
              ctx.log("popover: no marked text after setMarkedText; the Esc-during-composition check was skipped")
            }
          }
          extensions.closePopup(returnToManager: false)
          try await ctx.waitUntil("\(label) closed", timeout: 5) { extensions.popup == nil }
        }
      }
    }

    // Found after the re-dispatch fix: ⌘C / ⌘V did nothing in a page's field (Chromium hands a ⌘ key the page
    // didn't handle back to the app so the Edit menu can run it; that re-dispatch was dropped), while a typed ">" / "<"
    // ran ⇧> / ⇧< "Make / Remove subpage" (Chromium reports a typed character's key-down as unhandled).
    s.test("typing: ⌘A / ⌘C / ⌘V / ⌘Z edit a page's field, and typed > / < stay text", timeout: 90, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let workspace = d.e2eCurrentWorkspaceID()
      _ = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html", ["n": "above"]), workspaceID: workspace, parentID: nil, select: false)
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: workspace, parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      // The test uses the clipboard: put the person's text back afterwards.
      let savedClipboard = NSPasteboard.general.string(forType: .string)
      defer { if let savedClipboard { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(savedClipboard, forType: .string) } }

      try await ctx.step("> and < typed into a field are text, the page stays top level") {
        let lastCommand = system.env.lastExecutedCommandID
        try await ctx.focusField("plain", in: b, window: w)
        await ctx.typeKeys("a>b<c", in: w)
        let value = try await ctx.waitForJS(b, "window.__fieldValue('plain').length >= 5 ? window.__fieldValue('plain') : null", timeout: 5)
        ctx.expectEqual(value.string, "a>b<c", "the field got the text")
        ctx.expect(ctx.tab(d, tabID)?.parentID == nil, "the page wasn't made a subpage")
        ctx.expect(system.env.lastExecutedCommandID == lastCommand, "no Dew command ran", system.env.lastExecutedCommandID?.rawValue ?? "nil")
        ctx.expect(system.env.modals.modal == nil, "no shortcut prompt")
      }

      try await ctx.step("⌘A ⌘C in one field, ⌘V in another, ⌘Z undoes the paste") {
        let menuBefore = system.monitor.menuKeyEquivalents
        try await ctx.focusField("plain", in: b, window: w)
        await E2EInput.press("a", modifiers: .command, in: w)
        await E2EInput.press("c", modifiers: .command, in: w)
        try await ctx.waitUntil("⌘C copied the field's text", timeout: 3) { NSPasteboard.general.string(forType: .string) == "a>b<c" }
        try await ctx.focusField("area", in: b, window: w)
        await E2EInput.press("v", modifiers: .command, in: w)
        let pasted = try await ctx.waitForJS(b, "window.__fieldValue('area').length ? window.__fieldValue('area') : null", timeout: 5)
        ctx.expectEqual(pasted.string, "a>b<c", "⌘V pasted into the other field")
        await E2EInput.press("z", modifiers: .command, in: w)
        let undone = try await ctx.waitForJS(b, "window.__fieldValue('area') === '' ? 'empty' : null", timeout: 5)
        ctx.expectEqual(undone.string, "empty", "⌘Z undid the paste (not Dew's undo)")
        ctx.log("Edit-menu key equivalents via Chromium's re-dispatch: \(system.monitor.menuKeyEquivalents - menuBefore)")
      }
    }

    // Traditional ("classic") shortcuts follow Chrome's order against the page: Chrome's reserved ones (new page, done,
    // next / previous page…) run before the page, which never gets them, also while one of its fields is typed in; the
    // others (⌘L, zoom…) go to the page first. The page here keeps every one of them for itself (preventDefault).
    s.test("classic shortcuts: Chrome's reserved ones run before the page, also while typing; the others go to the page first",
           timeout: 90, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let savedMode = system.env.settings.settings.shortcutMappingMode
      system.env.setMappingMode(.traditional)
      defer { system.env.setMappingMode(savedMode) }
      let workspace = d.e2eCurrentWorkspaceID()
      _ = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html", ["n": "other"]), workspaceID: workspace, parentID: nil, select: false)
      let consume = "meta+t,meta+w,control+tab,control+shift+tab,meta+l,meta+="
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keys/", ["consume": consume]), workspaceID: workspace, parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      // The key-downs the page saw (`?consume=` makes it keep them), as "meta+t" style combos.
      @MainActor func pageKeys() async throws -> [String] {
        let log = try await ctx.js(b, "(window.__result.keyLog || []).filter(function (e) { return e.type === 'keydown' }).map(function (e) { return e.combo })")
        return log.array?.compactMap(\.string) ?? []
      }

      try await ctx.step("⌃Tab / ⌃⇧Tab while typing in the page's field: the next page and back; the page never gets them") {
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press(.tab, modifiers: .control, in: w)
        try await ctx.waitUntil("on the next page", timeout: 3) { d.e2eActiveTabID() != tabID }
        await E2EInput.press(.tab, modifiers: [.control, .shift], in: w)
        try await ctx.waitUntil("back on the page", timeout: 3) { d.e2eActiveTabID() == tabID }
        let keys = try await pageKeys()
        ctx.expect(!keys.contains("control+tab") && !keys.contains("control+shift+tab"), "the page didn't get ⌃Tab or ⌃⇧Tab", keys.joined(separator: " "))
      }

      try await ctx.step("⌘L and ⌘= go to the page first: it keeps them, no Lazy Search and no zoom") {
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press("l", modifiers: .command, in: w)
        // Out of the field: Dew used to zoom before the page there.
        _ = try await ctx.js(b, "(document.activeElement.blur(), true)")
        try await ctx.waitUntil("field left", timeout: 3) { !b.state.isEditableFocused }
        let zoom = b.state.zoomLevel
        await E2EInput.press("=", modifiers: .command, in: w)
        await ctx.sleep(0.4)
        let keys = try await pageKeys()
        ctx.expect(keys.contains("meta+l") && keys.contains("meta+="), "the page got ⌘L and ⌘=", keys.joined(separator: " "))
        ctx.expect(system.env.modals.modal == nil, "no Lazy Search")
        ctx.expectEqual(b.state.zoomLevel, zoom, "the page wasn't zoomed")
      }

      try await ctx.step("⌘T while typing: a new page; the page never gets it") {
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press("t", modifiers: .command, in: w)
        try await ctx.waitUntil("Lazy Search for a new page", timeout: 3) { system.env.lastExecutedCommandID == .newPage && system.env.modals.modal != nil }
        let keys = try await pageKeys()
        ctx.expect(!keys.contains("meta+t"), "the page didn't get ⌘T", keys.joined(separator: " "))
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { system.env.modals.modal == nil }
        await d.e2eSelectTab(id: tabID)
        try await ctx.waitUntil("back on the page", timeout: 3) { d.e2eActiveTabID() == tabID }
      }

      try await ctx.step("⌘W while typing: the page is done, although it keeps ⌘W for itself") {
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press("w", modifiers: .command, in: w)
        try await ctx.waitUntil("page done", timeout: 3) { ctx.tab(d, tabID) == nil }
      }
    }
  }
}

extension E2EContext {
  /// The page's `RenderWidgetHostViewCocoa` inside a browser's view.
  func pageView(in view: NSView) -> NSView? {
    if NSStringFromClass(type(of: view)).contains("RenderWidgetHostViewCocoa") { return view }
    for sub in view.subviews { if let found = pageView(in: sub) { return found } }
    return nil
  }

  /// Focuses a field of a page / popup and makes its view the window's first responder.
  func focusField(_ id: String, in browser: any BrowserHandle, window w: NSWindow) async throws {
    _ = try await js(browser, "(function(){ var el = document.getElementById('\(id)'); el.focus(); return document.activeElement === el; })()")
    if let view = pageView(in: browser.view), w.firstResponder !== view { w.makeFirstResponder(view) }
    await sleep(0.15)
  }

  /// Types `text`: real posted key events when the app is in front; otherwise straight to the window while it reports
  /// itself key (so Chromium handles and re-dispatches the keys as in the foreground).
  func typeKeys(_ text: String, in w: NSWindow) async {
    if NSApp.isActive && w.isKeyWindow {
      await E2EInput.type(text, in: w, interval: 0.03)
      await sleep(0.2)
      return
    }
    log("app not frontmost: keys sent to the window directly (window reports key)")
    E2EKeyWindowOverride.install()
    E2EKeyWindowOverride.forced = w
    defer { E2EKeyWindowOverride.forced = nil }
    for character in text {
      guard let key = E2EInput.Key.character(character) else { continue }
      if let e = E2EInput.keyEvent(.keyDown, key: key, modifiers: [], in: w) { w.sendEvent(e) }
      await sleep(0.03)
      if let e = E2EInput.keyEvent(.keyUp, key: key, modifiers: [], in: w) { w.sendEvent(e) }
      await sleep(0.04)
    }
    await sleep(0.2)
  }
}

/// Test-only: makes one window answer `isKeyWindow == true` while keys are sent to it in background runs (Chromium only
/// re-dispatches unhandled keys of a key window).
@MainActor
enum E2EKeyWindowOverride {
  static weak var forced: NSWindow?
  private static var installed = false

  static func install() {
    guard !installed else { return }
    installed = true
    let selector = #selector(getter: NSWindow.isKeyWindow)
    guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
    typealias Getter = @convention(c) (NSWindow, Selector) -> Bool
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let replacement: @convention(block) (NSWindow) -> Bool = { window in
      MainActor.assumeIsolated { window === forced } || original(window, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(replacement))
  }
}
