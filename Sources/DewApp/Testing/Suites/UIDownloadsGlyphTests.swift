#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The top bar's downloads glyph takes its progress at
/// most 4 times a second (`DownloadsModel.glyphProgress`), so a running download doesn't lay out the window's root on
/// every engine tick; it still settles on the last progress, and a finished download leaves the bar at once.
/// `DEW_DOWNLOADS_GLYPH_EVERY_TICK=1` reads every tick: its glyph and root counts are the other arm's.
/// Counters are a provisional diagnostic, never a score; run in front, in both arms.
extension UISuites {
  func addDownloadsGlyphTests(_ s: E2ESuite) {
    s.test("downloads glyph: 2 s of 60 Hz download progress reach the top bar's glyph at most 4 times a second, and it shows the last one",
           timeout: 60, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let everyTick = DownloadsModel.glyphEveryTick
      if everyTick { ctx.log("DEW_DOWNLOADS_GLYPH_EVERY_TICK=1: the glyph reads every tick, as before") }
      try await ctx.env.ensureForeground(w)
      if app.focus.focusMode { app.focus.toggleFocusMode() }
      let t = try await ctx.workspace(d, "Downloads glyph", tree: [("page", [])])
      try await ctx.clickRow(d, w, t["page"])
      _ = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)   // off the top bar

      // The engine's path without the toast (`AppEffects.downloadUpdated` also writes the download's toast, which lays
      // out the root by itself): the entry takes the item's bytes and the glyph is told.
      let download = GlyphTickingDownload()
      app.downloads.start(download)
      let entry = try ctx.unwrap(app.downloads.entry(for: download), "the download's entry")
      ctx.onCleanup {
        download.state = .cancelled
        entry.update(from: download)
        app.downloads.refreshGlyph()
        app.downloads.clearInactive()
      }
      try await ctx.waitUntil("the top bar shows the downloads glyph", timeout: 3) { E2EViewFrames.frame("topbar.downloads", in: w) != nil }
      await ctx.sleep(0.8)   // the glyph's arrival and anything else settle

      let ticks = 120
      let (roots0, bodies0, writes0) = (SidebarCellCounters.rootLayouts, DownloadsModel.glyphBodies, DownloadsModel.glyphWrites)
      let started = ContinuousClock.now
      for _ in 0..<ticks {
        download.receivedBytes += download.totalBytes / Int64(ticks + 20)
        entry.update(from: download)
        app.downloads.refreshGlyph()
        await ctx.sleep(1.0 / 60)
      }
      let elapsed = ContinuousClock.now - started
      let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
      let roots = SidebarCellCounters.rootLayouts - roots0
      let bodies = DownloadsModel.glyphBodies - bodies0
      let writes = DownloadsModel.glyphWrites - writes0
      ctx.metric("downloads_glyph.progress_2s.root_layouts", Double(roots), unit: "count")
      ctx.metric("downloads_glyph.progress_2s.glyph_updates", Double(bodies), unit: "count")
      ctx.metric("downloads_glyph.progress_2s.glyph_writes", Double(writes), unit: "count")
      ctx.log("downloads glyph (\(everyTick ? "every tick" : "4 a second")): \(ticks) ticks in \(String(format: "%.2f", seconds)) s, "
              + "\(bodies) glyph updates, \(writes) glyph writes, \(roots) root layouts")
      let cap = Int((seconds * 4).rounded(.up)) + 1
      if everyTick {
        ctx.expect(bodies >= 20, "with the switch on the glyph follows the ticks, as before", "\(bodies) glyph updates")
      } else {
        ctx.expect(writes <= cap, "at most 4 glyph writes a second", "\(writes) writes in \(String(format: "%.2f", seconds)) s (cap \(cap))")
        ctx.expect(writes >= 4, "and the bar still moves", "\(writes) writes")
        // A few more for anything else the glyph reads (the side view's state) and the window's own layouts.
        ctx.expect(bodies <= cap + 3, "the glyph updates no more often than it's written", "\(bodies) glyph updates (cap \(cap + 3))")
        ctx.expect(roots <= cap + 3, "the ticks don't lay out the root each time", "\(roots) root layouts in 2 s (cap \(cap + 3))")
      }

      // The last progress, shown: the trailing write lands it, and the bar's fill is that wide. The live sum over every
      // running download (one another test left running counts too).
      let expected = try ctx.unwrap(app.downloads.aggregateProgress, "the running downloads' progress")
      let shownValue = await ctx.poll(timeout: 1) {
        let value = everyTick ? app.downloads.aggregateProgress : app.downloads.glyphProgress
        return abs((value ?? -1) - expected) < 0.0001
      }
      ctx.expect(shownValue, "the glyph settles on the download's last progress",
                 "\(String(describing: app.downloads.glyphProgress)) vs \(expected)")
      await ctx.sleep(0.1)   // drawn
      let fill = E2EViewFrames.frame("topbar.downloads.progress", in: w)
      ctx.expect(fill.map { abs($0.width - 25 * expected) < 0.75 } == true, "the bar's fill shows it",
                 "fill \(fill.map { String(format: "%.2f", $0.width) } ?? "none"), expected \(String(format: "%.2f", 25 * expected)) pt")
      _ = ctx.capture(w, "downloads-glyph-last-progress")

      // Finished: the bar takes it at once (no wait for the interval), and leaves when nothing else runs.
      download.state = .completed
      entry.update(from: download)
      app.downloads.refreshGlyph()
      if !everyTick {
        ctx.expect(app.downloads.glyphProgress == app.downloads.aggregateProgress, "a finished download leaves the glyph's bar at once",
                   "\(String(describing: app.downloads.glyphProgress)) vs \(String(describing: app.downloads.aggregateProgress))")
      }
      if app.downloads.activeEntries.isEmpty {
        try await ctx.waitUntil("the bar is gone", timeout: 1) { E2EViewFrames.frame("topbar.downloads.progress", in: w) == nil }
      }
      app.downloads.clearInactive()   // the finished test download leaves the downloads list (and the glyph)
    }
  }
}

/// A download the test moves along itself (no file, no page).
@MainActor
private final class GlyphTickingDownload: DownloadItem {
  let id = Int.random(in: 1_000_000...9_000_000)
  let url: URL? = URL(string: "https://example.com/e2e-glyph-ticks.bin")
  let suggestedFilename = "e2e-glyph-ticks.bin"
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
