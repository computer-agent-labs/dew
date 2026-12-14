#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The Shelves sheet's strip and buttons:
/// - Scrolling: a card's pages scroll up and down, and a sideways scroll that starts over them moves the strip of cards,
///   as one over the space between the cards does (`StripListScroll`). Before, the card's list took the sideways scroll
///   and the strip didn't move. The scrolls go to a point over Unsorted's pages, so the window's own hit test picks the
///   view. In the background: precise scrolls without phases (what a run there can send: a trackpad gesture's phases
///   need the window server, which tracks the gesture once it begins) and a wheel's ticks. In front: trackpad gestures
///   posted to the system (began, changed, ended, then momentum), diagonals included.
/// - A card's ⋯ is a live button: its fill steps up under the pointer (it had no hover and read as disabled).
/// - Export is the sheet's own button, hidden while nothing is saved, and no card's ⋯ offers it.
extension UISuites {
  /// Shelves open with Unsorted holding more pages than its card shows and shelves enough that the strip runs past the
  /// sheet; Unsorted's page list, the strip around it, and a point over the list; the next card's (Recipes, also longer
  /// than its card) list and a point over it, with the strip at its start.
  @MainActor private struct ShelvesStrip {
    let w: NSWindow
    let list: NSScrollView
    let strip: NSScrollView
    let point: NSPoint
    let next: NSScrollView
    let nextPoint: NSPoint
    var stripX: CGFloat { strip.contentView.bounds.minX }
    var listY: CGFloat { list.contentView.bounds.minY }
    var nextY: CGFloat { next.contentView.bounds.minY }
    func reset(_ ctx: E2EContext) async {
      for scroll in [strip, list, next] {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
      }
      await ctx.sleep(0.3)
    }
  }

