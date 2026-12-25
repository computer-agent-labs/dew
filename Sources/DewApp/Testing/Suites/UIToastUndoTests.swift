
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found: a click in the middle of a toast's "Undo ⌘Z" pill did nothing (4 of 4 launches):
/// the plain button only took clicks on what it draws, and its middle is the gap between the title and the key caps.
extension UISuites {
  func addToastUndoTests(_ s: E2ESuite) {
    s.test("toast: a click anywhere on Undo, its middle too, brings the page marked done back",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let t = try await ctx.workspace(d, "Toast undo", tree: [("a", []), ("b", []), ("c", [])])
      @MainActor func stack() -> Toasts? { Self.toastStack(in: w) }
      for name in ["a", "b"] {
        let page = try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
        await d.e2eSelectTab(id: t[name])
        app.actions.removeTab(page)
        try await ctx.waitUntil("\(name): the Undo toast shows", timeout: 3) {
          E2EViewFrames.frame("toast.action", in: w) != nil && app.toasts.visibleToasts.contains { $0.action != nil }
        }
        let hint = app.toasts.visibleToasts.first { $0.action?.title == "Undo" }?.action?.shortcutHint ?? []
        let expected = app.commandSystem?.env.shortcuts.displayShortcut(for: .undoLastAction)?.strings ?? []
        ctx.expectEqual(hint, expected, "\(name): the toast shows undo's own key")
        var pill = try ctx.unwrap(E2EViewFrames.frame("toast.action", in: w), "the Undo pill")
        // Hovering the stack fans it out: the pill's frame after that is the one clicked.
        await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: w)
        try await ctx.waitUntilStill("\(name): the stack fanned out", stack)
        pill = try await ctx.waitUntilSteady("\(name): the Undo pill at rest") { E2EViewFrames.frame("toast.action", in: w) }
        ctx.capture(w, "toast-undo-\(name)")
        await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: w)
        try await ctx.waitUntil("\(name): the click on the pill's middle brings the page back", timeout: 3) {
          !page.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(page) ?? false)
        }
        // Its toast gone and the stack's slide-out done, so the next toast comes in on an empty stack.
        try await ctx.waitUntil("\(name): its toast gone", timeout: 3) {
          app.toasts.visibleToasts.isEmpty && E2EViewFrames.frame("toast.action", in: w) == nil
        }
        try await ctx.waitUntilStill("\(name): the stack slid out") { stack() ?? w.contentView }
      }
    }

    // VoiceOver and timing tools find a toast by `content.toastStack`: the stack hands that id to
    // each element in it (a container's id goes to the elements inside). On a view that isn't an element, an assistive
    // app found none while the toast showed (0 elements, 3 expected).
    // Foreground: the accessibility tree lists only windows on a shown desktop.
    s.test("toast: an assistive app finds the Mark as done toast by content.toastStack (its icon and title and Undo) and none once it goes",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let t = try await ctx.workspace(d, "Toast reader", tree: [("a", []), ("b", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      await d.e2eSelectTab(id: t["a"])
      app.toasts.clearAll()
      try await ctx.waitUntil("no toast has the id before", timeout: 3) { Self.axToastStack().isEmpty }
      app.actions.removeTab(page)
      // Held while it's read (it would go by itself 1.5 s after it came; reading the tree takes a while).
      try await ctx.waitUntil("the toast", timeout: 3) { app.toasts.toasts.contains { $0.title == BrowserActions.markedAsDoneTitle } }
      let held = app.toasts.toasts.filter { $0.title == BrowserActions.markedAsDoneTitle }.map(\.id)
      for id in held { app.toasts.update(id: id) { $0.sticky = true } }
      ctx.onCleanup { for id in held { app.toasts.dismiss(id: id) } }
      // All three in one read (a part-built tree doesn't count).
      try await ctx.waitUntil("an assistive app finds the toast", timeout: 2) {
        Self.axToastStack().map(\.role).sorted() == ["AXButton", "AXImage", "AXStaticText"]
      }
      let found = Self.axToastStack()
      ctx.log("content.toastStack: \(found.map { "\($0.role) \"\($0.text)\"" }.joined(separator: ", "))")
      ctx.expectEqual(found.map(\.role).sorted(), ["AXButton", "AXImage", "AXStaticText"], "its icon, title and Undo, nothing else")
      ctx.expect(found.contains { $0.role == "AXStaticText" && $0.text.contains("Marked as done") }, "the title is a text")
      ctx.expect(found.contains { $0.role == "AXButton" && $0.text.contains("Undo") }, "Undo is a button")
      // VoiceOver's press on Undo (AXPress) undoes, as a click does.
      let undo = try ctx.unwrap(Self.axToastUndo(), "the Undo element")
      ctx.expectEqual(AXUIElementPerformAction(undo, kAXPressAction as CFString), .success, "Undo takes AXPress")
      try await ctx.waitUntil("AXPress on Undo brings the page back", timeout: 3) {
        !page.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(page) ?? false)
      }
      app.toasts.clearAll()
      // Its three elements can stay while the card slides out (a blank AXUnknown left after is skipped by the read).
      try await ctx.waitUntil("none of its elements once it goes", timeout: 3) { Self.axToastStack().isEmpty }
    }

    // How long the Mark as done toast stays (measured: ~5.4 s up, ~3.0 s expected). It
    // goes `ToastCenter.dismissDelay` (1.5 s) after it came, then its card slides down; hovering the
    // stack pauses that, and leaving it starts the 1.5 s again. Each: from `removeTab` to the toast gone from
    // `app.toasts` and to its card gone from the screen (`toastCardDrawn`), within 0.3 s.
    s.test("toast life: with the pointer away the Mark as done toast goes 1.5 s after it came and its card slides away",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let t = try await ctx.workspace(d, "Toast life away", tree: [("a", []), ("b", [])])
      await d.e2eSelectTab(id: t["a"])
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)   // away from the stack
      try await Self.clearToasts(ctx, app, w)
      let page = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      let life = try await Self.toastLife(ctx, app, w, removing: page)
      Self.expectToastLife(ctx, life, goes: Self.toastDelay, "pointer away")
    }

    // A pointer resting where the stack comes up: on the card, the stack takes it as hovered as the card comes up under
    // it (hover at 0.02 s, a test Mac, 26 Nov), and the toast stays until the pointer moves off; just off the card
    // (above it, where Clear all comes after a hover, or beside it) it isn't on the stack, and the toast goes 1.5 s
    // after it came. Foreground: the real pointer stays put while the stack comes up under it (a background run's
    // pointer only moves).
    s.test("toast life: with the pointer resting where the stack comes up the toast goes 1.5 s after it came (on the card it waits for the pointer to move off)",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let t = try await ctx.workspace(d, "Toast life resting", tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])])
      await d.e2eSelectTab(id: t["e"])
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
      await E2EInput.hover(to: away, in: w)   // away from the stack
      try await Self.clearToasts(ctx, app, w)
      // Where the card and its Undo come to rest: a first toast's, read at rest, then cleared.
      let first = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      app.actions.removeTab(first)
      try await ctx.waitUntil("the first toast's Undo shows", timeout: 3) { E2EViewFrames.frame("toast.action", in: w) != nil }
      try await ctx.waitUntilStill("its slide-in settles") { Self.toastStack(in: w) ?? w.contentView }
      try await ctx.waitUntilSteady("the first toast's card at rest") {
        E2EViewFrames.frame("toast.undo.\(BrowserActions.markedAsDoneTitle)", in: w)
      }
      let spots = try Self.toastSpots(ctx, w)
      try ctx.require(!app.toasts.isHovered, "the first toast isn't hovered")
      let off = 3.5
      // Just off the card is the toast layer's (`isPointInHoverArea`); the root's stack (`DEW_TOASTS_IN_ROOT=1`) takes its
      // padded clip as hovered.
      let offCard: [(String, NSPoint, String, Double)] = AppState.toastsInRoot ? [] : [("12 pt above its card", spots.above, "c", Self.toastDelay),
                                                                                      ("10 pt beside its card", spots.beside, "d", Self.toastDelay)]
      for (name, spot, page, goes) in [("on its Undo", spots.pill, "b", off + Self.toastDelay)] + offCard {
        try await Self.clearToasts(ctx, app, w)
        // The pointer rests on that spot while no stack is up; the next toast's stack comes up around it.
        await E2EInput.hover(to: spot, in: w)
        await ctx.sleep(0.3)
        let tab = try ctx.unwrap(UUID(uuidString: t[page]).flatMap(app.findTab), "page \(page)")
        let life = try await Self.toastLife(ctx, app, w, removing: tab, moves: [(off, away)])
        Self.expectToastLife(ctx, life, goes: goes, "pointer resting \(name)\(goes > off ? ", off at \(off) s" : "")")
      }
      await E2EInput.hover(to: away, in: w)
    }

    // Hovering pauses it; leaving starts the full 1.5 s again: it goes 1.5 s after the pointer left the stack, to the
    // page's middle or just beside its card.
    s.test("toast life: hovered then left the Mark as done toast goes 1.5 s after the pointer leaves",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let t = try await ctx.workspace(d, "Toast life hover", tree: [("a", []), ("b", []), ("c", []), ("d", [])])
      await d.e2eSelectTab(id: t["d"])
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
      await E2EInput.hover(to: away, in: w)
      try await Self.clearToasts(ctx, app, w)
      let first = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      app.actions.removeTab(first)
      try await ctx.waitUntil("the first toast's Undo shows", timeout: 3) { E2EViewFrames.frame("toast.action", in: w) != nil }
      try await ctx.waitUntilStill("its slide-in settles") { Self.toastStack(in: w) ?? w.contentView }
      try await ctx.waitUntilSteady("the first toast's card at rest") {
        E2EViewFrames.frame("toast.undo.\(BrowserActions.markedAsDoneTitle)", in: w)
      }
      let spots = try Self.toastSpots(ctx, w)
      let (enter, leave) = (0.8, 1.8)
      // Just beside the card is off the toast layer's hover area only (`DEW_TOASTS_IN_ROOT=1`: the root's padded clip).
      let beside: [(String, NSPoint, String)] = AppState.toastsInRoot ? [] : [("10 pt beside its card", spots.beside, "c")]
      for (name, to, page) in [("to the page's middle", away, "b")] + beside {
        try await Self.clearToasts(ctx, app, w)
        await E2EInput.hover(to: away, in: w)
        let tab = try ctx.unwrap(UUID(uuidString: t[page]).flatMap(app.findTab), "page \(page)")
        let life = try await Self.toastLife(ctx, app, w, removing: tab, moves: [(enter, spots.pill), (leave, to)])
        ctx.expect(life.hovers.first?.hasPrefix("hover") == true, "\(name): the stack took the hover", life.hovers.joined(separator: ", "))
        Self.expectToastLife(ctx, life, goes: leave + Self.toastDelay, "hovered at \(enter) s, left \(name) at \(leave) s")
      }
      await E2EInput.hover(to: away, in: w)
    }

    // The card comes up from just below the window on the 0.55-damped spring, settling when the spring does (measured
    // on an M2: the card changed ~33 ms sooner but was still ~32–43 ms late), and goes back down to just
    // below it. Where its slide starts and ends as set (`toastSlide`: the clip frames), its offset from where it rests
    // every ~4 ms from `removeTab` (`toastCardOffset`: what's drawn, the layers' presentation, against the card's
    // frame), and the stack's shadows cast while it moves (`toastShadowsCast`), on the glass frame (macOS 26 on: the
    // cards cast their own) and the solid one (full screen: the stack casts three). The main window's toast layer's:
    // with `DEW_TOASTS_IN_ROOT=1` the root's stack moves by its own height (`.move(edge: .bottom)`).
    s.test("toast entrance: the Mark as done card comes up from just below the window and settles within its spring's envelope, and goes back down as far",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      if AppState.toastsInRoot { try ctx.skip("DEW_TOASTS_IN_ROOT=1: no toast layer, the root's stack moves by its own height") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let t = try await ctx.workspace(d, "Toast entrance", tree: [("a", []), ("b", []), ("c", [])])
      await d.e2eSelectTab(id: t["c"])
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)   // away from the stack
      defer { app.forcesSolidFrame = false }
      for (name, solid) in [("a", false), ("b", true)] {
        app.forcesSolidFrame = solid
        try await ctx.waitUntil("\(name): \(solid ? "solid" : "glass") palette", timeout: 3) {
          app.palette.glassFrame == (!solid && LiquidGlass.isAvailable)
        }
        try await Self.clearToasts(ctx, app, w)
        if let stack = Self.toastStack(in: w) {
          try await ctx.waitUntilStill("\(name): frame settled", view: stack)
        }
        try await self.windowAtRest(ctx, "\(name): window settled", in: w)
        try ctx.require(app.palette.glassFrame == (!solid && LiquidGlass.isAvailable), "\(name): the \(solid ? "solid" : "glass") frame")
        let page = try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
        let entrance = try await Self.toastEntrance(ctx, app, w, removing: page, solid: solid)
        let card = try ctx.unwrap(E2EViewFrames.frame("toast.undo.\(BrowserActions.markedAsDoneTitle)", in: w), "the card at rest")
        let motion = Self.toastEntranceMotion(travel: entrance.travel)
        let detail = String(format: "travel %.1f pt as set (drawn at most %.1f pt; card top %.1f pt up), moves %.3f s, still %.3f s after removeTab: %.3f s of motion (the spring's envelope %.3f s); no stack shadow in %d of %d moving samples; %@",
                            entrance.travel, entrance.drawn, card.maxY, entrance.moved, entrance.still, entrance.still - entrance.moved,
                            motion, entrance.shadowless, entrance.moving, entrance.curve)
        ctx.log("toast entrance \(name) (\(app.palette.glassFrame ? "glass" : "solid") frame): \(detail)")
        // The card's top starts 20 pt below the window (`ToastHostingView.offscreenTranslationY`: clipMargin).
        ctx.expect(abs(entrance.travel - (card.maxY + 20)) <= 1.5, "\(name): the card comes up from 20 pt below the window", detail)
        ctx.expect(entrance.drawn > 0.5 && entrance.drawn <= entrance.travel + 1, "\(name): it's drawn coming up from there", detail)
        // Its motion within the 0.55 spring's envelope from that travel, with a 50 ms margin for the ~4 ms main-actor
        // samples and a missed frame at its start.
        ctx.expect(entrance.still - entrance.moved <= motion + 0.05, "\(name): it settles within its spring's envelope", detail)
        // The stack casts its shadows as it moves; none appear only once it rests.
        ctx.expect(entrance.moving > 0 && entrance.shadowless == 0, "\(name): its shadows come up with it", detail)
        // Its way out: the layer slides from where it rests to its card's top `clipMargin` below the window
        // (`animateSlideOut`, from its last rects).
        let exit = try await Self.toastExit(ctx, app, w)
        let exitDetail = String(format: "slide out as set: from %.1f to %.1f pt below where it rests (card top %.1f pt up)",
                                exit?.start ?? -1, exit?.end ?? -1, card.maxY)
        ctx.log("toast exit \(name): \(exitDetail)")
        ctx.expect(exit.map { abs($0.end - (card.maxY + 20)) <= 1.5 && $0.start <= 1 } == true,
                   "\(name): the card goes back down to 20 pt below the window", exitDetail)
      }
      // As it found them: the glass frame and no toast (the next test, the toast layer's, reads its card's place right
      // after posting, and found this test's last card still up, on the frame it switched back to).
      app.forcesSolidFrame = false
      try await ctx.waitUntil("glass frame restored", timeout: 3) { app.palette.glassFrame == LiquidGlass.isAvailable }
      try await Self.clearToasts(ctx, app, w)
      if let stack = Self.toastStack(in: w) {
        try await ctx.waitUntilStill("glass frame restored", view: stack)
      }
      try await self.windowAtRest(ctx, "glass frame window settled", in: w)
    }

    // Reopen closed page (its command-bar row): the page marked as done last comes back though another page was moved
    // since, and the move stays for Undo to take back. Runs the commands, so it needs no key window.
    s.test("undo: Reopen closed page brings back the page marked done, and leaves what was done since",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let t = try await ctx.workspace(d, "Reopen", tree: [("a", []), ("b", []), ("c", [])])
      // The undo stack is the app's: earlier tests, and this workspace's own setup (its seed page is marked as done),
      // leave closed pages on it, which the second Reopen closed page below would bring back.
      app.undoStack.removeAll { _ in true }
      let a = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      let b = try ctx.unwrap(UUID(uuidString: t["b"]).flatMap(app.findTab), "page b")
      await d.e2eSelectTab(id: t["c"])
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
      let other = app.actions.createWorkspace(title: "Reopen elsewhere", icon: "📥", goTo: false)
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: other.id.uuidString) }
      app.undoStack.removeAll { _ in true }
      app.actions.removeTab(a)
      // In place: the window stays on this workspace.
      app.actions.moveTab(b, to: other, inPlace: true)
      try ctx.require(a.liveState.pendingDeletion && b.workspace === other, "a is marked as done, then b moved to the other workspace")
      env.run(.reopenClosedPage, keyboardShortcut: true)
      try await ctx.waitUntil("a is back", timeout: 3) {
        !a.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(a) ?? false)
      }
      ctx.expect(b.workspace === other, "the move made since stays", "b came back")
      env.run(.reopenClosedPage, keyboardShortcut: true)
      ctx.expect(b.workspace === other, "with no closed page left, it does nothing", "b came back")
      ctx.expectEqual(app.undoStack.actions.map(\.title), ["Page moved"], "the move is all that is left to undo")
      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("Undo takes the move back", timeout: 3) { b.workspace === home }

      // A move whose page Dew closed since has nothing to put back: the same Undo passes over it and brings back the page
      // marked as done before it.
      app.actions.removeTab(a)
      app.actions.moveTab(b, to: other, inPlace: true)
      app.actions.removeTab(b, userInitiated: false, canUndo: false)
      try ctx.require(a.liveState.pendingDeletion && b.liveState.pendingDeletion, "a is marked as done, then b moved and closed by Dew")
      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("one Undo brings a back", timeout: 3) { !a.liveState.pendingDeletion && home.tabs.contains(a) }
      ctx.expect(b.liveState.pendingDeletion && !home.tabs.contains(b), "b stays gone", "b came back")
      ctx.expect(app.undoStack.actions.isEmpty, "the one Undo took both steps", app.undoStack.actions.map(\.title).joined(separator: ", "))
    }

    // The app's own stack and toasts (the model's side: `PrivateBrowsingTests`). Runs the commands: no key window needed.
    s.test("undo: a closed incognito workspace stays gone and its toasts offer no Undo", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let t = try await ctx.workspace(d, "Incognito undo", tree: [("a", []), ("b", [])])
      let a = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
      await d.e2eSelectTab(id: t["b"])
      app.undoStack.removeAll { _ in true }
      app.actions.removeTab(a)
      for deleted in [false, true] {
        let name = deleted ? "deleted" : "last page closed"
        let secret = app.actions.createPrivateWorkspace()
        ctx.onCleanup { if app.library.contains(secret) { app.actions.deleteWorkspace(secret, undoable: false) } }
        let pages = try (0..<2).map { _ in
          try ctx.unwrap(app.actions.createTab(in: secret, url: URL(string: "about:blank")!, switchToTab: true), "\(name): a page")
        }
        app.toasts.clearAll()
        app.actions.removeTab(pages[0])
        ctx.expect(app.toasts.visibleToasts.contains { $0.action?.title == "Undo" }, "\(name): while it's open, a closed page's toast has Undo")
        if deleted { app.actions.deleteWorkspace(secret) } else { app.actions.removeTab(pages[1]) }
        try ctx.require(!app.library.contains(secret), "\(name): the incognito workspace is gone")
        ctx.expect(!app.toasts.visibleToasts.isEmpty && !app.toasts.visibleToasts.contains { $0.action?.title == "Undo" },
                   "\(name): a toast says so, and none offers Undo", app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
        try await ctx.waitUntil("\(name): the window shows another workspace", timeout: 3) { app.currentWorkspace === home }
        if let stack = Self.toastStack(in: w) { try await ctx.waitUntilStill("\(name): the toast at rest", view: stack) }
        ctx.capture(w, "incognito-gone-\(deleted ? "deleted" : "closed")")
        env.run(.reopenClosedPage, keyboardShortcut: true)
        try await ctx.waitUntil("\(name): a page comes back", timeout: 3) { home.tabs.contains(a) || app.library.contains(secret) }
        await ctx.sleep(0.4)   // the picture: the list at rest
        ctx.capture(w, "incognito-gone-\(deleted ? "deleted" : "closed")-after-reopen")
        ctx.expect(home.tabs.contains(a), "\(name): Reopen closed page brings back the normal page closed before it")
        env.run(.reopenClosedPage, keyboardShortcut: true)
        env.run(.undoLastAction, keyboardShortcut: true)
        ctx.expect(!app.library.contains(secret) && pages.allSatisfy { app.library.tab(withID: $0.id) == nil },
                   "\(name): it and its pages stay gone")
        app.actions.removeTab(a)
      }
    }
  }

  /// `ToastCenter.dismissDelay` in seconds (the Mark as done toast has no ✕).
  static let toastDelay = Double(ToastCenter.dismissDelay.components.seconds) + Double(ToastCenter.dismissDelay.components.attoseconds) / 1e18

  /// One toast's life: when it went from `app.toasts` and when its card went from the screen, seconds after `removeTab`;
  /// the stack's hover changes on the way ("hover 0.81", "unhover 1.82").
  struct ToastLife {
    var gone: Double
    var card: Double
    var hovers: [String]
    /// Reads of its card sliding away, and those in which its words weren't drawn (`toastWordsDrawn`).
    var sliding = 0
    var wordsLost = 0
  }

  /// No toast and no card on screen (the workspace's own setup marks its seed page as done, with its toast).
  @MainActor static func clearToasts(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow) async throws {
    app.toasts.clearAll()
    try await ctx.waitUntil("no toast card on screen", timeout: 5) { !toastCardDrawn(in: w, app: app) }
    try await ctx.waitUntilStill("toast stack at rest") { Self.toastStack(in: w) ?? w.contentView }
  }

  /// Where a resting toast card's parts are, in window coordinates (read while one is up and at rest): its Undo pill's
  /// middle, 12 pt above the card's top edge (where Clear all comes after a hover), and 10 pt left of its left edge.
  @MainActor static func toastSpots(_ ctx: E2EContext, _ w: NSWindow) throws -> (pill: NSPoint, above: NSPoint, beside: NSPoint) {
    let pill = try ctx.unwrap(E2EViewFrames.frame("toast.action", in: w), "the Undo pill at rest")
    let card = try ctx.unwrap(E2EViewFrames.frame("toast.undo.\(BrowserActions.markedAsDoneTitle)", in: w), "the card at rest")
    ctx.log("toast at rest: card \(NSStringFromRect(card)), Undo \(NSStringFromRect(pill))")
    return (NSPoint(x: pill.midX, y: pill.midY), NSPoint(x: card.midX, y: card.maxY + 12), NSPoint(x: card.minX - 10, y: card.midY))
  }

  /// Marks `page` as done and follows its toast every ~10 ms until its card is gone (12 s at most), moving the pointer to
  /// each of `moves` at its time (seconds after `removeTab`).
  @MainActor static func toastLife(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, removing page: BrowserTab,
                                   moves: [(at: Double, to: NSPoint)] = []) async throws -> ToastLife {
    let id = "undo.\(BrowserActions.markedAsDoneTitle)"
    let t0 = e2eNowNs()
    func since() -> Double { Double(e2eNowNs() - t0) / 1e9 }
    app.actions.removeTab(page)
    try ctx.require(app.toasts.toasts.contains { $0.id == id }, "the Marked as done toast is up")
    var gone: Double?, card: Double?
    var hovered = app.toasts.isHovered
    var hovers: [String] = hovered ? ["hover 0.00"] : []
    var pending = moves
    var sliding = 0, wordsLost = 0
    while since() < 12 {
      let now = since()
      if let move = pending.first, now >= move.at, gone == nil {
        pending.removeFirst()
        await E2EInput.hover(to: move.to, in: w)
        continue
      }
      if app.toasts.isHovered != hovered {
        hovered.toggle()
        hovers.append(String(format: "%@ %.2f", hovered ? "hover" : "unhover", now))
      }
      if gone == nil, !app.toasts.toasts.contains(where: { $0.id == id }) { gone = now }
      // Sliding away, its words stay drawn.
      if gone != nil, let content = w.contentView, let host = ToastHostingView.find(in: content.superview ?? content),
         let drawn = toastWordsDrawn(in: host.stack) {
        sliding += 1
        if !drawn { wordsLost += 1 }
      }
      // A beat after it went: the layer starts its slide-out on its next update.
      if let gone, now > gone + 0.1, !toastCardDrawn(in: w, app: app) { card = now; break }
      await ctx.sleep(0.01)
    }
    let life = ToastLife(gone: gone ?? .infinity, card: card ?? .infinity, hovers: hovers, sliding: sliding, wordsLost: wordsLost)
    ctx.log(String(format: "toast life: gone %.2f s, card gone %.2f s after removeTab; hover: %@", life.gone, life.card,
                   hovers.isEmpty ? "none" : hovers.joined(separator: ", ")))
    return life
  }

  /// The toast goes `goes` s after `removeTab` (±0.3 s), and its card slides down within 1.5 s of that.
  @MainActor static func expectToastLife(_ ctx: E2EContext, _ life: ToastLife, goes: Double, _ label: String) {
    let detail = String(format: "gone %.2f s, card %.2f s (expected %.2f ± 0.3); hover: %@", life.gone, life.card, goes,
                        life.hovers.isEmpty ? "none" : life.hovers.joined(separator: ", "))
    ctx.expect(abs(life.gone - goes) <= 0.3, "\(label): the toast goes \(goes) s after it came", detail)
    ctx.expect(life.card >= life.gone && life.card - life.gone <= 1.5, "\(label): its card slides away right after", detail)
    // (The root's stack, `DEW_TOASTS_IN_ROOT=1`, has no toast layer to read.)
    if !AppState.toastsInRoot {
      ctx.expect(life.sliding > 0 && life.wordsLost == 0, "\(label): its card keeps its words as it slides away",
                 "\(life.wordsLost) of \(life.sliding) reads without them")
    }
  }

  /// How long the card moves over `travel` points, from its first move to still (±0.5 pt), in seconds: its slide-in
  /// spring (`ToastHostingView.makeSpring`, response 0.5 s × `Motion` and damping 0.55) to within half a point of rest.
  static func toastEntranceMotion(travel: CGFloat) -> Double {
    // ζω₀ = 4π·0.55 / (2·response); the offset is within 0.5 pt once travel·e^(−ζω₀·t) < 0.5 (the envelope).
    let response = Motion.response(0.5)
    return Foundation.log(max(Double(travel), 1) / 0.5) / (2 * .pi * 0.55 / response)
  }

  /// One Mark as done card's entrance: how far below where it rests its slide starts as set (`toastSlide`) and the most
  /// it was drawn off it, when it first moved toward it and when it was last more than 0.5 pt off it (seconds after
  /// `removeTab`), and the offset every 50 ms (`curve`).
  @MainActor static func toastEntrance(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, removing page: BrowserTab, solid: Bool) async throws
    -> (travel: CGFloat, drawn: CGFloat, moved: Double, still: Double, curve: String, shadowless: Int, moving: Int) {
    let id = "undo.\(BrowserActions.markedAsDoneTitle)"
    let t0 = e2eNowNs()
    func since() -> Double { Double(e2eNowNs() - t0) / 1e9 }
    app.actions.removeTab(page)
    var samples: [(t: Double, offset: CGFloat)] = []
    var shadowless = 0, moving = 0
    var slide: CGFloat?
    var held = false
    while since() < 2.0 {
      // Held up while it's read: it would go by itself 1.5 s after it came, inside this 2 s read.
      if !held, let toast = app.toasts.toasts.first(where: { $0.title == BrowserActions.markedAsDoneTitle }) {
        app.toasts.update(id: toast.id) { $0.sticky = true }
        held = true
      }
      // The slide up (it ends where it rests); the app's last one stays set, its slide out until this one is.
      if let set = toastSlide(in: w), set.end == 0, set.start > 0 { slide = set.start }
      if let offset = toastCardOffset(in: w, id: id) {
        samples.append((since(), offset))
        if offset > 0.5 {
          moving += 1
          if !toastShadowsCast(in: w, solid: solid) { shadowless += 1 }
        }
      }
      await ctx.sleep(0.004)
    }
    let travel = slide ?? 0
    let drawn = samples.map(\.offset).max() ?? 0
    let start = samples.firstIndex { $0.offset > 0.5 } ?? 0
    let moved = samples.isEmpty ? .infinity : samples[start...].first { $0.offset < travel - 0.5 }?.t ?? .infinity
    let last = samples.lastIndex { $0.offset > 0.5 }
    let still = last.map { $0 + 1 < samples.count ? samples[$0 + 1].t : .infinity } ?? .infinity
    var curve: [String] = []
    var next = 0.0
    for sample in samples where sample.t >= next {
      curve.append(String(format: "%.0f:%.1f", sample.t * 1000, sample.offset))
      next = (sample.t / 0.05).rounded(.down) * 0.05 + 0.05
    }
    return (travel, drawn, moved, still, curve.joined(separator: " "), shadowless, moving)
  }

  /// The resting stack's slide out as set (`toastSlide`: where it starts and ends, below where it rests) once Clear all
  /// takes its toasts, waiting for its card to go (2 s at most); nil if none was seen.
  @MainActor static func toastExit(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow) async throws -> (start: CGFloat, end: CGFloat)? {
    let t0 = e2eNowNs()
    app.toasts.clearAll()
    var slide: (start: CGFloat, end: CGFloat)?
    while Double(e2eNowNs() - t0) / 1e9 < 2.0 {
      if let set = toastSlide(in: w), set.end > 0 { slide = set }
      if slide != nil, !toastCardDrawn(in: w, app: app) { break }
      await ctx.sleep(0.004)
    }
    return slide
  }

  /// The toast's Undo button as an assistive app has it (id `content.toastStack`, role AXButton, its words with "Undo").
  @MainActor static func axToastUndo() -> AXUIElement? {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
      guard depth < 80 else { return nil }
      let role = attr(e, kAXRoleAttribute) as? String ?? ""
      if role == "AXButton", attr(e, kAXIdentifierAttribute) as? String == "content.toastStack",
         [kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { (attr(e, $0) as? String)?.contains("Undo") == true }) { return e }
      guard role != "AXWebArea" else { return nil }
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { if let hit = find(child, depth + 1) { return hit } }
      return nil
    }
    return find(AXUIElementCreateApplication(getpid()), 0)
  }

  /// The elements an assistive app reads in this app's windows (`AXUIElementCreateApplication`) whose id is
  /// `content.toastStack`: role and words (title, description, value). Pages' own trees are skipped.
  @MainActor static func axToastStack() -> [(role: String, text: String)] {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    var found: [(role: String, text: String)] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
      guard depth < 80 else { return }
      let role = attr(e, kAXRoleAttribute) as? String ?? ""
      if attr(e, kAXIdentifierAttribute) as? String == "content.toastStack" {
        let words = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty }
        // A blank AXUnknown with the id can stay ~4 s after a toast goes (a stale node, seen once): no element of
        // a toast, so every read skips it (before, during and after).
        if !(role == "AXUnknown" && words.isEmpty) { found.append((role, words.joined(separator: " | "))) }
      }
      guard role != "AXWebArea" else { return }
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
    }
    walk(AXUIElementCreateApplication(getpid()), 0)
    return found
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// UIToastUndoTests' toast life checks: the stack (`Toasts`, in the root's toast layer) keeps a card as a view until its
// slide down ends, the last one riding the stack's own slide.
extension UISuites {
  /// A toast card is drawn in `window`'s stack: a card view is in it (up, or sliding down).
  @MainActor
  static func toastCardDrawn(in window: NSWindow, app: AppState) -> Bool {
    guard let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) else {
      return !app.toasts.visibleToasts.isEmpty
    }
    func hasCard(_ view: NSView) -> Bool { view is Toasts.Card || view.subviews.contains(where: hasCard) }
    return hasCard(host.stack)
  }

  /// Every word the toast cards under `view` show is drawn: each shown text has its visible rect over it. A card whose
  /// frame had left its stack's bounds while its layer still slid on screen had none (AppKit draws no text view out of
  /// every ancestor's bounds), and slid down showing only its icon and key caps. Nil with no card.
  @MainActor
  static func toastWordsDrawn(in view: NSView) -> Bool? {
    func cards(_ view: NSView) -> [Toasts.Card] { (view as? Toasts.Card).map { [$0] } ?? view.subviews.flatMap(cards) }
    func texts(_ view: NSView) -> [NSTextField] { view.subviews.flatMap { (($0 as? NSTextField).map { [$0] } ?? []) + texts($0) } }
    let found = cards(view)
    guard !found.isEmpty else { return nil }
    return found.allSatisfy { card in
      texts(card).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }.allSatisfy { $0.visibleRect.intersects($0.bounds) }
    }
  }

  /// How far the first toast card under `view` is drawn from where it rests, in points (its stack's clip: its layer's
  /// presentation against its model); nil with no card.
  @MainActor
  static func toastCardShownOffset(in view: NSView) -> CGFloat? {
    func card(_ view: NSView) -> Toasts.Card? { (view as? Toasts.Card) ?? view.subviews.lazy.compactMap(card).first }
    guard let clip = card(view)?.superview?.layer else { return nil }
    return abs((clip.presentation() ?? clip).position.y - clip.position.y)
  }

  /// How far the card `toast.<id>` is drawn from where it rests, in points: the stack's clip sliding up (its layer's
  /// presentation position against its model's; the card that comes with the stack rides it); nil before it's made.
  @MainActor
  static func toastCardOffset(in window: NSWindow, id: String) -> CGFloat? {
    guard E2EViewFrames.frame("toast.\(id)", in: window) != nil, let content = window.contentView,
          let host = ToastHostingView.find(in: content.superview ?? content) else { return nil }
    func card(_ view: NSView) -> Toasts.Card? { (view as? Toasts.Card) ?? view.subviews.lazy.compactMap(card).first }
    guard let clip = card(host.stack)?.superview?.layer else { return nil }
    return abs((clip.presentation() ?? clip).position.y - clip.position.y)
  }

  /// The stack's slide up or down with it as set (`Toasts.e2eStackSlide`: the clip's frames), in points below where
  /// it rests: where it starts and ends; nil with no toast layer.
  @MainActor
  static func toastSlide(in window: NSWindow) -> (start: CGFloat, end: CGFloat)? {
    guard let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) else { return nil }
    return host.stack.e2eStackSlide
  }

  /// The stack's shadows are cast now: on the solid frame (`solid`) each of its three shadow views is shown with its shadow
  /// opacity on, casting from what's drawn (a nil path) or from a path or a shown part with something in it, never an
  /// empty path with no part. On glass they're off by design (the cards cast their own).
  @MainActor
  static func toastShadowsCast(in window: NSWindow, solid: Bool) -> Bool {
    guard solid else { return true }
    guard let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) else { return false }
    let shadows = host.stack.e2eShadows
    return shadows.count == 3 && shadows.allSatisfy { view, parts in
      guard let layer = view.layer, !view.isHiddenOrHasHiddenAncestor, layer.shadowOpacity > 0 else { return false }
      guard let path = layer.shadowPath else { return true }   // from what's drawn
      return !path.isEmpty || parts.contains { !$0.isHidden && $0.shadowOpacity > 0 && !($0.shadowPath?.isEmpty ?? true) }
    }
  }
}
