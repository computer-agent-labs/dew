#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Favorites: pages kept above a workspace's pages, one set
/// for the workspaces on the shared profile and one per workspace with its own profile, one live page per favorite.
extension UISuites {
  func addFavoritesTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    s.test("applets: pinning the shown page keeps it on screen as a tile; its tile shows it in every shared-profile workspace, a page, ⌘W or ⌘D goes back; Unpin puts it back where it was; saved",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: before) }
      let tree = try await ctx.workspace(d, "Applets", tree: [("a", []), ("b", []), ("c", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free place in the shared set", "\(app.library.favorites(in: .shared).count) applets")
      let a = try ctx.unwrap(tree.byName["a"], "a"), b = try ctx.unwrap(tree.byName["b"], "b")
      let originalOrder = ctx.order(d, tree.ws)
      try await ctx.clickRow(d, w, b)
      let browser = try await ctx.readyBrowser(d, w, b)
      let page = try ctx.unwrap(UUID(uuidString: b).flatMap(app.library.tab(withID:)), "page b")

      // Pin (the command; the page menu's "Pin as Favorite" runs the same action).
      try ctx.unwrap(E2ECommandDriver.system?.env, "command system").run(.addPageToFavorites)
      try await ctx.waitUntil("b is an applet", timeout: 3) { page.isFavorite }
      ctx.expectEqual(ctx.order(d, tree.ws), originalOrder.filter { $0 != b }, "b left its workspace's list")
      ctx.expect(d.e2eBrowser(tabID: b) === browser, "the same live page (no reload)")
      ctx.expect(ctx.isDisplayed(d, w, b), "still on screen, now as the open applet")
      @MainActor func tile() -> NSRect? {
        app.library.favorites(in: .shared).firstIndex(of: page).flatMap { E2EViewFrames.frame("applets.tile.\($0)", in: w) }
      }
      try await ctx.waitUntil("its tile is above the pages", timeout: 3) { tile() != nil }
      let firstRow = try ctx.unwrap(await ctx.rowFrame(d, a), "row a")
      let tileFrame = try ctx.unwrap(tile(), "tile")
      ctx.expect(tileFrame.minY > firstRow.maxY, "the tiles sit above the first page", "tile \(tileFrame) row \(firstRow)")
      _ = ctx.capture(w, "applets-pinned-open")

      try await ctx.clickRow(d, w, a)
      try await ctx.waitUntil("a page click shows the page", timeout: 5) { ctx.isDisplayed(d, w, a) }
      ctx.expect(app.library.activeFavorite == nil, "the applet closed")
      ctx.expect(page.liveState.hasBrowser, "…and keeps running")

      await E2EInput.click(at: NSPoint(x: tileFrame.midX, y: tileFrame.midY), in: w)
      try await ctx.waitUntil("its tile shows the applet", timeout: 5) { ctx.isDisplayed(d, w, b) }
      await E2EInput.press("w", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘W closes the applet: back to the page shown before it", timeout: 5) { ctx.isDisplayed(d, w, a) }
      ctx.expect(page.isFavorite, "still pinned after ⌘W")
      await E2EInput.click(at: NSPoint(x: tileFrame.midX, y: tileFrame.midY), in: w)
      try await ctx.waitUntil("its tile shows the applet again", timeout: 5) { ctx.isDisplayed(d, w, b) }
      await E2EInput.press("d", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘D closes it the same way", timeout: 5) { ctx.isDisplayed(d, w, a) }
      ctx.expect(page.isFavorite && page.liveState.hasBrowser, "still pinned and running after ⌘D")
      ctx.expectEqual(ctx.order(d, tree.ws), originalOrder.filter { $0 != b }, "nothing was marked as done")
      // The page that was shown before the favorite: clicking its row goes back to it (found 09-30: the click was
      // taken as "focus the shown page" and the favorite stayed).
      await E2EInput.click(at: NSPoint(x: tileFrame.midX, y: tileFrame.midY), in: w)
      try await ctx.waitUntil("the applet shows", timeout: 5) { ctx.isDisplayed(d, w, b) }
      ctx.expect(app.library.tab(withID: UUID(uuidString: a)!)?.isPrimary == true, "a is still the page underneath")
      try await ctx.clickRow(d, w, a)
      try await ctx.waitUntil("clicking that page's row goes back to it", timeout: 5) { ctx.isDisplayed(d, w, a) }
      ctx.expect(app.library.activeFavorite == nil, "the applet closed")

      // Another workspace on the shared profile: the same tile, the same live page.
      let other = try await ctx.workspace(d, "Applets other", tree: [("o", [])])
      try await ctx.waitUntil("the tile is in the other workspace too", timeout: 3) { tile() != nil }
      let otherTile = try ctx.unwrap(tile(), "tile")
      await E2EInput.click(at: NSPoint(x: otherTile.midX, y: otherTile.midY), in: w)
      try await ctx.waitUntil("the applet shows there", timeout: 5) { ctx.isDisplayed(d, w, b) }
      ctx.expect(d.e2eBrowser(tabID: b) === browser, "one live page for every workspace")

      // Unpin from the other workspace: b goes back to its own workspace, between a and c.
      app.actions.unfavorite(page)
      try await ctx.waitUntil("b is a page again", timeout: 3) { !page.isFavorite }
      ctx.expectEqual(ctx.order(d, tree.ws), originalOrder, "back where it was")
      ctx.expect(!ctx.order(d, other.ws).contains(b), "not in the workspace it was unpinned from")
      ctx.expect(d.e2eBrowser(tabID: b) === browser, "still the same live page")
      ctx.checkTree(d, "after unpinning")

      // Saved: make it a favorite again, and the stored set matches.
      await d.e2eSelectWorkspace(id: tree.ws)
      try await ctx.waitUntil("back in the first workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == tree.ws }
      app.actions.goToTab(page)
      try ctx.unwrap(E2ECommandDriver.system?.env, "command system").run(.addPageToFavorites)
      try await ctx.waitUntil("pinned again", timeout: 3) { page.isFavorite }
      await app.session.waitForWrites()
      let disk = try SessionStore.loadLibrary(from: app.database)
      ctx.expectEqual(disk.favorites(in: .shared).map(\.id), app.library.favorites(in: .shared).map(\.id), "the shared set as stored")
      ctx.expectEqual(disk.favorites(in: .shared).first { $0.id == page.id }?.favoriteOrigin?.workspaceID.uuidString, tree.ws, "with where it came from")
      ctx.expect(disk.workspaces.allSatisfy { !$0.tabs.contains { $0.id == page.id } }, "no stored page row for an applet")
    }

    // Real key events posted to the main window (the keyboard monitor reads the event's window), no clicks: it doesn't
    // need the app in front.
    s.test("applets: ⌥1–⌥6 open the current workspace's applets in tile order, like a click on the tile; past the last applet nothing happens",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: before) }
      let tree = try await ctx.workspace(d, "Applet keys", tree: [("a", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 2, "two free applet places", "\(app.library.favorites(for: app.currentWorkspace).count) applets")
      let a = try ctx.unwrap(tree.byName["a"], "a")
      app.actions.goToTab(try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a"))
      try await ctx.waitUntil("a is shown", timeout: 10) { ctx.isDisplayed(d, w, a) }
      let one = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "71"]), open: false), "applet one")
      let two = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "72"]), open: false), "applet two")
      ctx.expect(ctx.isDisplayed(d, w, a), "added without opening")
      @MainActor func number(_ tab: BrowserTab) throws -> Character {
        Character("\(try ctx.unwrap(app.library.favorites(for: app.currentWorkspace).firstIndex(of: tab), "its place") + 1)")
      }
      try await ctx.waitUntil("a tile at each one's place", timeout: 3) {
        [one, two].allSatisfy { tab in
          app.library.favorites(for: app.currentWorkspace).firstIndex(of: tab).flatMap { E2EViewFrames.frame("applets.tile.\($0)", in: w) } != nil
        }
      }

      let twoKey = try number(two), oneKey = try number(one)
      await E2EInput.press(twoKey, modifiers: .option, in: w)
      try await ctx.waitUntil("⌥\(twoKey) from a page opens the applet at that place", timeout: 10) { ctx.isDisplayed(d, w, two.id.uuidString) }
      ctx.expect(app.library.activeFavorite === two, "it's the open applet")
      ctx.expect(app.library.tab(withID: UUID(uuidString: a)!)?.isPrimary == true, "a waits underneath")
      _ = ctx.capture(w, "applets-option-number")
      await E2EInput.press(oneKey, modifiers: .option, in: w)
      try await ctx.waitUntil("⌥\(oneKey) jumps to the other applet", timeout: 10) { ctx.isDisplayed(d, w, one.id.uuidString) }
      await E2EInput.press(oneKey, modifiers: .option, in: w)
      await E2EInput.settle(0.3)
      ctx.expect(ctx.isDisplayed(d, w, one.id.uuidString), "⌥\(oneKey) again keeps it open, like a click on its tile")

      let count = app.library.favorites(for: app.currentWorkspace).count
      if count < DefaultShortcuts.favoriteDigitKeys {
        await E2EInput.press(Character("\(count + 1)"), modifiers: .option, in: w)
        await E2EInput.settle(0.3)
        ctx.expect(app.library.activeFavorite === one && ctx.isDisplayed(d, w, one.id.uuidString), "⌥\(count + 1): no applet there, nothing happens")
      }
      await E2EInput.press("d", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘D still goes back to the page", timeout: 5) { ctx.isDisplayed(d, w, a) }
      ctx.expect(one.isFavorite && two.isFavorite, "both still pinned")
    }

    // Posted modifier and key events, no clicks: it doesn't need the app in front.
    s.test("applets: holding ⌥ shows each applet's ⌥ number in its tile's bottom-right corner; they stay through ⌥1… and go when ⌥ is let go",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup {
        E2EInput.modifierTransitions(.option, down: false, in: w)
        Self.removeFavorites(app, except: before)
      }
      let tree = try await ctx.workspace(d, "Applet numbers", tree: [("a", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 2, "two free applet places", "\(app.library.favorites(for: app.currentWorkspace).count) applets")
      let a = try ctx.unwrap(tree.byName["a"], "a")
      app.actions.goToTab(try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a"))
      try await ctx.waitUntil("a is shown", timeout: 10) { ctx.isDisplayed(d, w, a) }
      let one = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "81"]), open: false), "applet one")
      _ = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "82"]), open: false), "applet two")
      let count = app.library.favorites(for: app.currentWorkspace).count
      try await ctx.waitUntil("every applet has its tile", timeout: 3) {
        (0..<count).allSatisfy { E2EViewFrames.frame("applets.tile.\($0)", in: w) != nil }
      }
      @MainActor func badges() -> [Int] { (1...DefaultShortcuts.favoriteDigitKeys).filter { E2EViewFrames.frame("applets.number.\($0)", in: w) != nil } }
      ctx.expectEqual(badges(), [], "no numbers before ⌥ is held")

      E2EInput.modifierTransitions(.option, down: true, in: w)
      await E2EInput.settle(0.4)
      ctx.expectEqual(badges(), [], "not yet after 0.4 s")
      try await ctx.waitUntil("held 0.8 s: each applet's number", timeout: 3) { badges() == Array(1...count) }
      for number in 1...count {
        let tile = try ctx.unwrap(E2EViewFrames.frame("applets.tile.\(number - 1)", in: w), "tile \(number)")
        let badge = try ctx.unwrap(E2EViewFrames.frame("applets.number.\(number)", in: w), "badge \(number)")
        ctx.expect(abs(tile.maxX - badge.maxX) <= 1.5 && abs(tile.minY - badge.minY) <= 1.5 && badge.width < tile.width / 2,
                   "⌥\(number) in its tile's bottom-right corner", "tile \(tile) badge \(badge)")
      }
      _ = ctx.capture(w, "applets-option-numbers")

      // ⌥ still held: a number key opens that favorite and the numbers stay on screen.
      let place = try ctx.unwrap(app.library.favorites(for: app.currentWorkspace).firstIndex(of: one), "its place") + 1
      let key = try ctx.unwrap(E2EInput.Key.character(Character("\(place)")), "key")
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let e = E2EInput.keyEvent(type, key: key, modifiers: .option, in: w) { E2EInput.dispatch(e) }
      }
      try await ctx.waitUntil("⌥\(place) opens it", timeout: 10) { ctx.isDisplayed(d, w, one.id.uuidString) }
      ctx.expectEqual(badges(), Array(1...count), "the numbers stay while ⌥ is held")

      E2EInput.modifierTransitions(.option, down: false, in: w)
      try await ctx.waitUntil("⌥ let go: the numbers go", timeout: 2) { badges().isEmpty }
      E2EInput.modifierTransitions([.option, .shift], down: true, in: w)
      await E2EInput.settle(1.0)
      ctx.expectEqual(badges(), [], "not with another modifier held too")
      E2EInput.modifierTransitions([.option, .shift], down: false, in: w)
    }

    // Posted modifier events, no clicks: it doesn't need the app in front. Captures each grid in light and dark.
    s.test("applets: more Favorite rows (Dew Agent's setting) give every set room past six, in rows of three, with ⌥7–⌥9; fewer rows keep every applet and take away the \"+\"",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      let rowsBefore = app.preferences.favoriteRows
      ctx.onCleanup {
        E2EInput.modifierTransitions(.option, down: false, in: w)
        Self.removeFavorites(app, except: before)
        app.preferences.favoriteRows = rowsBefore
      }
      app.preferences.favoriteRows = BrowserLibrary.defaultFavoriteRows
      let tree = try await ctx.workspace(d, "Favorite rows", tree: [("a", [])])
      let a = try ctx.unwrap(tree.byName["a"], "a")
      app.actions.goToTab(try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a"))
      try await ctx.waitUntil("a is shown", timeout: 10) { ctx.isDisplayed(d, w, a) }
      var n = 90
      @MainActor func fill() throws {
        while app.actions.favoritePlacesLeft > 0 {
          n += 1
          _ = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "\(n)"]), open: false), "applet \(n)")
        }
      }
      @MainActor func tiles() -> [NSRect] {
        (0..<app.library.favorites(for: app.currentWorkspace).count).compactMap { E2EViewFrames.frame("applets.tile.\($0)", in: w) }
      }
      @MainActor func rows() -> Int { Set(tiles().map { Int($0.minY.rounded()) }).count }
      @MainActor func plus() -> NSRect? { E2EViewFrames.frame("applets.add", in: w) }
      @MainActor func badges() -> [Int] { (1...DefaultShortcuts.favoriteDigitKeys).filter { E2EViewFrames.frame("applets.number.\($0)", in: w) != nil } }
      @MainActor func shows(_ count: Int, _ rowCount: Int, _ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 5) { tiles().count == count && rows() == rowCount }
      }

      try fill()
      try await shows(6, 2, "six applets in two rows of three, as before")
      ctx.expect(plus() == nil, "a full set has no \"+\"")
      let page = try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a")
      ctx.expect(!app.actions.canMakeFavorite(page), "six is full with two rows")
      await Self.captureLightAndDark(ctx, app, w, "favorite-rows-six")

      // Dew Agent's card changes it through this path (`DewSettings.apply`, then `set`).
      _ = try DewSettings.set("favorite-rows", to: "3", env: env)
      ctx.expectEqual(app.actions.favoritePlacesLeft, 3, "three more places")
      ctx.expect(app.actions.canMakeFavorite(page), "a page can be pinned again")
      try fill()
      try await shows(9, 3, "nine applets in three rows")
      let grid = tiles()
      ctx.expect(abs(grid[6].minX - grid[0].minX) < 0.5 && grid[6].maxY < grid[3].minY, "the seventh starts the third row, under the fourth",
                 "\(grid)")
      // ⌥ held: every place through ⌥9 has its number, and ⌥9 opens the ninth.
      E2EInput.modifierTransitions(.option, down: true, in: w)
      try await ctx.waitUntil("held: ⌥1 to ⌥9", timeout: 3) { badges() == Array(1...9) }
      let ninth = app.library.favorites(for: app.currentWorkspace)[8]
      let key = try ctx.unwrap(E2EInput.Key.character("9"), "key")
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let e = E2EInput.keyEvent(type, key: key, modifiers: .option, in: w) { E2EInput.dispatch(e) }
      }
      try await ctx.waitUntil("⌥9 opens the ninth", timeout: 10) { ctx.isDisplayed(d, w, ninth.id.uuidString) }
      E2EInput.modifierTransitions(.option, down: false, in: w)
      try await ctx.waitUntil("⌥ let go: the numbers go", timeout: 2) { badges().isEmpty }
      app.actions.goToTab(page)
      try await ctx.waitUntil("a is shown again", timeout: 10) { ctx.isDisplayed(d, w, a) }
      await Self.captureLightAndDark(ctx, app, w, "favorite-rows-nine")

      _ = try DewSettings.set("favorite-rows", to: "4", env: env)
      try fill()
      try await shows(12, 4, "twelve applets in four rows")
      await Self.captureLightAndDark(ctx, app, w, "favorite-rows-twelve")

      // Back to two rows: all twelve stay, with no "+" and no room, until there are fewer than six.
      _ = try DewSettings.set("favorite-rows", to: "2", env: env)
      await ctx.sleep(0.3)
      try await shows(12, 4, "fewer rows keep every applet")
      ctx.expect(plus() == nil, "no \"+\" past the rows")
      ctx.expectEqual(app.actions.favoritePlacesLeft, 0, "no room")
      ctx.expect(!app.actions.canMakeFavorite(page), "nothing more fits")
    }

    // The top strip's well with more Favorite rows: six always, "+N" for the rest when the window is narrow, its drawer
    // opening one. Captures 9 and 12 at the narrowest window (600 pt) and a laptop's (1512 pt), and 12 and 18 at 1000 pt
    // (the strip's own buttons keep their room: favorites past six go behind "+N" first), light.
    s.test("applets: the top strip's well shows six favorites always and +N for the ones that don't fit; +N opens them in a drawer",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      let (rowsBefore, placement, scheme, frame) = (app.preferences.favoriteRows, app.sidebarPlacement, app.colorScheme, w.frame)
      ctx.onCleanup {
        Self.removeFavorites(app, except: before)
        app.preferences.favoriteRows = rowsBefore
        app.sidebarPlacement = placement
        app.colorScheme = scheme
        w.setFrame(frame, display: true)
      }
      app.preferences.favoriteRows = 6
      app.colorScheme = .light
      let tree = try await ctx.workspace(d, "Strip favorites", tree: [("a", [])])
      let a = try ctx.unwrap(tree.byName["a"], "a")
      app.actions.goToTab(try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a"))
      try await ctx.waitUntil("a is shown", timeout: 10) { ctx.isDisplayed(d, w, a) }
      app.sidebarPlacement = .top
      var n = 120
      @MainActor func fill(to count: Int) throws {
        while app.library.favorites(for: app.currentWorkspace).count < count {
          n += 1
          _ = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "\(n)"]), open: false), "applet \(n)")
        }
      }
      @MainActor func shownTiles() -> Int {
        app.library.favorites(for: app.currentWorkspace).filter { tab in
          E2EViewFrames.frame("strip.favorite.\(tab.id.uuidString)", in: w).map { $0.width > 0 } ?? false
        }.count
      }
      @MainActor func width(_ width: CGFloat) async {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        await ctx.sleep(0.6)
      }
      for count in [9, 12] {
        try fill(to: count)
        await width(600)
        try await ctx.waitUntil("\(count) at 600 pt: six tiles and +\(count - 6)", timeout: 5) {
          shownTiles() == 6 && E2EViewFrames.frame("strip.moreFavorites", in: w) != nil
        }
        ctx.capture(w, "strip-favorites-\(count)-600-light")
        await width(1512)
        try await ctx.waitUntil("\(count) at 1512 pt: all of them, no +N", timeout: 5) {
          shownTiles() == count && E2EViewFrames.frame("strip.moreFavorites", in: w) == nil
        }
        ctx.capture(w, "strip-favorites-\(count)-1512-light")
      }
      // 1000 pt: the buttons keep their room; past six, what fits and "+N" for the rest.
      for count in [12, 18] {
        try fill(to: count)
        await width(1000)
        try await ctx.waitUntil("\(count) at 1000 pt: six or more tiles, the rest behind +N", timeout: 5) {
          shownTiles() >= 6 && (shownTiles() == count) == (E2EViewFrames.frame("strip.moreFavorites", in: w) == nil)
        }
        ctx.capture(w, "strip-favorites-\(count)-1000-light")
      }
      try await ctx.waitUntil("eighteen, not all at 1000 pt", timeout: 5) { E2EViewFrames.frame("strip.moreFavorites", in: w) != nil }
      // Narrow again: +12 opens the other twelve in a drawer; one opens and the drawer closes.
      await width(600)
      try await ctx.waitUntil("the +N tile", timeout: 5) { E2EViewFrames.frame("strip.moreFavorites", in: w) != nil }
      let more = try ctx.unwrap(E2EViewFrames.frame("strip.moreFavorites", in: w), "the +N tile")
      await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
      try await ctx.waitUntil("its drawer", timeout: 3) { E2EViewFrames.frame("strip.favoritesDrawer", in: w) != nil }
      await ctx.sleep(0.4)
      ctx.capture(w, "strip-favorites-18-600-drawer-light")
      let last = try ctx.unwrap(app.library.favorites(for: app.currentWorkspace).last, "the last")
      let row = try ctx.unwrap(E2EViewFrames.frame("strip.favoritesDrawer.row.\(last.id.uuidString)", in: w), "its row")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("the last opens and the drawer closes", timeout: 5) {
        app.library.activeFavorite === last && E2EViewFrames.frame("strip.favoritesDrawer", in: w) == nil
      }
    }

    // Raised here, the grid opens by all the room the rows now have, every row past the favorites' own empty, for a moment
    // and settles back; a run of steps opens it further, a row a step. Not from sync (the preference set directly), not
    // going down (a decrease while it shows closes it), not with animations off; in a short window, no taller than the
    // column has room for. Frames in light and dark through a 2 → 6 run, and frames for a short video, sampled in real time
    // (the hold is a timer).
    s.test("applets: a new Favorite row shows its empty places for a moment, then the grid settles back",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      let (rowsBefore, scheme, policy, reduce, frame) = (app.preferences.favoriteRows, app.colorScheme, AnimationPolicy.app,
                                                         Motion.reduceMotionOverride, w.frame)
      ctx.onCleanup {
        Self.removeFavorites(app, except: before)
        app.preferences.favoriteRows = rowsBefore
        app.colorScheme = scheme
        AnimationPolicy.app = policy
        Motion.reduceMotionOverride = reduce
        w.setFrame(frame, display: true)
      }
      AnimationPolicy.app = .enabled
      Motion.reduceMotionOverride = false
      app.preferences.favoriteRows = BrowserLibrary.defaultFavoriteRows
      let tree = try await ctx.workspace(d, "Favorite reveal", tree: [("a", [])])
      let a = try ctx.unwrap(tree.byName["a"], "a")
      app.actions.goToTab(try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a"))
      try await ctx.waitUntil("a is shown", timeout: 10) { ctx.isDisplayed(d, w, a) }
      var n = 150
      while app.actions.favoritePlacesLeft > 0 {
        n += 1
        _ = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "\(n)"]), open: false), "applet \(n)")
      }
      @MainActor func height() -> CGFloat { E2EViewFrames.frame("applets", in: w)?.height ?? 0 }
      try await ctx.waitUntil("six favorites in two rows", timeout: 5) { abs(height() - FavoriteGrid.height(places: 6, width: 200)) < 1 }
      let rest = height(), row = FavoriteGrid.tileHeight + FavoriteGrid.rowSpacing
      @MainActor func backToTwo() async throws {
        app.preferences.favoriteRows = 2   // as sync sets it: no reveal
        try await ctx.waitUntil("two rows, nothing shown", timeout: 4) { app.favoriteRowsRevealShown == 0 && abs(height() - rest) < 1 }
      }
      @MainActor func raise() throws { _ = try DewSettings.set("favorite-rows", to: String(app.preferences.favoriteRows + 1), env: env) }
      // One step up (2 → 3): the third row's places.
      try raise()
      ctx.expectEqual(app.favoriteRowsRevealShown, 3, "the room up to three rows")
      try await ctx.waitUntil("open by a row", timeout: 2) { abs(height() - (rest + row)) < 1 }
      try await ctx.waitUntil("settled back", timeout: 4) { app.sidebar.favoriteRowsReveal == 0 && abs(height() - rest) < 1 }
      // Straight to six (2 → 6, one change): rows three to six at once.
      try await backToTwo()
      _ = try DewSettings.set("favorite-rows", to: "6", env: env)
      try await ctx.waitUntil("open by four rows", timeout: 2) { abs(height() - (rest + 4 * row)) < 1 }
      try await ctx.waitUntil("settled back", timeout: 4) { app.sidebar.favoriteRowsReveal == 0 && abs(height() - rest) < 1 }
      // A 2 → 6 run of steps, a Change every 0.35 s, in each look: it opens a row further each step.
      for look in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = look
        try await backToTwo()
        await ctx.sleep(0.4)
        for step in 3...6 {
          try raise()
          await ctx.sleep(0.35)
          ctx.capture(w, "favorite-rows-reveal-\(look.rawValue)-\(step)")
        }
        try await ctx.waitUntil("open by four rows", timeout: 2) { abs(height() - (rest + 4 * row)) < 1 }
        await ctx.sleep(0.8)
        ctx.capture(w, "favorite-rows-reveal-\(look.rawValue)-hold")
        try await ctx.waitUntil("settled back", timeout: 4) { app.sidebar.favoriteRowsReveal == 0 && abs(height() - rest) < 1 }
        await ctx.sleep(0.3)
        ctx.capture(w, "favorite-rows-reveal-\(look.rawValue)-settled")
      }
      // Frames for a short video: the same run, 10 frames a second for 3.6 s.
      app.colorScheme = .light
      try await backToTwo()
      let videoStart = Date()
      var raised = 2
      for i in 0..<36 {
        let wait = Double(i) / 10 - Date().timeIntervalSince(videoStart)
        if wait > 0 { await ctx.sleep(wait) }
        if raised < 6, Double(i) >= Double(raised - 2) * 3.5 { try raise(); raised += 1 }
        ctx.capture(w, String(format: "favorite-rows-reveal-video-%02d", i))
      }
      try await ctx.waitUntil("settled back", timeout: 4) { app.sidebar.favoriteRowsReveal == 0 }
      // Rows going down while it shows (an Undo, a card going down) close it at once.
      try await backToTwo()
      try raise()
      try await ctx.waitUntil("open", timeout: 2) { abs(height() - (rest + row)) < 1 }
      _ = try DewSettings.set("favorite-rows", to: "2", env: env)
      ctx.expectEqual(app.favoriteRowsRevealShown, 0, "gone with the row")
      try await ctx.waitUntil("closed at once, before its hold ends", timeout: 1) { abs(height() - rest) < 1 }
      try await ctx.waitUntil("its timer ends it", timeout: 4) { app.sidebar.favoriteRowsReveal == 0 }
      // A short window: up to ten rows (eight empty) is no taller than the column has room for; the title stays on screen.
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 520), display: true)
      await ctx.sleep(0.6)
      _ = try DewSettings.set("favorite-rows", to: "10", env: env)
      await ctx.sleep(0.8)
      let content = try ctx.unwrap(w.contentView?.bounds, "content")
      ctx.expect(height() < rest + 8 * row && height() < content.height - 120, "capped to the column's room", "\(height())")
      w.setFrame(frame, display: true)
      try await ctx.waitUntil("settled back", timeout: 4) { app.sidebar.favoriteRowsReveal == 0 }
      // None: from sync (the preference set directly), going down, or with animations off.
      try await backToTwo()
      app.preferences.favoriteRows = 3
      await ctx.sleep(0.3)
      ctx.expectEqual(app.sidebar.favoriteRowsReveal, 0, "sync's change shows nothing")
      _ = try DewSettings.set("favorite-rows", to: "2", env: env)
      await ctx.sleep(0.3)
      ctx.expectEqual(app.sidebar.favoriteRowsReveal, 0, "going down shows nothing")
      AnimationPolicy.app = .disabled
      _ = try DewSettings.set("favorite-rows", to: "3", env: env)
      await ctx.sleep(0.3)
      ctx.expectEqual(app.sidebar.favoriteRowsReveal, 0, "animations off: nothing")
      // Reduce Motion: it still shows (the room at once, its places crossfading).
      AnimationPolicy.app = .enabled
      Motion.reduceMotionOverride = true
      _ = try DewSettings.set("favorite-rows", to: "4", env: env)
      ctx.expectEqual(app.favoriteRowsRevealShown, 4, "Reduce Motion: shown, without the glide")
      try await ctx.waitUntil("settled back", timeout: 4) { app.sidebar.favoriteRowsReveal == 0 }
    }

    // Found (10-01): on a favorite whose text field has focus (a chat app), holding ⌥ showed no numbers. Posted
    // events, no clicks. In background mode there's no key window, so the badges' own focus check sees none (the unit
    // tests cover it); the keys go through the pipeline with the main window's real focus.
    s.test("applets: on an applet with its text field focused, a quick ⌥ + number types; holding ⌥ shows the numbers and ⌥ + a number then opens that applet",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup {
        E2EInput.modifierTransitions(.option, down: false, in: w)
        Self.removeFavorites(app, except: before)
      }
      let tree = try await ctx.workspace(d, "Applet chat", tree: [("a", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 2, "two free applet places", "\(app.library.favorites(for: app.currentWorkspace).count) applets")
      let a = try ctx.unwrap(tree.byName["a"], "a")
      app.actions.goToTab(try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a"))
      try await ctx.waitUntil("a is shown", timeout: 10) { ctx.isDisplayed(d, w, a) }
      let other = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "91"]), open: false), "other applet")
      let chat = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/focus/editable.html"), open: false), "chat applet")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      @MainActor func badges() -> [Int] { (1...DefaultShortcuts.favoriteDigitKeys).filter { E2EViewFrames.frame("applets.number.\($0)", in: w) != nil } }
      let place = try ctx.unwrap(app.library.favorites(for: app.currentWorkspace).firstIndex(of: other), "its place") + 1
      let key = try ctx.unwrap(E2EInput.Key.character(Character("\(place)")), "key")

      app.actions.goToFavorite(chat)
      try await ctx.waitUntil("the chat applet is shown", timeout: 10) { ctx.isDisplayed(d, w, chat.id.uuidString) }
      let br = try ctx.unwrap(d.e2eBrowser(tabID: chat.id.uuidString), "its browser")
      try await ctx.waitUntil("its page loaded", timeout: 10) { !br.state.isLoading }
      br.focusContent()
      _ = try await ctx.js(br, "(document.getElementById('text').focus(), true)")
      try await ctx.waitUntil("its text field has the keyboard", timeout: 4) {
        let s = system.resolver.snapshot(for: w)
        return s.responder == .webContent(.primary) && s.editableFocused
      }
      @MainActor func typed() async -> String { (try? await ctx.js(br, "document.getElementById('text').value"))?.string ?? "?" }

      await E2EInput.press(key, modifiers: .option, in: w)
      try await ctx.waitUntil("a quick ⌥\(place) types into the field", timeout: 3) { await typed() != "" }
      ctx.expect(ctx.isDisplayed(d, w, chat.id.uuidString), "and stays on the chat applet")
      let value = await typed()

      E2EInput.modifierTransitions(.option, down: true, in: w)
      try await ctx.waitUntil("held 0.8 s: the numbers show", timeout: 3) { badges().contains(place) }
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let e = E2EInput.keyEvent(type, key: key, modifiers: .option, in: w) { E2EInput.dispatch(e) }
      }
      try await ctx.waitUntil("⌥\(place) with the numbers on screen opens the other applet", timeout: 10) { ctx.isDisplayed(d, w, other.id.uuidString) }
      ctx.expectEqual(await typed(), value, "nothing typed into the chat's field")
      E2EInput.modifierTransitions(.option, down: false, in: w)
      try await ctx.waitUntil("⌥ let go: the numbers go", timeout: 2) { badges().isEmpty }
      ctx.expect(system.env.keyboard.favoriteBadgePlaces.isEmpty, "and ⌥ + a number types again")
    }

    s.test("applets: dragging an applet's tile onto another's place reorders the set (stored); released away from the applets and the pages, it goes back",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup {
        app.dragController.finish()
        Self.removeFavorites(app, except: before)
      }
      _ = try await ctx.workspace(d, "Applet order", tree: [("a", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 3, "three free applet places", "\(app.library.favorites(for: app.currentWorkspace).count) applets")
      let added = try (0..<3).map { n in
        try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "\(95 + n)"]), open: false), "applet \(n)")
      }
      @MainActor func order() -> [UUID] { app.library.favorites(for: app.currentWorkspace).map(\.id) }
      @MainActor func tile(_ tab: BrowserTab) -> NSRect? {
        order().firstIndex(of: tab.id).flatMap { E2EViewFrames.frame("applets.tile.\($0)", in: w) }
      }
      try await ctx.waitUntil("their tiles show", timeout: 3) { added.allSatisfy { tile($0) != nil } }
      let start = order()
      let from = try ctx.unwrap(tile(added[0]), "first tile"), to = try ctx.unwrap(tile(added[2]), "third tile")
      var expected = start
      expected.removeAll { $0 == added[0].id }
      expected.insert(added[0].id, at: try ctx.unwrap(start.firstIndex(of: added[2].id), "its place"))

      let g = await E2EDragGesture.begin(at: NSPoint(x: from.midX, y: from.midY), in: w)
      await g.move(to: NSPoint(x: from.midX + 12, y: from.midY), duration: 0.06)
      try await ctx.waitUntil("an applet drag started", timeout: 2) { app.sidebar.favoriteDrag != nil }
      await g.move(to: NSPoint(x: to.midX, y: to.midY), duration: 0.3)
      await g.hover(0.15)
      ctx.expectEqual(app.sidebar.favoriteDrag?.projected(app.library.favorites(for: app.currentWorkspace)).map(\.id), expected,
                      "the tiles show the new order while it's dragged")
      ctx.expectEqual(order(), start, "nothing moves before the drop")
      ctx.expect(E2EViewFrames.frame("applets.slot.0", in: w) == nil, "no \"+\" while an applet is dragged")
      _ = ctx.capture(w, "applets-reorder-drag")
      await g.release()
      try await ctx.waitUntil("dropped: the set in the new order", timeout: 3) { app.sidebar.favoriteDrag == nil && order() == expected }
      await app.session.waitForWrites()
      ctx.expectEqual(try SessionStore.loadLibrary(from: app.database).favorites(in: .shared).map(\.id), expected, "stored in that order")

      // Released away from the favorites and the pages (over the page on screen): the tile goes back. (Over the pages it'd be
      // unfavorited there: see "dragged off the tiles onto the pages".)
      let moved = order()
      let other = try ctx.unwrap(tile(added[1]), "second tile")
      let g2 = await E2EDragGesture.begin(at: NSPoint(x: other.midX, y: other.midY), in: w)
      await g2.move(to: NSPoint(x: other.midX + 12, y: other.midY), duration: 0.06)
      try await ctx.waitUntil("another applet drag started", timeout: 2) { app.sidebar.favoriteDrag != nil }
      let content = try ctx.unwrap(w.contentView?.bounds, "window")
      await g2.move(to: NSPoint(x: content.width * 0.65, y: other.minY - 160), duration: 0.3)
      await g2.release()
      try await ctx.waitUntil("the drag ended", timeout: 3) { app.sidebar.favoriteDrag == nil }
      ctx.expectEqual(order(), moved, "released over the page on screen: nothing moved, still pinned")
    }

    s.test("applets: dragged off the tiles onto the pages, an applet is unpinned where it's dropped (not where it was); dragged back onto the tiles, it stays pinned",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup {
        app.dragController.finish()
        Self.removeFavorites(app, except: before)
      }
      let tree = try await ctx.workspace(d, "Applet unpin drag", tree: [("a", []), ("b", []), ("c", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free applet place", "\(app.library.favorites(for: app.currentWorkspace).count) applets")
      let a = try ctx.unwrap(tree.byName["a"], "a")
      let page = try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a")
      let favoritedFrom = ctx.order(d, tree.ws)
      ctx.expect(app.actions.makeFavorite(page), "a pinned")
      let rest = ctx.order(d, tree.ws)
      // Aim below the last page, or above the first when a was last (so the drop isn't where it came from).
      let aimBelow = favoritedFrom.last != a
      let target = try ctx.unwrap(aimBelow ? rest.last : rest.first, "a page to drop next to")
      @MainActor func tile() -> NSRect? {
        app.library.favorites(for: app.currentWorkspace).firstIndex(of: page).flatMap { E2EViewFrames.frame("applets.tile.\($0)", in: w) }
      }
      try await ctx.waitUntil("its tile shows", timeout: 3) { tile() != nil }
      await E2EInput.settle(0.4)   // the tile's appearance animates
      let from = try ctx.unwrap(tile(), "tile")

      // Off the tiles, over that page: the list makes room for it there.
      let g = await E2EDragGesture.begin(at: NSPoint(x: from.midX, y: from.midY), in: w)
      await g.move(to: NSPoint(x: from.midX + 12, y: from.midY), duration: 0.06)
      try await ctx.waitUntil("an applet drag started", timeout: 2) { app.sidebar.favoriteDrag != nil }
      for _ in 0..<2 {   // the rows move when the list makes room: aim again
        let row = try ctx.unwrap(await ctx.rowFrame(d, target), "target row")
        await g.move(to: NSPoint(x: row.minX + row.width * 0.3, y: row.minY + row.height * (aimBelow ? 0.25 : 0.75)), duration: 0.25)
        await g.hover(0.15)
      }
      let slot = try ctx.unwrap(app.sidebar.tabDrag?.draggedPosition, "a place in the list while it's off the tiles")
      ctx.expectEqual(slot.tab.id.uuidString, target, "next to the page under the pointer")
      ctx.expect(page.isFavorite, "still pinned before the drop")
      var expected = rest
      let at = try ctx.unwrap(expected.firstIndex(of: slot.tab.id.uuidString), "slot in the list")
      expected.insert(a, at: slot.above ? at : at + 1)
      ctx.expect(expected != favoritedFrom, "a place other than where it came from", "\(expected) vs \(favoritedFrom)")
      _ = ctx.capture(w, "applets-unpin-drag")
      await g.release()
      try await ctx.waitUntil("dropped: a page again", timeout: 3) { !page.isFavorite && app.sidebar.favoriteDrag == nil }
      ctx.expectEqual(ctx.order(d, tree.ws), expected, "where it was dropped, not where it came from (Unpin in its menu does that)")
      ctx.checkTree(d, "after unpinning by drag")

      // A favorite again, dragged off the tiles and back onto them: it stays a favorite.
      ctx.expect(app.actions.makeFavorite(page), "a pinned again")
      try await ctx.waitUntil("its tile shows again", timeout: 3) { tile() != nil }
      await E2EInput.settle(0.4)
      let again = try ctx.unwrap(tile(), "tile")
      let g2 = await E2EDragGesture.begin(at: NSPoint(x: again.midX, y: again.midY), in: w)
      await g2.move(to: NSPoint(x: again.midX + 12, y: again.midY), duration: 0.06)
      try await ctx.waitUntil("another applet drag started", timeout: 2) { app.sidebar.favoriteDrag != nil }
      let row = try ctx.unwrap(await ctx.rowFrame(d, try ctx.unwrap(rest.first, "a page")), "a page's row")
      await g2.move(to: NSPoint(x: row.midX, y: row.midY), duration: 0.25)
      await g2.hover(0.15)
      ctx.expect(app.sidebar.tabDrag != nil, "over the pages: the list makes room for it")
      await g2.move(to: NSPoint(x: again.midX, y: again.midY), duration: 0.25)
      await g2.hover(0.15)
      ctx.expect(app.sidebar.tabDrag == nil, "back over the tiles: no place in the list")
      await g2.release()
      try await ctx.waitUntil("the drag ended", timeout: 3) { app.sidebar.favoriteDrag == nil }
      ctx.expect(page.isFavorite, "still pinned")
      ctx.expect(!ctx.order(d, tree.ws).contains(a), "not in the list")
    }

    // Actions and commands only (no real input), so it doesn't need the app in front.
    s.test("applets: Unpin puts a pinned subpage back under its parent (the open one still on screen, its collapsed parent opened); with its parent gone, where it was as a page",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: before) }
      let tree = try await ctx.workspace(d, "Applet subpage", tree: [("a", []), ("b", ["b1", "b2", "b3"]), ("c", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free place in the shared set", "\(app.library.favorites(in: .shared).count) applets")
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let a = try ctx.unwrap(tree.byName["a"], "a"), b = try ctx.unwrap(tree.byName["b"], "b")
      let b1 = try ctx.unwrap(tree.byName["b1"], "b1"), b2 = try ctx.unwrap(tree.byName["b2"], "b2"), b3 = try ctx.unwrap(tree.byName["b3"], "b3")
      try ctx.require(ctx.children(d, tree.ws, of: b) == [b1, b2, b3], "b's subpages as made", ctx.describe(d, tree.ws))
      @MainActor func page(_ id: String) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: id).flatMap(app.library.tab(withID:)), "page") }
      let pageB = try page(b), pageB2 = try page(b2)

      // The shown subpage, made a favorite (the command), then unfavorited (the command on the open favorite).
      app.actions.goToTab(pageB2)
      try await ctx.waitUntil("b2 is shown", timeout: 10) { ctx.isDisplayed(d, w, b2) }
      let browser = d.e2eBrowser(tabID: b2)
      env.run(.addPageToFavorites)
      try await ctx.waitUntil("b2 is an applet", timeout: 3) { pageB2.isFavorite }
      ctx.expectEqual(ctx.children(d, tree.ws, of: b), [b1, b3], "b2 left b's subpages")
      ctx.expect(ctx.isDisplayed(d, w, b2), "still on screen, as the open applet")
      app.actions.toggleCollapse(pageB)
      env.run(.unfavorite)
      try await ctx.waitUntil("b2 is a page again", timeout: 3) { !pageB2.isFavorite }
      ctx.expectEqual(ctx.order(d, tree.ws), tree.order, "back between b1 and b3")
      ctx.expectEqual(ctx.children(d, tree.ws, of: b), [b1, b2, b3], "a subpage of b again")
      ctx.expect(!pageB.collapseChildren, "its collapsed parent opened to show it")
      try await ctx.waitUntil("its row is shown", timeout: 3) { d.e2eSidebarRowFrame(tabID: b2) != nil }
      ctx.expect(ctx.isDisplayed(d, w, b2), "still on screen, now as the main page")
      ctx.expect(d.e2eBrowser(tabID: b2) === browser, "the same live page")
      ctx.checkTree(d, "after unpinning a subpage")
      await ctx.checkPersisted(d, "after unpinning a subpage")

      // Its parent closed meanwhile (with its other subpages): it goes where the family was, as a page.
      app.actions.goToTab(try page(a))
      ctx.expect(app.actions.makeFavorite(pageB2), "b2 pinned again")
      await d.e2eCloseTab(id: b)
      let family: Set = [b, b1, b2, b3]
      ctx.expectEqual(ctx.order(d, tree.ws), tree.order.filter { !family.contains($0) }, "b closed with b1 and b3")
      app.actions.unfavorite(pageB2)
      try await ctx.waitUntil("b2 is a page again", timeout: 3) { !pageB2.isFavorite }
      ctx.expectEqual(ctx.order(d, tree.ws), tree.order.compactMap { $0 == b ? b2 : family.contains($0) ? nil : $0 }, "where b was")
      ctx.expect(pageB2.parent == nil, "a top-level page")
      ctx.checkTree(d, "after unpinning a subpage whose parent is gone")
      await ctx.checkPersisted(d, "after unpinning a subpage whose parent is gone")
    }

    s.test("applets: a workspace with its own profile has its own set, signed in with its profile; the shared set isn't there",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: before) }
      let shared = try await ctx.workspace(d, "Applets shared", tree: [("s", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free place in the shared set", "\(app.library.favorites(in: .shared).count) applets")
      let sharedPage = try ctx.unwrap(shared.byName["s"].flatMap(UUID.init(uuidString:)).flatMap(app.library.tab(withID:)), "page s")
      ctx.expect(app.actions.makeFavorite(sharedPage), "a shared applet")

      let own = try await ctx.workspace(d, "Applets own profile", tree: [("p", []), ("q", [])])
      let ownWorkspace = try ctx.unwrap(UUID(uuidString: own.ws).flatMap(app.library.workspace(withID:)), "workspace")
      app.actions.editWorkspace(ownWorkspace, ownProfile: true, userInitiated: false)
      try await ctx.waitUntil("its own, empty set: nothing above the title", timeout: 3) {
        E2EViewFrames.frame("applets.tile.0", in: w) == nil && E2EViewFrames.frame("applets.add", in: w) == nil
      }
      ctx.expect(app.library.favorites(for: ownWorkspace).isEmpty, "none of the shared applets")
      let p = try ctx.unwrap(own.byName["p"], "p")
      try await ctx.clickRow(d, w, p)
      _ = try await ctx.readyBrowser(d, w, p)
      try ctx.unwrap(E2ECommandDriver.system?.env, "command system").run(.addPageToFavorites)
      let ownPage = try ctx.unwrap(UUID(uuidString: p).flatMap(app.library.tab(withID:)), "page p")
      try await ctx.waitUntil("p is this workspace's applet", timeout: 3) { ownPage.isFavorite }
      ctx.expectEqual(ownPage.favoriteScope, .profile(ownWorkspace.id), "in the workspace's own set")
      ctx.expectEqual(d.e2eBrowser(tabID: p)?.profile, .isolated(id: own.ws), "in the workspace's own profile")
      try await ctx.waitUntil("its tile shows", timeout: 3) { E2EViewFrames.frame("applets.tile.0", in: w) != nil }
      _ = ctx.capture(w, "applets-own-profile")

      // Switching between workspaces with different profiles swaps favorites in place with no slide/reorder animation.
      let animationsWere = AnimationPolicy.app
      AnimationPolicy.app = .enabled
      ctx.onCleanup { AnimationPolicy.app = animationsWere }
      @MainActor func favoritesView(_ root: NSView?) -> Favorites? {
        guard let root else { return nil }
        if let fav = root as? Favorites { return fav }
        return root.subviews.lazy.compactMap { favoritesView($0) }.first
      }
      @MainActor func animatedFavoriteTileKeys() -> [String] {
        guard let fav = favoritesView(w.contentView) else { return [] }
        return fav.subviews.compactMap { ($0 as? Favorites.Tile)?.layer?.animationKeys() }.flatMap { $0 }
          .filter { $0.hasPrefix("dew.") }
      }
      let sharedWorkspace = try ctx.unwrap(UUID(uuidString: shared.ws).flatMap(app.library.workspace(withID:)), "shared workspace")
      for (label, target, expectedTab) in [("own -> shared", sharedWorkspace, sharedPage),
                                           ("shared -> own", ownWorkspace, ownPage),
                                           ("own -> shared again", sharedWorkspace, sharedPage)] {
        app.actions.goToWorkspace(target)
        try await ctx.waitUntil("\(label): target favorites laid out", timeout: 3, poll: 0.002) {
          guard let fav = favoritesView(w.contentView) else { return false }
          fav.superview?.layoutSubtreeIfNeeded()
          let tiles = fav.subviews.compactMap { $0 as? Favorites.Tile }
          return tiles.contains { $0.tab === expectedTab && !$0.frame.isEmpty }
        }
        ctx.expectEqual(animatedFavoriteTileKeys(), [], "\(label): switching profiles does not animate favorite tiles")
      }
      ctx.expect(!app.library.favorites(for: app.currentWorkspace).contains(ownPage), "the own-profile applet isn't in the shared set")
      ctx.expect(app.library.favorites(for: app.currentWorkspace).contains(sharedPage), "the shared applet is")
    }

    s.test("applets: dragging a page onto the applets pins it, on the empty set's drop area (none at rest; it comes in with the drag), then over a tile (one drop zone around the set, no \"+\", while it's dragged)",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: before) }
      let tree = try await ctx.workspace(d, "Applet drop", tree: [("a", []), ("b", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 2, "two free applet places", "\(app.library.favorites(for: app.currentWorkspace).count) applets")
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")

      /// Drags page `name` from its row to the middle of `target()`, which shows once the drag has started, and drops it.
      @MainActor func drop(_ name: String, onto target: @escaping @MainActor () -> NSRect?, _ what: String) async throws {
        let id = try ctx.unwrap(tree.byName[name], name)
        let page = try ctx.unwrap(UUID(uuidString: id).flatMap(app.library.tab(withID:)), "page \(name)")
        let row = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(name)")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: row.minX + row.width * 0.3, y: row.midY), in: w)
        // A wait that fails below doesn't leave the drag running.
        ctx.onCleanup {
          await gesture.release()
          app.dragController.finish()
        }
        await gesture.move(to: NSPoint(x: row.minX + row.width * 0.3 + 12, y: row.midY + 14), duration: 0.06)
        try await ctx.waitUntil("a sidebar drag started", timeout: 2) { d.e2eDragProjection() != nil }
        try await ctx.waitUntil("\(what) shows", timeout: 2) { target() != nil }
        // The "+" fades out as the drag starts (0.12 s).
        try await ctx.waitUntil("no \"+\" while dragging", timeout: 1) { E2EViewFrames.frame("applets.slot.0", in: w) == nil }
        let frame = try ctx.unwrap(target(), what)
        await gesture.move(to: NSPoint(x: frame.midX, y: frame.midY), duration: 0.4)
        await gesture.hover(0.1)
        ctx.expectEqual(adapter.dragHoveredTarget(), "applets", "the applets are the drop target")
        ctx.expect(d.e2eDragProjection()?.anchorTabID == nil, "the only one: no slot in the list",
                   String(describing: d.e2eDragProjection()))
        _ = ctx.capture(w, "applets-drop-target-\(name)")
        await gesture.release()
        try await ctx.waitUntil("\(name) is an applet", timeout: 3) { page.isFavorite }
        ctx.expect(!ctx.order(d, tree.ws).contains(id), "\(name) left its workspace's list")
      }

      // No favorite (the private copy's set is emptied): nothing shows at rest; drag shows the zero-shift Favorites
      // pill, and hovering it expands the full drop box without shifting pages on pickup.
      if app.library.favorites(for: app.currentWorkspace).isEmpty {
        ctx.expect(E2EViewFrames.frame("applets.dropTab", in: w) == nil && E2EViewFrames.frame("applets.add", in: w) == nil
                     && E2EViewFrames.frame("applets", in: w) == nil,
                   "no favorites pill or box at rest with none")
        // Picked up, hovered onto the pill to expand, then let go back over the list: both collapse and nothing pinned.
        let b = try ctx.unwrap(tree.byName["b"], "b")
        let row = try ctx.unwrap(await ctx.rowFrame(d, b), "row b")
        let start = NSPoint(x: row.minX + row.width * 0.3, y: row.midY)
        let gesture = await E2EDragGesture.begin(at: start, in: w)
        ctx.onCleanup { await gesture.release(); app.dragController.finish() }
        await gesture.move(to: NSPoint(x: start.x + 12, y: start.y + 14), duration: 0.06)
        try await ctx.waitUntil("the zero-shift Favorites pill shows with the drag", timeout: 2) {
          E2EViewFrames.frame("applets.dropTab", in: w) != nil
        }
        let tabFrame = try ctx.unwrap(E2EViewFrames.frame("applets.dropTab", in: w), "Favorites pill")
        await gesture.move(to: NSPoint(x: tabFrame.midX, y: tabFrame.midY), duration: 0.25)
        try await ctx.waitUntil("hovering the pill expands the drop box", timeout: 2) {
          E2EViewFrames.frame("applets.add", in: w) != nil
        }
        let list = try ctx.unwrap(await ctx.rowFrame(d, b), "row b while dragged")
        await gesture.move(to: NSPoint(x: list.midX, y: list.midY), duration: 0.3)
        await gesture.hover(0.1)
        await gesture.release()
        try await ctx.waitUntil("let go over the list: pill and drop area go", timeout: 3) {
          E2EViewFrames.frame("applets.dropTab", in: w) == nil && E2EViewFrames.frame("applets.add", in: w) == nil
            && d.e2eDragProjection() == nil
        }
        ctx.expect(app.library.favorites(for: app.currentWorkspace).isEmpty, "no favorite made")
      }
      if app.library.favorites(for: app.currentWorkspace).isEmpty {
        try await drop("a", onto: {
          E2EViewFrames.frame("applets.dropTab", in: w) ?? E2EViewFrames.frame("applets.add", in: w)
        }, "the empty set's Favorites pill")
      } else {
        ctx.log("the set isn't empty (not a private copy): a is pinned from the menu instead of onto the empty box")
        let a = try ctx.unwrap(tree.byName["a"].flatMap(UUID.init(uuidString:)).flatMap(app.library.tab(withID:)), "page a")
        ctx.expect(app.actions.makeFavorite(a), "a pinned")
      }
      try await ctx.waitUntil("a tile shows", timeout: 3) { E2EViewFrames.frame("applets.tile.0", in: w) != nil }
      if app.library.favorites(for: app.currentWorkspace).count == 1 {
        ctx.expect(E2EViewFrames.frame("applets.slot.0", in: w) != nil, "one applet: the \"+\" at the row's end")
      }
      // Favorites: one drop zone around the whole set, so the page drops onto a tile too.
      try await drop("b", onto: {
        E2EViewFrames.frame("applets.dropZone", in: w).flatMap { _ in E2EViewFrames.frame("applets.tile.0", in: w) }
      }, "the drop zone around the set")
      ctx.checkTree(d, "after the drops")
    }

    s.test("applets: the picker pins an open page that is the typed address (out of the list) or a new applet; Return pins and opens; Esc closes",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup {
        E2ECommandDriver.system?.env.modals.dismiss()
        Self.removeFavorites(app, except: before)
      }
      let tree = try await ctx.workspace(d, "Applet picker", tree: [("a", []), ("keep", [])])
      try ctx.require(app.actions.favoritePlacesLeft >= 2, "two free applet places", "\(app.library.favorites(for: app.currentWorkspace).count) applets")
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let a = try ctx.unwrap(tree.byName["a"], "a"), keep = try ctx.unwrap(tree.byName["keep"], "keep")
      try await ctx.clickRow(d, w, keep)

      @MainActor func openPicker() async throws {
        if let plus = E2EViewFrames.frame("applets.add", in: w) ?? E2EViewFrames.frame("applets.slot.0", in: w) {
          await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)   // "+" (first row only)
        } else {
          env.run(.addFavorite)                                                     // none yet, or three or more: "Add favorite"
        }
        try await ctx.waitUntil("the picker opens", timeout: 3) { env.modals.modal == .favoritePicker }
        do { try await ctx.waitUntil("the picker search field owns keyboard input", timeout: 3) {
          @MainActor func isEditingSearch(_ view: NSView) -> Bool {
            if let field = view as? NavigableNSTextField,
               field.placeholderString == "Search sites, or type an address",
               let editor = field.currentEditor(), editor === w.firstResponder { return true }
            return view.subviews.contains(where: isEditingSearch)
          }
          // From the frame view: the picker is in the command layer beside the content view (`CommandLayer`), or in
          // the root with `DEW_COMMAND_LAYER_IN_ROOT=1`.
          return (w.contentView?.superview ?? w.contentView).map(isEditingSearch) ?? false
        } } catch {
          ctx.log("picker focus failure: responder \(w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil"), key \(w.isKeyWindow), active \(NSApp.isActive)")
          ctx.capture(w, "applets-focus-failure-before-cleanup")
          throw error
        }
      }

      // The address of an open page: that page is made a favorite, out of the list, same tab.
      try await openPicker()
      _ = ctx.capture(w, "applets-picker")
      let aURL = try ctx.unwrap(ctx.tab(d, a)?.url, "a's URL")
      @MainActor func searchField(_ view: NSView) -> NavigableNSTextField? {
        if let field = view as? NavigableNSTextField, field.placeholderString == "Search sites, or type an address" { return field }
        return view.subviews.lazy.compactMap { searchField($0) }.first
      }
      let field = (w.contentView?.superview ?? w.contentView).flatMap(searchField)
      await E2EInput.type(aURL.absoluteString, in: w)
      // Real keyboard input must retain every character even while the window draws or a background page loads.
      ctx.expectEqual(field?.stringValue, aURL.absoluteString, "picker retains the complete typed fixture address")
      do {
        try await ctx.waitUntil("the address is offered", timeout: 3) { E2EViewFrames.frame("appletPicker.address:\(aURL.absoluteString)", in: w) != nil }
      } catch {
        ctx.capture(w, "applets-address-failure-before-cleanup")
        throw error
      }
      await E2EInput.press(.returnKey, in: w)
      let aPage = try ctx.unwrap(UUID(uuidString: a).flatMap(app.library.tab(withID:)), "page a")
      try await ctx.waitUntil("the open page a is the applet", timeout: 5) { env.modals.modal == nil && aPage.isFavorite }
      ctx.expectEqual(ctx.order(d, tree.ws), [keep], "a left the list (no duplicate)")
      try await ctx.waitUntil("it opens", timeout: 10) { ctx.isDisplayed(d, w, a) }

      // A new address: a new favorite.
      try await openPicker()
      let url = try ctx.fixture("/tab", ["n": "picked"])
      await E2EInput.type(url.absoluteString, in: w)
      try await ctx.waitUntil("the address is offered", timeout: 3) { E2EViewFrames.frame("appletPicker.address:\(url.absoluteString)", in: w) != nil }
      _ = ctx.capture(w, "applets-picker-address")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("a new applet at the address", timeout: 5) {
        env.modals.modal == nil && app.library.favorites(for: app.currentWorkspace).contains { $0.url == url }
      }
      let picked = try ctx.unwrap(app.library.favorites(for: app.currentWorkspace).first { $0.url == url }, "picked applet")
      try await ctx.waitUntil("it opens at once", timeout: 10) { ctx.isDisplayed(d, w, picked.id.uuidString) }

      if app.actions.favoritePlacesLeft > 0 {
        try await openPicker()
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Esc closes it", timeout: 3) { env.modals.modal == nil }
      }
    }
  }

  /// A real profile may already have all six slots occupied. Run fixture pin/drag tests in an empty set
  /// inside the disposable private copy, then restore the copied sets in order, with the same page IDs.
  /// Never touches the source profile, and never treats a full legitimate set as a product failure.
  @MainActor
  static func isolatePrivateFavoriteFixtures(_ ctx: E2EContext, _ app: AppState) {
    guard E2EPrivacy.enabled else { return }
    let original = app.library.allFavorites.compactMap { tab in tab.favoriteScope.map { (tab, $0) } }
    guard !original.isEmpty else { return }
    let active = app.library.activeFavorite
    for (tab, _) in original {
      app.effects.unload(tab)
      app.library.removeFavorite(tab)
    }
    ctx.onCleanup {
      Self.removeFavorites(app, except: [])
      for (tab, scope) in original { app.library.insertFavorite(tab, in: scope) }
      app.library.activeFavorite = active
      await app.session.waitForWrites()
      let expected = Dictionary(grouping: original, by: { $0.1 }).mapValues { $0.map { $0.0.id } }
      ctx.expect(expected.allSatisfy { scope, ids in app.library.favorites(in: scope).map(\.id) == ids },
                 "copied applet sets restored with the same IDs and order")
      ctx.expect(app.library.allFavorites.count == original.count, "copied applet count restored")
    }
    ctx.log("private fixture setup: temporarily detached \(original.count) copied applets; cleanup restores them")
  }
}