  @MainActor private func shelvesStrip(_ ctx: E2EContext) async throws -> ShelvesStrip {
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    let library = app.library
    DemoContent.clearShelves(app: app)
    ctx.onCleanup {
      env.modals.dismiss()
      DemoContent.clearShelves(app: app)
    }
    let now = Date()
    for i in 0..<24 {
      _ = library.saveToUnsorted(url: URL(string: "https://example.com/page-\(i)")!, title: "Page \(i)", at: now.addingTimeInterval(Double(-i)))
    }
    for (i, name) in ["Recipes", "Reading", "Travel", "Work", "Music"].enumerated() {
      let shelf = library.addShelf(title: name, icon: nil, at: now)
      for j in 0..<(i == 0 ? 24 : 6) {
        _ = library.placePage(url: URL(string: "https://example.org/\(i)/\(j)")!, title: "\(name) \(j)", in: shelf.id, at: now)
      }
    }
    while app.cards.top != nil { app.cards.topList.dismiss() }
    env.modals.present(.shelves)
    try await ctx.waitUntil("Shelves open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "shelves" }
    await ctx.sleep(0.6)
    let root = try ctx.unwrap(w.contentView, "content view")
    let shelves = try ctx.unwrap(UIScenarios.views(of: Shelves.self, in: root).first, "the Shelves view")
    let unsorted = try ctx.unwrap(UIScenarios.views(of: ShelfCard.self, in: shelves).first { $0.shelfID == ShelfItem.unsortedID },
                                  "Unsorted's card")
    // (By its kind as any scroll view, so the same spec runs on a build from before `StripListScroll`.)
    let list = try ctx.unwrap(UIScenarios.views(of: NSScrollView.self, in: unsorted).first, "Unsorted's page list")
    let strip = try ctx.unwrap(list.enclosingScrollView, "the strip of cards")
    ctx.expect((strip.documentView?.frame.width ?? 0) > strip.contentView.bounds.width + 300, "the strip runs past the sheet")
    ctx.expect((list.documentView?.frame.height ?? 0) > list.contentView.bounds.height + 100, "Unsorted's pages run past its card")
    // A third of the way down Unsorted's list.
    let point = list.convert(NSPoint(x: list.bounds.midX, y: list.bounds.minY + list.bounds.height / 3), to: nil)
    let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
    ctx.expect(hit?.isDescendant(of: list) == true, "the point is over Unsorted's page list")
    let recipes = try ctx.unwrap(UIScenarios.views(of: ShelfCard.self, in: shelves).first { $0.shelfID == library.shelves.first?.id },
                                 "Recipes' card")
    let next = try ctx.unwrap(UIScenarios.views(of: NSScrollView.self, in: recipes).first, "Recipes' page list")
    let nextPoint = next.convert(NSPoint(x: next.bounds.midX, y: next.bounds.minY + next.bounds.height / 3), to: nil)
    return ShelvesStrip(w: w, list: list, strip: strip, point: point, next: next, nextPoint: nextPoint)
  }

  func addShelvesModalTests(_ s: E2ESuite) {
    s.test("shelves: a sideways scroll over a card's pages moves the strip; up and down still scroll the card",
           requires: [.shellDriver]) { ctx in
      let t = try await self.shelvesStrip(ctx)
      // Precise scroll events without phases, as a smooth-scrolling mouse sends: `count` of them, `dx`, `dy` points each.
      @MainActor func scroll(dx: CGFloat, dy: CGFloat, count: Int = 10) async {
        for _ in 0..<count {
          E2EInput.scroll(dx: dx, dy: dy, at: t.point, in: t.w)
          await ctx.sleep(0.016)
        }
        await ctx.sleep(0.4)
      }

      // Sideways (fingers moving left): the strip goes on to the right, the card's pages stay where they are.
      await t.reset(ctx)
      await scroll(dx: -20, dy: 0)
      ctx.log("sideways: strip at \(Int(t.stripX)) pt, Unsorted's list at \(Int(t.listY)) pt")
      ctx.expect(t.stripX >= 100, "a sideways scroll over a card's pages moves the strip", "strip at \(t.stripX)")
      ctx.expectEqual(t.listY, 0, "the card's pages didn't scroll")
      _ = ctx.capture(t.w, "1-after-sideways")
      // Leaning sideways.
      await t.reset(ctx)
      await scroll(dx: -16, dy: -6)
      ctx.expect(t.stripX > 0, "a scroll leaning sideways moves the strip", "strip at \(t.stripX)")
      ctx.expectEqual(t.listY, 0, "the card's pages didn't scroll with it")

      // Up and down: the card's pages scroll and the strip stays put, leaning down included.
      await t.reset(ctx)
      await scroll(dx: 0, dy: -20)
      ctx.log("vertical: list at \(Int(t.listY)) pt, strip at \(Int(t.stripX)) pt")
      ctx.expect(t.listY >= 100, "an up and down scroll moves the card's pages", "list at \(t.listY)")
      ctx.expectEqual(t.stripX, 0, "the strip didn't move")
      _ = ctx.capture(t.w, "2-after-vertical")
      await t.reset(ctx)
      await scroll(dx: -6, dy: -16)
      ctx.expect(t.listY > 0, "a scroll leaning down moves the card's pages", "list at \(t.listY)")
      ctx.expectEqual(t.stripX, 0, "the strip didn't move with it")

      // A wheel's sideways ticks (a mouse with a tilt wheel, or ⇧ and the wheel) move the strip too.
      await t.reset(ctx)
      for _ in 0..<6 {
        E2EInput.scroll(dx: -3, dy: 0, at: t.point, in: t.w, precise: false)
        await ctx.sleep(0.05)
      }
      await ctx.sleep(0.4)
      ctx.log("wheel: strip at \(Int(t.stripX)) pt, list at \(Int(t.listY)) pt")
      ctx.expect(t.stripX > 0, "a wheel's sideways ticks over a card's pages move the strip")
      ctx.expectEqual(t.listY, 0, "the card's pages didn't scroll with them")
    }

    // Trackpad gestures through the window server (posted to the system, so the scroll views track them as a real
    // gesture): the whole gesture goes the way its first move leans, its momentum too.
    s.test("shelves: a trackpad swipe over a card goes the way it first leans, its momentum too",
           timeout: 90, requires: [.shellDriver, .foreground]) { ctx in
      let t = try await self.shelvesStrip(ctx)
      try await ctx.env.ensureForeground(t.w)
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("Mac cannot post HID events") }
      let source = CGEventSource(stateID: .hidSystemState)
      let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
      var at = CGPoint.zero
      // The pointer to `windowPoint`, where the swipes after it happen.
      @MainActor func pointer(to windowPoint: NSPoint) async {
        let screen = t.w.convertPoint(toScreen: windowPoint)
        at = CGPoint(x: screen.x, y: screenTop - screen.y)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
        await ctx.sleep(0.2)
      }
      await pointer(to: t.point)
      // Quartz's phases: may begin 128, began 1, changed 2, ended 4; momentum 1 begins, 2 goes on, 3 ends.
      @MainActor func wheel(dx: CGFloat, dy: CGFloat, phase: Int64 = 0, momentum: Int64 = 0) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()),
                                  wheel2: Int32(dx.rounded()), wheel3: 0) else { return }
        event.location = at
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.post(tap: .cghidEventTap)
      }
      let film = E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: t.w, directory: ctx.artifactDirectory.appendingPathComponent("shelves-swipes-video"), fps: 30)
        : nil
      // Its start, `moves` (each a dx, dy), its end, then momentum the way its last move went. Returns where the strip
      // was when the fingers lifted, before any momentum.
      @discardableResult
      @MainActor func swipe(_ moves: [(CGFloat, CGFloat)], momentum: Bool) async -> CGFloat {
        wheel(dx: 0, dy: 0, phase: 128)
        wheel(dx: 0, dy: 0, phase: 1)
        await ctx.sleep(0.02)
        for (dx, dy) in moves {
          wheel(dx: dx, dy: dy, phase: 2)
          await ctx.sleep(0.016)
        }
        wheel(dx: 0, dy: 0, phase: 4)
        await ctx.sleep(0.15)
        let lifted = t.stripX
        if momentum, let last = moves.last {
          for (step, scale) in [(Int64(1), 0.9), (2, 0.7), (2, 0.5), (2, 0.3), (2, 0.15), (3, 0)] {
            await ctx.sleep(0.016)
            wheel(dx: last.0 * scale, dy: last.1 * scale, momentum: step)
          }
        }
        await ctx.sleep(0.6)
        return lifted
      }

      let sideways = Array(repeating: (CGFloat(-20), CGFloat(0)), count: 8)
      await t.reset(ctx)
      film?.mark("sideways over Unsorted's pages")
      await swipe(sideways, momentum: false)
      let afterSwipe = t.stripX
      ctx.log("sideways: strip at \(Int(afterSwipe)) pt, list at \(Int(t.listY)) pt")
      ctx.expect(afterSwipe >= 100, "a sideways swipe over a card's pages moves the strip", "strip at \(afterSwipe)")
      ctx.expectEqual(t.listY, 0, "the card's pages didn't scroll")
      await t.reset(ctx)
      film?.mark("sideways, fingers lifted mid-swipe")
      let lifted = await swipe(sideways, momentum: true)
      ctx.log("sideways with momentum: strip at \(Int(lifted)) pt as the fingers lift, \(Int(t.stripX)) pt after the momentum")
      ctx.expect(t.stripX > lifted + 5, "its momentum carries the strip on", "\(lifted) as the fingers lift, \(t.stripX) after")
      ctx.expectEqual(t.listY, 0, "the card's pages didn't scroll with the momentum")

      // A diagonal leaning sideways stays the strip's when it turns downward, and one leaning down stays the card's.
      await t.reset(ctx)
      film?.mark("diagonal, leaning sideways, then down")
      await swipe([(-14, -6), (-10, -12), (-4, -18), (0, -20), (0, -20)], momentum: false)
      ctx.log("diagonal sideways: strip at \(Int(t.stripX)) pt, list at \(Int(t.listY)) pt")
      ctx.expect(t.stripX > 0, "a diagonal leaning sideways moves the strip")
      ctx.expectEqual(t.listY, 0, "the card's pages didn't scroll when it turned down")
      await t.reset(ctx)
      film?.mark("vertical, with momentum")
      await swipe(Array(repeating: (CGFloat(0), CGFloat(-20)), count: 8), momentum: true)
      ctx.log("vertical: list at \(Int(t.listY)) pt, strip at \(Int(t.stripX)) pt")
      ctx.expect(t.listY >= 100, "an up and down swipe scrolls the card's pages", "list at \(t.listY)")
      ctx.expectEqual(t.stripX, 0, "the strip didn't move")
      await t.reset(ctx)
      film?.mark("diagonal, leaning down, then sideways")
      await swipe([(-6, -14), (-12, -10), (-20, -4), (-20, 0)], momentum: false)
      ctx.log("diagonal down: list at \(Int(t.listY)) pt, strip at \(Int(t.stripX)) pt")
      ctx.expect(t.listY > 0, "a diagonal leaning down scrolls the card's pages")
      ctx.expectEqual(t.stripX, 0, "the strip didn't move when it turned sideways")

      // Card 2 (Recipes) scrolled up and down, then a sideways swipe from card 1 that carries card 2 under the still
      // pointer: what of the swipe lands on card 2's list is a gesture it didn't see start, not its last one, and goes on
      // moving the strip; card 2's pages stay where they were. Once with the fingers lifting mid-swipe (momentum).
      for withMomentum in [false, true] {
        let label = withMomentum ? "with momentum" : "without momentum"
        await t.reset(ctx)
        // Where card 2's list starts and where the pointer is, along the strip, with the strip at its start: the strip
        // past their difference has card 2 under the pointer.
        let document = try ctx.unwrap(t.strip.documentView, "the strip's cards")
        let reaches = t.next.convert(t.next.bounds, to: document).minX - document.convert(t.point, from: nil).x
        await pointer(to: t.nextPoint)
        await swipe(Array(repeating: (CGFloat(0), CGFloat(-20)), count: 6), momentum: false)
        let nextY = t.nextY
        ctx.expect(nextY > 0, "\(label): card 2's pages scrolled first", "card 2 at \(nextY)")
        await pointer(to: t.point)
        film?.mark("card 2 carried under the pointer, \(label)")
        // How many of the swipe's events reach card 2's list itself: AppKit may keep a gesture with the view it began on.
        let reachedBefore = StripListScroll.eventCounts[ObjectIdentifier(t.next)] ?? 0
        await swipe(Array(repeating: (CGFloat(-20), CGFloat(0)), count: 16), momentum: withMomentum)
        let reached = (StripListScroll.eventCounts[ObjectIdentifier(t.next)] ?? 0) - reachedBefore
        ctx.log("card 2 under the pointer, \(label): strip at \(Int(t.stripX)) pt (card 2 under the pointer past \(Int(reaches)) pt), card 2's list at \(Int(t.nextY)) pt, card 1's at \(Int(t.listY)) pt; card 2's list was handed \(reached) of the swipe's events")
        ctx.expect(t.stripX > reaches + 40, "\(label): the strip carried card 2 under the pointer and on", "strip at \(t.stripX), card 2 under the pointer past \(reaches)")
        ctx.expectEqual(t.nextY, nextY, "\(label): card 2's pages didn't take the swipe")
        ctx.expectEqual(t.listY, 0, "\(label): card 1's pages didn't take it either")
      }
      if let film {
        let frames = try await film.finish()
        ctx.log("film: \(frames) frames")
      }
    }

    // The ⋯ on each card is a live button: its fill steps up under the pointer. Captured at rest and hovered, light and
    // dark, for the before and after.
    s.test("shelves: a card's ⋯ steps up under the pointer, light, dark and Magic", requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1): the captures.
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      let scheme = app.preferences.colorScheme
      DemoContent.clearShelves(app: app)
      ctx.onCleanup {
        env.modals.dismiss()
        DemoContent.clearShelves(app: app)
        app.preferences.colorScheme = scheme
        app.updatePalette()
      }
      for i in 0..<5 {
        _ = library.saveToUnsorted(url: URL(string: "https://example.com/page-\(i)")!, title: "Page \(i)")
      }
      let recipes = library.addShelf(title: "Recipes", icon: "🍞")
      for j in 0..<4 { _ = library.placePage(url: URL(string: "https://example.org/r/\(j)")!, title: "Recipe \(j)", in: recipes.id) }
      for (name, look) in [("light", ColorSchemeSetting.light), ("dark", .dark), ("magic", .magic)] {
        app.preferences.colorScheme = look
        app.updatePalette()
        while app.cards.top != nil { app.cards.topList.dismiss() }
        env.modals.dismiss()
        await ctx.sleep(0.3)
        env.modals.present(.shelves)
        try await ctx.waitUntil("Shelves open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "shelves" }
        await ctx.sleep(0.6)
        let root = try ctx.unwrap(w.contentView, "content view")
        let card = try ctx.unwrap(UIScenarios.views(of: ShelfCard.self, in: root).first { $0.shelfID == recipes.id }, "Recipes' card")
        let more = try ctx.unwrap(UIScenarios.views(of: NSView.self, in: card).first { $0.accessibilityRole() == .menuButton }, "Recipes' ⋯")
        // Away from it first, then onto it.
        await E2EInput.hover(to: card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.minY + 120), to: nil), in: w)
        await ctx.sleep(0.4)
        let rest = more.layer?.backgroundColor
        _ = ctx.capture(w, "more-\(name)-rest")
        await E2EInput.hover(to: more.convert(NSPoint(x: more.bounds.midX, y: more.bounds.midY), to: nil), in: w)
        await ctx.sleep(0.4)
        let hovered = more.layer?.backgroundColor
        _ = ctx.capture(w, "more-\(name)-hovered")
        ctx.expect(rest != nil && hovered != nil && rest != hovered, "\(name): the ⋯'s fill steps up under the pointer",
                   "rest \(String(describing: rest)), hovered \(String(describing: hovered))")
      }
    }

    // Export writes every shelf, so it's the sheet's own button (top right, on the title's line), not an item in each
    // card's ⋯; with nothing on Shelves there's nothing to export and it isn't shown.
    s.test("shelves: Export is the sheet's button, hidden while nothing is saved; no card's ⋯ offers it",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1): the captures.
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      DemoContent.clearShelves(app: app)
      ctx.onCleanup {
        env.modals.dismiss()
        DemoContent.clearShelves(app: app)
      }
      @MainActor func open() async throws -> NSView {
        while app.cards.top != nil { app.cards.topList.dismiss() }
        env.modals.dismiss()
        await ctx.sleep(0.3)
        env.modals.present(.shelves)
        try await ctx.waitUntil("Shelves open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "shelves" }
        await ctx.sleep(0.6)
        return try ctx.unwrap(UIScenarios.views(of: Shelves.self, in: w.contentView).first, "the Shelves view")
      }
      @MainActor func exportButton(in shelves: NSView) -> NSView? {
        UIScenarios.views(of: NSView.self, in: shelves).first { $0.accessibilityIdentifier() == "shelves.export" }
      }

      // Nothing saved: no Export (an empty shelf has no page to write either).
      let empty = library.addShelf(title: "Empty", icon: nil)
      var shelves = try await open()
      ctx.expect(exportButton(in: shelves).map { $0.isHidden || $0.window == nil } ?? true, "no Export while nothing is saved")
      _ = ctx.capture(w, "export-1-nothing-saved")

      // Pages saved: Export shows at the top right of the sheet, on the title's line. (Empty goes, so Recipes' card is
      // in view with its ⋯.)
      _ = library.removeShelfItems([empty.id])
      for i in 0..<3 { _ = library.saveToUnsorted(url: URL(string: "https://example.com/page-\(i)")!, title: "Page \(i)") }
      let recipes = library.addShelf(title: "Recipes", icon: "🍞")
      for j in 0..<3 { _ = library.placePage(url: URL(string: "https://example.org/r/\(j)")!, title: "Recipe \(j)", in: recipes.id) }
      shelves = try await open()
      let export = try ctx.unwrap(exportButton(in: shelves), "the sheet's Export")
      ctx.expect(!export.isHidden, "Export shows once a page is saved")
      let frame = export.convert(export.bounds, to: shelves)
      ctx.expect(frame.maxX > shelves.bounds.width - 60 && frame.minY < 80, "Export sits at the sheet's top right", "\(frame) in \(shelves.bounds)")
      ctx.expectEqual(export.accessibilityLabel(), "Export bookmarks", "Export's name to VoiceOver")
      // Quiet at rest, its plate only under the pointer; captured both ways, light and dark.
      let scheme = app.preferences.colorScheme
      ctx.onCleanup {
        app.preferences.colorScheme = scheme
        app.updatePalette()
      }
      for (name, look) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
        app.preferences.colorScheme = look
        app.updatePalette()
        shelves = try await open()
        let export = try ctx.unwrap(exportButton(in: shelves), "the sheet's Export")
        await E2EInput.hover(to: shelves.convert(NSPoint(x: shelves.bounds.midX, y: 60), to: nil), in: w)
        await ctx.sleep(0.4)
        let rest = export.layer?.opacity ?? 0
        _ = ctx.capture(w, "export-2-\(name)-rest")
        await E2EInput.hover(to: export.convert(NSPoint(x: export.bounds.midX, y: export.bounds.midY), to: nil), in: w)
        await ctx.sleep(0.6)
        let hovered = export.layer?.opacity ?? 0
        _ = ctx.capture(w, "export-3-\(name)-hovered")
        ctx.expect(hovered > rest, "\(name): Export comes up under the pointer", "rest \(rest), hovered \(hovered)")
      }

      // Neither Unsorted's ⋯ nor a shelf's lists an export.
      var checked: [String] = []
      for card in UIScenarios.views(of: ShelfCard.self, in: shelves) {
        guard let more = UIScenarios.views(of: NSView.self, in: card).first(where: { $0.accessibilityRole() == .menuButton }) else { continue }
        let point = more.convert(NSPoint(x: more.bounds.midX, y: more.bounds.midY), to: nil)
        let name = card.shelfID == ShelfItem.unsortedID ? "Unsorted" : "Recipes"
        let titles = try ctx.unwrap(DewBackgroundMenus.items(at: point, in: w)?.map(\.title), "\(name)'s ⋯ items")
        ctx.expect(!titles.contains { $0.localizedCaseInsensitiveContains("export") }, "\(name)'s ⋯ offers no export", "\(titles)")
        checked.append(name)
      }
      ctx.expectEqual(checked.sorted(), ["Recipes", "Unsorted"], "both cards' ⋯ checked")
    }
  }
}
