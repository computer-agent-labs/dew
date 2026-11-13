import AppKit
import DewCore

/// UI track: an empty workspace shows its "New Page" row and the day's gradient from its first frames,
/// not a row that appears 2 s later. Proof on the screen image: the row is drawn 0.4 s after the workspace shows, neither
/// the row / sidebar nor the background changes between 0.4 s and 2.8 s, and the background, up under the top bar, is
/// today's gradient.
extension UISuites {
  func addEmptyWorkspaceTests(_ s: E2ESuite) {
    s.test("empty workspace: the New Page row and the gradient show at once", requires: [.shellDriver, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.lockedSectionOn()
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
        await ctx.lockedSectionOn()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        ctx.log("workspace \(app.currentWorkspace?.displayTitle ?? "-") tabs \(app.currentWorkspace?.tabs.count ?? -1); process up \(String(format: "%.2f", Date().timeIntervalSince(E2EProcessStart.date))) s")
        try await expectEmptyWorkspaceShowsAtOnce(ctx, app, w, since: Date())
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

  // Today's gradient, in the middle of the page and up under the top bar (left of its controls).
  let look = NewPageBackgroundView.look(app.palette)
  let spots = [("middle", NSRect(x: backdrop.midX - 10, y: backdrop.midY - 3, width: 20, height: 6)),
               ("under the top bar", NSRect(x: backdrop.minX + 24, y: backdrop.maxY - 12, width: 20, height: 6))]
  for (name, spot) in spots {
    let region = try ctx.unwrap(E2ERegion(late, spot, windowHeight: height, scale: scale), "\(name) region")
    let c = look.color(at: CGPoint(x: spot.midX - backdrop.minX, y: backdrop.maxY - spot.midY), in: backdrop.size)
    let expected = E2ECapture.Pixel(r: Int((c.r * 255).rounded()), g: Int((c.g * 255).rounded()), b: Int((c.b * 255).rounded()))
    ctx.expect(region.dominant.close(to: expected, tolerance: 12), "the gradient shows \(name)",
               "\(region.dominant) vs \(expected) (\(NSStringFromRect(spot)) in \(NSStringFromRect(backdrop)))")
  }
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
