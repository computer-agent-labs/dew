#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// The bug this guards: Video Speed Controller's toolbar icon never changed when it was turned off from its popup, and
/// Bitwarden never showed its locked icon or its login count. Chrome kept what `chrome.action.setIcon` / `setBadgeText`
/// asked for, but Dew drew each pinned button from the manifest and had no badge. Chromium patch 0013 reads Chrome's action
/// state and reports its changes; the workspace title row's buttons draw the shown page's icon and badge.
extension CommandTrackSuites {
  static func addExtensionActionTests(_ s: E2ESuite, requires web: Set<E2ERequirement>) {
    s.test("extensions: setIcon and badges show on the pinned button, per page and by default, a page's own cleared when it navigates",
           timeout: 120, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
      let model = extensions.model
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if !extensions.controller.reportsActionChanges {
        try ctx.envBlocked("this engine doesn't read extensions' action state (no Chromium patch 0013)")
      }
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("probe in the extensions model", timeout: 10) { model.info(probe.id) != nil }
      let workspace = try ctx.unwrap(extensions.currentWorkspaceID, "current workspace")
      try ctx.require(model.isActive(probe.id, in: workspace), "probe active in this workspace at the start",
                      "scope \(model.scope(of: probe.id, in: workspace))")
      model.setPinned(probe.id, in: workspace, pinned: true)
      if !app.layout.showLeftPanel { app.layout.showLeftPanel = true }
      let buttonID = "extension.pinned.\(workspace.uuidString).\(probe.id)"
      let badgeID = "extension.badge.\(workspace.uuidString).\(probe.id)"
      try await ctx.waitUntil("the probe's pinned button in the title row", timeout: 5) { E2EViewFrames.frame(buttonID, in: w) != nil }

      /// Asks the probe's service worker (through its content script on `handle`) for setIcon / setBadge*.
      @MainActor func setAction(_ handle: any BrowserHandle, scope: String, icon: String? = nil, badge: String? = nil,
                                color: String? = nil, textColor: String? = nil, check: Bool = true) async throws -> JSONValue {
        func js(_ v: String?) -> String { v.map { "'\($0)'" } ?? "undefined" }
        _ = try await ctx.js(handle, """
          (document.documentElement.removeAttribute('data-dewprobe-action'),
           window.postMessage({type: 'dewprobe-request', what: 'action', scope: '\(scope)', icon: \(js(icon)), badge: \(js(badge)),
                               color: \(js(color)), textColor: \(js(textColor))}, '*'), true)
          """)
        let r: JSONValue
        do {
          r = try await ctx.waitForJS(handle, "document.documentElement.getAttribute('data-dewprobe-action') && JSON.parse(document.documentElement.getAttribute('data-dewprobe-action'))", timeout: 10)
        } catch {
          let page = try? await ctx.js(handle, "JSON.stringify({url: location.search, ready: document.readyState, cs: document.documentElement.getAttribute('data-dewprobe'), action: document.documentElement.getAttribute('data-dewprobe-action'), resp: document.documentElement.getAttribute('data-dewprobe-resp')})")
          ctx.log("no answer to set-action: page \(page?.string ?? "?"), engine \(DewEngineBootstrap.extensionActionDiagnostics(app.engine)), installed enabled \(extensions.controller.installed.first { $0.id == probe.id }?.isEnabled ?? false)")
          throw error
        }
        if check { try ctx.require(r["error"].string == nil, "chrome.action calls succeeded", r["error"].string ?? "") }
        return r
      }
      /// What the row's button shows now.
      @MainActor func shown() -> (badge: String, icon: NSImage?, background: RGBA?, onScreen: Bool) {
        let a = extensions.actionAppearance(probe.id, in: workspace)
        return (a?.badgeText ?? "", a?.icon, a?.badgeBackground, E2EViewFrames.frame(badgeID, in: w) != nil)
      }
      /// The centre pixel's colour of the icon the button shows (the probe draws solid colours).
      func centre(_ image: NSImage?) -> RGBA? {
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let rep = Optional(NSBitmapImageRep(cgImage: cg)), let c = rep.colorAt(x: cg.width / 2, y: cg.height / 2)?.usingColorSpace(.sRGB)
        else { return nil }
        return RGBA(r: c.redComponent, g: c.greenComponent, b: c.blueComponent, a: c.alphaComponent)
      }
      // The probe's solid colours come back through PNG and colour-space conversion: check which channel leads.
      func isRed(_ c: RGBA?) -> Bool { c.map { $0.r > 0.7 && $0.r > $0.g + 0.35 && $0.r > $0.b + 0.35 } ?? false }
      func isGreen(_ c: RGBA?) -> Bool { c.map { $0.g > 0.45 && $0.g > $0.r + 0.2 && $0.g > $0.b + 0.2 } ?? false }
      func near(_ a: RGBA?, _ r: Double, _ g: Double, _ b: Double) -> Bool {
        guard let a else { return false }
        return abs(a.r - r) < 0.08 && abs(a.g - g) < 0.08 && abs(a.b - b) < 0.08
      }
      /// What the engine and the row see, for a failure's log.
      @MainActor func diagnose(_ page: any BrowserHandle) {
        let direct = extensions.controller.actionState(probe.id, for: page)
        let row = extensions.rowBrowser?(workspace).map { "\($0.id)" } ?? "nil"
        let revision = extensions.actionRevisions[.init(id: probe.id, browser: page.id)] ?? 0
        let defaultRevision = extensions.actionRevisions[.init(id: probe.id, browser: nil)] ?? 0
        let engine = DewEngineBootstrap.extensionActionDiagnostics(app.engine)
        let directBadge = direct.map { "'\($0.badgeText)'" } ?? "nil"
        let now = shown()
        let icon = now.icon.map { "\($0.size)" } ?? "nil"
        var line = "diag: engine \(engine), revisions page \(revision) default \(defaultRevision) epoch \(extensions.actionEpoch), "
        line += "row page \(row), page \(page.id), direct badge \(directBadge) dynamic icon \(direct?.iconIsDynamic ?? false), "
        line += "shown badge '\(now.badge)' on screen \(now.onScreen), icon centre \(String(describing: centre(now.icon))), icon \(icon)"
        ctx.log(line)
      }
      /// Waits for `condition`, logging `diagnose(page)` when it doesn't come.
      @MainActor func waitShown(_ what: String, on page: any BrowserHandle, timeout: TimeInterval = 5,
                                _ condition: @escaping @MainActor () -> Bool) async throws {
        do { try await ctx.waitUntil(what, timeout: timeout, condition) } catch { diagnose(page); throw error }
      }
      /// The title row around the button, cropped from the window (a before / after pair for review).
      @MainActor func captureButton(_ name: String) async {
        await ctx.sleep(0.4)
        guard let image = ctx.capture(w, name + "-window"), let button = E2EViewFrames.frame(buttonID, in: w) else { return }
        // Window coordinates have their origin at the bottom left; the image's is at the top left.
        let scale = CGFloat(image.width) / w.frame.width
        let crop = CGRect(x: (button.minX - 150) * scale, y: (w.frame.height - button.maxY - 14) * scale,
                          width: (button.width + 170) * scale, height: (button.height + 28) * scale)
          .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if let cropped = image.cropping(to: crop), let png = E2ECapture.pngData(cropped) {
          ctx.attach(png, name: E2EContext.slug(name) + ".png")
        }
      }

      /// The badge hangs over the icon's bottom-right corner as Chrome's: its middle on the icon's bottom edge, its right
      /// end 5 pt past the icon's, as wide as its text up to the button's 29 pt (its left end at most 1 pt past the button's
      /// left edge: wider text shrinks), inside the button's bottom and right edges. The frames are the
      /// views' whole bounds, so this checks layout, not what a parent clips. Window coordinates: the icon (17 pt, 6 pt
      /// in) ends 6 pt above the button's bottom and 6 pt left of its right.
      @MainActor func expectOnCorner(_ text: String) {
        guard let badge = E2EViewFrames.frame(badgeID, in: w), let button = E2EViewFrames.frame(buttonID, in: w) else {
          ctx.expect(false, "badge \"\(text)\" and its button on screen")
          return
        }
        let frames = "badge \(badge), button \(button)"
        ctx.expect(abs(badge.midY - (button.minY + 6)) <= 1, "badge \"\(text)\" centred on the icon's bottom edge", frames)
        ctx.expect(abs(badge.maxX - (button.maxX - 1)) <= 0.5, "badge \"\(text)\" ends 5 pt past the icon's right edge", frames)
        ctx.expect(badge.height >= 10.5 && badge.minY >= button.minY - 0.5, "badge \"\(text)\" inside the button's bottom edge", frames)
        let textWidth = (text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)]).width
        ctx.expect(badge.width >= min(28.5, max(12, textWidth + 4)), "badge \"\(text)\" as wide as its text, up to the cap", frames)
        ctx.expect(badge.minX >= button.minX - 1, "badge \"\(text)\" ends at the button's left edge, not over the next icon", frames)
      }

