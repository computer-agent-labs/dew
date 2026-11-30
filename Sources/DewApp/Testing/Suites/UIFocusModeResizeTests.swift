#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Gaps { var worst: CGFloat = 0; var samples = 0 }

private struct Turn { let t: TimeInterval; let moving: Bool; let cursorRects: Bool; let layouts: Int }

private final class Turns { var all: [Turn] = []; var toast = NSRect.null }

/// Found: leaving focus mode flickered the right side, shrank the page and resized it back. The page's container
/// animated (sidebar docking back, top bar docking) every display frame, while the page inside was framed once for the
/// final layout. Sampled every run-loop turn: the page must cover its container throughout.
extension UISuites {
  func addFocusModeResizeTests(_ s: E2ESuite) {
    s.test("focus mode: leaving it, the page follows its card on every frame (no blank strip)",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Focus", tree: [("t", [])], urls: [try ctx.fixture("/theme/none.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      let sidebarWasShown = app.layout.showLeftPanel
      app.setFocusMode(true)
      await ctx.sleep(1.2)
      let container = try ctx.unwrap(browser.view.superview, "page container")

      let gaps = Gaps()
      let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
        MainActor.assumeIsolated {
          // A blank strip = container area right of / below the page (the page may extend past the top / left).
          let right = container.bounds.width - browser.view.frame.maxX
          let bottom = container.bounds.height - browser.view.frame.maxY
          gaps.worst = max(gaps.worst, right, bottom)
          gaps.samples += 1
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      app.setFocusMode(false)
      await ctx.sleep(1.5)
      CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
      ctx.log(String(format: "%d samples, largest blank strip %.1f pt (sidebar shown before: %@)", gaps.samples, gaps.worst, sidebarWasShown ? "yes" : "no"))
      ctx.expect(gaps.samples > 10, "sampled through the animation", "\(gaps.samples)")
      ctx.expect(gaps.worst <= 0.5, "the page covers its card on every frame while leaving focus mode", String(format: "%.1f pt", gaps.worst))
    }

    // The shell counts as moving (`MainWindow.isShellMoving`: the cursor-rect, drag-region and engine-window holds, and
    // shell-perf's settle) until the motion's last frame, not long after: each F press logs when the window last changed
    // on screen (captures as the window server has them, 24 × 24 cells), the root's last layout, when the shell stopped
    // moving and when the cursor rects came back. `DEW_FOCUS_SETTLE_OLD=1` (the old 1.4 s guess) only logs.
    // The press posts a toast ("Focus mode activated" / "Left Focus mode"): its stack comes up from the bottom on a bouncy
    // spring of its own (damping 0.55) whose last wobble can reach the screen after the shell has stopped (2 of 8 presses
    // on a run). That is the toast's motion, not the shell's (ui/toast* test it), so "nothing changes once the shell has
    // stopped" leaves out the cells under the toast's travel: its cards' frames as they moved, the clip's margin, their
    // shadows and the overshoot around them, down to the window's bottom edge. Every other cell stays strict.
    // Recorded with ScreenCaptureKit's window stream: the frames the window server shows. A window image
    // (`E2EScreenSampler`) has the window as of its last commit, and the AppKit app moves the shell on Core Animation from
    // one layout, so window images saw it jump at the press and the screen's "last change" came far too early.
    s.test("focus mode: the shell stops moving with its last frame on F presses", timeout: 120,
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission (the window stream needs it)") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let main = try ctx.unwrap(w as? MainWindow, "main window")
      guard AnimationPolicy.app.enabled else { try ctx.skip("animations are off: focus mode doesn't move") }
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let restore = LagLayout.dock(app)
      defer { restore() }
      let page = try await LagPage.red(ctx, d, w, "Settle")
      // The pointer rests on the page (cursor rects only matter under it), without a mouse event.
      if let top = NSScreen.screens.first?.frame.maxY {
        let p = w.convertPoint(toScreen: page.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil))
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: top - p.y))
        CGAssociateMouseAndMouseCursorPosition(1)
      }
      let key = env.shortcuts.shortcuts(for: .focusMode).first
      ctx.log(key == nil ? "no focus-mode key in this mapping: the command runs directly" : "F press: the focus-mode shortcut")
      let old = MainWindow.focusSettlesOld
      ctx.log(old ? "arm: old (DEW_FOCUS_SETTLE_OLD=1, 1.4 s guess)" : "arm: new (motion's end + its layouts)")

