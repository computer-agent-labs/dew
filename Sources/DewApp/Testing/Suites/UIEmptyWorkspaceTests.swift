#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An empty workspace shows its "New Page" row and the day's background from its first frames,
/// not a row that appears 2 s later. Proof on the screen image: the row is drawn 0.4 s after the workspace shows, neither
/// the row / sidebar nor the background changes between 0.4 s and 2.8 s, and the background, up under the top bar, is
/// today's picture.
extension UISuites {
  func addEmptyWorkspaceTests(_ s: E2ESuite) {
    s.test("empty workspace: the New Page row and the gradient show at once", requires: [.shellDriver, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)   // off the sidebar
      _ = try await ctx.workspace(d, "Empty", tree: [])
      try await expectEmptyWorkspaceShowsAtOnce(ctx, app, w, since: Date())
    }

    // The picture is the day's (`NewPageBackdrop.pick`): a New Page left on screen moves on to the next day's when the
    // system says the day changed (midnight, a clock or time zone change, waking on a new day), and the frame follows.
    s.test("empty workspace: a New Page on screen moves on to the next day's picture, and the frame's color, when the day changes",
           requires: [.shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (pinned, scheme) = (NewPageLook.pinnedDate, app.colorScheme)
      defer {
        NewPageLook.pinnedDate = pinned
        app.colorScheme = scheme
      }
      func day(_ n: Int) -> Date? { Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: n, hour: 12)) }
      app.colorScheme = .light
      NewPageLook.pinnedDate = day(1)
      _ = try await ctx.workspace(d, "Empty", tree: [])
      // A theme change redraws a New Page already on screen with the pinned day; Magic: the frame takes the picture's colors.
      app.colorScheme = .magic
      try await ctx.waitUntil("the New Page shows", timeout: 5) {
        app.palette.showsWallpaper && E2EViewFrames.frame("content.newPageBackground", in: w) != nil
      }
      let content = try ctx.unwrap(w.contentView, "content view")
      @MainActor func newPages(_ view: NSView) -> [NewPage] { ((view as? NewPage).map { [$0] } ?? []) + view.subviews.flatMap(newPages) }
      @MainActor func shows(_ look: NewPageBackdrop.Look) -> Bool {
        guard let art = look.picture?.image else { return false }
        return newPages(content).contains { page in page.layer?.sublayers?.contains { ($0.contents as AnyObject?) === art } ?? false }
      }
      // The frame as Magic colors it for a picture: its average, or a neutral of it (`Palette.wallpaperFrame`).
      @MainActor func frame(_ look: NewPageBackdrop.Look) -> String {
        let palette = Palette(setting: .magic, systemIsDark: app.palette.systemIsDark, showsWallpaper: true)
        palette.apply(wallpaper: look.wallpaperColors, showsWallpaper: true)
        return palette.background.rgba(for: w.effectiveAppearance).hex
      }
      let first = NewPageLook.look(app.palette)
      try await ctx.waitUntil("the first day's picture shows", timeout: 5) { shows(first) }
      ctx.expect(app.palette.background.rgba(for: w.effectiveAppearance).hex == frame(first), "the frame has the first day's color")

      // The clock passes midnight: nothing on screen changes until the system says the day did.
      NewPageLook.pinnedDate = day(2)
      let next = NewPageLook.look(app.palette)
      ctx.expect(first.art != next.art, "the two days have different pictures", "\(first.art ?? "-") and \(next.art ?? "-")")
      NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
      try await ctx.waitUntil("the next day's picture shows", timeout: 2) { shows(next) }
      let color = app.palette.background.rgba(for: w.effectiveAppearance).hex
      ctx.log("frame \(frame(first)) -> \(color) (expected \(frame(next)))")
      ctx.expect(color == frame(next), "the frame has the next day's color", "\(color) vs \(frame(next))")
    }

