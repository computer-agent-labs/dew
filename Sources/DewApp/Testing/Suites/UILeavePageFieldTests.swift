#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Leaving a page's field under Modern (design rule M12, `EmptyChromeClick`, `PageFocusScripts.leaveField`): a click on
/// the top bar's or the sidebar's empty space, and Esc twice on a page that takes its field back, each leave the field,
/// so Space opens Lazy Search. A page that keeps taking a field stays out of it through Dew's own keys, until a key
/// reaches it, and the person's own input in the page (a click on a button that focuses an editor in a frame, a ⌘ key
/// that opens the page's palette) lets it focus one at once. A click on the sidebar's own space leaves the field too; a
/// click on a control doesn't. Classic keeps the field. Real keys at the HID level (`KeyboardHomeKeys`). (One Esc in a
/// cross-origin frame's field left it on main already: the main frame's blur of the frame element moves the focus out,
/// so it isn't a step here.)
extension UISuites {
  func addLeavePageFieldTests(_ s: E2ESuite) {
    s.test("leave a page's field (Modern): a click on the top bar's or the sidebar's empty space, or Esc twice on a page that takes the field back, leaves it, and Space opens Lazy Search (Classic keeps the field)",
           timeout: 240, requires: [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let env = system.env
      let saved = (mode: env.settings.settings.shortcutMappingMode, sidebar: app.layout.showLeftPanel,
                   autoHide: app.preferences.enableAutoHideTopBar)
      ctx.onCleanup {
        env.modals.dismiss()
        if env.settings.settings.shortcutMappingMode != saved.mode { env.setMappingMode(saved.mode) }
        app.layout.showLeftPanel = saved.sidebar
        app.preferences.enableAutoHideTopBar = saved.autoHide
      }
      let t = try await ctx.workspace(d, "Leave a field", tree: [("a", [])], urls: [try ctx.fixture("/focus/leave.html")])
      try await ctx.clickRow(d, w, t["a"])
      let br = try await ctx.readyBrowser(d, w, t["a"])
      if !app.layout.showLeftPanel { app.layout.showLeftPanel = true }
      app.preferences.enableAutoHideTopBar = false
      if app.rightPanel.showing { withAppAnimation(.fastSnap) { app.rightPanel.showing = false } }
      try await ctx.env.ensureForeground(w)

      @MainActor func pageHasKeyboard() -> Bool {
        guard let view = w.firstResponder as? NSView else { return false }
        return view === br.view || view.isDescendant(of: br.view)
      }
      @MainActor func holder() -> String {
        let responder = w.firstResponder
        return responder === w ? "the window" : responder.map { String(describing: type(of: $0)) } ?? "nothing"
      }
      @MainActor func active() async -> String {
        (try? await ctx.js(br, "document.activeElement ? (document.activeElement.id || document.activeElement.tagName) : 'none'"))?.string ?? "?"
      }
      /// The page has the keyboard and `id` has the focus, the hold of a step before ended (as a click in the page would).
      @MainActor func focusField(_ label: String, _ id: String) async throws {
        try await ctx.env.ensureForeground(w)
        if env.modals.modal != nil { env.modals.dismiss() }
        br.focusContent()
        _ = try await ctx.js(br, "(window.__relentless = false, window.__paletteKey = null, document.getElementById('palette').style.display = 'none', (h => h && (h.endAll || h.end).call(h))(window.__dewFieldHold), scrollTo(0, 0), document.getElementById(\(ctx.jsString(id))).focus(), true)")
        try await ctx.waitUntil("\(label): the page's field has the focus", timeout: 3) { pageHasKeyboard() && br.state.isEditableFocused }
      }
      /// No field has the focus, the page still has the keyboard, and a real Space opens Lazy Search (Esc closes it).
      @MainActor func expectLeft(_ label: String) async throws {
        let left = await ctx.poll(timeout: 1.5) { !br.state.isEditableFocused }
        let focusNow = await active()
        ctx.expect(left, "\(label): the page's field was left", "the focus is on '\(focusNow)'")
        ctx.expect(pageHasKeyboard(), "\(label): the page still has the keyboard", "the keyboard is with \(holder())")
        guard left else { return }
        let opened: @MainActor () -> Bool = { env.modals.modal?.isLazySearch == true }
        await KeyboardHomeKeys.press(ctx, KeyboardHomeKeys.space, until: opened)
        let didOpen = await ctx.poll(timeout: 2) { opened() }
        let focusThen = await active()
        ctx.expect(didOpen, "\(label): Space opened Lazy Search", "the focus is on '\(focusThen)', the keyboard is with \(holder())")
        if didOpen {
          await KeyboardHomeKeys.press(ctx, KeyboardHomeKeys.escape) { env.modals.modal == nil }
          _ = await ctx.poll(timeout: 2) { env.modals.modal == nil }
        }
      }
      /// A spot on the top bar's empty strip (`TopBarChromeNSView`).
      @MainActor func topBarSpot() async throws -> NSPoint {
        await ctx.sleep(0.4)
        let frame = try ctx.unwrap(w.contentView?.superview, "the window's frame")
        let points = stride(from: CGFloat(12), to: CGFloat(40), by: 4).flatMap { down in
          stride(from: w.frame.width / 2, to: w.frame.width - 20, by: 4).map { NSPoint(x: $0, y: w.frame.height - down) }
        }
        return try ctx.unwrap(points.first { frame.hitTest($0) is TopBarChromeNSView }, "an empty top-bar strip")
      }
      /// Under the sidebar's last page: the list's empty space.
      @MainActor func sidebarSpot() throws -> NSPoint {
        let list = try ctx.unwrap(app.dragController.tabList?.table, "the page list")
        let last = list.convert(list.rect(ofRow: list.numberOfRows - 1), to: nil)
        return NSPoint(x: last.midX, y: last.minY - 80)
      }
      /// A spot on the sidebar's own space, past its controls: `EmptyChromeClickNSView` (today's app) or `TwinSidebar`
      /// itself (the AppKit app).
      @MainActor func sidebarMarginSpot() throws -> NSPoint {
        let frame = try ctx.unwrap(w.contentView?.superview, "the window's frame")
        let names: Set<String> = ["EmptyChromeClickNSView", "TwinSidebar"]
        for y in stride(from: w.frame.height - 70, to: CGFloat(40), by: -6) {
          for x in stride(from: CGFloat(2), to: CGFloat(320), by: 2) {
            let point = NSPoint(x: x, y: y)
            if let hit = frame.hitTest(point), names.contains(String(describing: type(of: hit))) { return point }
          }
        }
        // No such view (an app without the hook): the first spot, in the same order, where the sidebar's SwiftUI
        // background takes the click, left of the page list's right edge.
        let list = try ctx.unwrap(app.dragController.tabList?.table, "the page list")
        let right = list.convert(list.bounds, to: nil).maxX
        for y in stride(from: w.frame.height - 70, to: CGFloat(40), by: -6) {
          for x in stride(from: CGFloat(2), to: min(CGFloat(320), right), by: 2) {
            let point = NSPoint(x: x, y: y)
            if let hit = frame.hitTest(point), String(describing: type(of: hit)).contains("Hosting") {
              ctx.log("the sidebar's margin: no hook view; clicking \(point), on \(String(describing: type(of: hit)))")
              return point
            }
          }
        }
        return try ctx.unwrap(nil as NSPoint?, "a spot on the sidebar's own space")
      }
      /// A firm leave by a click on the top bar: no field has the focus, and the hold is on.
      @MainActor func firmLeave(_ label: String) async throws {
        let spot = try await topBarSpot()
        await E2EInput.click(at: spot, in: w)
        try await ctx.waitUntil("\(label): the field was left", timeout: 2) { !br.state.isEditableFocused }
      }
      /// A ⌘ + letter Dew binds to nothing (nor the system's menus), so it goes to the page.
      @MainActor func unboundCommandLetter() throws -> Character {
        let bound = Set(env.shortcuts.appMapping.entries.flatMap(\.shortcuts))
        let letter = "jyiuobeg".first { !bound.contains(Shortcut(ShortcutKey.fromTranslated($0), .command)) }
        return try ctx.unwrap(letter, "a ⌘ + letter Dew doesn't bind")
      }
      /// Esc, then Esc again 0.2 s later: a double Esc (both reach the page).
      @MainActor func doubleEscape() async {
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        await ctx.sleep(0.2)
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
      }

      // Modern
      if env.settings.settings.shortcutMappingMode != .modern { env.setMappingMode(.modern) }

      try await ctx.step("Modern: a click on the top bar's empty strip leaves the page's field") {
        let spot = try await topBarSpot()
        try await focusField("Modern top bar", "plain")
        await E2EInput.click(at: spot, in: w)
        try await expectLeft("Modern, a click on the top bar")
      }

      try await ctx.step("Modern: a click in the sidebar's empty space leaves the page's field") {
        let spot = try sidebarSpot()
        try await focusField("Modern sidebar", "plain")
        await E2EInput.click(at: spot, in: w)
        try await expectLeft("Modern, a click in the sidebar's empty space")
      }

      try await ctx.step("Modern: Esc twice on a field whose Esc puts the focus back leaves it") {
        try await focusField("Modern returning", "returning")
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        await ctx.sleep(0.2)
        ctx.log("Modern, returning: after one Esc the field \(br.state.isEditableFocused ? "had the focus back" : "was left")")
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        await ctx.sleep(0.5)
        try await expectLeft("Modern, Esc twice on a field whose Esc puts the focus back")
      }

      try await ctx.step("Modern: Esc twice on a page that keeps taking a field; Dew's keys don't give it back, a key that reaches the page does") {
        try await focusField("Modern relentless", "relentless")
        _ = try await ctx.js(br, "(window.__relentless = true, true)")
        await doubleEscape()
        // Longer than a 1 s timer would hold it: the hold lasts until input, so a page that keeps trying stays out.
        await ctx.sleep(1.5)
        try await expectLeft("Modern, Esc twice on a page that keeps taking a field")
        await ctx.sleep(0.6)
        let stillOut = !br.state.isEditableFocused
        let focusNow = await active()
        ctx.expect(stillOut, "Modern: Space and Esc (Dew's keys) didn't give the page its field back", "the focus is on '\(focusNow)'")
        // Y: no shortcut of Dew's, so it reaches the page, which takes its field again.
        let keysBefore = (try? await ctx.js(br, "window.__keys.length"))?.double ?? 0
        KeyboardHomeKeys.press(KeyboardHomeKeys.y)
        let back = await ctx.poll(timeout: 2) { br.state.isEditableFocused }
        let reached = ((try? await ctx.js(br, "window.__keys.length"))?.double ?? 0) > keysBefore
        let focusAfter = await active()
        ctx.expect(back, "Modern: a key that reached the page ended the hold (the page took its field again)",
                   "the page \(reached ? "saw" : "never saw") the key, the focus is on '\(focusAfter)'")
        _ = try await ctx.js(br, "(window.__relentless = false, document.activeElement && document.activeElement.blur(), true)")
      }

      try await ctx.step("Modern: a click on the sidebar's own space (its margin) leaves the page's field") {
        let spot = try sidebarMarginSpot()
        try await focusField("Modern sidebar margin", "plain")
        await E2EInput.click(at: spot, in: w)
        try await expectLeft("Modern, a click on the sidebar's margin")
      }

      try await ctx.step("Modern: a click on a control (the current page's row) leaves the page's field alone") {
        try await focusField("Modern row", "plain")
        try await ctx.clickRow(d, w, t["a"])
        await ctx.sleep(0.5)
        let focusNow = await active()
        ctx.expect(br.state.isEditableFocused && focusNow == "plain", "Modern: a click on the current page's row kept the page's field",
                   "the focus is on '\(focusNow)', the keyboard is with \(holder())")
      }

      // After a firm leave, the person's own input in the page lets it focus a field again at once, in any frame.
      try await ctx.step("Modern: after a firm leave, a click on a page button that focuses an editor in its frame focuses it") {
        try await focusField("Modern frame editor", "plain")
        try await firmLeave("Modern frame editor")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#edit", handle: br), in: w)
        let focused = await ctx.poll(timeout: 2) { br.state.isEditableFocused }
        let focusNow = await active()
        ctx.expect(focused && focusNow == "frame-editor", "Modern: the page's button focused the editor in its frame after a firm leave",
                   "the focus is on '\(focusNow)'")
      }

      try await ctx.step("Modern: after a firm leave, a ⌘ key Dew doesn't bind opens the page's palette with its field focused") {
        let letter = try unboundCommandLetter()
        let keyCode = try ctx.unwrap(USKeyLayout.keyCode(for: letter), "the key of ⌘\(letter)")
        try await focusField("Modern palette", "plain")
        try await firmLeave("Modern palette")
        _ = try await ctx.js(br, "(window.__paletteKey = \(ctx.jsString(String(letter))), true)")
        await KeyboardHomeKeys.press(ctx, CGKeyCode(keyCode), flags: .maskCommand) { br.state.isEditableFocused }
        let focused = await ctx.poll(timeout: 2) { br.state.isEditableFocused }
        let focusNow = await active()
        ctx.expect(focused && focusNow == "palette", "Modern: ⌘\(letter) opened the page's palette with its field focused after a firm leave",
                   "the focus is on '\(focusNow)'")
      }

      // Classic: unchanged (these pin what must not move, so they pass on main as well).
      env.setMappingMode(.classic)

      try await ctx.step("Classic: Esc twice and a click on the top bar keep the page's field; a letter types into it") {
        let spot = try await topBarSpot()
        try await focusField("Classic", "plain")
        _ = try await ctx.js(br, "(document.getElementById('plain').value = '', true)")
        await doubleEscape()
        await E2EInput.click(at: spot, in: w)
        await ctx.sleep(0.4)
        KeyboardHomeKeys.press(KeyboardHomeKeys.y)
        let typed = await ctx.poll(timeout: 2) { (try? await ctx.js(br, "document.getElementById('plain').value"))?.string == "y" }
        let focusNow = await active()
        ctx.expect(typed, "Classic: the field kept the focus and Y typed into it",
                   "the focus is on '\(focusNow)', the keyboard is with \(holder())")
        _ = try await ctx.js(br, "(document.getElementById('plain').value = '', document.activeElement && document.activeElement.blur(), true)")
      }
    }
  }
}
