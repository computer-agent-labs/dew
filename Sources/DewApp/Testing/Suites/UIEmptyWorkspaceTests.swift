import AppKit
import DewCore

/// UI track: an empty workspace shows its "New Page" row and the day's wallpaper from its first frames,
/// not a dark gradient and a row that appears 2 s later.
/// Proof on the screen image: the row is drawn 0.4 s after the workspace shows, and neither the row / sidebar nor the
/// background changes between 0.4 s and 2.8 s.
extension UISuites {
  func addEmptyWorkspaceTests(_ s: E2ESuite) {
    s.test("empty workspace: the New Page row and the wallpaper show at once", requires: [.shellDriver, .foreground, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)   // off the sidebar
      _ = try await ctx.workspace(d, "Empty", tree: [])
      try await expectEmptyWorkspaceShowsAtOnce(ctx, app, w, since: Date())
    }
  }
}

/// Diagnostics (explicit only): the fresh profile's Home workspace right after launch.
final class UIEmptyWorkspaceProbes: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiprobe-empty", explicitOnly: true) { s in
      s.test("fresh profile: the empty Home workspace right after launch", timeout: 60, requires: [.shellDriver, .foreground, .captures]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        ctx.log("workspace \(app.currentWorkspace?.displayTitle ?? "-") tabs \(app.currentWorkspace?.tabs.count ?? -1); process up \(String(format: "%.2f", Date().timeIntervalSince(E2EProcessStart.date))) s")
        try await expectEmptyWorkspaceShowsAtOnce(ctx, app, w, since: Date())
      }
    }]
  }
}

/// Diagnostics (explicit only; perf follow-up): main-process footprint of the new-page wallpaper —
/// baseline with no new page on screen, an empty workspace shown, hidden, flipped 5×, released after
/// `WallpaperCache.releaseDelay`, shown again. Run with `--release --no-capture` (no in-process GPU in the main process).
final class UIWallpaperMemoryProbes: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiprobe-wallpaper-memory", explicitOnly: true) { s in
      s.test("wallpaper memory: empty workspace shown / hidden / flipped / released", timeout: 240, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        @MainActor func mainMB() -> Double { E2EProcess.snapshot().footprintByClass()["main"]?.mb ?? -1 }
        @MainActor func showsNewPage() -> Bool { app.dragController.tabList?.rows.map(\.debugID) == ["create.empty"] }
        // Launch state: the fresh profile's empty Home workspace, its wallpaper decoded at launch and on screen.
        try await ctx.waitUntil("launch wallpaper on screen", timeout: 5, poll: 0.05) { WallpaperCache.ready?.image != nil && WallpaperCache.ready?.colors != nil }
        await ctx.sleep(3)
        let launchShown = mainMB()
        ctx.metric("wallpaper.main_launch_home_shown_mb", launchShown, unit: "MB")
        ctx.log(String(format: "launch, empty Home with its wallpaper: main %.1f MB (process up %.1f s)", launchShown, Date().timeIntervalSince(E2EProcessStart.date)))
        let pages = try await ctx.workspace(d, "Pages", tree: [("a", [])])
        try await ctx.clickRow(d, w, pages["a"])
        _ = try await ctx.readyBrowser(d, w, pages["a"], fixtureReady: false)
        // A fresh E2E profile opens on the empty Home workspace (decoded at launch); wait until that image is released.
        try await ctx.waitUntil("launch wallpaper released", timeout: 45, poll: 0.5) { WallpaperCache.ready?.image == nil }
        await ctx.sleep(3)
        let base = mainMB()
        let empty = try await ctx.workspace(d, "Empty", tree: [])
        try await ctx.waitUntil("empty workspace shown", timeout: 3) { showsNewPage() }
        try await ctx.waitUntil("wallpaper decoded and coloured", timeout: 5, poll: 0.01) { WallpaperCache.ready?.image != nil && WallpaperCache.ready?.colors != nil }
        let shown0 = mainMB()
        await ctx.sleep(3)
        let shown3 = mainMB()
        await d.e2eSelectWorkspace(id: pages.ws)
        await ctx.sleep(3)
        let hidden3 = mainMB()
        for _ in 0..<5 {
          await d.e2eSelectWorkspace(id: empty.ws)
          await ctx.sleep(0.5)
          await d.e2eSelectWorkspace(id: pages.ws)
          await ctx.sleep(0.5)
        }
        await ctx.sleep(3)
        let flipped = mainMB()
        try await ctx.waitUntil("image released after the grace period", timeout: 45, poll: 0.5) { WallpaperCache.ready?.image == nil }
        await ctx.sleep(3)
        let released = mainMB()
        await d.e2eSelectWorkspace(id: empty.ws)
        try await ctx.waitUntil("decoded again", timeout: 5, poll: 0.01) { WallpaperCache.ready?.image != nil }
        await ctx.sleep(3)
        let again = mainMB()
        await d.e2eSelectWorkspace(id: pages.ws)
        let rows: [(String, Double)] = [("base", base), ("shown_0s", shown0), ("shown_3s", shown3), ("hidden_3s", hidden3), ("flipped_5x_3s", flipped),
                                        ("released_3s", released), ("shown_again_3s", again)]
        for (name, v) in rows { ctx.metric("wallpaper.main_\(name)_mb", v, unit: "MB") }
        ctx.log(rows.map { String(format: "%@ %.1f (%+.1f)", $0.0, $0.1, $0.1 - base) }.joined(separator: " · "))
        ctx.expect(shown3 - base <= 80, "showing an empty workspace adds ≤ 80 MB", String(format: "%+.1f MB", shown3 - base))
        ctx.expect(flipped - shown3 <= 10, "flipping it 5× doesn't grow", String(format: "%+.1f MB", flipped - shown3))
        ctx.expect(again - base <= 80, "showing it again after the release adds ≤ 80 MB", String(format: "%+.1f MB", again - base))
      }
    }]
  }
}