    // The mark lies under the top bar's band: as the band goes and comes with focus mode, it glides with its card. It
    // jumped to its end when the band's height reached the page after the card's own move had begun.
    s.test("empty workspace: the carved mark glides as focus mode takes the top bar away and brings it back",
           requires: [.shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      guard AnimationPolicy.app.enabled, !Motion.reduceMotion else { try ctx.skip("animations are off: the mark doesn't move") }
      let restore = LagLayout.dock(app)
      ctx.onCleanup(restore)
      _ = try await ctx.workspace(d, "Empty", tree: [])
      let content = try ctx.unwrap(w.contentView, "content view")
      @MainActor func newPages(_ view: NSView) -> [NewPage] { ((view as? NewPage).map { [$0] } ?? []) + view.subviews.flatMap(newPages) }
      for page in ["empty workspace", "New Page"] {
        if page == "New Page" {
          await E2EInput.press("t", modifiers: .command, in: w)
          try await ctx.waitUntil("the New Page's search is up", timeout: 5) {
            newPages(content).contains { !$0.isHiddenOrHasHiddenAncestor && $0.searchHost?.isHidden == false }
          }
        }
        for on in [true, false] {
          await ctx.sleep(1.2)   // the last move is over
          let mark = try ctx.unwrap(newPages(content).first { !$0.isHiddenOrHasHiddenAncestor && !$0.e2eMark.isHidden }?.e2eMark,
                                    "\(page): the carved mark")
          let from = mark.position.y
          var shown: [CGFloat] = []
          app.setFocusMode(on)
          let start = Date()
          while Date().timeIntervalSince(start) < 1 {
            await ctx.sleep(0.008)
            shown.append((mark.presentation() ?? mark).position.y)
          }
          let to = mark.position.y
          let between = shown.filter { $0 > min(from, to) + 2 && $0 < max(from, to) - 2 }.count
          ctx.log("\(page), focus mode \(on ? "on" : "off"): mark \(from) -> \(to), \(between) of \(shown.count) samples on the way")
          ctx.expect(abs(to - from) > 10, "\(page): the band's height moves the mark", "\(from) -> \(to)")
          ctx.expect(between >= 3, "\(page): the mark glides there, it doesn't jump", "\(between) samples on the way")
        }
      }
    }
  }
}

/// Diagnostics (explicit only): the fresh profile's Home workspace right after launch.
final class UIEmptyWorkspaceProbes: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiprobe-empty", explicitOnly: true) { s in
      s.test("fresh profile: the empty Home workspace right after launch", timeout: 60, requires: [.shellDriver, .foreground, .captures]) { ctx in
        let (_, w) = try await ctx.shell()
        await ctx.pinnedSectionOn()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        ctx.log("workspace \(app.currentWorkspace?.displayTitle ?? "-") tabs \(app.currentWorkspace?.tabs.count ?? -1); process up \(String(format: "%.2f", Date().timeIntervalSince(E2EProcessStart.date))) s")
        try await expectEmptyWorkspaceShowsAtOnce(ctx, app, w, since: Date())
      }
    }]
  }
}

