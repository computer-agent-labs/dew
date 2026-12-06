#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// "Keep loaded" (`BrowserActions.setKeepLoaded`) as the person sees it: its warning, the two buttons sharing one row at
/// one width with Keep loaded (a split button: "Keep loaded and don't ask again" in its ⌄) on the right (design rule K3,
/// K5); and a kept page's ∞ at its row's end, on a side page's half of a pair too, which lets it unload. Light and dark.
/// Refusing agents, Undo and the switch are the unit tests' (`BrowserActionsTests.testKeepLoadedAsksFirst`,
/// `DewControlTests.testOnlyThePersonTurnsOffKeepLoadedsWarning`).
extension UISuites {
  func addKeepLoadedTests(_ s: E2ESuite) {
    s.test("keep loaded: its warning's two buttons share one row at one width, Keep loaded on the right; its ⌄ keeps the page and stops asking",
           requires: [.shellDriver, .fixtures]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Keep", tree: [("a", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      let asked = app.preferences.askBeforeKeepingLoaded
      app.preferences.askBeforeKeepingLoaded = true
      ctx.onCleanup {
        page.keepLoaded = false
        app.preferences.askBeforeKeepingLoaded = asked
        app.cards.topList.dismiss()
      }
      let keep = "promptModal.button.\(BrowserActions.KeepLoadedCopy.confirm)"
      let cancel = "promptModal.button.\(BrowserActions.KeepLoadedCopy.cancel)"
      app.actions.setKeepLoaded(true, for: page)
      try await ctx.waitUntil("the warning", timeout: 3) {
        E2EViewFrames.frame("\(keep).split", in: w) != nil && E2EViewFrames.frame(cancel, in: w) != nil
      }
      await ctx.sleep(0.5)
      // The whole split button (its answer and its ⌄) against Cancel.
      let k = try ctx.unwrap(E2EViewFrames.frame("\(keep).split", in: w), keep)
      let c = try ctx.unwrap(E2EViewFrames.frame(cancel, in: w), cancel)
      ctx.log("Keep loaded \(k), Cancel \(c)")
      ctx.expect(abs(k.width - c.width) < 0.5, "one width", "\(k.width) and \(c.width)")
      ctx.expect(abs(k.midY - c.midY) < 0.5, "one row", "\(k.midY) and \(c.midY)")
      ctx.expect(k.minX > c.maxX, "Keep loaded on the right")
      ctx.expect(!page.keepLoaded, "nothing until the person answers")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "keep-loaded-warning", always: true)
      try await AgentDialogE2E.captureOpen(ctx, w, control: "\(keep).more", list: "\(keep).list", "keep-loaded-more")
      // The person's own pick in the ⌄ (its answer ticked, a line, then this row), past the arrow's 0.3 s after its list
      // closed, when a press is the one that closed it (`PromptCard.SplitButton.openMore`).
      await ctx.sleep(0.5)
      try await AgentDialogE2E.pick(ctx, w, control: "\(keep).more", row: "\(keep).list.2")
      try await ctx.waitUntil("kept, and the warning gone", timeout: 3) {
        page.keepLoaded && E2EViewFrames.frame("\(keep).split", in: w) == nil
      }
      ctx.expect(!app.preferences.askBeforeKeepingLoaded, "not asked again")

      // The `dew` tool (an agent, a script): turns the warning back on, never off.
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dew, _) = try await dewTool(ctx, delegate)
      let on = await dew(["settings", "set", "ask-before-keep-loaded", "on"])
      ctx.expect(on.status == 0, "dew settings set … on", on.stderr)
      ctx.expect(app.preferences.askBeforeKeepingLoaded, "asks again")
      let off = await dew(["settings", "set", "ask-before-keep-loaded", "off"])
      ctx.expect(off.status != 0, "dew settings set … off is refused", off.stdout)
      ctx.expect(off.stderr.contains(DewSettings.askBeforeKeepLoadedRefusal), "says why", off.stderr)
      ctx.expect(app.preferences.askBeforeKeepingLoaded, "still asks")
    }

    s.test("keep loaded: a kept page's ∞ sits at its row's end at rest, a side page's on its half; clicking it lets the page unload",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Kept rows", tree: [("A", []), ("B", []), ("S", [])])
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
      }
      let (a, b, side) = (try page("A"), try page("B"), try page("S"))
      ctx.onCleanup {
        for p in [a, b, side] { p.keepLoaded = false }
        app.cards.topList.dismiss()
      }
      @MainActor func mark(_ name: String) -> NSRect? { E2EViewFrames.frame("tabRow.keepLoaded.\(t[name])", in: w) }
      // B shown, A at rest: A's ∞ needs no pointer.
      try await ctx.clickRow(d, w, t["B"])
      a.keepLoaded = true
      try await ctx.waitUntil("A's ∞", timeout: 3) { mark("A") != nil }
      await ctx.sleep(0.5)
      let rowA = try ctx.unwrap(await ctx.rowFrame(d, t["A"]), "row A")
      let markA = try ctx.unwrap(mark("A"), "A's ∞")
      ctx.log("row A \(rowA), its ∞ \(markA)")
      ctx.expect(markA.maxX <= rowA.maxX + 0.5 && rowA.maxX - markA.maxX < 12, "at the row's end")
      ctx.expect(abs(markA.midY - rowA.midY) < 1, "on the row's middle")
      ctx.expect(mark("B") == nil, "not on a page that isn't kept")

      // S attached to B as its side page, and kept: its ∞ on its own half, none on B's.
      ctx.expect(app.actions.attach(side, to: b), "S attached to B")
      side.keepLoaded = true
      try await ctx.waitUntil("S's ∞ on its half", timeout: 3) { mark("S") != nil }
      await ctx.sleep(0.5)
      let half = try ctx.unwrap(UIAnchors.frame("tabRow.pairedSide.\(t["B"])", in: w), "the row's right half")
      let markS = try ctx.unwrap(mark("S"), "S's ∞")
      ctx.log("B's right half \(half), S's ∞ \(markS)")
      ctx.expect(half.insetBy(dx: -0.5, dy: -0.5).contains(markS), "on the side page's half")
      ctx.expect(mark("B") == nil, "B isn't kept")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "keep-loaded-rows", always: true)

      // The person's click on each ∞: the page may unload again, and the mark goes.
      try await ctx.env.ensureForeground(w)
      await E2EInput.click(at: NSPoint(x: markS.midX, y: markS.midY), in: w)
      try await ctx.waitUntil("S may unload", timeout: 3) { !side.keepLoaded && mark("S") == nil }
      let markA2 = try ctx.unwrap(mark("A"), "A's ∞")
      await E2EInput.click(at: NSPoint(x: markA2.midX, y: markA2.midY), in: w)
      try await ctx.waitUntil("A may unload", timeout: 3) { !a.keepLoaded && mark("A") == nil }
    }
  }
}
