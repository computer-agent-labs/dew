#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Keyboard home (design rule M12, `KeyboardHome`): once a surface of Dew's lets go of the keyboard, the shown page has
/// it again, so keys typed next reach the page. Page Down is the key: no shortcut of Dew's has it, so it scrolls only
/// when the page holds the keyboard (left on the window, it did nothing until a click, in Modern and in Classic alike).
/// The keys are real ones, posted at the HID level (`KeyboardHomeKeys`): what a person's keyboard does, in order.
extension UISuites {
  func addKeyboardHomeTests(_ s: E2ESuite) {
    s.test("keyboard home: after the find bar, a rename, Lazy Search, Settings, a click on the top bar or the sidebar or a side extension popup lets go, Page Down scrolls the page (Modern and Classic)",
           timeout: 240, requires: [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let env = system.env
      let saved = (mode: env.settings.settings.shortcutMappingMode, singleKeys: env.settings.settings.enableSingleKeyShortcuts,
                   sidebar: app.layout.showLeftPanel, autoHide: app.preferences.enableAutoHideTopBar)
      ctx.onCleanup {
        env.modals.dismiss()
        app.sidebar.renamingTabID = nil
        if env.settings.settings.shortcutMappingMode != saved.mode { env.setMappingMode(saved.mode) }
        env.settings.settings.enableSingleKeyShortcuts = saved.singleKeys
        app.layout.showLeftPanel = saved.sidebar
        app.preferences.enableAutoHideTopBar = saved.autoHide
      }
      let t = try await ctx.workspace(d, "Keyboard home", tree: [("a", [])], urls: [try ctx.fixture("/focus/home.html")])
      try await ctx.clickRow(d, w, t["a"])
      let br = try await ctx.readyBrowser(d, w, t["a"])
      let tab = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap { app.library.tab(withID: $0) }, "the page's tab")
      if !app.layout.showLeftPanel { app.layout.showLeftPanel = true }
      try await ctx.env.ensureForeground(w)

      @MainActor func pageHasKeyboard() -> Bool {
        guard let view = w.firstResponder as? NSView else { return false }
        return view === br.view || view.isDescendant(of: br.view)
      }
      @MainActor func holder() -> String {
        let responder = w.firstResponder
        return responder === w ? "the window" : responder.map { String(describing: type(of: $0)) } ?? "nothing"
      }
      /// The page has the keyboard, at the top, nothing in it focused.
      @MainActor func atRest(_ label: String) async throws {
        try await ctx.env.ensureForeground(w)
        br.focusContent()
        _ = try await ctx.js(br, "(window.__dewFieldHold && window.__dewFieldHold.end(), document.activeElement && document.activeElement.blur(), scrollTo(0, 0), true)")
        try await ctx.waitUntil("\(label): the page has the keyboard to start", timeout: 3) { pageHasKeyboard() && !br.state.isEditableFocused }
      }
      /// When the last closing key was posted: how long the page then took to have the keyboard is logged (the hand-over's
      /// next turn, the time a key typed straight after the close can go to the window instead).
      @MainActor func closeKey(_ key: CGKeyCode, until done: (@MainActor () -> Bool)? = nil) async {
        await KeyboardHomeKeys.press(ctx, key, until: done)
      }
      /// After the close: the page has the keyboard again, with no click, and Page Down scrolls it.
      @MainActor func expectHome(_ label: String, capture: String? = nil, film: E2EWindowFilm? = nil) async throws {
        let home = await ctx.poll(timeout: 1.0, interval: 0.002) { pageHasKeyboard() }
        if home { ctx.log("\(label): the page had the keyboard \(Int((CACurrentMediaTime() - KeyboardHomeKeys.closedAt) * 1000)) ms after the key") }
        ctx.expect(home, "\(label): the page has the keyboard again", "the keyboard is with \(holder())")
        // From the top: the find bar searches its query as it opens and may have scrolled the page itself. A person's next
        // key comes a beat after the close, not in the same instant.
        _ = try await ctx.js(br, "(scrollTo(0, 0), true)")
        await ctx.sleep(0.2)
        let seen = (try? await ctx.js(br, "window.__pageDowns"))?.double ?? 0
        film?.key("Page Down")
        let scrolled = await KeyboardHomeKeys.pageDownScrolls(ctx, w) { ((try? await ctx.js(br, "scrollY"))?.double ?? 0) > 100 }
        let pageSaw = ((try? await ctx.js(br, "window.__pageDowns"))?.double ?? 0) > seen
        ctx.expect(scrolled, "\(label): Page Down scrolled the page",
                   "the keyboard is with \(holder()), the page \(pageSaw ? "saw" : "never saw") the key")
        if let capture { ctx.capture(w, capture) }
      }

      for mode in [ShortcutMappingMode.modern, .classic] {
        if env.settings.settings.shortcutMappingMode != mode { env.setMappingMode(mode) }
        let style = mode.title
        // The page shown, with nothing beside it (a side view left by the step before takes Esc first).
        if app.rightPanel.showing { withAppAnimation(.fastSnap) { app.rightPanel.showing = false } }
        try await ctx.clickRow(d, w, t["a"])
        try await ctx.waitUntil("\(style): the page shows", timeout: 5) { ctx.isDisplayed(d, w, t["a"]) && !app.rightPanel.showing }

        try await ctx.step("\(style): the find bar, Esc") {
          try await atRest("\(style) find")
          // On video when asked for (`DEW_E2E_RECORD_VIDEO=1`): a before/after of Esc, then Page Down.
          let film = E2EVideoRecorder.isRequested
            ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("find-esc-page-down-\(mode.rawValue)-video")) : nil
          ctx.onCleanup { _ = try? await film?.finish() }
          await ctx.sleep(0.5)
          film?.key("⌘F")
          env.run(.findText)
          try await ctx.waitUntil("\(style): the find bar's field has the keyboard", timeout: 3) { w.firstResponder is NSText }
          await ctx.sleep(0.8)
          film?.key("Esc")
          await closeKey(KeyboardHomeKeys.escape) { !tab.liveState.isFinding }
          try await ctx.waitUntil("\(style): the find bar closed", timeout: 3) { !tab.liveState.isFinding }
          try await expectHome("\(style), the find bar's Esc", capture: "find-esc-page-down-\(mode.rawValue)", film: film)
          await ctx.sleep(1.0)
          _ = try? await film?.finish()
        }

        for (key, name) in [(KeyboardHomeKeys.returnKey, "Return"), (KeyboardHomeKeys.escape, "Esc")] {
          try await ctx.step("\(style): a page's rename, \(name)") {
            try await atRest("\(style) rename \(name)")
            app.sidebar.renamingTabID = tab.id
            try await ctx.waitUntil("\(style): the rename field has the keyboard", timeout: 3) { w.firstResponder is NSText }
            await closeKey(key) { app.sidebar.renamingTabID == nil }
            try await ctx.waitUntil("\(style): the rename ended", timeout: 3) { app.sidebar.renamingTabID == nil }
            try await expectHome("\(style), a rename's \(name)")
          }
        }

        try await ctx.step("\(style): Lazy Search, Esc") {
          try await atRest("\(style) Lazy Search")
          env.presentLazySearch()
          try await ctx.waitUntil("\(style): Lazy Search's field has the keyboard", timeout: 3) {
            env.modals.modal?.isLazySearch == true && w.firstResponder is NSText
          }
          await closeKey(KeyboardHomeKeys.escape) { env.modals.modal == nil }
          try await ctx.waitUntil("\(style): Lazy Search closed", timeout: 3) { env.modals.modal == nil }
          try await expectHome("\(style), Lazy Search's Esc")
        }

        // Opened by their own keys, as a person does (Space is the page's under Classic: ⌘L there), then a real Esc.
        try await ctx.step("\(style): Lazy Search opened by its key, Esc") {
          try await atRest("\(style) Lazy Search by key")
          let opened: @MainActor () -> Bool = { env.modals.modal?.isLazySearch == true }
          if mode == .modern { await KeyboardHomeKeys.press(ctx, KeyboardHomeKeys.space, until: opened) } else {
            await KeyboardHomeKeys.press(ctx, KeyboardHomeKeys.l, flags: .maskCommand, until: opened)
          }
          try await ctx.waitUntil("\(style): Lazy Search's field has the keyboard", timeout: 3) {
            env.modals.modal?.isLazySearch == true && w.firstResponder is NSText
          }
          await closeKey(KeyboardHomeKeys.escape) { env.modals.modal == nil }
          try await ctx.waitUntil("\(style): Lazy Search closed", timeout: 3) { env.modals.modal == nil }
          try await expectHome("\(style), Lazy Search opened by its key, Esc")
        }

        try await ctx.step("\(style): Settings opened by ⌘,, Esc") {
          try await atRest("\(style) Settings by key")
          await KeyboardHomeKeys.press(ctx, KeyboardHomeKeys.comma, flags: .maskCommand) {
            if case .accountPreferences? = env.modals.modal { return true } else { return false }
          }
          try await ctx.waitUntil("\(style): Settings shows", timeout: 5) {
            if case .accountPreferences? = env.modals.modal { return true } else { return false }
          }
          await ctx.sleep(0.5)
          for _ in 0..<2 where env.modals.modal != nil {
            await closeKey(KeyboardHomeKeys.escape)
            _ = await ctx.poll(timeout: 1) { env.modals.modal == nil }
          }
          try ctx.require(env.modals.modal == nil, "\(style): Esc closed Settings")
          try await expectHome("\(style), Settings opened by ⌘,, Esc")
        }

        try await ctx.step("\(style): Settings, Esc") {
          try await atRest("\(style) Settings")
          env.modals.present(.accountPreferences(nil))
          try await ctx.waitUntil("\(style): Settings shows", timeout: 5) {
            if case .accountPreferences? = env.modals.modal { return true } else { return false }
          }
          await ctx.sleep(0.5)
          // Its search may have the keyboard (the AppKit app's does): the first Esc clears it if anything is typed, the next closes.
          for _ in 0..<2 where env.modals.modal != nil {
            await closeKey(KeyboardHomeKeys.escape)
            _ = await ctx.poll(timeout: 1) { env.modals.modal == nil }
          }
          try ctx.require(env.modals.modal == nil, "\(style): Esc closed Settings")
          try await expectHome("\(style), Settings' Esc")
        }

        /// A spot on the top bar's empty strip, drawn by `TopBarChromeNSView`; nil in a layout without one.
        @MainActor func topBarSpot() async throws -> NSPoint? {
          app.preferences.enableAutoHideTopBar = false
          await ctx.sleep(0.4)
          let frame = try ctx.unwrap(w.contentView?.superview, "the window's frame")
          let points = stride(from: CGFloat(12), to: CGFloat(40), by: 4).flatMap { down in
            stride(from: w.frame.width / 2, to: w.frame.width - 20, by: 4).map { NSPoint(x: $0, y: w.frame.height - down) }
          }
          guard let spot = points.first(where: { frame.hitTest($0) is TopBarChromeNSView }) else {
            ctx.log("\(style): no empty top-bar strip of `TopBarChromeNSView` in this app")
            return nil
          }
          return spot
        }

        try await ctx.step("\(style): a click on the top bar's empty strip") {
          guard let spot = try await topBarSpot() else { return }
          try await atRest("\(style) top bar")
          KeyboardHomeKeys.closedAt = CACurrentMediaTime()
          await E2EInput.click(at: spot, in: w)
          await ctx.sleep(0.3)
          try await expectHome("\(style), a click on the top bar")
        }

        // From a page field, under Classic a click on chrome brings the caret back (as Chrome after a click on its
        // toolbar): the page's own focus comes back with the keyboard, so a letter typed next goes into the field. Under
        // Modern the click leaves the field (`EmptyChromeClick`): the letter goes to the page, not into the field. Y: no
        // shortcut of Dew's.
        try await ctx.step("\(style): a click on the top bar's empty strip from a page field, then a letter") {
          guard let spot = try await topBarSpot() else { return }
          try await atRest("\(style) caret")
          _ = try await ctx.js(br, "(document.getElementById('text').value = '', document.getElementById('text').focus(), true)")
          try await ctx.waitUntil("\(style): the page field has the caret", timeout: 3) { pageHasKeyboard() && br.state.isEditableFocused }
          await E2EInput.click(at: spot, in: w)
          await ctx.sleep(0.3)
          KeyboardHomeKeys.press(KeyboardHomeKeys.y)
          let typed = await ctx.poll(timeout: 2) { (try? await ctx.js(br, "document.getElementById('text').value"))?.string == "y" }
          let value = (try? await ctx.js(br, "document.getElementById('text').value"))?.string ?? "?"
          let focused = (try? await ctx.js(br, "document.activeElement && document.activeElement.id"))?.string ?? ""
          if mode == .classic {
            ctx.expect(typed, "\(style), a click on the top bar from a page field: a letter typed next goes into the field",
                       "the field reads '\(value)', the page's focus is on '\(focused)', the keyboard is with \(holder())")
          } else {
            ctx.expect(!typed && focused != "text" && pageHasKeyboard(),
                       "\(style), a click on the top bar from a page field leaves the field: a letter typed next isn't in it",
                       "the field reads '\(value)', the page's focus is on '\(focused)', the keyboard is with \(holder())")
            _ = try? await ctx.js(br, "(window.__dewFieldHold && window.__dewFieldHold.end(), true)")
          }
          _ = try await ctx.js(br, "(document.getElementById('text').value = '', document.activeElement && document.activeElement.blur(), true)")
        }

        // The sidebar's empty space below the pages: a click there takes nothing of its own.
        try await ctx.step("\(style): a click in the sidebar's empty space") {
          let list = try ctx.unwrap(app.dragController.tabList?.table, "the page list")
          let last = list.convert(list.rect(ofRow: list.numberOfRows - 1), to: nil)
          let spot = NSPoint(x: last.midX, y: last.minY - 80)
          let hit = w.contentView?.superview?.hitTest(spot).map { String(describing: type(of: $0)) } ?? "nothing"
          try await atRest("\(style) sidebar")
          KeyboardHomeKeys.closedAt = CACurrentMediaTime()
          await E2EInput.click(at: spot, in: w)
          await ctx.sleep(0.3)
          ctx.log("\(style): the sidebar's empty space hit \(hit); the keyboard then with \(holder())")
          try await expectHome("\(style), a click in the sidebar's empty space")
        }

        try await ctx.step("\(style): an extension's popup docked on the side, closed") {
          guard let extensions = system.extensions,
                (try? ctx.requireExtensionActionPatch()) != nil else {
            ctx.log("\(style): no extension actions in this engine: the side popup isn't tried")
            return
          }
          let probe = try await ctx.probeExtension()
          try await ctx.waitUntil("the probe in the extensions model", timeout: 10) { extensions.model.info(probe.id) != nil }
          try await atRest("\(style) side popup")
          extensions.togglePopup(probe.id, placement: .side)
          try await ctx.waitUntil("\(style): the popup docked on the side", timeout: 10) { extensions.sidePopupExtensionID == probe.id }
          let took = await ctx.poll(timeout: 3) { w.firstResponder.map { extensions.popupBrowser(containing: $0) != nil } ?? false }
          guard took else {
            ctx.log("\(style): the side popup didn't take the keyboard (the keyboard is with \(holder())): nothing to give back")
            extensions.togglePopup(probe.id, placement: .side)
            return
          }
          KeyboardHomeKeys.closedAt = CACurrentMediaTime()
          extensions.togglePopup(probe.id, placement: .side)
          try await ctx.waitUntil("\(style): the side popup closed", timeout: 5) { extensions.sidePopupExtensionID == nil }
          try await expectHome("\(style), the side popup closing")
          if app.rightPanel.showing { withAppAnimation(.fastSnap) { app.rightPanel.showing = false } }
        }
      }
    }
  }
}

