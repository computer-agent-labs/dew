#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page's pop-up (a sized `window.open`) comes as its card, in place at once, under its action bar (done · pop out ·
/// send to side), which slides up 40 pt and fades in over 0.5 s (`PopupActionBar`). In both apps, dark and light: the
/// AppKit twin's card moved in from the window's top left (its frame animated from zero) while the bar slid in.
extension UISuites {
  func addPopupCardTests(_ s: E2ESuite) {
    s.test("popup: its card shows in place at once, and its action bar slides up and fades in above its right edge",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let scheme = app.colorScheme
      let t = try await ctx.workspace(d, "Pop-up card", tree: [("opener", [])], urls: [try ctx.fixture("/popup/opener.html")])
      let opener = try ctx.unwrap(UUID(uuidString: t["opener"]).flatMap(app.findTab), "the opener")
      @MainActor func closePopup() {
        // The opener's own card (`PageCards`): a page's pop-up is on its page's list.
        if let list = PageCards.existingPresenter(for: opener.id), case .popup(let handle, _)? = list.current {
          app.runtime.closePopup(handle)
          list.dismissPopup(browserID: handle.id)
        }
      }
      ctx.onCleanup {
        closePopup()
        app.colorScheme = scheme
        await d.e2eDeleteWorkspace(id: t.ws)
      }
      try await ctx.clickRow(d, w, t["opener"])
      let b = try await ctx.readyBrowser(d, w, t["opener"])
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 20)

      // Once before the measured passes, so the modal layer's views exist when the clock is held (a view made during the
      // action runs on its own clock until it's picked up, and the bar had slid in by then).
      _ = try await ctx.js(b, "(document.getElementById('open-manual').click(), true)", userGesture: true)
      try await ctx.waitUntil("the first pop-up's card", timeout: 8) { E2EViewFrames.frame("popup.card", in: w) != nil }
      await ctx.sleep(0.8)
      closePopup()
      try await ctx.waitUntil("the first pop-up's gone", timeout: 4) { E2EViewFrames.frame("popup.card", in: w) == nil }
      await ctx.sleep(0.6)

      for (look, setting) in [("dark", ColorSchemeSetting.dark), ("light", .light)] {
        app.colorScheme = setting
        await ctx.sleep(0.8)
        // The card's shadow on the backdrop in a band just under its bottom edge: there whatever the pop-up's page has
        // drawn yet (it fills in a few frames after the card). A card moving in from elsewhere isn't there.
        let steady = { () -> NSRect? in
          E2EViewFrames.frame("popup.card", in: w).map { NSRect(x: $0.minX + 16, y: $0.minY - 6, width: $0.width - 32, height: 6) }
        }
        try await ctx.expectMotion(w, "pixel/popup/card/entrance", of: "popup.done", "\(look): the pop-up's action bar",
                                   fade: .appears, probe: 150, steady: steady) {
          // A sized window.open by script, as a click would (no click: it runs in the background).
          _ = try await ctx.js(b, "(document.getElementById('open-manual').click(), true)", userGesture: true)
          try await ctx.waitUntil("\(look): the pop-up's card and its bar", timeout: 8) {
            E2EViewFrames.frame("popup.card", in: w) != nil && E2EViewFrames.frame("popup.done", in: w) != nil
          }
          let popup = try ctx.unwrap(app.runtime.popupHandle(for: opener), "\(look): the pop-up")
          // Its page drawn before the clock moves on, so only the motion differs between the frames.
          try await ctx.waitUntil("\(look): the pop-up's page loaded", timeout: 10) { !popup.state.isLoading && popup.state.url != nil }
          await ctx.sleep(0.5)
        }
        await ctx.sleep(0.3)
        ctx.capture(w, "popup-card-\(look)")
        let card = try ctx.unwrap(E2EViewFrames.frame("popup.card", in: w), "\(look): the card")
        let done = try ctx.unwrap(E2EViewFrames.frame("popup.done", in: w), "\(look): done")
        let side = try ctx.unwrap(E2EViewFrames.frame("popup.sendToSide", in: w), "\(look): send to side")
        ctx.expect(abs(side.maxX - card.maxX) <= 1, "\(look): the bar ends at the card's right edge", "\(side.maxX) vs \(card.maxX)")
        ctx.expect(abs(card.maxY + 8 - done.minY) <= 1, "\(look): the bar sits 8 pt above the card", "\(done.minY) vs \(card.maxY)")
        closePopup()
        try await ctx.waitUntil("\(look): the pop-up's gone", timeout: 4) { E2EViewFrames.frame("popup.card", in: w) == nil }
        await ctx.sleep(0.4)
      }
    }
  }
}
