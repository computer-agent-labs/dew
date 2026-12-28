#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page's preview card beside the sidebar (`PageHoverCardController`): rest the pointer on a page's row and its card
/// comes out past the sidebar's edge, halfway down the row, with the picture Dew kept of the page on top and its whole
/// title under it. The
/// page on screen has none; an unloaded page's is its title and address, with no picture. It moves to the next row,
/// keeps out of the way of a row's buttons, goes on a click and stays away, and never takes a picture itself.
extension UISuites {
  func addPageHoverCardTests(_ s: E2ESuite) {
    s.test("page previews: resting on a row brings its card past the sidebar, halfway down the row, with its picture; it moves to the next row; none for the page on screen; no picture for an unloaded page, nor once its page unloads; a row's button, a click and leaving take it away; none when turned off",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let wasOn = app.preferences.pagePreviews
      app.preferences.pagePreviews = true
      ctx.onCleanup { app.preferences.pagePreviews = wasOn }
      let long = "A page whose title goes on and on, well past the width of the sidebar's row, so the row cuts it off"
      let t = try await ctx.workspace(d, "Previews", tree: [("a", []), ("b", []), ("c", []), ("n", [])],
                                      urls: [try ctx.fixture("/theme", ["title": long]), try ctx.fixture("/theme", ["title": "Second page"]),
                                             try ctx.fixture("/theme", ["title": "Third page"]), try ctx.fixture("/theme", ["title": "Never shown"])])
      let a = try ctx.unwrap(t["a"], "row a"), b = try ctx.unwrap(t["b"], "row b"), c = try ctx.unwrap(t["c"], "row c")
      // Each shown once (so each has its title, and Dew keeps a picture of the ones it hides), then on c.
      for (id, title) in [(a, long), (b, "Second page"), (c, "Third page")] {
        try await ctx.clickRow(d, w, id)
        try await ctx.waitUntil("the page has its title", timeout: 10) { ctx.tab(d, id)?.title == title }
        // Dew takes its picture of a shown page once it has settled for a second.
        await ctx.sleep(1.5)
      }
      try await ctx.env.ensureForeground(w)
      let restored = w.frame
      ctx.onCleanup { w.setFrame(restored, display: true) }
      await UISuites.keepOffScreenEdges(w, ctx)
      @MainActor func page(_ id: String) -> BrowserTab? { app.currentWorkspace?.tabs.first { $0.id.uuidString == id } }
      let pageA = try ctx.unwrap(page(a), "page a")
      try await ctx.waitUntil("Dew has kept a picture of page a", timeout: 10) {
        app.runtime.comebacks.pictures.picture(for: pageA.id)?.isOf(pageA.url) == true
      }
      // The page on screen has its own picture by now too: from here, only hovering would take one.
      let pageC0 = try ctx.unwrap(page(c), "page c")
      try await ctx.waitUntil("Dew has kept a picture of page c", timeout: 10) { app.runtime.comebacks.pictures.picture(for: pageC0.id) != nil }
      // And none due any more (a page's picture taken while it still loaded is taken again once it has).
      var lastCount = app.runtime.comebacks.stats.captures, steadySince = Date()
      try await ctx.waitUntil("Dew's pictures have settled", timeout: 15) {
        let count = app.runtime.comebacks.stats.captures
        if count != lastCount { lastCount = count; steadySince = Date() }
        return Date().timeIntervalSince(steadySince) >= 2.5
      }
      let capturesBefore = app.runtime.comebacks.stats.captures

      @MainActor func card() -> PageHoverCardWindow? {
        w.childWindows?.compactMap { $0 as? PageHoverCardWindow }.first { $0.isVisible && $0.alphaValue > 0.9 && $0.tabID != nil }
      }
      @MainActor func toolTip() -> ToolTipWindow? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      @MainActor func away(_ label: String) async throws {
        await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
        try await ctx.waitUntil("\(label): no card before", timeout: 3) { card() == nil }
        await ctx.sleep(0.3)
      }
      /// Rests the pointer on a row's title; its frame in window points.
      @MainActor func rest(on id: String) async throws -> NSRect {
        let row = try ctx.unwrap(await ctx.rowFrame(d, id), "row")
        await E2EInput.hover(to: NSPoint(x: row.minX + min(80, row.width / 3), y: row.midY), in: w)
        return row
      }
      /// Halfway down the row while the window and the screen have room for that, else its top level with the row's pill.
      @MainActor func expectPlaced(_ layout: PageHoverCardLayout, by row: NSRect, _ label: String) {
        let pill = w.convertToScreen(row).insetBy(dx: 0, dy: RowSize.pillInset)
        let screen = w.screen?.visibleFrame ?? w.frame
        let room = w.frame.intersection(screen).insetBy(dx: 0, dy: PageHoverCardMetrics.screenMargin)
        let centered = pill.midY - layout.card.height / 2
        if centered >= room.minY, centered + layout.card.height <= room.maxY {
          ctx.expect(abs(layout.card.midY - pill.midY) <= 1, "\(label): halfway down its row", "card \(layout.card) pill \(pill)")
        } else {
          ctx.expect(abs(layout.card.maxY - pill.maxY) <= 1 || layout.card.minY <= screen.minY + PageHoverCardMetrics.screenMargin + 1,
                     "\(label): no room to center it, so its top is level with the row's", "card \(layout.card) pill \(pill)")
        }
      }
      @MainActor func save(_ name: String, around row: NSRect) {
        guard let shown = card() else { return }
        let rect = w.convertToScreen(row).union(shown.frame).insetBy(dx: -24, dy: -24)
        if let image = E2ECapture.screenImage(in: rect), let png = E2ECapture.pngData(image) {
          ctx.attach(png, name: "page-card-\(name).png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
        }
      }

      // Page a, not on screen: after half a second (not at once), out past the sidebar, halfway down the row, with the
      // picture Dew kept of it and its whole title. No title tooltip as well.
      try await away("page a")
      var row = try await rest(on: a)
      await ctx.sleep(0.25)
      ctx.expect(card() == nil, "it waits before it shows")
      try await ctx.waitUntil("page a's card shows", timeout: 3) { card()?.tabID == pageA.id }
      await ctx.sleep(0.25)
      var shown = try ctx.unwrap(card(), "page a's card")
      var layout = try ctx.unwrap(shown.layout, "its layout")
      let rowOnScreen = w.convertToScreen(row)
      let sidebarEdge = layout.card.minX - PageHoverCardMetrics.gap
      ctx.expect(layout.trailing && layout.card.minX >= rowOnScreen.maxX - 1, "out past the sidebar, off the row",
                 "\(layout.card) row \(rowOnScreen)")
      expectPlaced(layout, by: row, "page a")
      ctx.expect(layout.card.width == PageHoverCardMetrics.width, "240 pt wide", "\(layout.card)")
      ctx.expect(shown.showsPicture, "a page not on screen shows the picture Dew kept of it")
      ctx.expect(layout.card.height > PageHoverCardMetrics.maxPictureHeight * 0.5, "tall enough for its picture", "\(layout.card)")
      ctx.expect(!shown.hasShadow && shown.ignoresMouseEvents, "click-through, its shadow its own")
      ctx.expect(toolTip() == nil, "the card replaces the cut-off title's tooltip")
      save("with-picture", around: row)
      // macOS tells every window its screen changed whenever any display's setup does (another app's display coming or
      // going), also when the window stays on the screen it was on: the row is where it was, so the card stays.
      NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: w)
      await ctx.sleep(0.1)
      ctx.expect(card()?.tabID == pageA.id, "it stays when its window is told of a screen change that leaves it where it was")

      // On to b: moved over after a short rest, gliding (not jumping) to the same x, by b.
      let startY = layout.card.minY
      row = try await rest(on: b)
      let pageB = try ctx.unwrap(page(b), "page b")
      try await ctx.waitUntil("it moves to page b's row", timeout: 1.5) { card()?.tabID == pageB.id }
      var ys: [CGFloat] = []
      for _ in 0..<40 {
        if let y = card()?.frame.minY { ys.append(y) }
        await ctx.sleep(0.008)
      }
      // The window's own y (the card's, less the room for its shadow) on the way: neither where it was nor where it went.
      let from = startY - PageHoverCardMetrics.pad, to = ys.last ?? from
      let between = Set(ys.filter { abs($0 - from) > 1 && abs($0 - to) > 1 }.map { Int($0) })
      if app.preferences.enableAnimations {
        ctx.expect(between.count >= 3, "it glides over to b's row (frames on the way)", "\(between.count) positions between")
      }
      await ctx.sleep(0.3)
      shown = try ctx.unwrap(card(), "page b's card")
      layout = try ctx.unwrap(shown.layout, "b's layout")
      ctx.expect(abs((layout.card.minX - PageHoverCardMetrics.gap) - sidebarEdge) < 1, "the same x: it only moves up and down",
                 "\(layout.card)")
      expectPlaced(layout, by: row, "page b")

      // A row's button: the card makes way for its tooltip.
      try await ctx.waitUntil("b's ✓ shows", timeout: 3) { E2EViewFrames.visibleFrame("tabRow.done.\(b)", in: w) != nil }
      let done = try ctx.unwrap(E2EViewFrames.visibleFrame("tabRow.done.\(b)", in: w), "b's ✓")
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("the card goes for the row's ✓", timeout: 2) { card() == nil }

      // The page on screen (c): no card.
      row = try await rest(on: c)
      let pageC = try ctx.unwrap(page(c), "page c")
      await ctx.sleep(1.2)
      ctx.expect(card() == nil, "the page on screen has no card", card().map { "\($0.tabID == pageC.id ? "c's" : "another") card" })

      // A page never shown has no picture yet (and isn't loaded, as a page restored at launch isn't until it's shown):
      // its card is just its text.
      let pageN = try ctx.unwrap(page(try ctx.unwrap(t["n"], "row n")), "page n")
      if app.runtime.comebacks.pictures.picture(for: pageN.id) == nil {
        try await away("never shown")
        row = try await rest(on: pageN.id.uuidString)
        try await ctx.waitUntil("the never-shown page has a card", timeout: 3) { card()?.tabID == pageN.id }
        ctx.expect(card()?.showsPicture == false, "no picture yet")
        await ctx.sleep(0.3)
        let short = try ctx.unwrap(card()?.layout, "n's layout")
        ctx.expect(short.card.height < 100, "without a picture the card is just its text", "\(short.card)")
        ctx.expect(abs((card()?.frame.height ?? 0) - short.window.height) < 1, "its window is the shorter card's size",
                   "\(String(describing: card()?.frame))")
        expectPlaced(short, by: row, "page n")
        save("text-only", around: row)
      } else {
        ctx.log("page n was shown at creation: no text-only card to check")
      }

      // Hovering took no pictures of its own.
      ctx.expect(app.runtime.comebacks.stats.captures == capturesBefore, "the cards took no pictures",
                 "\(app.runtime.comebacks.stats.captures - capturesBefore) captures while hovering")

      // A click takes it away, and it stays away while the pointer rests on that row.
      try await away("click")
      row = try await rest(on: b)
      try await ctx.waitUntil("b's card shows", timeout: 3) { card()?.tabID == pageB.id }
      await E2EInput.click(at: NSPoint(x: row.minX + min(80, row.width / 3), y: row.midY), in: w)
      try await ctx.waitUntil("the card goes with the click", timeout: 2) { card() == nil }
      await ctx.sleep(1.0)
      ctx.expect(card() == nil, "it stays away while the pointer rests on the row")

      // Leaving the rows takes it away.
      try await away("leaving")
      _ = try await rest(on: a)
      try await ctx.waitUntil("a's card shows again", timeout: 3) { card()?.tabID == pageA.id }
      await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
      try await ctx.waitUntil("leaving the rows takes it away", timeout: 1) { card() == nil }

      // Unloading its page while its card is up (not a click or a key: as Dew or a command would): the card stays and
      // its picture goes. The unloaded page's card has none after, though Dew still keeps one of the page. (Page a: the
      // click above showed b.) Expectations, not waits, so a run on an older build still takes its capture.
      try await away("unloading")
      row = try await rest(on: a)
      try await ctx.waitUntil("a's card shows once more, with its picture", timeout: 3) {
        card()?.tabID == pageA.id && card()?.showsPicture == true
      }
      await ctx.sleep(0.3)
      let tall = try ctx.unwrap(card()?.layout, "a's layout").card.height
      app.actions.unloadByHand([pageA])
      try await ctx.waitUntil("a is unloaded", timeout: 3) { !pageA.isLoaded }
      for _ in 0..<20 where card()?.showsPicture != false { await ctx.sleep(0.05) }
      await ctx.sleep(0.3)
      ctx.expect(card()?.tabID == pageA.id, "its card stays as its page unloads")
      ctx.expect(card()?.showsPicture == false, "its picture goes")
      ctx.expect((card()?.layout?.card.height ?? tall) < tall, "the card is just its text now",
                 "\(String(describing: card()?.layout?.card)) from \(tall)")
      try await away("unloaded")
      row = try await rest(on: a)
      try await ctx.waitUntil("the unloaded page's row has its card", timeout: 3) { card()?.tabID == pageA.id }
      await ctx.sleep(0.3)
      ctx.expect(card()?.showsPicture == false, "an unloaded page's card has no picture",
                 "picture kept: \(app.runtime.comebacks.pictures.picture(for: pageA.id) != nil)")
      ctx.expect((card()?.layout?.card.height ?? .infinity) < 100, "just its title and address",
                 "\(String(describing: card()?.layout?.card))")
      save("unloaded", around: row)
      // Loaded while its card is up (as a page loaded ahead is): its picture comes in, decoded, not an empty slot.
      _ = app.runtime.ensureBrowser(for: pageA, startsHidden: true)
      try await ctx.waitUntil("a is loaded again", timeout: 5) { pageA.isLoaded }
      for _ in 0..<40 where card()?.model?.image == nil { await ctx.sleep(0.05) }
      await ctx.sleep(0.3)
      ctx.expect(card()?.tabID == pageA.id, "its card stays as its page loads")
      ctx.expect(card()?.showsPicture == true, "its picture comes")
      ctx.expect(card()?.model?.image != nil, "decoded, not an empty slot")
      ctx.expect((card()?.layout?.card.height ?? 0) > PageHoverCardMetrics.maxPictureHeight * 0.5, "tall enough for its picture",
                 "\(String(describing: card()?.layout?.card))")
      save("loaded-under-card", around: row)

      // The page on screen gets no card, so a title its row cuts off still shows whole in its tooltip (pinned: no
      // "double-click to rename" hint in its place).
      try await ctx.clickRow(d, w, a)
      pageA.pinned = true
      ctx.onCleanup { pageA.pinned = false }
      try await away("on screen")
      try await ctx.waitUntil("no tooltip before", timeout: 3) { toolTip() == nil }
      _ = try await rest(on: a)
      try await ctx.waitUntil("the page on screen shows its cut-off title's tooltip", timeout: 3) { toolTip() != nil }
      ctx.expect(toolTip()?.rows.first?.title == long, "its whole title", E2EPrivacy.enabled ? "a title" : toolTip()?.rows.first?.title)
      ctx.expect(card() == nil, "and no card")

      // Turned off: no card (and the cut-off title's tooltip is back, `tooltips: a page's whole title…`).
      app.preferences.pagePreviews = false
      try await away("off")
      _ = try await rest(on: b)
      await ctx.sleep(1.2)
      ctx.expect(card() == nil, "no card with page previews off")
    }

    // Pinned pages get the same preview card as page rows.
    s.test("page previews: resting on a pinned page's tile brings its card past the sidebar, level with the tile, with the picture Dew kept of it and no title tooltip; leaving takes it away; no picture while it's unloaded; none while it's on screen",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let wasOn = app.preferences.pagePreviews
      app.preferences.pagePreviews = true
      ctx.onCleanup { app.preferences.pagePreviews = wasOn }
      UISuites.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { UISuites.removeFavorites(app, except: before) }
      let t = try await ctx.workspace(d, "Pinned previews", tree: [("a", []), ("p", [])],
                                      urls: [try ctx.fixture("/theme", ["title": "A page"]), try ctx.fixture("/theme", ["title": "Pinned page"])])
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free place in the shared set", "\(app.library.favorites(in: .shared).count) applets")
      let a = try ctx.unwrap(t["a"], "row a"), p = try ctx.unwrap(t["p"], "row p")
      try await ctx.clickRow(d, w, p)
      try await ctx.waitUntil("the page has its title", timeout: 10) { ctx.tab(d, p)?.title == "Pinned page" }
      let page = try ctx.unwrap(UUID(uuidString: p).flatMap(app.library.tab(withID:)), "page p")
      try ctx.unwrap(E2ECommandDriver.system?.env, "command system").run(.addPageToFavorites)
      try await ctx.waitUntil("p is pinned", timeout: 3) { page.isFavorite }
      // Shown as the open pinned page: Dew keeps a picture of it once it has settled for a second.
      try await ctx.waitUntil("Dew has kept a picture of the pinned page", timeout: 10) {
        app.runtime.comebacks.pictures.picture(for: page.id)?.isOf(page.url) == true
      }
      try await ctx.clickRow(d, w, a)
      try await ctx.waitUntil("a page click shows the page", timeout: 5) { ctx.isDisplayed(d, w, a) }
      try await ctx.env.ensureForeground(w)
      let restored = w.frame
      ctx.onCleanup { w.setFrame(restored, display: true) }
      await UISuites.keepOffScreenEdges(w, ctx)

      @MainActor func tile() -> NSRect? {
        app.library.favorites(in: .shared).firstIndex(of: page).flatMap { E2EViewFrames.frame("applets.tile.\($0)", in: w) }
      }
      @MainActor func card() -> PageHoverCardWindow? {
        w.childWindows?.compactMap { $0 as? PageHoverCardWindow }.first { $0.isVisible && $0.alphaValue > 0.9 && $0.tabID != nil }
      }
      @MainActor func toolTip() -> ToolTipWindow? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      @MainActor func away() async throws {
        await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
        try await ctx.waitUntil("no card", timeout: 3) { card() == nil }
        await ctx.sleep(0.3)
      }

      try await away()
      var frame = try ctx.unwrap(tile(), "the pinned page's tile")
      await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("the pinned page's card shows", timeout: 3) { card()?.tabID == page.id }
      await ctx.sleep(0.25)
      let shown = try ctx.unwrap(card(), "its card")
      let layout = try ctx.unwrap(shown.layout, "its layout")
      let onScreen = w.convertToScreen(frame)
      ctx.expect(layout.trailing && layout.card.minX >= onScreen.maxX - 1, "out past the sidebar, off the tile", "\(layout.card) tile \(onScreen)")
      let room = w.frame.intersection(w.screen?.visibleFrame ?? w.frame).insetBy(dx: 0, dy: PageHoverCardMetrics.screenMargin)
      if layout.card.height < room.height / 2 {
        ctx.expect(abs(layout.card.midY - onScreen.midY) <= 1 || abs(layout.card.maxY - onScreen.maxY) <= 1, "level with the tile",
                   "card \(layout.card) tile \(onScreen)")
      }
      ctx.expect(shown.showsPicture, "it shows the picture Dew kept of the pinned page")
      // No other tooltip beside it either, past a hint's wait: the floating sidebar's header, out over the docked column,
      // had its sidebar toggle's "Hide left panel" show over the tile.
      var stray = toolTip()
      for _ in 0..<8 where stray == nil {
        await ctx.sleep(0.1)
        stray = toolTip()
      }
      ctx.expect(stray == nil, "the card replaces the tile's title tooltip, and no other tooltip shows", stray.map { "\($0.rows.map(\.title))" } ?? "")
      if let image = E2ECapture.screenImage(in: onScreen.union(shown.frame).insetBy(dx: -24, dy: -24)), let png = E2ECapture.pngData(image) {
        ctx.attach(png, name: "page-card-pinned.png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      }

      // Leaving takes it away.
      await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
      try await ctx.waitUntil("leaving the tile takes it away", timeout: 1) { card() == nil }

      // Unloaded: its card, without the picture.
      app.actions.unloadByHand([page])
      try await ctx.waitUntil("the pinned page is unloaded", timeout: 3) { !page.isLoaded }
      try await away()
      frame = try ctx.unwrap(tile(), "the tile")
      await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("the unloaded pinned page's card shows", timeout: 3) { card()?.tabID == page.id }
      ctx.expect(card()?.showsPicture == false, "an unloaded pinned page's card has no picture")

      // On screen (open): no card; its tooltip says its title instead.
      await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("the tile shows the pinned page", timeout: 5) { ctx.isDisplayed(d, w, p) }
      try await away()
      frame = try ctx.unwrap(tile(), "the tile")
      await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("the open pinned page's tile shows its title tooltip", timeout: 3) { toolTip() != nil }
      ctx.expect(card() == nil, "and no card")
    }
  }
}