/// Real keys at the HID level: they reach the app in front as a person's do, in order with what the app does between.
@MainActor
enum KeyboardHomeKeys {
  static let escape: CGKeyCode = 53
  static let returnKey: CGKeyCode = 36
  static let pageDown: CGKeyCode = 121
  /// When the last closing key was posted (`closeKey`).
  static var closedAt = CACurrentMediaTime()
  static let space: CGKeyCode = 49
  static let l: CGKeyCode = 37
  static let comma: CGKeyCode = 43
  static let y: CGKeyCode = 16

  /// `key`, pressed again once only if what it does (`done`) hasn't happened a second later: in the test VMs the first
  /// posted key after a launch can reach neither the app nor the window server. (Whether a key-down reached the app
  /// can't be told from a monitor of ours: Dew's own monitors take Esc and single keys before it.) No `done`: once.
  /// Marks `closedAt` at each press.
  static func press(_ ctx: E2EContext, _ key: CGKeyCode, flags: CGEventFlags = [], until done: (@MainActor () -> Bool)?) async {
    closedAt = CACurrentMediaTime()
    press(key, flags: flags)
    guard let done else { return }
    if await ctx.poll(timeout: 1.0, interval: 0.002, { done() }) { return }
    ctx.log("key \(key): nothing happened in 1 s; pressed once more")
    closedAt = CACurrentMediaTime()
    press(key, flags: flags)
  }