      // Default state the probe goes back to (another test's page would see a leftover badge). Not needed once it was
      // turned off and on (Chrome starts it from its manifest; that also leaves the open pages without its content script).
      var resetByChrome = false
      ctx.onCleanup {
        if !resetByChrome, let tab = d.e2eActiveTabID(), let browser = d.e2eBrowser(tabID: tab) {
          _ = try? await setAction(browser, scope: "global", icon: "manifest", badge: "", check: false)
        }
      }

      let first = await d.e2eCreateTab(url: try ctx.fixture("/extension/page.html", ["tab": "first"]), workspaceID: d.e2eCurrentWorkspaceID(),
                                      parentID: nil, select: true)
      try await ctx.waitUntil("first page displayed", timeout: 10) { ctx.isDisplayed(d, w, first) }
      let firstPage = try ctx.unwrap(d.e2eBrowser(tabID: first), "first page's browser")
      _ = try await ctx.waitForJS(firstPage, "window.__result && window.__result.csRan && window.__result.csResponse && true", timeout: 15)

      try await ctx.step("before: the manifest's icon, no badge") {
        _ = try await setAction(firstPage, scope: "global", icon: "manifest", badge: "")
        try await ctx.waitUntil("no badge on the button", timeout: 5) { shown().badge.isEmpty && !shown().onScreen }
        await captureButton("extension-button-before")
      }

