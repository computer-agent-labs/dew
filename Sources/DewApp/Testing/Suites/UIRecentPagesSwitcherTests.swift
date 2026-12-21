#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Carbon.HIToolbox
import DewCore

/// The recent pages switcher (⌃Tab) driven by keys as a keyboard sends them: ⌃ goes down on its own, Tab with it, the
/// switcher's own keys while ⌃ stays down, then ⌃ let go.
extension UISuites {
  func addRecentPagesSwitcherTests(_ s: E2ESuite) {
    s.test("switcher: ⌃⇧Tab and ↑ go back up the list and Esc closes it without switching",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem, "command system").env
      let switcher = env.recentPages
      ctx.onCleanup {
        switcher.cancel()
        _ = E2EInput.releaseModifiersDown(fallback: w)
      }
      let order = try await recentPagesWorkspace(ctx, d, "Switcher keys")
      let keys = SwitcherKeys(window: w)

      try await ctx.step("⌃Tab twice, then ⌃⇧Tab: one back up") {
        keys.control(down: true)
        await keys.press(.tab)
        try await ctx.waitUntil("⌃Tab opens the switcher", timeout: 2) { switcher.isOpen }
        ctx.expectEqual(switcher.highlightedIndex, 1, "⌃Tab: the page before")
        await keys.press(.tab)
        ctx.expectEqual(switcher.highlightedIndex, 2, "Tab again: one further down")
        keys.shift(down: true)
        await keys.press(.tab)
        ctx.expectEqual(switcher.highlightedIndex, 1, "⌃⇧Tab: one back up")
        keys.shift(down: false)
        await keys.press(.upArrow)
        ctx.expectEqual(switcher.highlightedIndex, 0, "↑: one more up")
        await keys.press(.downArrow)
        await keys.press(.downArrow)
        ctx.expectEqual(switcher.highlightedIndex, 2, "↓ ↓: back down")
        keys.control(down: false)
        try await ctx.waitUntil("⌃ let go: the highlighted page is shown", timeout: 3) {
          !switcher.isOpen && d.e2eActiveTabID() == order[2]
        }
      }

      try await ctx.step("⌃⇧Tab from closed starts at the bottom of the list") {
        let shown = try ctx.unwrap(d.e2eActiveTabID(), "the page shown")
        keys.control(down: true)
        keys.shift(down: true)
        await keys.press(.tab)
        try await ctx.waitUntil("⌃⇧Tab opens the switcher", timeout: 2) { switcher.isOpen }
        ctx.expectEqual(switcher.highlightedIndex, switcher.pages.count - 1, "⌃⇧Tab: the last page")
        keys.shift(down: false)
        await keys.press(.escape)
        keys.control(down: false)
        await ctx.sleep(0.3)
        ctx.expectEqual(d.e2eActiveTabID(), shown, "Esc: still on the page")
      }

      try await ctx.step("Esc with ⌃ held closes it; letting go of ⌃ then switches nothing") {
        let shown = try ctx.unwrap(d.e2eActiveTabID(), "the page shown")
        keys.control(down: true)
        await keys.press(.tab)
        await keys.press(.tab)
        try await ctx.waitUntil("the switcher is shown", timeout: 2) { switcher.isVisible }
        _ = ctx.capture(w, "switcher-open")
        await keys.press(.escape)
        ctx.expect(!switcher.isOpen && !switcher.isVisible, "Esc closes the switcher with ⌃ still down")
        _ = ctx.capture(w, "switcher-esc")
        keys.control(down: false)
        await ctx.sleep(0.4)
        ctx.expectEqual(d.e2eActiveTabID(), shown, "⌃ let go after Esc: still on the page")
      }
    }