  /// Page Down, then `scrolled` for up to 2 s. Once more only if the press never reached the app (no key-down in it): in
  /// the test VMs the first posted key after a launch can reach neither the app nor the window server. A press the app
  /// got that didn't scroll fails at once.
  static func pageDownScrolls(_ ctx: E2EContext, _ w: NSWindow, _ scrolled: @escaping () async -> Bool) async -> Bool {
    for attempt in 1...2 {
      var reached = false
      let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        if event.keyCode == pageDown { reached = true }
        return event
      }
      press(pageDown)
      let ok = await ctx.poll(timeout: 2) { await scrolled() }
      if let monitor { NSEvent.removeMonitor(monitor) }
      if ok || reached { return ok }
      ctx.log("Page Down \(attempt) never reached the app")
    }
    return false
  }

  /// ⌘ goes down and up around the key as on a keyboard (`flags` on the key alone: AppKit's menus still see ⌘ held).
  static func press(_ key: CGKeyCode, flags: CGEventFlags = []) {
    let source = CGEventSource(stateID: .hidSystemState)
    let command: CGKeyCode = 55
    if flags.contains(.maskCommand) {
      let down = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: true)
      down?.flags = .maskCommand
      down?.post(tap: .cghidEventTap)
    }
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
      event?.flags = flags
      event?.post(tap: .cghidEventTap)
    }
    if flags.contains(.maskCommand) {
      CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: false)?.post(tap: .cghidEventTap)
    }
  }
}