      let grid = 24
      var afterScreen: [Double] = [], late: [Double] = []
      for i in 0..<8 {
        try await ctx.waitUntil("press \(i): the shell is still", timeout: 5) { !main.isShellMoving }
        _ = await ctx.poll(timeout: 5) { app.toasts.visibleToasts.isEmpty }
        await ctx.sleep(0.6)
        let wasOn = app.focus.focusMode
        let content = try ctx.unwrap(w.contentView, "content view")
        let region = content.convert(content.bounds, to: nil)
        let stream = try await E2EWindowStream.start(w, maxFrames: 400)
        // Stopped however the test ends (a failed step mustn't leave it recording into later tests).
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("press \(i): the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
        let turns = Turns()
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
          MainActor.assumeIsolated {
            turns.all.append(Turn(t: ProcessInfo.processInfo.systemUptime, moving: main.isShellMoving,
                                  cursorRects: w.areCursorRectsEnabled, layouts: SidebarCellCounters.rootLayouts))
            // Where the toast's cards are this turn (wherever their layer is), so the mask covers their whole travel.
            for toast in app.toasts.visibleToasts {
              if let card = E2EViewFrames.frame("toast.\(toast.id)", in: w) { turns.toast = turns.toast.union(card) }
            }
          }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        await ctx.sleep(0.15)   // a still baseline
        let t0 = ProcessInfo.processInfo.systemUptime
        if let key { LagInput.pressNow(key, in: w) } else { env.run(.focusMode) }
        await ctx.sleep(2.3)
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        // The content's cells in each frame the window server showed (it sends one only when the window changes); frames
        // ScreenCaptureKit scaled down to fit map differently and are left out.
        let shotRect = NSRect(origin: .zero, size: w.frame.size)
        let samples = await stream.stop().filter { $0.contentScale == 1 }
          .compactMap { E2EScreenSampler.sample(of: $0.image, part: region, of: shotRect, at: $0.time, grid: grid) }
        ctx.expect(app.focus.focusMode != wasOn, "press \(i): focus mode toggled")

        // The toast's travel: its cards' frames, outset by the clip's margin and the 20 pt shadow beside and above them
        // (plus the spring's ~12 pt overshoot above), down to the window's bottom edge where it comes in from.
        var toastMask: Set<Int> = []
        if !turns.toast.isNull {
          let side: CGFloat = 40   // `ToastStack.clipMargin` (20) + the stack's 20 pt shadow
          let r = turns.toast
          let travel = NSRect(x: r.minX - side, y: region.minY, width: r.width + 2 * side, height: r.maxY + side + 16 - region.minY)
          toastMask = E2EScreenSampler.cells(touching: travel, of: region, grid: grid)
        }
        var changes: [Double] = [], shellChanges: [Double] = []
        for (a, b) in zip(samples, samples.dropFirst()) where b.time > t0 && b.cellDistance(to: a) >= 2 {
          changes.append((b.time - t0) * 1000)
          if b.cellDistance(to: a, skipping: toastMask) >= 2 { shellChanges.append((b.time - t0) * 1000) }
        }
        let all = turns.all
        var lastLayout: Double?, movingEnd: Double?, cursorBack: Double?
        var sawMoving = false, sawRectsOff = false
        for (a, b) in zip(all, all.dropFirst()) where b.t > t0 {
          let ms = (b.t - t0) * 1000
          if b.layouts != a.layouts { lastLayout = ms }
          if b.moving { sawMoving = true } else if sawMoving, movingEnd == nil { movingEnd = ms }
          if !b.cursorRects { sawRectsOff = true } else if sawRectsOff, cursorBack == nil { cursorBack = ms }
        }
        let f = { (v: Double?) in v.map { String(format: "%.0f", $0) } ?? "—" }
        let after = changes.filter { $0 > 450 }.prefix(12).map { String(format: "%.0f", $0) }.joined(separator: " ")
        ctx.log("press \(i) (\(wasOn ? "off" : "on")): screen last changed \(f(changes.last)) ms (\(changes.count) of \(samples.count) captures changed; after 450 ms: \(after.isEmpty ? "none" : after)), outside the toast \(f(shellChanges.last)) ms (\(toastMask.count) of \(grid * grid) cells under the toast), last root layout \(f(lastLayout)) ms, shell moving until \(f(movingEnd)) ms, cursor rects back \(f(cursorBack)) ms, \(all.count) turns")
        ctx.expect(movingEnd != nil, "press \(i): the shell moved and stopped within 2.3 s")
        // The stream sends a frame when the window changes: several while the shell moves, or "nothing changes once it has
        // stopped" would hold on a recording of only its two ends.
        let during = movingEnd.map { end in samples.filter { $0.time > t0 && ($0.time - t0) * 1000 < end }.count } ?? 0
        ctx.expect(during >= 5, "press \(i): the screen was recorded while the shell moved", "\(during) frames before it stopped")
        if let end = movingEnd, let last = changes.last { afterScreen.append(end - last) }
        if let end = movingEnd, let last = shellChanges.last, last > end + 50 { late.append(last - end) }
      }
      let median = afterScreen.isEmpty ? .infinity : afterScreen.sorted()[afterScreen.count / 2]
      ctx.log(String(format: "shell stopped moving a median %.0f ms after the screen's last change (n=%d); the screen outside the toast changed after it stopped on %d presses",
                     median, afterScreen.count, late.count))
      ctx.metric("focus.settle.moving_after_screen_ms", samples: afterScreen)
      if !old {
        // The root still lays out until ~1.0 s in, likely the toast's bouncy spring (`ToastStackView`, damping 0.55),
        // whose last wobble the 24 × 24 cells mostly don't see (and the late check leaves out when they do), and the
        // shell rightly moves through it: 304 ms median on a test Mac (235-435), 732 ms with the old guess.
        ctx.expect(median <= 450, "the shell stops moving within 0.45 s of the screen's last change", String(format: "%.0f ms", median))
        ctx.expect(late.isEmpty, "nothing on screen outside the toast changes once the shell has stopped moving", late.map { String(format: "%.0f ms", $0) }.joined(separator: ", "))
      }
    }
  }
}
