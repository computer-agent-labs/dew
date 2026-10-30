import AppKit
import DewCore

/// Password managers' menus under login fields (Bitwarden's "inline menu"), end to end in the real shell (part of the
/// `cmd` suite). The probe extension copies Bitwarden's steps on `/extension/login.html`: a focused field asks the
/// service worker, which needs the field's tab to be the active tab of the "current window" (Bitwarden loads the menu's
/// logins for that tab only), messages the top frame to add an extension iframe in a closed shadow root, and answers
/// that frame's port with its position, which the page applies only while `document.hasFocus()`.
extension CommandTrackSuites {
  static func inlineMenuTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

    s.test("inline menu: a password manager's menu opens under a clicked login field, after tab switches and its popup",
           timeout: 120, requires: web.union([.foreground])) { ctx in   // the page's focus events need the app in front
      let (d, w, foreground) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("probe in the extensions model", timeout: 10) { extensions.model.info(probe.id) != nil }
      if let modal = E2EDrivers.commands?.e2ePresentedModalID {
        ctx.log("modal \(modal) up at the start: dismissed")
        system.env.modals.dismiss()
        try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
      }
      if !w.isKeyWindow { ctx.log("key window: \(NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none"), app active \(NSApp.isActive)") }
      let ws = d.e2eCurrentWorkspaceID()
      let a = await d.e2eCreateTab(url: try ctx.fixture("/extension/login.html", ["tab": "A"]), workspaceID: ws, parentID: nil, select: true)
      let b = await d.e2eCreateTab(url: try ctx.fixture("/extension/login.html", ["tab": "B"]), workspaceID: ws, parentID: nil, select: false)

      /// Shows `tab`, clicks into `field` and returns what the probe's inline menu saw.
      @MainActor func open(_ tab: String, _ field: String, _ label: String) async throws {
        await d.e2eSelectTab(id: tab)
        try await ctx.waitUntil("\(label): page displayed", timeout: 10) { ctx.isDisplayed(d, w, tab) }
        let br = try ctx.unwrap(d.e2eBrowser(tabID: tab), "\(label) browser")
        try await ctx.waitForJS(br, "window.__ready === true && document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
        _ = try await ctx.js(br, "(document.activeElement && document.activeElement.blur(), ['menufocus', 'menuopen', 'menu'].forEach(k => { document.documentElement.removeAttribute('data-dewprobe-' + k); delete window.__result[k]; }), true)")
        if foreground && ctx.canUseRealInput(w) {
          await E2EInput.click(at: try await ctx.pagePoint("#\(field)", in: br), in: w)
        } else {
          try await ctx.focusField(field, in: br, window: w)
        }
        let focused = await ctx.poll(timeout: 4) { (try? await ctx.js(br, "!!window.__result.menufocus").bool) == true }
        if !focused && !(NSApp.isActive && w.isKeyWindow) {
          try ctx.skip("\(label): the page got no focus event with another app in front (\(ctx.env.frontmostAppDescription)); needs the app in front")
        }
        let opened = try await ctx.waitForJS(br, "window.__result.menuopen || null", timeout: 10)
        ctx.expect(opened["appended"].string == "appended" || opened["appended"].string == "present", "\(label): the service worker reached the page's top frame", opened.brief())
        ctx.expect(opened["frame"]["parentFrameId"].int == -1, "\(label): webNavigation.getFrame finds the field's frame", opened.brief())
        ctx.expectEqual(opened["currentTabId"].int, opened["senderTabId"].int,
                        "\(label): tabs.query({active, windowId: WINDOW_ID_CURRENT}) is the field's tab (Bitwarden loads its logins for it)")
        ctx.expectEqual(opened["lastFocusedTabId"].int, opened["senderTabId"].int, "\(label): the last focused window's active tab is the field's tab")
        let menu = try await ctx.waitForJS(br, "window.__result.menu || null", timeout: 10)
        ctx.expectEqual(menu["portTabId"].int, opened["senderTabId"].int, "\(label): the menu frame's port belongs to the page's tab")
        let focus = try await ctx.js(br, "window.__result.menufocus || null")
        ctx.log("\(label): focus \(focus.brief()), menu \(menu.brief()), key=\(w.isKeyWindow) active=\(NSApp.isActive)")
        if NSApp.isActive && w.isKeyWindow {
          ctx.expect(menu["hasFocus"] == .bool(true), "\(label): document.hasFocus() while the field is focused (Bitwarden places its menu only then)", menu.brief())
          ctx.expectEqual(menu["width"].int, 240, "\(label): the menu frame got its size")
          ctx.capture(w, "inline-menu-\(label.replacingOccurrences(of: " ", with: "-"))")
        } else {
          ctx.log("\(label): window not key; document.hasFocus() not checked")
        }
      }

      try await ctx.step("first tab") { try await open(a, "u", "tab A") }
      try await ctx.step("another tab") { try await open(b, "p", "tab B") }
      try await ctx.step("back to the first tab") { try await open(a, "p", "tab A again") }
      try await ctx.step("after the extension's popup (where a password manager is unlocked)") {
        extensions.togglePopup(probe.id, placement: .anchored)
        try await ctx.waitUntil("popup open", timeout: 15) { extensions.popup?.handle != nil }
        let popup = try ctx.unwrap(extensions.popup?.handle, "popup browser")
        try await ctx.waitForJS(popup, "!!document.getElementById('q')", timeout: 10)
        try await ctx.focusField("q", in: popup, window: w)
        await ctx.typeKeys("pw", in: w)
        extensions.closePopup(returnToManager: false)
        await ctx.sleep(0.5)
        try await open(a, "u", "tab A after popup")
      }
    }
  }
}
