#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// An extension that asks for Chrome's own Google sign-in, which Chromium refuses outside Chrome, is told by a toast
/// (`ChromeOnlySignInWatch`): only when the person used it, and not when it opens a sign-in on the web instead. The
/// refusals are Chromium's own: the fixture calls `chrome.identity.getAuthToken`, and no sign-in reaches Google.
extension UISuites {
  func addExtensionChromeOnlySignInTests(_ s: E2ESuite) {
    s.test("extension sign-in only Chrome has: a click on its button tells, once, and again after its close button", timeout: 150,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ChromeOnlySignInRig(ctx)
      if PixelScreen.wantsTwoX { try await PixelScreen.moveToTwoX(rig.w, ctx) }
      let id = try await rig.load("Web Clipper")

      try await ctx.step("a call no one clicked for, with a prompt or without, tells nothing") {
        for message in ["quiet", "prompt"] { _ = try await rig.call(id, message) }
        await ctx.sleep(5)
        ctx.expectEqual(rig.told, [], "no toast")
      }
      try await ctx.step("a real click on its button in the top bar tells") {
        rig.extensions.model.setPinned(id, in: rig.workspace, pinned: true)
        try await ctx.waitUntil("its button", timeout: 10) { rig.button(id) != nil }
        try await E2EWindowHelpers.captureBothAppearances(ctx, rig.w, "chrome-only-sign-in-before")
        let button = try ctx.unwrap(rig.button(id), "its button")
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: rig.w)
        try await rig.waitTold([id])
        let toast = try ctx.unwrap(rig.app.toasts.toasts.first, "the toast")
        ctx.expect(toast.text.contains("Web Clipper"), "it names the extension", toast.text)
        await ctx.sleep(6)
        ctx.expectEqual(rig.told, [id], "it stays")
        try await E2EWindowHelpers.captureBothAppearances(ctx, rig.w, "chrome-only-sign-in-after")
      }
      try await ctx.step("clicked again there is still one; closed, the next click tells again") {
        rig.extensions.togglePopup(id)
        await ctx.sleep(4)
        ctx.expectEqual(rig.told, [id], "one toast")
        rig.app.toasts.dismissByPerson(id: ExtensionsSystem.chromeOnlySignInToastID(id))
        rig.extensions.togglePopup(id)
        try await rig.waitTold([id])
      }
    }

    s.test("extension sign-in only Chrome has: a web sign-in it opens at once keeps it quiet, one it opens late takes the toast back", timeout: 150,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ChromeOnlySignInRig(ctx)
      let id = try await rig.load("Web Clipper")
      ctx.onCleanup { for card in ctx.popupCards(rig.app) { ctx.closeCard(card, rig.app) } }

      try await ctx.step("at once: the sign-in window, no toast") {
        try await rig.then(id, "web")
        rig.extensions.togglePopup(id)
        try await ctx.waitUntil("the web sign-in", timeout: 10) { !ctx.popupCards(rig.app).isEmpty }
        await ctx.sleep(5)
        ctx.expectEqual(rig.told, [], "no toast")
        for card in ctx.popupCards(rig.app) { ctx.closeCard(card, rig.app) }
        try await ctx.waitUntil("the sign-in closed", timeout: 5) { ctx.popupCards(rig.app).isEmpty }
      }
      try await ctx.step("late: the toast, gone once the sign-in window is there") {
        try await rig.then(id, "late", wait: 6000)
        rig.extensions.togglePopup(id)
        try await rig.waitTold([id])
        try await ctx.waitUntil("the web sign-in", timeout: 12) { !ctx.popupCards(rig.app).isEmpty }
        try await rig.waitTold([])
      }
    }

