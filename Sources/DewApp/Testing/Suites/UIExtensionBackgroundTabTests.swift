#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// The extension's own page in front, and a second page of Dew's behind it. `opensBehind`: the test needs tabs opened in
/// the background to stay there (patch 0060's update).
@MainActor
private struct ExtensionTabsRig {
  let ctx: E2EContext
  let d: any E2EShellDriving
  let w: NSWindow
  let extensions: ExtensionsSystem
  let id: String
  let t: E2ETree
  let ws: Workspace
  let page: any BrowserHandle
  let opened: String
  let other: String

  init(_ ctx: E2EContext, opensBehind: Bool = true) async throws {
    guard !opensBehind || DewEngineBootstrap.keepsExtensionTabsBehind else { try ctx.envBlocked("engine without Chromium patch 0060's update (extension tabs behind)") }
    self.ctx = ctx
    (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let extensions = try ctx.unwrap(app.extensions, "extensions")
    let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/background-tabs"))
    await ctx.engine.extensions.refresh()
    ctx.onCleanup {
      for card in ctx.popupCards(app) { ctx.closeCard(card, app) }
      extensions.closePopup()
      try? await ctx.engine.extensions.uninstall(id)
    }
    try await ctx.waitUntil("Dew lists it", timeout: 10) { extensions.model.info(id) != nil }
    opened = try ctx.fixture("/nav/a.html").absoluteString
    let second = try ctx.fixture("/nav/b.html")
    other = second.absoluteString
    let first = try ctx.unwrap(URL(string: "chrome-extension://\(id)/page.html"), "its page")
    t = try await ctx.workspace(d, "Extension tabs", tree: [("a", []), ("b", [])], urls: [first, second])
    let workspace = t.ws
    ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == workspace }, "workspace")
    self.extensions = extensions
    self.id = id
    for page in ["b", "a"] {
      try await ctx.clickSettledRow(d, w, t[page])
      let (d, id) = (d, t[page])
      try await ctx.waitUntil("page \(page)", timeout: 10) { d.e2eBrowser(tabID: id) != nil }
    }
    page = try ctx.unwrap(d.e2eBrowser(tabID: t["a"]), "its page's browser")
    try await ctx.waitForJS(page, "!!document.querySelector('#field') && !!chrome.tabs", timeout: 10)
  }

  var inFront: String? { d.e2eActiveTabID() }

  func ask(_ expression: String) async throws -> String {
    guard case .string(let answer) = try await ctx.js(page, "Promise.resolve(\(expression)).then(String)") else { return "no answer" }
    return answer
  }

  /// What Chrome told the extension since this was last asked, of tab `made` alone.
  func events() async throws -> [String] {
    try await ask("chrome.runtime.sendMessage('events').then(all => all.filter(e => e.endsWith(' made ' + made) || e.startsWith('popup')).map(e => e.replace(' made ' + made, '')).join(','))")
      .split(separator: ",").map(String.init)
  }

  /// `call` (the URL is `U`), answered with a tab: that answer's `active`, and the page Dew made of the tab, loaded.
  func open(_ call: String) async throws -> (active: String, tab: BrowserTab, browser: any BrowserHandle) {
    _ = try await ctx.js(page, "(window.made = 0, document.querySelector('#field').focus(), true)")
    _ = try await ask("chrome.runtime.sendMessage('events')")
    let active = try await ask("\(call.replacingOccurrences(of: "U", with: ctx.jsString(opened))).then(t => (window.made = t.id, t.active))")
    let (tab, browser) = try await openedPage(call)
    return (active, tab, browser)
  }

  func openedPage(_ what: String) async throws -> (BrowserTab, any BrowserHandle) {
    let (ws, d, opened) = (ws, d, opened)
    try await ctx.waitUntil("\(what): a page", timeout: 10) { ws.tabs.contains { $0.url?.absoluteString == opened } }
    let tab = try ctx.unwrap(ws.tabs.first { $0.url?.absoluteString == opened }, what)
    try await ctx.waitUntil("\(what): its browser", timeout: 10) { d.e2eBrowser(tabID: tab.id.uuidString) != nil }
    let browser = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), what)
    try await ctx.waitForJS(browser, "document.readyState === 'complete' && location.href === \(ctx.jsString(opened))", timeout: 10)
    return (tab, browser)
  }

  /// `tab.active` now, and whether `tabs.query` for active tabs, and for the last window's, has it.
  func reads() async throws -> String {
    let get = try await ask("chrome.tabs.get(made).then(t => t.active)")
    let query = try await ask("chrome.tabs.query({active: true}).then(l => l.some(t => t.id === made))")
    let current = try await ask("chrome.tabs.query({active: true, lastFocusedWindow: true}).then(l => l.some(t => t.id === made))")
    return "\(get) \(query) \(current)"
  }

  /// Whether a new window's first tab goes into that window (patch 0019's update); only this suite asks.
  static var newWindowKeepsItsTab: Bool {
    let engine = Bundle.main.privateFrameworksURL?.appendingPathComponent("Chromium Embedded Framework.framework/Chromium Embedded Framework")
    guard let engine, let image = dlopen(engine.path, RTLD_LAZY | RTLD_NOLOAD) else { return false }
    defer { dlclose(image) }
    return dlsym(image, "dew_new_window_keeps_its_tab_v1") != nil
  }

  func closeOpened() async throws {
    let (ws, t, d) = (ws, t, d)
    for tab in ws.tabs where ![t["a"], t["b"]].contains(tab.id.uuidString) { await d.e2eCloseTab(id: tab.id.uuidString) }
    try await ctx.waitUntil("the first pages left", timeout: 5) { ws.tabs.count == 2 }
    try await ctx.clickSettledRow(d, w, t["a"])
  }
}

