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

    // Dew Agent's panel buttons run on a click while Dew's window isn't key (Private/).
    s.addTests(at: "firstClick.dewAgent")
  }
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