enum E2EProcessStart {
  /// Process start time (kinfo_proc), for "how long after launch" logs.
  static var date: Date {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
    let tv = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1e6)
  }
}

@MainActor
private func expectEmptyWorkspaceShowsAtOnce(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, since t0: Date) async throws {
  try await ctx.waitUntil("only the New Page row in the sidebar", timeout: 2) {
    app.dragController.tabList?.rows.map(\.debugID) == ["create.empty"]
  }
  await ctx.sleep(max(0, 0.4 - Date().timeIntervalSince(t0)))
  let hasWallpaper = !DailyWallpaper.candidates().isEmpty
  ctx.expect(!hasWallpaper || WallpaperCache.ready != nil, "the wallpaper is decoded 0.4 s after the workspace shows")
  ctx.expect(app.palette.showsWallpaper, "the new-page background is showing")
  let list = try ctx.unwrap(app.dragController.tabList?.table, "tab list")
  let row = try ctx.unwrap(app.dragController.tabList?.rows.firstIndex { $0.debugID == "create.empty" }, "New Page row")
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
  ctx.expect(bandChanged < 0.005, "the page background does not change after 0.4 s (no gradient → wallpaper swap)", String(format: "%.2f%% changed", bandChanged * 100))
}

/// RGBA pixels of a window-coordinates rect (bottom-left origin) cut out of a window capture.
struct E2ERegion {
  let pixels: [UInt8]
  let count: Int

  @MainActor
  init?(_ image: CGImage, _ rect: NSRect, windowHeight: CGFloat, scale: CGFloat) {
    let px = CGRect(x: rect.minX * scale, y: (windowHeight - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale).integral
      .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard !px.isEmpty, let crop = image.cropping(to: px), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let width = Int(px.width), height = Int(px.height)
    var buf = [UInt8](repeating: 0, count: width * height * 4)
    let drawnOK = buf.withUnsafeMutableBytes { raw -> Bool in
      guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawnOK else { return nil }
    pixels = buf
    count = width * height
  }

  private func pixel(_ i: Int) -> E2ECapture.Pixel {
    E2ECapture.Pixel(r: Int(pixels[i * 4]), g: Int(pixels[i * 4 + 1]), b: Int(pixels[i * 4 + 2]), a: Int(pixels[i * 4 + 3]))
  }

  /// The most common colour (quantised to 8 levels per channel), i.e. the background.
  var dominant: E2ECapture.Pixel {
    var counts: [Int: Int] = [:]
    for i in 0..<count { counts[(Int(pixels[i * 4]) >> 3) << 10 | (Int(pixels[i * 4 + 1]) >> 3) << 5 | Int(pixels[i * 4 + 2]) >> 3, default: 0] += 1 }
    let key = counts.max { $0.value < $1.value }?.key ?? 0
    return E2ECapture.Pixel(r: (key >> 10 & 31) << 3 | 4, g: (key >> 5 & 31) << 3 | 4, b: (key & 31) << 3 | 4)
  }

  /// Share of pixels differing from the dominant colour by more than `tolerance` in some channel.
  func fractionDiffering(fromDominant tolerance: Int) -> Double {
    let bg = dominant
    return Double((0..<count).filter { !pixel($0).close(to: bg, tolerance: tolerance) }.count) / Double(max(count, 1))
  }

  /// Share of pixels differing from the same pixel of `other` (same size) by more than `tolerance`.
  func fractionDiffering(from other: E2ERegion, by tolerance: Int) -> Double {
    guard other.count == count else { return 1 }
    return Double((0..<count).filter { !pixel($0).close(to: other.pixel($0), tolerance: tolerance) }.count) / Double(max(count, 1))
  }
}