    s.test("extension sign-in only Chrome has: a click in its popup or side panel tells, and the page stays with its other way", timeout: 150,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ChromeOnlySignInRig(ctx)
      guard rig.extensions.controller.supportsSidePanels else { try ctx.envBlocked("engine without Chromium patch 0014 (extension side panels)") }
      for (what, name) in [("popup", "Web Clipper"), ("side panel", "Side Clipper")] {
        try await ctx.step(what) {
          let id = try await rig.load(name, popup: what == "popup", panel: what == "side panel")
          @MainActor func shown() -> (any BrowserHandle)? {
            what == "popup" ? rig.extensions.popup?.handle : rig.extensions.sidePanels.shownSession(id)?.handle
          }
          rig.extensions.togglePopup(id)
          try await ctx.waitUntil("its page", timeout: 10) { shown() != nil }
          let page = try ctx.unwrap(shown(), "its page")
          try await ctx.waitForJS(page, "document.readyState === 'complete' && !!document.getElementById('google')")
          await ctx.sleep(4)   // past the click that opened it
          ctx.expectEqual(rig.told, [], "opening it tells nothing")
          let point = try await ctx.waitUntilSteady("its button holds still") { try await ctx.windowPoint(for: "#google", handle: page) }
          await E2EInput.click(at: point, in: try ctx.unwrap(page.view.window, "its window"))
          try await rig.waitTold([id])
          ctx.expect(shown() === page, "it stays")
          ctx.expectEqual(try await ctx.js(page, "document.getElementById('email').hidden").bool, false, "its other way shows")
          rig.app.toasts.dismiss(id: ExtensionsSystem.chromeOnlySignInToastID(id))
          rig.extensions.closePopup()
          rig.extensions.sidePanels.closeShown()
          try await ctx.waitUntil("closed", timeout: 5) { shown() == nil }
          ctx.expect(rig.extensions.extensionPageInput == nil, "no clicks are listened for with none showing")
        }
      }
    }

    s.test("extension sign-in only Chrome has: another extension's sign-in without a prompt isn't put on the one clicked, one that can't ask is never read for, a private page tells nothing",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ChromeOnlySignInRig(ctx)
      let clicked = try await rig.load("Quiet Notes", asks: false)
      let other = try await rig.load("Web Clipper")
      let plain = try await rig.load("Plain", client: false)
      ctx.expectEqual(rig.extensions.chromeSignInUsers[plain]?.uses, false, "no client id: can't ask")
      rig.extensions.togglePopup(clicked)
      _ = try await rig.call(other, "quiet")
      await ctx.sleep(5)
      ctx.expectEqual(rig.told, [], "no toast")
      let ws = rig.app.actions.createPrivateWorkspace(goTo: true)
      ctx.onCleanup { await rig.d.e2eSelectWorkspace(id: rig.workspace.uuidString) }
      _ = rig.app.actions.createTab(in: ws, url: try ctx.fixture("/nav/a.html"), switchToTab: true)
      try await ctx.waitUntil("a private page in front", timeout: 15) { rig.extensions.activeBrowser()?.profile.isIncognito == true }
      rig.extensions.togglePopup(other)
      await ctx.sleep(8)
      ctx.expectEqual(rig.told, [], "nothing on a private page")
    }

    s.test("extension sign-in only Chrome has: its button over a WebKit page tells", timeout: 180,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
      guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
      let rig = try await ChromeOnlySignInRig(ctx)
      let id = try await rig.load("Web Clipper")
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "sign-in"])
      ctx.expectEqual(page.pageEngine, .webkit, "a WebKit page")
      for what in ["the first click there", "the next"] {
        rig.extensions.togglePopup(id)
        try await ctx.step(what) { try await rig.waitTold([id]) }
        app.toasts.dismiss(id: ExtensionsSystem.chromeOnlySignInToastID(id))
      }
    }
  }
}

/// A page in front, a page of each loaded extension's behind it to talk to it from, and copies of the fixture under
/// names of their own (an unpacked extension's id comes from its folder).
@MainActor
private final class ChromeOnlySignInRig {
  let ctx: E2EContext
  let d: any E2EShellDriving
  let w: NSWindow
  let app: AppState
  let extensions: ExtensionsSystem
  let workspace: UUID
  private let row: String
  private var controls: [String: any BrowserHandle] = [:]
  private var spare: [String]

  init(_ ctx: E2EContext) async throws {
    self.ctx = ctx
    (d, w) = try await ctx.shell()
    app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    extensions = try ctx.unwrap(app.extensions, "extensions")
    let url = try ctx.fixture("/nav/a.html")
    let t = try await ctx.workspace(d, "Reading", tree: [("a", []), ("x", []), ("y", []), ("z", [])], urls: [url, url, url, url])
    workspace = try ctx.unwrap(UUID(uuidString: t.ws), "workspace")
    row = t["a"]
    spare = [t["x"], t["y"], t["z"]]
    let (app, extensions) = (app, extensions)
    ctx.onCleanup {
      extensions.closePopup()
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
    }
    try await front(row)
  }