    s.test("switcher: holding ⌃ for ⌃Tab opens no workspace row with the Classic keys, and leaves another window's hold alone",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let env = system.env
      let switcher = env.recentPages
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let mode = env.shortcuts.mappingMode
      ctx.onCleanup {
        switcher.cancel()
        _ = E2EInput.releaseModifiersDown(fallback: w)
        env.setMappingMode(mode)
      }
      env.setMappingMode(.classic)
      _ = try await recentPagesWorkspace(ctx, d, "Switcher hold")
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY), in: w)
      await ctx.sleep(0.3)
      let keys = SwitcherKeys(window: w)
      @MainActor func rowOut() -> Bool { row.isVisible || app.sidebar.showWorkspaceNumbers }

      try await ctx.step("⌃ then Tab at once, ⌃ kept down past the hold: no row") {
        keys.control(down: true)
        await ctx.sleep(0.15)
        await keys.press(.tab)
        try await ctx.waitUntil("⌃Tab opens the switcher", timeout: 2) { switcher.isOpen }
        var cameOut = false
        for i in 0..<50 {
          if rowOut() { cameOut = true }
          if i == 40 { _ = ctx.capture(w, "switcher-hold-quick") }
          await ctx.sleep(0.03)
        }
        ctx.expect(!cameOut, "⌃ kept down for the switcher: no workspace row or numbers")
        await keys.press(.escape)
        keys.control(down: false)
        try await ctx.waitUntil("let go: nothing out", timeout: 2) { !rowOut() && !switcher.isOpen }
      }

      try await ctx.step("⌃ held long enough to open the row, then Tab: the row goes") {
        keys.control(down: true)
        try await ctx.waitUntil("⌃ held alone: the row opens", timeout: 3) { row.isSettledIdle }
        _ = ctx.capture(w, "switcher-hold-row")
        await keys.press(.tab)
        try await ctx.waitUntil("⌃Tab opens the switcher", timeout: 2) { switcher.isOpen }
        try await ctx.waitUntil("the switcher is shown", timeout: 2) { switcher.isVisible }
        await ctx.sleep(0.3)
        _ = ctx.capture(w, "switcher-hold-long")
        ctx.log("the switcher up: row out \(row.isVisible), numbers \(app.sidebar.showWorkspaceNumbers)")
        try await ctx.waitUntil("Tab with ⌃: the row goes", timeout: 2) { !rowOut() }
        var cameBack = false
        for _ in 0..<40 {
          if rowOut() { cameBack = true }
          await ctx.sleep(0.03)
        }
        ctx.expect(!cameBack, "⌃ still down with the switcher: the row stays away")
        await keys.press(.escape)
        var outAfterEsc = false
        for _ in 0..<35 {
          if rowOut() { outAfterEsc = true }
          await ctx.sleep(0.03)
        }
        ctx.expect(!outAfterEsc, "Esc with ⌃ still down: that ⌃ holds nothing")
        keys.control(down: false)
        await ctx.sleep(0.3)
        keys.control(down: true)
        try await ctx.waitUntil("⌃ let go and held afresh: the row opens", timeout: 3) { row.isVisible }
        keys.control(down: false)
        try await ctx.waitUntil("let go: the row goes", timeout: 2) { !rowOut() }
      }

      // The switcher is shared by the windows; only the active one's row goes for it. Another window's hold, which can't
      // see ⌃ go up while it isn't active, would otherwise stay blocked and ignore the next ⌃ held in it.
      try await ctx.step("⌃Tab in one window, then another window brought forward: a ⌃ held there opens its row") {
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let elsewhere = app.actions.createWorkspace(title: "Switcher elsewhere \(Int.random(in: 100...999))", icon: "🗂️", goTo: false)
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: elsewhere.id.uuidString) }
        let other = windows.openWindow(showing: elsewhere, frame: NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40,
                                                                       width: max(900, w.frame.width - 120), height: max(640, w.frame.height - 80)))
        let w2 = try ctx.unwrap(other.window, "the second window")
        ctx.onCleanup {
          if !other.isClosed { w2.close() }
          try? await ctx.env.ensureForeground(w)
        }
        other.setLeftPanel(showing: true, floating: false)
        let otherRow = try ctx.unwrap(other.workspaceRow, "the second window's row")
        try await ctx.env.ensureForeground(w2)
        try await ctx.waitUntil("the second window is the active one", timeout: 4) { other.isActiveWindow }
        keys.window = w2
        keys.control(down: true)
        try await ctx.waitUntil("⌃ held in the second window: its row opens", timeout: 5) { otherRow.isSettledIdle }

        // ⌃ still down, the first window comes forward: the second one last saw ⌃ down.
        try await ctx.env.ensureForeground(w)
        try await ctx.waitUntil("the first window is the active one, the second's row gone", timeout: 4) {
          app.isActiveWindow && !otherRow.isVisible
        }
        keys.window = w
        await keys.press(.tab)
        try await ctx.waitUntil("⌃Tab in the first window: the switcher is shown", timeout: 2) { switcher.isVisible }
        await ctx.sleep(0.1)
        await keys.press(.escape)
        keys.control(down: false)
        await ctx.sleep(0.2)

        // Brought forward as a click does it: no key reaches the second window's hold on the way.
        try await ctx.env.ensureForeground(w2)
        try await ctx.waitUntil("the second window is the active one again", timeout: 4) { other.isActiveWindow }
        await ctx.sleep(0.2)
        keys.window = w2
        keys.control(down: true)
        try await ctx.waitUntil("⌃ held in the second window: its row opens", timeout: 3) { otherRow.isVisible }
        keys.control(down: false)
        try await ctx.waitUntil("let go: the second window's row goes", timeout: 2) { !otherRow.isVisible }
      }
    }
  }
}

/// Four pages, shown one after the other, so the switcher lists them last shown first. Returns their ids in that order.
@MainActor
private func recentPagesWorkspace(_ ctx: E2EContext, _ d: any E2EShellDriving, _ title: String) async throws -> [String] {
  let names = ["a", "b", "c", "d"]
  let tree = try await ctx.workspace(d, title, tree: names.map { ($0, []) })
  for name in names {
    let id = try ctx.unwrap(tree.byName[name], "page \(name)")
    await d.e2eSelectTab(id: id)
    try await ctx.waitUntil("page \(name) shown", timeout: 3) { d.e2eActiveTabID() == id }
    await ctx.sleep(0.05)
  }
  return names.reversed().compactMap { tree.byName[$0] }
}

/// Keys as a keyboard sends them while ⌃ stays down: each modifier its own flagsChanged, each key a down and an up with
/// the modifiers held.
@MainActor
private final class SwitcherKeys {
  var window: NSWindow
  private(set) var held: NSEvent.ModifierFlags = []

  init(window: NSWindow) { self.window = window }

  func control(down: Bool) { modifier(.control, keyCode: UInt16(kVK_Control), down: down) }
  func shift(down: Bool) { modifier(.shift, keyCode: UInt16(kVK_Shift), down: down) }

  private func modifier(_ flag: NSEvent.ModifierFlags, keyCode: UInt16, down: Bool) {
    if down { held.insert(flag) } else { held.remove(flag) }
    if let e = E2EInput.flagsChanged(held, keyCode: keyCode, in: window) { E2EInput.dispatch(e) }
  }

  func press(_ key: E2EInput.Key) async {
    if let e = E2EInput.keyEvent(.keyDown, key: key, modifiers: held, in: window) { E2EInput.dispatch(e) }
    await E2EInput.settle(0.03)
    if let e = E2EInput.keyEvent(.keyUp, key: key, modifiers: held, in: window) { E2EInput.dispatch(e) }
    await E2EInput.settle(0.05)
  }
}
