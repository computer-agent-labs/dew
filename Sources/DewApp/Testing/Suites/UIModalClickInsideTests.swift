#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A click on a modal's card (its padding, its words, the room between its parts) keeps the card; only a click
/// beside it is a click out. Real mouse events at the card's points (`E2EInput.click`, through the window's own hit
/// testing), in the main window's modal layer (a page's confirmation), the command layer (Lazy Search's bar) and a
/// mini-window's question ("Open subpage?"'s card). Esc still closes each card.

extension UISuites {
  func addModalClickInsideTests(_ s: E2ESuite) {
    s.test("modals: a click on the card keeps it, a click beside it closes it (confirmation, Lazy Search)",
           timeout: 90, requires: [.shellDriver, .commandDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let ids = try await ctx.workspace(d, "Click inside", tree: [("t", [])])
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["t"], "tab"))
      ctx.onCleanup {
        app.modals.dismiss()
        system.env.modals.dismiss()
      }

      // 1. A confirmation in the main window's modal layer.
      @MainActor func present() {
        app.modals.present(.confirmation(ConfirmationRequest(
          title: "Keep this?", message: "A question with a line of text under its title.", icon: "questionmark.circle",
          buttons: [.init(title: "Keep", style: .main) { app.modals.dismiss() },
                    .init(title: "Cancel", style: .cancel) { app.modals.dismiss() }])))
      }
      present()
      try await ctx.waitUntil("the confirmation's card placed", timeout: 3) { (E2EViewFrames.frame("contentModal.card", in: w)?.width ?? 0) > 100 }
      await ctx.sleep(0.4)  // its fade in
      let card = try ctx.unwrap(E2EViewFrames.frame("contentModal.card", in: w), "the confirmation's card")
      ctx.capture(w, "modal-click-inside-confirmation")
      for (what, point) in Self.pointsInside(card, title: E2EViewFrames.frame("contentModal.title", in: w)) {
        await E2EInput.click(at: point, in: w)
        await ctx.sleep(0.3)
        ctx.expect(app.modals.current != nil, "confirmation: a click on its \(what) keeps it", "\(point) in \(card)")
        if app.modals.current == nil {
          present()
          try await ctx.waitUntil("confirmation shown again", timeout: 3) { E2EViewFrames.frame("contentModal.card", in: w) != nil }
          await ctx.sleep(0.4)
        }
      }
      await E2EInput.click(at: Self.pointBeside(card, in: w), in: w)
      try await ctx.waitUntil("confirmation: a click beside it closes it", timeout: 3) { app.modals.current == nil }
      present()
      try await ctx.waitUntil("confirmation shown for Esc", timeout: 3) { E2EViewFrames.frame("contentModal.card", in: w) != nil }
      await ctx.sleep(0.4)
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("confirmation: Esc closes it", timeout: 3) { app.modals.current == nil }

      // 2. Lazy Search's bar in the command layer.
      system.env.presentLazySearch()
      try await ctx.waitUntil("the bar placed", timeout: 3) { (E2EViewFrames.frame("lazySearch.card", in: w)?.width ?? 0) > 100 }
      await ctx.sleep(0.6)
      let bar = try ctx.unwrap(E2EViewFrames.frame("lazySearch.card", in: w), "the bar's card")
      // Its padding above and below: the middle of each side is a result row, which a click opens.
      let barPoints = [("top padding", NSPoint(x: bar.midX, y: bar.maxY - 8)), ("bottom padding", NSPoint(x: bar.midX, y: bar.minY + 8))]
      for (what, point) in barPoints {
        await E2EInput.click(at: point, in: w)
        await ctx.sleep(0.3)
        ctx.expect(system.env.modals.modal != nil, "Lazy Search: a click on its \(what) keeps it", "\(point) in \(bar)")
        if system.env.modals.modal == nil {
          system.env.presentLazySearch()
          try await ctx.waitUntil("the bar shown again", timeout: 3) { system.currentLazySearchModel != nil }
          await ctx.sleep(0.6)
        }
      }
      await E2EInput.click(at: Self.pointBeside(bar, in: w), in: w)
      try await ctx.waitUntil("Lazy Search: a click beside it closes it", timeout: 3) { system.env.modals.modal == nil }
    }