      try await ctx.step("this page: setIcon (red) + setBadgeText \"12\" on blue → the button shows both") {
        let r = try await setAction(firstPage, scope: "tab", icon: "#e53935", badge: "12", color: "#1565c0")
        ctx.expectEqual(r["badge"].string, "12", "Chrome kept the badge for the tab")
        try await waitShown("badge \"12\" and the red icon on the button", on: firstPage) {
          let s = shown()
          return s.badge == "12" && s.onScreen && isRed(centre(s.icon))
        }
        ctx.expect(near(shown().background, 0x15 / 255.0, 0x65 / 255.0, 0xc0 / 255.0), "the badge is the colour the extension set",
                   "\(String(describing: shown().background))")
        expectOnCorner("12")
        await captureButton("extension-button-after")
      }

      let second = await d.e2eCreateTab(url: try ctx.fixture("/extension/page.html", ["tab": "second"]), workspaceID: d.e2eCurrentWorkspaceID(),
                                       parentID: nil, select: true)
      try await ctx.waitUntil("second page displayed", timeout: 10) { ctx.isDisplayed(d, w, second) }
      let secondPage = try ctx.unwrap(d.e2eBrowser(tabID: second), "second page's browser")
      _ = try await ctx.waitForJS(secondPage, "window.__result && window.__result.csRan && window.__result.csResponse && true", timeout: 15)

