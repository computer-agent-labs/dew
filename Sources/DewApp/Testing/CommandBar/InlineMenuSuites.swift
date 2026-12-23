#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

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
        try await ctx.waitUntil("popup closed", timeout: 5) { extensions.popup == nil && popup.view.window == nil }
        try await open(a, "u", "tab A after popup")
      }
    }

    // Measured for both engines (DEW_ENGINE_EXTENSION_BROAD_VOTER=1 keeps the broad voter): the time
    // from the click to the menu with the worker running and after it stopped. With patch 0016's lease, also: the
    // asked worker is boosted, and the boost ends once the person stops, however often the page's script pings it.
    s.test("inline menu: opens with the worker running and stopped; with the lease (patch 0016) the worker is boosted while asked and not after",
           timeout: 180, requires: web.union([.foreground])) { ctx in
      let (d, w, foreground) = try await ctx.commandTrackShell()
      _ = try await ctx.probeExtension()
      let tab = await d.e2eCreateTab(url: try ctx.fixture("/extension/login.html", ["tab": "lease"]),
                                     workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tab) }
      let br = try ctx.unwrap(d.e2eBrowser(tabID: tab), "browser")
      try await ctx.waitForJS(br, "window.__ready === true && document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
      let leases = DewEngineBootstrap.diagnostics(br)["extensionLeases"] != nil
      let seconds = Double(ProcessInfo.processInfo.environment["DEW_ENGINE_EXTENSION_LEASE_SECONDS"] ?? "") ?? 10
      let mode = DewEngineBootstrap.diagnostics(br)["extensionPriority"] as? String ?? "?"
      ctx.log("extension priority: \(mode)" + (leases ? ", lease of \(Int(seconds)) s (patch 0016)" : ", no lease"))
      @MainActor func state() -> (leases: Int, boosted: Int) {
        let diag = DewEngineBootstrap.diagnostics(br)
        return ((diag["extensionLeases"] as? Int) ?? 0, (diag["extensionLeaseBoostedWorkers"] as? Int) ?? 0)
      }
      /// Clicks (or focuses) `field` and waits for the probe's menu; the worker's answer (with its start time).
      @MainActor func openMenu(_ field: String, _ label: String) async throws -> JSONValue {
        _ = try await ctx.js(br, "(document.activeElement && document.activeElement.blur(), ['menufocus', 'menuopen', 'menu'].forEach(k => { document.documentElement.removeAttribute('data-dewprobe-' + k); delete window.__result[k]; }), true)")
        let start = Date()
        let person = foreground && ctx.canUseRealInput(w)
        if person {
          await E2EInput.click(at: try await ctx.pagePoint("#\(field)", in: br), in: w)
        } else {
          try await ctx.focusField(field, in: br, window: w)
        }
        _ = try await ctx.waitForJS(br, "window.__result.menu || null", timeout: 10)
        let ms = Date().timeIntervalSince(start) * 1000
        let asked = state()  // at once: with the 3 s arm a slow answer's lease ends soon after
        let opened = try await ctx.waitForJS(br, "window.__result.menuopen || null", timeout: 10)
        ctx.metric("inline_menu.\(label)_ms", ms)
        ctx.log("\(label) worker: menu in \(Int(ms)) ms; leases \(asked.leases), boosted workers \(asked.boosted)")
        // A focus from script leases once a page (the page's first message already did): only a click is checked, and
        // only an answer within the lease (a slower one's lease may have ended by now).
        if leases && person && ms < seconds * 1000 {
          ctx.expect(asked.boosted >= 1, "\(label) worker: boosted while asked", "\(asked)")
        }
        return opened
      }

      var warm = JSONValue.null
      try await ctx.step("worker running") { warm = try await openMenu("u", "warm") }
      if leases {
        try await ctx.step("the lease ends after the person stops, though the page pings the worker every 2 s") {
          _ = try await ctx.js(br, "(document.activeElement && document.activeElement.blur(), window.__ping = setInterval(() => window.postMessage({type: 'dewprobe-request', what: 'probe'}, '*'), 2000), true)")
          // The click's activation lasts 5 s (its pings renew until then), then the lease's own length.
          let ended = await ctx.poll(timeout: seconds + 10) { state().leases == 0 && state().boosted == 0 }
          ctx.expect(ended, "the lease ended", "\(state())")
          // Three of the page's 2 s pings: none may bring the lease back.
          _ = await ctx.poll(timeout: 6) { state().leases != 0 || state().boosted != 0 }
          ctx.expect(state().leases == 0 && state().boosted == 0, "pings without the person's activation don't renew it", "\(state())")
        }
      }
      try await ctx.step("worker stopped (35 s without messages)") {
        // The menu frame goes too: its port would keep the worker busy, and a new one connects to the new worker.
        _ = try await ctx.js(br, "(clearInterval(window.__ping), document.activeElement && document.activeElement.blur(), document.querySelectorAll('dewprobe-menu').forEach(e => e.remove()), true)")
        await ctx.sleep(35)  // real timer: an MV3 worker stops after 30 s idle, and nothing here reports it stopped
        let cold = try await openMenu("p", "cold")
        ctx.expect(cold["worker"].double != nil && cold["worker"].double != warm["worker"].double,
                   "the worker had stopped and started again for this menu", "warm \(warm["worker"].brief()), cold \(cold["worker"].brief())")
      }
    }
  }
}