@MainActor
private func expectEmptyWorkspaceShowsAtOnce(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, since t0: Date) async throws {
  // (No hairline: Tidy and Clear have nothing to act on.)
  try await ctx.waitUntil("only the New Page row in the sidebar", timeout: 2) {
    app.dragController.tabList?.rows.map(\.debugID) == ["create.main"]
  }
  await ctx.sleep(max(0, 0.4 - Date().timeIntervalSince(t0)))
  ctx.expect(app.palette.showsWallpaper, "the new-page background is showing")
  let backdrop = try ctx.unwrap(E2EViewFrames.frame("content.newPageBackground", in: w), "new-page background frame")
  let list = try ctx.unwrap(app.dragController.tabList?.table, "tab list")
  let row = try ctx.unwrap(app.dragController.tabList?.rows.firstIndex { $0.debugID == "create.main" }, "New Page row")
  let rowRect = list.convert(list.rect(ofRow: row).intersection(list.visibleRect), to: nil)
  // The page background: a band across the content area, right of the sidebar.
  let band = NSRect(x: rowRect.maxX + 60, y: w.frame.height * 0.45, width: max(10, w.frame.width - rowRect.maxX - 120), height: 12)
  let early = try ctx.unwrap(ctx.capture(w, "empty-0.4s"), "capture at 0.4 s")
  let tEarly = Date().timeIntervalSince(t0)
  await ctx.sleep(max(0, 2.8 - Date().timeIntervalSince(t0)))
  let late = try ctx.unwrap(ctx.capture(w, "empty-2.8s"), "capture at 2.8 s")
  let height = w.frame.height, scale = CGFloat(early.width) / w.frame.width

  let rowEarly = E2ERegion(early, rowRect, windowHeight: height, scale: scale)
  let rowLate = E2ERegion(late, rowRect, windowHeight: height, scale: scale)
  let bandEarly = E2ERegion(early, band, windowHeight: height, scale: scale)
  let bandLate = E2ERegion(late, band, windowHeight: height, scale: scale)
  guard let rowEarly, let rowLate, let bandEarly, let bandLate else { throw E2EFailure(description: "could not read the capture regions") }
  let drawn = rowEarly.fractionDiffering(fromDominant: 24)
  let rowChanged = rowEarly.fractionDiffering(from: rowLate, by: 24)
  let bandChanged = bandEarly.fractionDiffering(from: bandLate, by: 24)
  ctx.log(String(format: "early capture at %.2f s; New Page row %@: %.1f%% ink at 0.4 s, %.1f%% changed by 2.8 s; background band %.1f%% changed; background %@",
                 tEarly, NSStringFromRect(rowRect), drawn * 100, rowChanged * 100, bandChanged * 100, bandEarly.dominant.description))
  ctx.metric("ui.empty_row_ink_early", drawn * 100, unit: "%")
  ctx.expect(drawn > 0.01, "the New Page row is drawn 0.4 s after the workspace shows", String(format: "%.2f%% ink", drawn * 100))
  ctx.expect(rowChanged < 0.005, "the sidebar row does not change after 0.4 s (no delayed fade-in, no late theme tint)", String(format: "%.2f%% changed", rowChanged * 100))
  ctx.expect(bandChanged < 0.005, "the page background does not change after 0.4 s", String(format: "%.2f%% changed", bandChanged * 100))

  // Today's background, in the middle of the page and up under the top bar (left of its controls). A picture is dots:
  // the spot's commonest color is one of the picture's dots inside the spot.
  let look = NewPageBackgroundView.look(app.palette)
  let spots = [("middle", NSRect(x: backdrop.midX - 10, y: backdrop.midY - 3, width: 20, height: 6)),
               ("under the top bar", NSRect(x: backdrop.minX + 24, y: backdrop.maxY - 12, width: 20, height: 6))]
  for (name, spot) in spots {
    let region = try ctx.unwrap(E2ERegion(late, spot, windowHeight: height, scale: scale), "\(name) region")
    var points: [CGPoint] = [CGPoint(x: spot.midX, y: spot.midY)]
    if look.art != nil {
      points = []
      for i in 0..<5 {
        for j in 0..<3 {
          let x: CGFloat = spot.minX + (CGFloat(i) + 0.5) * spot.width / 5
          let y: CGFloat = spot.minY + (CGFloat(j) + 0.5) * spot.height / 3
          points.append(CGPoint(x: x, y: y))
        }
      }
    }
    var expected: [E2ECapture.Pixel] = []
    for p in points {
      let c = look.color(at: CGPoint(x: p.x - backdrop.minX, y: backdrop.maxY - p.y), in: backdrop.size)
      expected.append(E2ECapture.Pixel(r: Int((c.r * 255).rounded()), g: Int((c.g * 255).rounded()), b: Int((c.b * 255).rounded())))
    }
    let tolerance = look.art == nil ? 12 : 16
    ctx.expect(expected.contains { region.dominant.close(to: $0, tolerance: tolerance) }, "the background shows \(name)",
               "\(region.dominant) vs \(expected) (\(NSStringFromRect(spot)) in \(NSStringFromRect(backdrop)))")
  }
}

