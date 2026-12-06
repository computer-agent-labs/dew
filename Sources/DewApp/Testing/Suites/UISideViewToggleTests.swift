#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The split screen's toggles: opening the right panel sets its content width first and
/// its width 10 ms later, and the side views' toggles (cheat sheet, extensions, downloads) read
/// the width: one pressed again in between saw the panel closed and opened it again. Each toggle is pressed twice inside
/// that step (both presses delivered before the app runs anything else, the second checked to arrive while the panel is
/// still opening: on that side view, its width not set yet), three times over: the panel ends closed. Then one press opens it
/// on that side view and one more closes it.
extension UISuites {
  func addSideViewToggleTests(_ s: E2ESuite) {
    s.test("side views: a side view's toggle pressed again while the panel opens closes it (cheat sheet, extensions, downloads)",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      ctx.onCleanup {
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      let t = try await ctx.workspace(d, "Side toggles", tree: [("p", [])], urls: [try ctx.fixture("/tab", ["n": "81"])])
      try await ctx.clickRow(d, w, t["p"])
      _ = try await ctx.readyBrowser(d, w, t["p"])
      try await ctx.env.ensureForeground(w)

      @MainActor func closePanel() async {
        withAppAnimation(.fastSnap) { panel.showing = false }
        _ = await ctx.poll(timeout: 2) { !panel.showing }
        // On another side view while closed: a press whose open ran has switched it (see `opening`).
        panel.sideViewType = .home
        await ctx.sleep(0.6)
      }
      /// The window holds the keyboard (a single-key shortcut isn't typing in the page).
      @MainActor func keyboardToWindow() {
        w.makeFirstResponder(nil)
      }

      var failures: [String] = []
      // Pairs whose second press didn't come while the panel was opening: they wouldn't test the race.
      var notOpening: [String] = []
      let toggles: [(String, CommandID, SideViewType)] = [
        ("cheat sheet", .toggleCheatSheet, .cheatSheet),
        ("extensions", .toggleExtensionsManager, .extensions),
      ]
      var pressed = 0
      for (name, id, type) in toggles {
        guard let key = commands.env.shortcuts.shortcuts(for: id).first else { ctx.log("\(name): no key in this mapping, skipped"); continue }
        pressed += 1
        for pair in 1...3 {
          await closePanel()
          keyboardToWindow()
          LagInput.pressNow(key, in: w)
          // The first press opened it (it switched the side view) and its width step hasn't run yet (nothing ran since).
          let opening = !panel.showing && panel.sideViewType == type
          LagInput.pressNow(key, in: w)
          await ctx.sleep(1)
          ctx.log("\(name): pair \(pair), second press while opening \(opening), panel \(panel.showing ? "open on \(panel.sideViewType.rawValue)" : "closed")")
          if !opening { notOpening.append("\(name) pair \(pair)") }
          if panel.showing { failures.append("\(name): pressed twice while opening, it ended open") }
        }
        await closePanel()
        keyboardToWindow()
        await LagInput.press(key, in: w)
        if await ctx.poll(timeout: 3, { panel.showing && panel.sideViewType == type }) {
          await ctx.sleep(0.6)
          await LagInput.press(key, in: w)
          if !(await ctx.poll(timeout: 3) { !panel.showing }) { failures.append("\(name): pressed on its open panel, it stayed open") }
        } else {
          failures.append("\(name): one press didn't open it")
        }
        await ctx.sleep(0.6)
      }
      ctx.expect(pressed > 0, "some side view has a key in this mapping")

      // Downloads has no key by default: its command run twice in one turn (two inputs in one run-loop pass).
      await closePanel()
      commands.env.run(.toggleDownloadsManager)
      let downloadsOpening = !panel.showing && panel.sideViewType == .downloadManager
      commands.env.run(.toggleDownloadsManager)
      await ctx.sleep(1)
      ctx.log("downloads: run twice in one turn, second while opening \(downloadsOpening), panel \(panel.showing ? "open" : "closed")")
      if !downloadsOpening { notOpening.append("downloads") }
      if panel.showing { failures.append("downloads: twice in one turn left it open") }
      await closePanel()

      ctx.expect(notOpening.isEmpty, "every second press came while the panel was still opening", notOpening.joined(separator: ", "))
      ctx.expect(failures.isEmpty, "each side view's toggle pressed again while the panel opens closes it", failures.joined(separator: "; "))
    }

    // No "Read more...": "Got it!" alone, still in the card.
    s.test("side views: the home's New Side Page shows ⇧Space's command's keys (else New side page's), live: the default, a remap, none",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let store = try ctx.unwrap(app.commandSystem?.env.shortcuts, "shortcuts")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      ctx.onCleanup {
        store.resetToDefault(.lazySearchInSide)
        store.resetToDefault(.newPageInSide)
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      store.resetToDefault(.lazySearchInSide)
      store.resetToDefault(.newPageInSide)
      panel.sideViewType = .home
      panel.showing = true
      _ = try await ctx.visibleControl("sideView.home.newSidePage", in: w, "New Side Page")
      // The tag is a probe inside the button (`ViewAnchors.place`): the button is its superview.
      @MainActor func label() -> String { E2EViewFrames.tagged("sideView.home.newSidePage", in: w)?.view.superview?.accessibilityLabel() ?? "" }
      // Each step's keys read from the command itself, not from `newSideKeys`, so a wrong fallback fails.
      @MainActor func showing(_ command: CommandID) -> String { "New Side Page, \(Keycap.spokenKeys(app.keycaps(command)))" }
      // The default: ⇧Space in Modern (the shortcut New Side Page shows, 2026-12-05); ⌥⌘T in Classic, where single keys
      // are off.
      ctx.log("Search in a new side page's default keys: \(app.keycaps(.lazySearchInSide))")
      let first: CommandID = app.keycaps(.lazySearchInSide).isEmpty ? .newPageInSide : .lazySearchInSide
      ctx.expect(!app.keycaps(first).isEmpty, "New Side Page has keys by default (⇧Space in Modern, ⌥⌘T in Classic)")
      try await ctx.waitUntil("its keys are \(first)'s", timeout: 3) { label() == showing(first) }
      let before = label()
      store.setShortcuts([Shortcut("n", [.control, .option])], for: .lazySearchInSide)
      try await ctx.waitUntil("a remap shows at once", timeout: 3) { label() == showing(.lazySearchInSide) && label() != before }
      // New side page bound, so the fallback has keys to show in either mode.
      store.setShortcuts([Shortcut("j", [.control, .option])], for: .newPageInSide)
      store.setShortcuts([], for: .lazySearchInSide)
      try await ctx.waitUntil("Search in a new side page unbound: New side page's keys", timeout: 3) {
        !app.keycaps(.newPageInSide).isEmpty && label() == showing(.newPageInSide)
      }
      store.setShortcuts([], for: .newPageInSide)
      try await ctx.waitUntil("no binding: no keys", timeout: 3) { label() == "New Side Page" }
      _ = ctx.capture(w, "side-home-unbound")
    }

    s.test("side views: the extensions info card opens from its ?, shows its tips with Got it! inside it, and Got it! closes it",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      ctx.onCleanup {
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      panel.sideViewType = .extensions
      panel.showing = true
      let toggle = try await ctx.visibleControl("extensions.info.toggle", in: w, "the ? by Extensions")
      if E2EViewFrames.frame("extensions.info", in: w) == nil {
        await E2EInput.click(at: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
      }
      let card = try await ctx.visibleControl("extensions.info", in: w, "the info card")
      let gotIt = try await ctx.visibleControl("extensions.info.gotIt", in: w, "Got it!")
      await ctx.sleep(0.4)
      _ = ctx.capture(w, "extensions-info-card")
      ctx.expect(card.insetBy(dx: -1, dy: -1).contains(gotIt), "Got it! is inside the card", "card \(card), Got it! \(gotIt)")
      ctx.expect(card.maxX - gotIt.maxX < 40, "at its trailing edge", "card \(card), Got it! \(gotIt)")
      ctx.expect(gotIt.width > 40 && gotIt.height > 20, "and full size", "\(gotIt)")
      await E2EInput.click(at: NSPoint(x: gotIt.midX, y: gotIt.midY), in: w)
      try await ctx.waitUntil("Got it! closed the card", timeout: 3) { E2EViewFrames.frame("extensions.info", in: w) == nil }
    }
  }
}