extension UISuites {
  func addExtensionBackgroundTabTests(_ s: E2ESuite) {
    s.test("extension tabs: one opened in the background stays there and says so until it's shown", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ExtensionTabsRig(ctx)
      let (d, w, t) = (rig.d, rig.w, rig.t)

      try await ctx.step("in the background: the page in front, its field and its focus stay; the new one loads out of sight") {
        let focused = w.firstResponder
        let made = try await rig.open("chrome.tabs.create({url: U, active: false})")
        // Its window's own asks to come forward land by now.
        await ctx.sleep(1)
        ctx.capture(w, "opened-behind")
        ctx.expectEqual(rig.inFront, t["a"], "the first page stays in front")
        ctx.expect(w.firstResponder === focused, "the keyboard stays where it was")
        ctx.expectEqual(try await rig.ask("document.activeElement.id + ' ' + document.visibilityState"), "field visible", "its field keeps the focus")
        ctx.expectEqual(try await ctx.js(made.browser, "document.visibilityState"), .string("hidden"), "loaded out of sight")
        ctx.expectEqual(made.active, "false", "tabs.create's answer")
        ctx.expectEqual(try await rig.reads(), "false false false", "tabs.get and tabs.query")
        ctx.expectEqual(try await rig.events(), ["created false"], "no onActivated yet")

        try await ctx.clickSettledRow(d, w, made.tab.id.uuidString)
        try await ctx.waitUntil("shown", timeout: 5) { rig.inFront == made.tab.id.uuidString }
        try await ctx.waitUntil("told it's active", timeout: 5) { try await rig.reads().hasPrefix("true true") }
        ctx.expectEqual(try await rig.events(), ["activated"], "onActivated, once it's shown")
        try await rig.closeOpened()
      }
      for (what, call) in [("active: true", "chrome.tabs.create({url: U, active: true})"), ("active left out", "chrome.tabs.create({url: U})"),
                           ("a window", "chrome.windows.create({url: U}).then(w => w.tabs[0])")] {
        try await ctx.step("\(what): in front, and says so") {
          let made = try await rig.open(call)
          try await ctx.waitUntil("\(what): in front", timeout: 5) { rig.inFront == made.tab.id.uuidString }
          ctx.expectEqual(made.active, "true", "\(what): the answer")
          ctx.expect(try await rig.reads().hasPrefix("true true"), "\(what): tabs.get and tabs.query")
          ctx.expectEqual(try await rig.events(), ["created true", "activated"], "\(what): the events")
          try await rig.closeOpened()
        }
      }
    }

    s.test("extension tabs: tabs.update brings a page forward, opened behind or not", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ExtensionTabsRig(ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.step("one it opened behind") {
        let made = try await rig.open("chrome.tabs.create({url: U, active: false})")
        await ctx.sleep(1)
        ctx.expectEqual(rig.inFront, rig.t["a"], "behind first")
        ctx.expectEqual(try await rig.ask("chrome.tabs.update(made, {active: true}).then(t => t.active)"), "true", "its answer")
        try await ctx.waitUntil("in front", timeout: 5) { rig.inFront == made.tab.id.uuidString }
        await ctx.sleep(0.3)
        ctx.expectEqual(try await rig.events(), ["created false", "activated"], "onActivated once")
        try await rig.closeOpened()
      }
      try await ctx.step("a page of Dew's own; nothing for active: false") {
        let find = "chrome.tabs.query({url: \(ctx.jsString(rig.other))}).then(l => l[0].id)"
        _ = try await rig.ask("\(find).then(id => chrome.tabs.update(id, {active: false})).then(t => t.id)")
        await ctx.sleep(0.5)
        ctx.expectEqual(rig.inFront, rig.t["a"], "active: false")
        _ = try await rig.ask("\(find).then(id => chrome.tabs.update(id, {active: true})).then(t => t.id)")
        try await ctx.waitUntil("in front", timeout: 5) { rig.inFront == rig.t["b"] }
        try await ctx.clickSettledRow(rig.d, rig.w, rig.t["a"])
      }
      try await ctx.step("its popup window stays over its own page: tabs.update focuses no window") {
        _ = try await rig.ask("chrome.windows.create({url: \(ctx.jsString(rig.opened)), type: 'popup', width: 400, height: 300}).then(w => window.made = w.tabs[0].id)")
        try await ctx.waitUntil("a card", timeout: 10) { ctx.popupCards(app).count == 1 }
        try await ctx.clickSettledRow(rig.d, rig.w, rig.t["b"])
        try await ctx.waitUntil("the card stays with its page", timeout: 5) { app.runtime.host?.popupInFront() == nil }
        _ = try await rig.ask("chrome.tabs.update(made, {active: true}).then(t => t.id)")
        await ctx.sleep(1)
        ctx.expect(app.runtime.host?.popupInFront() == nil, "not moved to the page in front")
        ctx.expectEqual(rig.inFront, rig.t["b"], "the page in front stays")
      }
    }

    s.test("extension tabs: a popup opening one in the background stays open and finishes", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ExtensionTabsRig(ctx)
      for active in [false, true] {
        let what = "active: \(active)"
        try await ctx.step(active ? "\(what): in front, and the popup closes" : "\(what): behind, and the popup goes on") {
          _ = try await ctx.js(rig.page, "(window.made = 0, true)")
          rig.extensions.togglePopup(rig.id)
          try await ctx.waitUntil("its popup", timeout: 10) { rig.extensions.popup?.handle != nil }
          let popup = try ctx.unwrap(rig.extensions.popup?.handle, "popup")
          try await ctx.waitForJS(popup, "typeof window.openTab === 'function'")
          _ = try await rig.ask("chrome.runtime.sendMessage('events')")
          _ = try? await ctx.js(popup, "(openTab({url: \(ctx.jsString(rig.opened)), active: \(active)}), true)", userGesture: true, timeout: 3)
          let (tab, _) = try await rig.openedPage(what)
          if active {
            try await ctx.waitUntil("in front", timeout: 5) { rig.inFront == tab.id.uuidString }
            try await ctx.waitUntil("the popup closed", timeout: 5) { rig.extensions.popup == nil }
          } else {
            await ctx.sleep(1.5)
            ctx.capture(rig.w, "popup-stays")
            ctx.expect(rig.extensions.popup?.handle === popup, "the popup stays open")
            ctx.expectEqual(rig.inFront, rig.t["a"], "the page under it stays")
            ctx.expectEqual(try await rig.events(), (1...5).map { "popup \($0)" }, "every step of its work")
            rig.extensions.closePopup()
          }
          try await rig.closeOpened()
        }
      }
    }

    // With no address, Chrome fills the new window as New Tab does. That went by way of an older window of the
    // extension's: the older page came in front, and the answer's window stayed empty.
    s.test("extension tabs: a new window with no address is in front and holds its page, with an older page open or not", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ExtensionTabsRig(ctx, opensBehind: false)
      guard ExtensionTabsRig.newWindowKeepsItsTab else { try ctx.envBlocked("engine without Chromium patch 0019's update (a new window keeps its tab)") }
      let (d, w, t, ws) = (rig.d, rig.w, rig.t, rig.ws)
      for (what, older, behind, options) in [
        ("no older page", false, false, "{}"), ("the older page in front", true, false, "{}"), ("the older page behind", true, true, "{}"),
        ("an address, the older page in front", true, false, "{url: \(ctx.jsString(rig.other))}"),
      ] {
        try await ctx.step(what) {
          if older {
            let made = try await rig.open("chrome.tabs.create({url: U})")
            try await ctx.waitUntil("\(what): the older page shown", timeout: 5) { rig.inFront == made.tab.id.uuidString }
            if behind { try await ctx.clickSettledRow(d, w, t["a"]) }
            // Its window's own asks to come forward land by now.
            await ctx.sleep(1)
          }
          let before = Set(ws.tabs.map(\.id))
          ctx.capture(w, "\(what)-before")
          let tabs = try await rig.ask("chrome.windows.create(\(options)).then(w => (window.made = w.id, (w.tabs || []).length))")
          try await ctx.waitUntil("\(what): a new page", timeout: 10) { ws.tabs.contains { !before.contains($0.id) } }
          await ctx.sleep(1)
          ctx.capture(w, "\(what)-after")
          let new = ws.tabs.filter { !before.contains($0.id) }.map(\.id.uuidString)
          ctx.expectEqual(new.count, 1, "\(what): one new page")
          ctx.expectEqual(rig.inFront, new.first, "\(what): the new page is in front")
          ctx.expectEqual(tabs, "1", "\(what): the answer has the window's page")
          ctx.expectEqual(try await rig.ask("chrome.windows.getAll({populate: true}).then(l => l.filter(w => !w.tabs.length).length)"), "0",
                          "\(what): no empty window left")
          _ = try await rig.ask("chrome.windows.remove(made)")
          try await ctx.waitUntil("\(what): closing that window closes the page", timeout: 5) { Set(ws.tabs.map(\.id)) == before }
          try await rig.closeOpened()
        }
      }
    }
  }
}
