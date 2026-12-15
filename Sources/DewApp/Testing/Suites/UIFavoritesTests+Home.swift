#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A favorite's home: the address it was made a favorite at. Its page going elsewhere in place (a sign-in link to
/// another site, the site's own link that sends it on by script, as a sign-in portal's app does) doesn't move it, and
/// there's a way back: Back to Favorite in its menu, "Back to pinned URL", a click on its tile while it's open,
/// and Free (it opens at home again).
extension UISuites {
  func addFavoriteHomeTests(_ s: E2ESuite) {
    s.test("favorites home: a sign-in link and a page that sends the favorite on to another site leave its home; Back to Favorite, Back to pinned URL and a click on the open favorite go home; from another page a click or a double-click shows it where it is; freed, it opens at home",
           timeout: 120, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine]) { ctx in
      let home = try await Self.favoriteHomeSetUp(ctx)
      let (d, w, app, tab, b) = (home.d, home.w, home.app, home.tab, home.browser)
      let homeURL = home.url
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      @MainActor func atHome() -> Bool { b.state.url.map { Self.sameFavoriteAddress($0, homeURL) } == true && !b.state.isLoading }
      @MainActor func menuItem() -> NSMenuItem? { Self.favoriteTileMenu(app, tab, in: w)?.items.first { $0.title == "Back to Favorite" } }

      ctx.expect(menuItem() == nil, "at home: no Back to Favorite")

      // 1. A plain click on a sign-in link to another site loads in place (as before): the favorite keeps its home.
      try await Self.favoriteClickSignInLink(ctx, home)
      ctx.expect(app.cards.top == nil, "1: no Peek for a sign-in link")
      ctx.expectEqual(tab.pinnedURL, homeURL, "1: its home stays")
      ctx.expect(tab.canGoBackToPinnedURL, "1: away from home")
      let menu = try ctx.unwrap(Self.favoriteTileMenu(app, tab, in: w), "1: its tile's menu")
      let index = try ctx.unwrap(menu.items.firstIndex { $0.title == "Back to Favorite" }, "1: Back to Favorite in its tile's menu")
      menu.performActionForItem(at: index)
      try await ctx.waitUntil("1: Back to Favorite goes home", timeout: 10) { atHome() }
      ctx.expectEqual(tab.url.map { Self.sameFavoriteAddress($0, homeURL) }, true, "1: the favorite's address is home")
      ctx.expect(menuItem() == nil, "1: home again: no Back to Favorite")

      // 2. The site's own link, then its page sends it on to another site without a click: "Back to pinned URL".
      try await Self.favoriteLeaveByScript(ctx, home)
      ctx.expectEqual(tab.pinnedURL, homeURL, "2: its home stays")
      env.run(.goBackToMainPinnedUrl)
      try await ctx.waitUntil("2: Back to pinned URL goes home", timeout: 10) { atHome() }

      // 2b. Away again, the pin command on the open favorite, twice: its lock doesn't move its home.
      try await Self.favoriteLeaveByScript(ctx, home)
      env.run(.togglePinPage)
      try await ctx.waitUntil("2b: pinned", timeout: 3) { tab.pinned }
      ctx.expectEqual(tab.pinnedURL, homeURL, "2b: pinned away from home, its home stays")
      env.run(.togglePinPage)
      try await ctx.waitUntil("2b: unpinned", timeout: 3) { !tab.pinned }
      ctx.expectEqual(tab.pinnedURL, homeURL, "2b: unpinned, its home stays")
      env.run(.goBackToMainPinnedUrl)
      try await ctx.waitUntil("2b: Back to pinned URL still goes home", timeout: 10) { atHome() }

      // 2c. Away again, the open favorite's tile dragged one place over (onto another favorite's): a reorder, not a click
      // on it, so it stays where its page is.
      let other = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "2c"]), open: false), "another favorite")
      try await ctx.waitUntil("2c: its tile shows", timeout: 3) { Self.favoriteTileFrame(app, other, in: w) != nil }
      try await Self.favoriteLeaveByScript(ctx, home)
      let before = app.library.favorites(for: app.library.currentWorkspace).map(\.id)
      let from = try ctx.unwrap(Self.favoriteTileFrame(app, tab, in: w), "2c: its tile")
      let onto = try ctx.unwrap(Self.favoriteTileFrame(app, other, in: w), "2c: the other tile")
      let g = await E2EDragGesture.begin(at: NSPoint(x: from.midX, y: from.midY), in: w)
      await g.move(to: NSPoint(x: from.midX + 12, y: from.midY), duration: 0.06)
      try await ctx.waitUntil("2c: a favorite drag started", timeout: 2) { app.sidebar.favoriteDrag != nil }
      await g.move(to: NSPoint(x: onto.midX, y: onto.midY), duration: 0.3)
      await g.hover(0.15)
      await g.release()
      try await ctx.waitUntil("2c: dropped, the set in another order", timeout: 3) {
        app.sidebar.favoriteDrag == nil && app.library.favorites(for: app.library.currentWorkspace).map(\.id) != before
      }
      try await Task.sleep(for: .milliseconds(1000))
      ctx.expect(b.state.url.map { Self.sameFavoriteAddress($0, home.elsewhere) } == true && tab.canGoBackToPinnedURL,
                 "2c: dragged to another place, it's still where its page is", b.state.url?.absoluteString ?? "nil")
      env.run(.goBackToMainPinnedUrl)
      try await ctx.waitUntil("2c: Back to pinned URL goes home", timeout: 10) { atHome() }

      // 3. Away again, then another page: a double-click on its tile shows it where it is (its second click isn't one on
      // the open favorite); then a click (on it) goes home.
      try await Self.favoriteLeaveByScript(ctx, home)
      let under = home.under
      try await ctx.clickRow(d, w, under)
      try await ctx.waitUntil("3: the page under it shows", timeout: 5) { app.library.activeFavorite == nil && ctx.isDisplayed(d, w, under) }
      let tile = try ctx.unwrap(Self.favoriteTileFrame(app, tab, in: w), "its tile")
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w, clickCount: 2)
      try await ctx.waitUntil("3: a double-click from another page shows it", timeout: 5) { app.library.activeFavorite === tab }
      try await Task.sleep(for: .milliseconds(600))
      ctx.expectEqual(b.state.url?.path, home.elsewhere.path, "3: where its page is, not home")
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      try await ctx.waitUntil("3: a click on the open favorite goes home", timeout: 10) { atHome() }
      ctx.expect(app.library.activeFavorite === tab, "3: still the open favorite")

      // 4. Away again, then Free: it's at home again, and opens there from its tile, with nothing to go Back to.
      try await Self.favoriteLeaveByScript(ctx, home)
      app.actions.unloadByHand([tab])
      try await ctx.waitUntil("4: freed", timeout: 5) { !tab.liveState.hasBrowser }
      ctx.expectEqual(tab.url.map { Self.sameFavoriteAddress($0, homeURL) }, true, "4: freed, its address is home")
      ctx.expect(tab.title != "E2E App — Home", "4: not the other page's name", tab.title ?? "nil")
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      let reopened = try await ctx.readyBrowser(d, w, home.id, fixtureReady: false)
      try await ctx.waitUntil("4: it opens at home", timeout: 10) {
        reopened.state.url.map { Self.sameFavoriteAddress($0, homeURL) } == true && !reopened.state.isLoading
      }
      ctx.expect(!app.runtime.canGoBack(tab), "4: nothing to go Back to")
    }

    // The before/after pictures: its menu away from home, and a click on the open favorite away from home. Asserts only
    // what the pictures need; the spec above checks what happens.
    s.test("favorites home: on screen, its tile's menu away from home and a click on the open favorite",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      let home = try await Self.favoriteHomeSetUp(ctx)
      let (w, app, tab, b) = (home.w, home.app, home.tab, home.browser)
      try await Self.favoriteLeaveByScript(ctx, home)
      let tile = try ctx.unwrap(Self.favoriteTileFrame(app, tab, in: w), "its tile")
      let menu = try ctx.unwrap(Self.favoriteTileMenu(app, tab, in: w), "its tile's menu")
      ctx.log("menu: \(menu.items.map(\.title))")
      let shot = FavoriteMenuShot()
      shot.read = {
        shot.opened = true
        if let screen = w.screen { _ = ctx.captureScreen(screen, "favorite-home/menu-away") }
        menu.cancelTracking()
      }
      let read = Timer(timeInterval: 0.6, repeats: false) { _ in MainActor.assumeIsolated { shot.read?() } }
      shot.close = { menu.cancelTracking() }
      let safety = Timer(timeInterval: 5, repeats: false) { _ in MainActor.assumeIsolated { shot.close?() } }
      RunLoop.main.add(read, forMode: .common)
      RunLoop.main.add(safety, forMode: .common)
      let at = w.convertPoint(toScreen: NSPoint(x: tile.midX, y: tile.minY))
      _ = menu.popUp(positioning: nil, at: at, in: nil)
      read.invalidate()
      safety.invalidate()
      ctx.expect(shot.opened, "the menu showed")

      try await Task.sleep(for: .milliseconds(400))
      _ = ctx.capture(w, "favorite-home/click-before")
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      try await Task.sleep(for: .milliseconds(1500))
      ctx.log("after the click: \(b.state.url?.host ?? "")\(b.state.url?.path ?? "")")
      _ = ctx.capture(w, "favorite-home/click-after")
    }
  }

  /// The favorite these specs use: `/popup/links.html` made a favorite in a workspace of its own, open, with a page
  /// under it; `elsewhere`, a page of another site (the fixture server's other origin, else the same server by its
  /// other name, as Peek's specs do).
  struct FavoriteHome {
    let d: any E2EShellDriving
    let w: NSWindow
    let app: AppState
    let tab: BrowserTab
    let browser: any BrowserHandle
    let id: String
    let under: String
    let url: URL
    let signIn: URL
    let elsewhere: URL
  }

  @MainActor
  static func favoriteHomeSetUp(_ ctx: E2EContext) async throws -> FavoriteHome {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    isolatePrivateFavoriteFixtures(ctx, app)
    let before = Set(app.library.allFavorites.map(\.id))
    ctx.onCleanup { Self.removeFavorites(app, except: before) }
    let t = try await ctx.workspace(d, "Favorite home", tree: [("under", []), ("portal", [])])
    let id = t["portal"]
    let tab = try ctx.unwrap(UUID(uuidString: id).flatMap(app.library.tab(withID:)), "portal")
    try await ctx.clickRow(d, w, id)
    let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false)
    try await ctx.loadFixture(b, "/popup/links.html")
    try ctx.require(app.actions.makeFavorite(tab), "made a favorite")
    try await ctx.waitUntil("the favorite is open, its tile shown", timeout: 5) {
      app.library.activeFavorite === tab && favoriteTileFrame(app, tab, in: w) != nil
    }
    let url = try ctx.unwrap(tab.url, "its address")
    let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
    func elsewhere(_ path: String, _ query: [String: String] = [:]) -> URL {
      let other = fixtures.url(path, query, alt: true)
      guard other.host == url.host, var c = URLComponents(url: other, resolvingAgainstBaseURL: false) else { return other }
      c.host = url.host == "localhost" ? "127.0.0.1" : "localhost"
      return c.url ?? other
    }
    ctx.expectEqual(tab.pinnedURL, url, "its home: where it was made a favorite")
    return FavoriteHome(d: d, w: w, app: app, tab: tab, browser: b, id: id, under: t["under"], url: url,
                        signIn: elsewhere("/popup/signin/app-login.html"), elsewhere: elsewhere("/popup/app-home.html", ["account": "1"]))
  }

  /// A plain click on a sign-in link to another site, put first on the favorite's page.
  @MainActor
  static func favoriteClickSignInLink(_ ctx: E2EContext, _ home: FavoriteHome) async throws {
    let b = home.browser
    try await favoriteDocumentSettled(ctx, b)
    _ = try await b.evaluateJavaScript("""
      (() => { const a = document.createElement('a'); a.id = 'signin'; a.className = 'btn'; a.textContent = 'Sign in';
        a.href = '\(home.signIn.absoluteString)'; document.body.prepend(a); return 1; })()
      """, userGesture: false)
    await E2EInput.click(at: try await ctx.windowPoint(for: "#signin", handle: b), in: home.w)
    try await ctx.waitUntil("the sign-in page loads in the favorite", timeout: 10) {
      b.state.url?.path == home.signIn.path && b.state.url?.host == home.signIn.host && !b.state.isLoading
    }
  }

  /// The site's own link (a portal's app), then its page sends the favorite on to another site by script, without a
  /// click (as a sign-in form a page posts by itself does).
  @MainActor
  static func favoriteLeaveByScript(_ ctx: E2EContext, _ home: FavoriteHome) async throws {
    let b = home.browser
    try await favoriteDocumentSettled(ctx, b)
    _ = try await b.evaluateJavaScript("""
      (() => { const a = document.createElement('a'); a.id = 'launch'; a.className = 'btn'; a.textContent = 'Launch';
        a.href = '/popup/child.html?via=launch'; document.body.prepend(a); return 1; })()
      """, userGesture: false)
    let point = try await ctx.windowPoint(for: "#launch", handle: b)
    await E2EInput.click(at: point, in: home.w)
    do {
      // Once in a while the first click right after the page loaded isn't taken as a click on the link (the same
      // sequence alone follows it every time, on main too): once more, said in the log.
      let followed = await ctx.poll(timeout: 3) { b.state.url?.query == "via=launch" && !b.state.isLoading }
      if !followed {
        ctx.log("launch: the first click didn't follow the link (page \(b.state.url?.absoluteString ?? "nil")): clicking it again")
        await E2EInput.click(at: point, in: home.w)
        try await ctx.waitUntil("the launch page loads in the favorite", timeout: 10) { b.state.url?.query == "via=launch" && !b.state.isLoading }
      }
    } catch {
      ctx.log("launch: after the click, page \(b.state.url?.absoluteString ?? "nil") card \(String(describing: home.app.cards.top))")
      _ = ctx.capture(home.w, "favorite-home/launch-timeout")
      throw error
    }
    _ = try await b.evaluateJavaScript("location.href = '\(home.elsewhere.absoluteString)'; 1", userGesture: false)
    try await ctx.waitUntil("the other site loads in the favorite", timeout: 10) {
      b.state.url?.host == home.elsewhere.host && b.state.url?.path == home.elsewhere.path && !b.state.isLoading
    }
    try await Task.sleep(for: .milliseconds(300))
  }

  /// The page's document is the one its address says, loaded: a link put on it now isn't on the page it just left.
  @MainActor
  static func favoriteDocumentSettled(_ ctx: E2EContext, _ b: any BrowserHandle) async throws {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if !b.state.isLoading, let url = b.state.url,
         let json = try? await b.evaluateJavaScript("document.readyState === 'complete' ? location.href : ''", userGesture: false),
         let seen = (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) as? String,
         let page = URL(string: seen), sameFavoriteAddress(page, url) {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    try ctx.require(false, "the favorite's page settled")
  }

  /// The same address, whatever place on the page either names.
  static func sameFavoriteAddress(_ a: URL, _ b: URL) -> Bool {
    var first = URLComponents(url: a, resolvingAgainstBaseURL: false), second = URLComponents(url: b, resolvingAgainstBaseURL: false)
    first?.fragment = nil
    second?.fragment = nil
    return first == second
  }

  @MainActor
  static func favoriteTileFrame(_ app: AppState, _ tab: BrowserTab, in w: NSWindow) -> NSRect? {
    app.library.favorites(for: app.library.currentWorkspace).firstIndex(of: tab).flatMap { E2EViewFrames.frame("applets.tile.\($0)", in: w) }
  }

  @MainActor
  static func favoriteTileMenu(_ app: AppState, _ tab: BrowserTab, in w: NSWindow) -> NSMenu? {
    favoriteTileFrame(app, tab, in: w).flatMap { contextMenu(at: NSPoint(x: $0.midX, y: $0.midY), in: w) }
  }
}

private final class FavoriteMenuShot: @unchecked Sendable {
  var opened = false
  var read: (@MainActor () -> Void)?
  var close: (@MainActor () -> Void)?
}
