#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Carbon
import DewCore

/// macOS's secure keyboard entry, which Chromium turns on while a page's password field has the keyboard. It's one switch
/// for the whole Mac: left on, other apps' shortcuts and text expanders stop hearing keys until Dew quits.
extension UISuites {
  func addSecureTypingTests(_ s: E2ESuite) {
    // Real clicks bring the other app forward: macOS doesn't hand an app the front on request while secure entry is on.
    s.test("secure typing: a page's password field lets go of macOS's secure keyboard entry when another Dew window or another app is in use, and takes it again on the way back",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      try ctx.requireChromiumPatch("secure-input-off-with-key-window", "0120 (secure entry off with the key window)")
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("no event-posting access: a real click brings the other app forward") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      let probe = try await ctx.probeExtension().id
      let login = try ctx.fixture("/extension/login.html")
      let ids = try await ctx.workspace(d, "Secure typing", tree: [("page", []), ("mini", []), ("plain", [])],
                                        urls: [login, try ctx.fixture("/extension/login.html", ["n": "mini"]), try ctx.fixture("/nav/a.html")])

      // Room at the screen's right for the other app's window.
      let original = w.frame, screen = try ctx.unwrap(w.screen, "its screen").visibleFrame
      w.setFrame(NSRect(x: screen.minX, y: screen.minY, width: screen.width - 180, height: screen.height), display: true)
      ctx.onCleanup { w.setFrame(original, display: true) }
      let beside = NSRect(x: screen.maxX - 150, y: screen.minY + 60, width: 120, height: 120)

      @MainActor func expect(_ on: Bool, _ label: String) async throws {
        if await ctx.poll(timeout: 3, { IsSecureEventInputEnabled() == on }) {
          // Still so once focus has settled.
          await ctx.sleep(0.5)
          if IsSecureEventInputEnabled() == on { return ctx.log("\(label): secure entry \(on ? "on" : "off")") }
        }
        try ctx.fail("\(label): secure entry is \(on ? "off" : "still on")")
      }
      /// Types into the page's password field, clicked first unless it should have the keyboard already.
      @MainActor func type(_ text: String, in b: any BrowserHandle, click: Bool = true, field: String = "#p", _ label: String) async throws {
        let window = try ctx.unwrap(b.view.window, "\(label): its window")
        let before = try await ctx.js(b, "document.querySelector('\(field)').value.length").double ?? 0
        if click { await E2EInput.click(at: try await ctx.windowPoint(for: field, handle: b), in: window) }
        await ctx.sleep(0.3)
        await E2EInput.type(text, in: window)
        _ = try await ctx.waitForJS(b, "document.querySelector('\(field)').value.length === \(Int(before) + text.count)", timeout: 5)
        try await expect(true, "\(label): typing a password")
      }
      /// The other app comes forward by a click on its window, then `window` is in use again.
      @MainActor func otherApp(_ label: String, back window: NSWindow, _ meanwhile: @MainActor () async throws -> Void = {}) async throws {
        let at = CGPoint(x: beside.midX, y: NSScreen.screens[0].frame.maxY - beside.midY)
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
          E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: .left))
          await ctx.sleep(0.08)
        }
        guard await ctx.poll(timeout: 5, { !NSApp.isActive }) else { try ctx.envBlocked("\(label): the click didn't bring the other app forward") }
        try await expect(false, "\(label): another app in front")
        try await meanwhile()
        try await ctx.env.ensureForeground(window, timeout: 8)
      }

      await d.e2eSelectTab(id: ids["page"])
      let page = try await ctx.readyBrowser(d, w, ids["page"], fixtureReady: false)
      await d.e2eOpenMiniWindow(tabID: ids["mini"])
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: ids["mini"]), "mini-window")
      ctx.env.registerOwnWindow(mini)
      try await ctx.waitUntil("the mini-window's page", timeout: 10) { d.e2eBrowser(tabID: ids["mini"]) != nil }
      let miniPage = try ctx.unwrap(d.e2eBrowser(tabID: ids["mini"]), "the mini-window's page")
      _ = try await ctx.waitForJS(miniPage, "document.readyState === 'complete'", timeout: 15)
      // Up before any password is typed: an app starting while secure entry is on doesn't get the front.
      _ = try await E2EOtherAppWindow(ctx, beside)
      try await ctx.env.ensureForeground(w, timeout: 8)
      guard !IsSecureEventInputEnabled() else { try ctx.envBlocked("secure entry is on before the test: another app holds it") }

      // Another Dew window: the main window's page lets go, and has it again with the keyboard back.
      try await type("madeup", in: page, "page")
      mini.makeKeyAndOrderFront(nil)
      try await expect(false, "page: the mini-window in use")
      w.makeKeyAndOrderFront(nil)
      try await expect(true, "page: the main window in use again")
      try await type("more", in: page, click: false, "page, back from the mini-window")

      // Another app. A page that moves the focus to its password field behind it doesn't turn secure entry on.
      try await otherApp("page", back: w) {
        _ = try await ctx.js(page, "(document.querySelector('#p').blur(), document.querySelector('#p').focus(), true)")
        try await expect(false, "page: its field focused by the page, behind the other app")
      }
      try await expect(true, "page: back in Dew")
      try await type("again", in: page, click: false, "page, back from the other app")

      // The other way round: a mini-window's page, with the main window on a page with no field.
      await d.e2eSelectTab(id: ids["plain"])
      try await expect(false, "page: another page in its place")
      mini.makeKeyAndOrderFront(nil)
      try await type("madeup", in: miniPage, "mini-window")
      w.makeKeyAndOrderFront(nil)
      try await expect(false, "mini-window: the main window in use")
      await d.e2eCloseTab(id: ids["mini"])

      // An extension's pop-up.
      try await ctx.env.ensureForeground(w)
      extensions.togglePopup(probe)
      ctx.onCleanup { extensions.closePopup() }
      try await ctx.waitUntil("the pop-up", timeout: 10) { extensions.popup?.handle != nil }
      let popup = try ctx.unwrap(extensions.popup?.handle, "the pop-up's page")
      _ = try await ctx.waitForJS(popup, "document.readyState === 'complete'", timeout: 15)
      _ = try await ctx.js(popup, """
        (() => { const p = document.createElement('input'); p.type = 'password'; p.id = 'made-up';
          p.style.cssText = 'position:fixed;left:16px;top:16px;width:160px;height:24px;z-index:2147483647'; document.body.append(p); return true })()
        """)
      await ctx.sleep(0.5)
      try await type("madeup", in: popup, field: "#made-up", "pop-up")
      try await otherApp("pop-up", back: w)
    }
  }
}