      try await ctx.step("another page: the first page's icon and badge aren't its") {
        try await waitShown("no badge, not the first page's icon", on: secondPage) {
          let s = shown()
          // The default icon (the manifest's, set by path in the first step), not the first page's red one.
          return s.badge.isEmpty && !s.onScreen && !isRed(centre(s.icon))
        }
      }

      try await ctx.step("by default (no tabId): green \"on\" shows on the second page; the first keeps its own") {
        _ = try await setAction(secondPage, scope: "global", icon: "#43a047", badge: "on", textColor: "#ffeb3b")
        try await waitShown("\"on\" and the green icon on the second page", on: secondPage) {
          let s = shown()
          return s.badge == "on" && s.onScreen && isGreen(centre(s.icon))
        }
        ctx.expect(shown().background == nil, "no colour set by default: Dew's default badge colour")
        await d.e2eSelectTab(id: first)
        try await waitShown("back on the first page: its own \"12\" and red icon", on: firstPage) {
          let s = shown()
          return s.badge == "12" && isRed(centre(s.icon))
        }
      }

      try await ctx.step("the first page navigates: Chrome clears its own values, the default shows") {
        firstPage.load(try ctx.fixture("/extension/page.html", ["tab": "first", "step": "navigated"]))
        try await waitShown("the default \"on\" and the green icon", on: firstPage, timeout: 10) {
          let s = shown()
          return s.badge == "on" && isGreen(centre(s.icon))
        }
      }

      try await ctx.step("empty badge text removes the badge") {
        // The navigated document's content script, not the old one's (Chrome clears the values at commit, before it runs).
        _ = try await ctx.waitForJS(firstPage, "document.readyState === 'complete' && location.search.includes('navigated') && "
                                      + "window.__result && window.__result.csRan && window.__result.csResponse && true", timeout: 15)
        // Four characters (the most Chrome shows) grow leftward from the same right end.
        _ = try await setAction(firstPage, scope: "global", badge: "1234")
        try await waitShown("badge \"1234\"", on: firstPage) { shown().badge == "1234" && shown().onScreen }
        expectOnCorner("1234")
        await captureButton("extension-button-four-characters")
        // Wider than the button (Chrome allows four of any character): capped at its width, the text shrinks to fit.
        _ = try await setAction(firstPage, scope: "global", badge: "WWWW")
        try await waitShown("badge \"WWWW\"", on: firstPage) { shown().badge == "WWWW" && shown().onScreen }
        expectOnCorner("WWWW")
        await captureButton("extension-button-wide")
        _ = try await setAction(firstPage, scope: "global", badge: "")
        try await waitShown("no badge", on: firstPage) { shown().badge.isEmpty && !shown().onScreen }
      }

      try await ctx.step("turned off and on in Chrome (as a workspace switch does): it starts from its manifest, the badge goes") {
        _ = try await setAction(firstPage, scope: "tab", icon: "#e53935", badge: "7")
        try await waitShown("badge \"7\" on the first page", on: firstPage) {
          shown().badge == "7" && shown().onScreen && isRed(centre(shown().icon))
        }
        expectOnCorner("7")
        await captureButton("extension-button-one-character")
        // Chrome drops the extension's action state and reports nothing; Dew reads it again when the installed list changes.
        try await extensions.controller.setEnabled(probe.id, enabled: false)
        resetByChrome = true
        try await extensions.controller.setEnabled(probe.id, enabled: true)
        try await waitShown("no badge, not the red icon", on: firstPage) {
          shown().badge.isEmpty && !shown().onScreen && !isRed(centre(shown().icon))
        }
      }
    }
  }
}