    s.test("modals: a click on a mini-window's question keeps it, a click beside it answers no",
           timeout: 90, requires: [.shellDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      _ = w
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Click inside mini", tree: [("page", [])])
      let page = t["page"]
      let pageID = try ctx.unwrap(UUID(uuidString: page), "page id")
      await d.e2eOpenMiniWindow(tabID: page)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: page) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: page), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { if d.e2eMiniWindow(tabID: page) != nil { app.effects.miniWindows.close(tabID: pageID) } }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("mini-window is key", timeout: 3) { mini.isKeyWindow }
      let prompt = try ctx.unwrap(app.effects.miniWindows.prompt(for: pageID), "the mini-window's question")
      var answers: [Bool] = []
      @MainActor func ask() {
        prompt.ask(ConfirmationRequest(
          title: "Open subpage?", message: "Minimize this mini-window to open link", icon: "arrow.up.right.square",
          buttons: [.init(title: "Close popout & open subpage", style: .main) { prompt.answer(true) },
                    .init(title: "Cancel", style: .cancel) { prompt.answer(false) }])) { answers.append($0) }
      }
      ask()
      try await ctx.waitUntil("the question's card placed", timeout: 3) { (E2EViewFrames.frame("contentModal.card", in: mini)?.width ?? 0) > 100 }
      await ctx.sleep(0.4)  // its 0.2 s fade in
      let card = try ctx.unwrap(E2EViewFrames.frame("contentModal.card", in: mini), "the question's card")
      ctx.capture(mini, "modal-click-inside-mini-window")
      for (what, point) in Self.pointsInside(card, title: E2EViewFrames.frame("contentModal.title", in: mini)) {
        await E2EInput.click(at: point, in: mini)
        await ctx.sleep(0.3)
        ctx.expect(prompt.request != nil, "mini-window question: a click on its \(what) keeps it", "\(point) in \(card); answers \(answers)")
        if prompt.request == nil {
          ask()
          try await ctx.waitUntil("the question shown again", timeout: 3) { E2EViewFrames.frame("contentModal.card", in: mini) != nil }
          await ctx.sleep(0.4)
        }
      }
      answers = []
      // Beside the card, on the dimmed page (right of it, clear of the header).
      let beside = NSPoint(x: min(card.maxX + 30, mini.frame.width - 20), y: card.midY)
      try ctx.require(beside.x > card.maxX + 5, "room beside the question", "\(card) in \(mini.frame.size)")
      await E2EInput.click(at: beside, in: mini)
      try await ctx.waitUntil("mini-window question: a click beside it answers no", timeout: 3) { prompt.request == nil }
      ctx.expectEqual(answers, [false], "the click beside it answered no")
      ask()
      try await ctx.waitUntil("the question shown for Esc", timeout: 3) { E2EViewFrames.frame("contentModal.card", in: mini) != nil }
      await ctx.sleep(0.4)
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("mini-window question: Esc answers no", timeout: 3) { prompt.request == nil }
      ctx.expectEqual(answers, [false, false], "Esc answered no")
    }
  }

  /// Points on a card that no button covers: its padding at each side's middle, and its title's words.
  @MainActor static func pointsInside(_ card: NSRect, title: NSRect?) -> [(String, NSPoint)] {
    var points: [(String, NSPoint)] = [
      ("left padding", NSPoint(x: card.minX + 8, y: card.midY)),
      ("right padding", NSPoint(x: card.maxX - 8, y: card.midY)),
      ("top padding", NSPoint(x: card.midX, y: card.maxY - 8)),
      ("bottom padding", NSPoint(x: card.midX, y: card.minY + 8)),
    ]
    if let title, title.width > 4 { points.append(("title", NSPoint(x: title.midX, y: title.midY))) }
    return points
  }

  /// A point beside a card in the main window: right of it, at its middle (clear of the sidebar a page's question leaves
  /// open).
  @MainActor static func pointBeside(_ card: NSRect, in window: NSWindow) -> NSPoint {
    NSPoint(x: min(card.maxX + 60, (window.contentView?.bounds.maxX ?? card.maxX + 80) - 20), y: card.midY)
  }
}
