#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Peek in a mini-window: a
/// ⌘⌥-click on the mini-window's page shows the link in Peek there, over its page (cut back a gutter and blurred), not in
/// the main window. Its buttons, beside it as in the main window, are only close and pop out (no keeping it as a
/// page, no split screen), and ⌥→ doesn't keep it. Esc and a click beside it close it, the mini-window staying; pop
/// out opens its page in a mini-window of its own, the first one staying and the main window's page unchanged.
extension UISuites {
  func addPeekMiniWindowTests(_ s: E2ESuite) {
    s.test("peek: ⌘⌥-click in a mini-window peeks there; only close and pop out; Esc and a click beside close it; pop out opens a new mini-window",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Peek mini", tree: [("main", []), ("mini", [])],
                                      urls: [try ctx.fixture("/popup/child.html"), try ctx.fixture("/popup/links.html")])
      let (ws, mainID, miniID) = (t.ws, t["main"], t["mini"])
      let miniTab = try ctx.unwrap(UUID(uuidString: miniID).flatMap { app.library.tab(withID: $0) }, "mini page")
      let mode = system.env.shortcuts.mappingMode
      let savedSingleKeys = system.env.settings.settings.enableSingleKeyShortcuts
      var poppedOut: [UUID] = []
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        system.env.settings.settings.enableSingleKeyShortcuts = savedSingleKeys
        if app.effects.miniWindows.modals(for: miniTab.id) != nil, case let modals = app.cards.presenter(focusedMiniWindow: miniTab.id), case .popup(let handle, _)? = modals.current {
          app.runtime.closePopup(handle)
          modals.dismissPopup(browserID: handle.id)
        }
        for id in poppedOut + [miniTab.id] { app.effects.miniWindows.close(tabID: id) }
      }
      system.env.setMappingMode(.modern)

      try await ctx.clickRow(d, w, miniID)
      let b = try await ctx.readyBrowser(d, w, miniID)
      try await ctx.clickRow(d, w, mainID)
      _ = try await ctx.readyBrowser(d, w, mainID)
      await d.e2eOpenMiniWindow(tabID: miniID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: miniID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: miniID), "mini-window")
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("its page is in the mini-window", timeout: 3) { b.view.window === mini }
      try await ctx.waitUntil("the main window shows its own page", timeout: 3) { ctx.isDisplayed(d, w, mainID) }
      let miniModals = try ctx.unwrap(app.effects.miniWindows.modals(for: miniTab.id), "the mini-window's questions")

      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = miniModals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func children() -> [String] { ctx.children(d, ws, of: miniID) }
      /// How far the page is cut back on each side (its container's mask): 0 unless a Peek is over it.
      @MainActor func cutBack() -> CGSize {
        guard let container = b.view.superview, let mask = container.layer?.mask else { return .zero }
        let shown = mask.presentation()?.bounds.size ?? mask.bounds.size
        return CGSize(width: (container.bounds.width - shown.width) / 2, height: (container.bounds.height - shown.height) / 2)
      }
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }
      @MainActor func open(_ step: String) async throws -> any BrowserHandle {
        try await ctx.waitUntil("\(step): the page is whole", timeout: 3) { whole() }
        await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: b), in: mini, modifiers: [.command, .option])
        try await ctx.waitUntil("\(step): Peek shows in the mini-window", timeout: 6) { peek() != nil }
        let p = try ctx.unwrap(peek(), "peek")
        try await ctx.waitUntil("\(step): its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
        try await ctx.waitUntil("\(step): its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: mini) != nil }
        return p
      }

      // 1. ⌘⌥-click: Peek in the mini-window, not the main window; the page cut back; 2 buttons beside the card.
      let p = try await open("⌘⌥-click")
      ctx.expect(app.modals.current == nil, "nothing shows in the main window")
      ctx.expect(p.view.window === mini, "the Peek's page is in the mini-window")
      ctx.expect(children().isEmpty, "no subpage")
      try await ctx.waitUntil("it opened like an eye", timeout: 3) { p.view.superview?.layer?.mask == nil }
      let gutter = ShellGeometry.margin
      ctx.expect(abs(cutBack().width - gutter) < 0.6 && abs(cutBack().height - gutter) < 0.6,
                 "the page behind is cut back by a gutter on every side", "\(cutBack())")
      let card = p.view.convert(p.view.bounds, to: nil)
      let close = try ctx.unwrap(E2EViewFrames.frame("peek.close", in: mini), "close button")
      let popOut = try ctx.unwrap(E2EViewFrames.frame("peek.popOut", in: mini), "pop-out button")
      ctx.expect(E2EViewFrames.frame("peek.keep", in: mini) == nil && E2EViewFrames.frame("peek.sendToSide", in: mini) == nil,
                 "no keep-as-a-page or split-screen button")
      ctx.expect(close.minX > card.maxX && popOut.minX > card.maxX && close.maxX < mini.frame.width,
                 "the buttons are beside the card, in the window", "card \(card) close \(close) pop out \(popOut)")
      ctx.expect(close.midY > popOut.midY, "close above pop out")
      ctx.capture(mini, "peek-mini-window")

      // 2. ⌥→ (keep as a page) does nothing here.
      await E2EInput.click(at: NSPoint(x: card.midX, y: card.midY), in: mini)
      await E2EInput.press(.rightArrow, modifiers: .option, in: mini)
      await ctx.sleep(0.5)
      ctx.expect(peek() != nil && children().isEmpty, "⌥→: still a Peek, no subpage")

      // 3. Esc closes it; the mini-window stays.
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("Esc: Peek closed", timeout: 3) { peek() == nil && miniModals.current == nil }
      ctx.expect(d.e2eMiniWindow(tabID: miniID) != nil, "Esc: the mini-window stays")
      ctx.expect(children().isEmpty, "Esc: nothing left behind")

      // 4. A click beside it (on the blurred page, left of the card) closes it.
      let again = try await open("click beside")
      let cardAgain = again.view.convert(again.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: (cardAgain.minX + b.view.convert(b.view.bounds, to: nil).minX) / 2 + 4, y: cardAgain.midY), in: mini)
      try await ctx.waitUntil("a click beside: Peek closed", timeout: 3) { peek() == nil }
      ctx.expect(d.e2eMiniWindow(tabID: miniID) != nil, "a click beside: the mini-window stays")

      // 5. Pop out: a mini-window of its own with the Peek's browser; the first stays, the main window's page too.
      let third = try await open("pop out")
      let popOutAgain = try ctx.unwrap(E2EViewFrames.frame("peek.popOut", in: mini), "pop-out button")
      await E2EInput.click(at: NSPoint(x: popOutAgain.midX, y: popOutAgain.midY), in: mini)
      try await ctx.waitUntil("popped out: a subpage of the mini-window's page", timeout: 4) { peek() == nil && children().count == 1 }
      let kept = try ctx.unwrap(children().first.flatMap(UUID.init(uuidString:)), "popped-out page")
      poppedOut.append(kept)
      try await ctx.waitUntil("popped out: in a new mini-window, with the Peek's browser", timeout: 4) {
        d.e2eMiniWindow(tabID: kept.uuidString).map { third.view.window === $0 } ?? false
      }
      ctx.expect(d.e2eMiniWindow(tabID: miniID) != nil, "popped out: the first mini-window stays")
      ctx.expect(ctx.isDisplayed(d, w, mainID), "popped out: the main window still shows its page")
    }
  }
}