  private func front(_ id: String) async throws {
    try await ctx.clickSettledRow(d, w, id)
    try await ctx.waitUntil("the page", timeout: 10) { self.d.e2eBrowser(tabID: id) != nil }
  }

  /// The extensions with a toast, in every window.
  var told: [String] {
    let ids = app.allWindows.flatMap { $0.toasts.toasts.map(\.id) }
    return extensions.model.installed.map(\.id).filter { ids.contains(ExtensionsSystem.chromeOnlySignInToastID($0)) }
  }

  func waitTold(_ ids: [String]) async throws {
    try await ctx.waitUntil("told: \(ids.count)", timeout: 8) { self.told == ids }
  }

  func button(_ id: String) -> NSRect? { E2EViewFrames.frame("extension.pinned.\(workspace.uuidString).\(id)", in: w) }

  func load(_ name: String, popup: Bool = false, panel: Bool = false, client: Bool = true, asks: Bool = true) async throws -> String {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-chrome-sign-in-\(UUID().uuidString)")
    try FileManager.default.copyItem(at: try ctx.checkoutFile("Tests/Fixtures/extension/chrome-only-sign-in"), to: folder)
    let file = folder.appendingPathComponent("manifest.json")
    var manifest = try ctx.unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any], "manifest")
    manifest["name"] = name
    if popup { manifest["action"] = (manifest["action"] as? [String: Any] ?? [:]).merging(["default_popup": "popup.html"]) { $1 } }
    if panel {
      manifest["side_panel"] = ["default_path": "popup.html"]
      manifest["permissions"] = (manifest["permissions"] as? [String] ?? []) + ["sidePanel"]
    }
    if !client { manifest["oauth2"] = nil }
    try JSONSerialization.data(withJSONObject: manifest).write(to: file)
    if !asks { try Data("chrome.action.onClicked.addListener(() => {})".utf8).write(to: folder.appendingPathComponent("sw.js")) }
    let engine = ctx.engine.extensions
    let id = try await engine.loadUnpacked(at: folder)
    ctx.onCleanup {
      try? await engine.uninstall(id)
      try? FileManager.default.removeItem(at: folder)
    }
    await engine.refresh()
    try await ctx.waitUntil("Dew lists \(name) and read its manifest", timeout: 10) {
      self.extensions.model.info(id) != nil && self.extensions.chromeSignInUsers[id].map { $0.uses == client } == true
    }
    extensions.model.move(id, to: .global, from: workspace)
    await extensions.model.syncChromeEnabledState(for: workspace)
    extensions.model.dismissNewExtension()
    let tab = spare.removeFirst()
    try await front(tab)
    let page = try ctx.unwrap(d.e2eBrowser(tabID: tab), "its page")
    page.load(try ctx.unwrap(URL(string: "chrome-extension://\(id)/control.html"), "its address"))
    try await ctx.waitForJS(page, "!!(window.chrome && chrome.storage)")
    controls[id] = page
    if panel { _ = try await ctx.js(page, "chrome.sidePanel.setPanelBehavior({openPanelOnActionClick: true}).then(() => true)") }
    try await front(row)
    return id
  }

  /// Its worker asks for the sign-in with no click on it, from its own page: "quiet", or with a "prompt". Its answer.
  func call(_ id: String, _ message: String) async throws -> String? {
    let answer = try await ctx.js(try ctx.unwrap(controls[id], "its page"), "chrome.runtime.sendMessage('\(message)')").string
    ctx.log("getAuthToken (\(message), no click): \(answer ?? "-")")
    return answer
  }

  /// What its button does after the refusal.
  func then(_ id: String, _ what: String, wait: Int = 0) async throws {
    let url = try ctx.fixture("/nav/b.html").absoluteString
    _ = try await ctx.js(try ctx.unwrap(controls[id], "its page"),
                         "chrome.storage.local.set({then: '\(what)', url: \(ctx.jsString(url)), wait: \(wait)}).then(() => true)")
  }
}
