#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The main window's toast stack is drawn in a layer of its own
/// (`ToastLayer`), so a toast posted, dismissed or updated doesn't lay out the whole shell, and a download's toast
/// takes at most 4 progress updates a second. The layer takes clicks only on a card (its Undo works) and lets a click
/// beside one through to the page. `DEW_TOASTS_IN_ROOT=1` (or `DEW_SWITCH_SYNC_SAME_TURN=1` / `DEW_SIDE_PAGE_DEBOUNCE=1`,
/// the ladder) keeps the stack in the root: the root then lays out on the download's ticks, and its count is higher.
/// Counters are a provisional diagnostic, never a score.
extension UISuites {
  func addToastLayerTests(_ s: E2ESuite) {
    // The layers over a page keep the real pointer from it. The app draws its command layer and its toast layer inside
    // its root view, where Chromium's own hit test finds them (the engine asks layers marked `dew.layerOverContent`
    // beside the content view first, DewBrowser.mm's `HitOverContentView`). With HID moves (routed as a person's): the
    // page hears the pointer before, none of its moves under Lazy Search's backdrop or on a toast card, and has it back
    // after.
    s.test("layers over a page: under Lazy Search's backdrop and on a toast card the page hears none of the real pointer's moves, and has them back after",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let ids = try await ctx.workspace(d, "Over a page", tree: [("u", [])], urls: [try ctx.fixture("/cursor/under-card.html")])
      let tabID = try ctx.unwrap(ids["u"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      try await ctx.env.ensureForeground(w)
      try await self.waitViewAtRest(ctx, "window settled") { browser.view }
      let source = CGEventSource(stateID: .hidSystemState)
      /// The real pointer to `point` (the window's) in small steps, as a person's hand moves it.
      @MainActor func hid(to point: NSPoint) async {
        let target = w.convertPoint(toScreen: point), start = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let n = max(1, Int((hypot(target.x - start.x, target.y - start.y) / 6).rounded(.up)))
        for i in 1...n {
          let t = CGFloat(i) / CGFloat(n)
          let p = CGPoint(x: start.x + (target.x - start.x) * t, y: top - (start.y + (target.y - start.y) * t))
          E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
          try? await Task.sleep(nanoseconds: 8_000_000)
        }
        await ctx.sleep(0.35)
      }
      @MainActor func moves() async -> Int { (try? await ctx.js(browser, "window.__moves"))?.int ?? -1 }
      let pageRect = browser.view.convert(browser.view.bounds, to: nil)
      let a = NSPoint(x: pageRect.minX + pageRect.width * 0.35, y: pageRect.minY + pageRect.height * 0.45)
      let b = NSPoint(x: pageRect.minX + pageRect.width * 0.55, y: pageRect.minY + pageRect.height * 0.55)

      await hid(to: a)
      let start = await moves()
      await hid(to: b)
      let free = await moves()
      ctx.expect(free > start, "the page hears the pointer's moves before", "\(start) → \(free)")

      // Under Lazy Search's backdrop.
      env.presentLazySearch()
      ctx.onCleanup { env.modals.dismiss() }
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { app.commandSystem?.currentLazySearchModel != nil }
      try await self.windowAtRest(ctx, "Lazy Search settled", in: w)
      let under = await moves()
      await hid(to: a)
      await hid(to: b)
      let underAfter = await moves()
      ctx.expect(underAfter == under, "the page under the backdrop hears none of the moves", "\(under) → \(underAfter)")
      env.modals.dismiss()
      try await ctx.waitUntil("Lazy Search closed", timeout: 3) { app.commandSystem?.currentLazySearchModel == nil }
      try await self.windowAtRest(ctx, "Lazy Search closed", in: w)
      let closed = await moves()
      await hid(to: a)
      let back = await moves()
      ctx.expect(back > closed, "the page hears the moves again once it closed", "\(closed) → \(back)")

      // On a toast card over the page.
      let toastID = "e2e.layersOverPage"
      _ = app.toasts.post(Toast(id: toastID, title: "E2E toast", text: "Over the page", sticky: true))
      ctx.onCleanup { app.toasts.dismiss(id: toastID) }
      try await ctx.waitUntil("the toast is on screen", timeout: 3) { E2EViewFrames.frame("toast.\(toastID)", in: w) != nil }
      let card = try await ctx.waitUntilSteady("the toast settled") { E2EViewFrames.frame("toast.\(toastID)", in: w) }
      try await ctx.waitUntilStill("the toast slide-in settled") { Self.toastStack(in: w) ?? w.contentView }
      ctx.expect(pageRect.contains(NSPoint(x: card.midX, y: card.midY)), "the card lies over the page", "card \(card), page \(pageRect)")
      await hid(to: NSPoint(x: card.minX + card.width * 0.3, y: card.midY))
      let onCard = await moves()
      await hid(to: NSPoint(x: card.minX + card.width * 0.7, y: card.midY))
      let onCardAfter = await moves()
      ctx.expect(onCardAfter == onCard, "the page under the card hears none of the moves on it", "\(onCard) → \(onCardAfter)")
      app.toasts.dismiss(id: toastID)
    }

    s.test("toasts: in their own layer, Undo works, a click beside a toast reaches the page, and a download's ticks don't lay out the root",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let inRoot = AppState.toastsInRoot
      if inRoot { ctx.log("DEW_TOASTS_IN_ROOT=1 (or a later switch of the ladder): the stack is in the root, every tick is written") }
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      @MainActor func stack() -> Toasts? { Self.toastStack(in: w) }

      let t = try await ctx.workspace(d, "Toast layer", tree: [("page", []), ("gone", [])])
      try await ctx.clickRow(d, w, t["page"])
      let countDowns = "(() => { window.__downs = 0; document.addEventListener('mousedown', () => window.__downs++, true); return true })()"
      var counted = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      _ = try await ctx.js(counted, countDowns)
      @MainActor func downs() async -> Int { Int((try? await ctx.js(counted, "String(window.__downs)"))?.string ?? "") ?? -1 }

      // A toast with Undo: removing a page. Its Undo, clicked in the pill's middle, brings the page back.
      let gone = try ctx.unwrap(UUID(uuidString: t["gone"]).flatMap(app.findTab), "the page to remove")
      app.actions.removeTab(gone)
      try await ctx.waitUntil("the Undo toast shows", timeout: 3) {
        E2EViewFrames.frame("toast.action", in: w) != nil && app.toasts.visibleToasts.contains { $0.action?.title == "Undo" }
      }
      // Held: it would go by itself 1.5 s after it came, about when the click below lands if the hover doesn't register.
      let held = app.toasts.toasts.filter { $0.title == BrowserActions.markedAsDoneTitle }.map(\.id)
      for id in held { app.toasts.update(id: id) { $0.sticky = true } }
      ctx.onCleanup { for id in held { app.toasts.dismiss(id: id) } }
      // Look up the toast layer after the first toast posts (overlay layers install lazily on demand).
      let host = ToastHostingView.find(in: content.superview ?? content)
      ctx.expect(inRoot ? host == nil : host != nil, inRoot ? "no toast layer: the stack is in the root" : "the toast stack has its own layer")
      if let host { ctx.expect(!host.hitArea.rects.isEmpty, "the layer knows where its card is") }
      var pill = try ctx.unwrap(E2EViewFrames.frame("toast.action", in: w), "the Undo pill")
      await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: w)
      // The posted hover does not register as the stack's hover in front runs on a test Mac, with this layer or with the
      // toasts in the root (DEW_TOASTS_IN_ROOT=1) alike, so it is logged here, not required: pausing on hover is not what
      // this layer changes.
      // Short to keep the run quick (the toast is held above, so the click can't come after it went).
      let paused = await ctx.poll(timeout: 0.6) { app.toasts.isHovered }
      ctx.log("hovering the card paused the stack: \(paused)")
      try await ctx.waitUntilStill("the fan-out settles", stack)
      pill = try await ctx.waitUntilSteady("Undo at rest") { E2EViewFrames.frame("toast.action", in: w) }
      ctx.capture(w, "toast-layer-undo")
      await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: w)
      try await ctx.waitUntil("Undo brings the page back", timeout: 3) {
        !gone.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(gone) ?? false)
      }
      // Undo shows the page it brought back (the undo ends with goToTab), so a click beside a card lands on that page:
      // count mouse-downs on the page shown now.
      if let shown = d.e2eActiveTabID(), shown != t["page"] {
        counted = try await ctx.readyBrowser(d, w, shown, fixtureReady: false)
        _ = try await ctx.js(counted, countDowns)
      }

      // A click beside a card, inside the stack's transparent margin, reaches the page under it.
      let stickyID = "e2e.toastLayer.beside"
      _ = app.toasts.post(Toast(id: stickyID, title: "E2E toast", text: "Click beside me", sticky: true))
      defer { app.toasts.dismiss(id: stickyID) }
      try await ctx.waitUntil("the toast is on screen", timeout: 3) { E2EViewFrames.frame("toast.\(stickyID)", in: w) != nil }
      let card = try await ctx.waitUntilSteady("the slide-in settles") { E2EViewFrames.frame("toast.\(stickyID)", in: w) }
      try await ctx.waitUntilStill("the slide-in settles", stack)
      let beside = NSPoint(x: card.maxX + 10, y: card.midY)
      let before = await downs()
      await E2EInput.hover(to: beside, in: w)
      await E2EInput.click(at: beside, in: w)
      let reached = await ctx.poll(timeout: 2) { await downs() == before + 1 }
      let after = await downs()
      ctx.expect(reached, "a click 10 pt beside the card reaches the page", "page mouse-downs \(before) → \(after)")
      ctx.expect(app.toasts.visibleToasts.contains { $0.id == stickyID }, "and leaves the toast alone")
      app.toasts.dismiss(id: stickyID)

      // Hover is limited to the cards and "Clear all" too: hovered for 0.4 s, the stack fans out and shows "Clear all",
      // which a click clears the stack with. With the pointer parked in the gap between the fanned-out cards and in the
      // one under "Clear all", whether the stack stays hovered is logged, not checked: in the root the stack is
      // hit-tested by its content too, so the gaps may not hover there either. Compare with a DEW_TOASTS_IN_ROOT=1 run.
      // The fan-out and Clear all need the posted hover to register as the stack's hover; when it did not (above), they
      // are skipped and logged, not failed.
      if paused {
        let olderID = "e2e.toastLayer.older", newerID = "e2e.toastLayer.newer"
        _ = app.toasts.post(Toast(id: olderID, title: "E2E older", text: "One", sticky: true))
        _ = app.toasts.post(Toast(id: newerID, title: "E2E newer", text: "Two", sticky: true))
        defer { app.toasts.dismiss(id: olderID); app.toasts.dismiss(id: newerID) }
        try await ctx.waitUntil("both toasts are on screen", timeout: 3) {
          E2EViewFrames.frame("toast.\(olderID)", in: w) != nil && E2EViewFrames.frame("toast.\(newerID)", in: w) != nil
        }
        let newer = try await ctx.waitUntilSteady("the slide-in settles") { E2EViewFrames.frame("toast.\(newerID)", in: w) }
        try await ctx.waitUntilStill("the slide-in settles", stack)
        await E2EInput.hover(to: NSPoint(x: newer.midX, y: newer.midY), in: w)
        try await ctx.waitUntil("hovering a card shows Clear all", timeout: 2) { app.toasts.isHovered && app.toasts.showsClearAll }
        try await ctx.waitUntilStill("the fan-out settles", stack)
        let clearAll = try await ctx.waitUntilSteady("Clear all settled") { E2EViewFrames.frame("toastStack.clearAll", in: w) }
        let fanned = try ctx.unwrap(E2EViewFrames.frame("toast.\(newerID)", in: w), "the newer card, fanned out")
        let older = try ctx.unwrap(E2EViewFrames.frame("toast.\(olderID)", in: w), "the older card")
        // Window coordinates, y up: the older card is above the newer one, "Clear all" above both.
        for (name, low, high) in [("between the cards", fanned.maxY, older.minY), ("under Clear all", older.maxY, clearAll.minY)] {
          guard high - low >= 2 else { ctx.log("toast gap \(name): \(String(format: "%.1f", high - low)) pt, not parked in"); continue }
          await E2EInput.hover(to: NSPoint(x: clearAll.midX, y: (low + high) / 2), in: w)
          await ctx.sleep(0.15)
          ctx.log("toast gap \(name) (\(String(format: "%.1f", high - low)) pt, \(inRoot ? "in the root" : "own layer")): hovered \(app.toasts.isHovered), Clear all \(app.toasts.showsClearAll)")
          await E2EInput.hover(to: NSPoint(x: fanned.midX, y: fanned.midY), in: w)
          try await ctx.waitUntil("back on the card, the stack is hovered with Clear all", timeout: 2) { app.toasts.isHovered && app.toasts.showsClearAll }
          try await ctx.waitUntilStill("fanned out again", stack)
        }
        await E2EInput.hover(to: NSPoint(x: clearAll.midX, y: clearAll.midY), in: w)
        await ctx.sleep(0.1)
        ctx.expect(app.toasts.showsClearAll, "Clear all stays with the pointer on it")
        await E2EInput.click(at: NSPoint(x: clearAll.midX, y: clearAll.midY), in: w)
        try await ctx.waitUntil("Clear all clears the stack", timeout: 2) { app.toasts.toasts.isEmpty }
      } else {
        ctx.log("posted hover did not register: fan-out, gap and Clear all checks skipped in this run")
      }

      let parked = NSPoint(x: content.bounds.midX, y: content.bounds.maxY - 120)   // away from the stack and the sidebar
      await E2EInput.hover(to: parked, in: w)
      try await ctx.waitUntil("the stack is no longer hovered once the pointer leaves it", timeout: 2) { !app.toasts.isHovered }
      try await ctx.waitUntilStill("the stack's un-hover settles") { stack() ?? w.contentView }
      let ticks = 120

      // A toast's progress written 60 times a second for 2 s (what a download's toast took before the 4-a-second cap):
      // in its own layer the root doesn't lay out for it; in the root it does, so the count there is higher.
      let barID = "e2e.toastLayer.progress"
      _ = app.toasts.post(Toast(id: barID, title: "E2E progress", text: "ticks", sticky: true, progress: 0))
      defer { app.toasts.dismiss(id: barID) }
      try await ctx.waitUntil("the progress toast shows", timeout: 3) { E2EViewFrames.frame("toast.\(barID)", in: w) != nil }
      try await ctx.waitUntilStill("its slide-in settles") { stack() ?? w.contentView }   // (its bar keeps moving)
      let (roots, hosts) = (SidebarCellCounters.rootLayouts, ToastHostingView.layouts)
      for tick in 1...ticks {
        app.toasts.update(id: barID) { $0.progress = Double(tick) / Double(ticks) }
        await ctx.sleep(1.0 / 60)
      }
      let (rootLayouts, hostLayouts) = (SidebarCellCounters.rootLayouts - roots, ToastHostingView.layouts - hosts)
      ctx.metric("toast_layer.progress_2s.root_layouts", Double(rootLayouts), unit: "count")
      ctx.metric("toast_layer.progress_2s.layer_layouts", Double(hostLayouts), unit: "count")
      ctx.log("toast progress (\(inRoot ? "in the root" : "own layer")): \(ticks) updates, \(rootLayouts) root layouts, \(hostLayouts) layer layouts")
      if inRoot {
        ctx.expect(rootLayouts >= 20, "in the root the toast's updates lay out the root (higher than in the own-layer arm)",
                   "\(rootLayouts) root layouts")
      } else {
        ctx.expect(rootLayouts <= 3, "the toast's updates don't lay out the root", "\(rootLayouts) root layouts in 2 s")
        ctx.expect(hostLayouts >= 1, "the toast layer does", "\(hostLayouts) layer layouts")
      }
      app.toasts.dismiss(id: barID)
      try await ctx.waitUntil("the progress toast leaves", timeout: 3) {
        app.toasts.visibleToasts.isEmpty && E2EViewFrames.frame("toast.\(barID)", in: w) == nil
      }
      try await ctx.waitUntilStill("the progress toast slid out") { stack() ?? w.contentView }

      // A download's engine ticks, 60 a second for 2 s: its toast takes at most 4 a second (one more for the leading
      // write). The root's count is logged only: the top bar's downloads glyph, when shown, follows every tick itself.
      let download = TickingDownload()
      app.effects.downloadStarted(download)
      let toastID = "download.\(download.id)"
      defer { app.toasts.dismiss(id: toastID); app.toasts.dismiss(id: toastID + ".done") }
      try await ctx.waitUntil("the download's toast shows", timeout: 3) { E2EViewFrames.frame("toast.\(toastID)", in: w) != nil }
      try await ctx.waitUntilStill("its slide-in settles") { stack() ?? w.contentView }   // (its bar keeps moving)
      let (downloadRoots, writes) = (SidebarCellCounters.rootLayouts, AppEffects.downloadToastWrites)
      let started = ContinuousClock.now
      for _ in 0..<ticks {
        download.receivedBytes += download.totalBytes / Int64(ticks + 20)
        app.effects.downloadUpdated(download)
        await ctx.sleep(1.0 / 60)
      }
      let elapsed = ContinuousClock.now - started
      let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
      let (progressWrites, downloadRootLayouts) =
        (AppEffects.downloadToastWrites - writes, SidebarCellCounters.rootLayouts - downloadRoots)
      ctx.metric("toast_layer.download_2s.progress_writes", Double(progressWrites), unit: "count")
      ctx.metric("toast_layer.download_2s.root_layouts", Double(downloadRootLayouts), unit: "count")
      ctx.log("download ticks: \(ticks) in \(String(format: "%.2f", seconds)) s, \(progressWrites) toast writes, \(downloadRootLayouts) root layouts")
      if inRoot {
        ctx.expectEqual(progressWrites, ticks, "in the root every tick is written, as before")
      } else {
        let cap = Int((seconds * 4).rounded(.up)) + 1
        ctx.expect(progressWrites <= cap, "at most 4 progress writes a second", "\(progressWrites) writes in \(String(format: "%.2f", seconds)) s (cap \(cap))")
        ctx.expect(progressWrites >= 4, "and the toast still moves", "\(progressWrites) writes")
      }
      // The trailing write shows the progress as it is at the end.
      let expected = Double(download.receivedBytes) / Double(download.totalBytes)
      let settled = await ctx.poll(timeout: 1) {
        abs((app.toasts.toasts.first { $0.id == toastID }?.progress ?? -1) - expected) < 0.0001
      }
      ctx.expect(settled, "the toast settles on the download's last progress")

      // Completion goes through at once.
      download.state = .completed
      app.effects.downloadUpdated(download)
      ctx.expect(!app.toasts.toasts.contains { $0.id == toastID }, "the progress toast leaves on completion")
      ctx.expect(app.toasts.toasts.contains { $0.id == toastID + ".done" }, "and Download complete! shows")
      ctx.capture(w, "toast-layer-download-done")
      app.downloads.clearInactive()   // the finished test download leaves the downloads list (and the top bar's glyph)
    }
  }

  /// The window's toast stack view (in its own overlay layer, or inside the root view).
  @MainActor static func toastStack(in window: NSWindow) -> Toasts? {
    if let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) {
      return host.stack
    }
    return window.contentView.flatMap { firstDescendant(of: Toasts.self, in: $0) }
  }
}

/// A download the test moves along itself (no file, no page).
@MainActor
private final class TickingDownload: DownloadItem {
  let id = Int.random(in: 1_000_000...9_000_000)
  let url: URL? = URL(string: "https://example.com/e2e-ticks.bin")
  let suggestedFilename = "e2e-ticks.bin"
  let destination: URL? = nil
  var receivedBytes: Int64 = 0
  let totalBytes: Int64 = 100_000_000
  var state: DownloadState = .inProgress
  let mimeType = "application/octet-stream"
  let originatingBrowser: BrowserID? = nil
  let danger: DownloadDanger = .none
  func cancel() { state = .cancelled }
  func pause() {}
  func resume() {}
  func keepDangerous() -> Bool { false }
}
