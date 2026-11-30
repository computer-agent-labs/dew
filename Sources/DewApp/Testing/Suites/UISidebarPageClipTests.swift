#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Turns { var lines: [String] = []; var worst: CGFloat = 0 }

/// Found: opening or closing the sidebar with ⌘←, the page didn't look masked to its card: it reached
/// past the top bar until the slide ended. The page's own clip was right; the card's toolbar band was cut back by a mask
/// the size of the card's END layout, so while the card narrowed (the sidebar opening) the band stopped short of the
/// card's right edge and the frame showed past it, over the page (`ToolbarBandFillView.cutBack`, since fixed).
///
/// The page is the red fixture (a red band at its top, `theme-color` red, so the card's toolbar band is red too). On every
/// frame the window server shows, the page's red must not reach past the band's red: the card moves as one piece. With
/// `--in-process-gpu` (the default) the frames are window captures; without it (`run-e2e.sh --no-capture`, Chromium's GPU
/// in its own process, as people run it) they're a screen recording (`E2EWindowStream`, needs Screen Recording, and the
/// first capture from an app's path raises macOS's recording reminder, which makes the run read ENV). The page's
/// container, the band's view and the page's view are logged at every run-loop activity: they move together.
///
/// The band is read 4 pt above its bottom, under the stoplights and the top bar's icons: read through them, the band's
/// first red was hidden by the stoplights while the card's edge passed under them (up to 11 pt that wasn't there).
/// Measured 2026-11-11 (a test Mac, production GPU): before the fix the band stopped up to 307 pt short of the card's right
/// edge while opening; after it, both edges match on every frame. Foreground: a window on a desktop that isn't shown gets
/// few frames drawn (3 in one background slot), too few to see a slide.
extension UISuites {
  func addSidebarPageClipTests(_ s: E2ESuite) {
    s.test("sidebar: opening and closing it, the page and its card's top bar move as one piece on every frame",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      let recording = !ctx.runner.options.inProcessGPU
      if recording ? !E2EWindowStream.isAvailable : !E2ECapture.isAvailable {
        try ctx.skip(recording ? "no Screen Recording permission (needed without --in-process-gpu)" : "window capture unavailable")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let ids = try await ctx.workspace(d, "Clip", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      defer { app.setLeftPanel(showing: shown, floating: floating) }
      app.setLeftPanel(showing: true, floating: false)
      await ctx.sleep(1.0)
      let content = try ctx.unwrap(w.contentView, "content view")
      let container = try ctx.unwrap(browser.view.superview, "page container")

      @MainActor func windowFrame(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }
      /// The main card's toolbar band: the band view whose left edge is nearest the page container's.
      @MainActor func bandView() -> NSView? {
        var found: [NSView] = []
        func walk(_ v: NSView) {
          if v is ToolbarBandFillView { found.append(v) }
          for sub in v.subviews { walk(sub) }
        }
        walk(content)
        let c = windowFrame(container)
        return found.min { abs(windowFrame($0).minX - c.minX) < abs(windowFrame($1).minX - c.minX) }
      }
      let band = try ctx.unwrap(bandView(), "toolbar band view")
      let bandFrame = windowFrame(band)
      // Rows (points from the window's top): the toolbar band under its controls, and the page's red band under it.
      let height = w.frame.height
      let bandRow = height - bandFrame.minY - 4
      let pageRow = height - bandFrame.minY + 50
      ctx.log(String(format: "band %@, rows: band %.0f, page %.0f (%@)", NSStringFromRect(bandFrame), bandRow, pageRow,
                     recording ? "screen recording" : "window captures"))

      /// The first and last red pixel along a row (points from the window's left), or nil.
      func redSpan(_ image: CGImage, row: CGFloat, scale: CGFloat) -> ClosedRange<CGFloat>? {
        let y = Int((row * scale).rounded(.down))
        guard y >= 0, y < image.height, let line = image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: 1)),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let n = line.width
        var buf = [UInt8](repeating: 0, count: n * 4)
        guard let c = CGContext(data: &buf, width: n, height: 1, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(line, in: CGRect(x: 0, y: 0, width: n, height: 1))
        func red(_ x: Int) -> Bool { buf[x * 4] > 200 && buf[x * 4 + 1] < 70 && buf[x * 4 + 2] < 70 }
        guard let first = (0..<n).first(where: red), let last = (0..<n).last(where: red) else { return nil }
        return CGFloat(first) / scale...CGFloat(last + 1) / scale
      }

      /// Records the window while `action` runs and the slide settles; checks every frame. `inSight`: the card's slide shows
      /// (not under the floating panel, which docks in place over it: there only the panel's 4 pt glide moves the red's
      /// edge, and the run-loop log says the card moved as one).
      @MainActor func measure(_ what: String, inSight: Bool = true, _ action: () -> Void) async throws {
        let turns = Turns()
        let t0 = ProcessInfo.processInfo.systemUptime
        var last = ""
        // Every run-loop activity: a busy main thread can run several display frames without ever going to wait.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, _ in
          MainActor.assumeIsolated {
            let c = windowFrame(container), b = windowFrame(band), p = windowFrame(browser.view)
            turns.worst = max(turns.worst, abs(c.minX - p.minX), abs(b.minX - c.minX), abs(b.maxX - c.maxX))
            let line = String(format: "container %.1f…%.1f | band %.1f…%.1f | page %.1f…%.1f",
                              c.minX, c.maxX, b.minX, b.maxX, p.minX, p.maxX)
            guard line != last else { return }
            last = line
            turns.lines.append(String(format: "%6.1fms ", (ProcessInfo.processInfo.systemUptime - t0) * 1000) + line)
          }
        }
        let stream = recording ? try await E2EWindowStream.start(w) : nil
        let sampler = recording ? nil : try ctx.unwrap(E2EScreenSampler(window: w, rect: content.bounds, keepsImages: true), "screen sampler")
        await ctx.sleep(0.15)
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        action()
        await ctx.sleep(0.9)
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        let samples: [(time: TimeInterval, image: CGImage?)] = if let stream {
          await stream.stop().map { ($0.time, $0.image) }
        } else {
          sampler?.stop().map { ($0.time, $0.image) } ?? []
        }
        ctx.attach(Data(turns.lines.joined(separator: "\n").utf8), name: "\(what)-turns.txt", allowedWhenPrivate: true)

        // How far the page's red reaches past the band's: on the left (toward the sidebar), on the right.
        var frames = 0, moving = 0, worstLeft: CGFloat = 0, worstRight: CGFloat = 0, worstIndex = -1
        var lines: [String] = []
        var previous: ClosedRange<CGFloat>?
        for (i, sample) in samples.enumerated() {
          guard let image = sample.image else { continue }
          let scale = CGFloat(image.width) / w.frame.width
          let b = redSpan(image, row: bandRow, scale: scale)
          let p = redSpan(image, row: pageRow, scale: scale)
          lines.append(String(format: "%6.1fms band red %@, page red %@", (sample.time - t0) * 1000,
                              b.map { String(format: "%.1f…%.1f", $0.lowerBound, $0.upperBound) } ?? "-",
                              p.map { String(format: "%.1f…%.1f", $0.lowerBound, $0.upperBound) } ?? "-"))
          guard let b, let p else { continue }
          frames += 1
          if let previous, previous != p { moving += 1 }
          previous = p
          let left = b.lowerBound - p.lowerBound, right = p.upperBound - b.upperBound
          if max(left, right) > max(worstLeft, worstRight) { worstIndex = i }
          worstLeft = max(worstLeft, left)
          worstRight = max(worstRight, right)
        }
        ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "\(what)-frames.txt", allowedWhenPrivate: true)
        // A strip of the frames as they showed (every other one while it moves), and the worst.
        var kept = 0
        for (i, sample) in samples.enumerated() where sample.image != nil {
          kept += 1
          guard kept % 2 == 1 || i == worstIndex, kept < 40, let image = sample.image, let png = E2ECapture.pngData(image) else { continue }
          ctx.attach(png, name: String(format: "%@-%02d-%.0fms%@.png", what, kept, (sample.time - t0) * 1000, i == worstIndex ? "-worst" : ""))
        }
        ctx.log(String(format: "%@ (%@): %d changes (views apart by up to %.1f pt), %d frames, %d moving; the page past the band by up to %.1f pt on the left, %.1f pt on the right",
                       what, recording ? "screen recording" : "window captures", turns.lines.count, turns.worst, frames, moving, worstLeft, worstRight))
        ctx.expect(turns.worst <= 0.5, "\(what): the page's container, its view and the band move together", String(format: "%.1f pt", turns.worst))
        if inSight {
          ctx.expect(moving >= 3, "\(what): frames recorded while the card moves", "\(moving) of \(frames)")
        } else {
          // Under the panel the card's slide barely shows, but the frames are still read: none would pass by default.
          ctx.expect(frames >= 3, "\(what): frames recorded through the dock", "\(frames)")
        }
        ctx.expect(worstRight <= 1.5, "\(what): the band reaches the card's right edge with the page on every frame",
                   String(format: "the page %.1f pt past it", worstRight))
        ctx.expect(worstLeft <= 1.5, "\(what): the page never shows left of its card's top bar on any frame",
                   String(format: "%.1f pt", worstLeft))
      }

      // ⌘← (`toggleLeftPanel`): a docked sidebar hides and shows; a floating one shown as a panel over the page docks.
      try await measure("closing") { app.setLeftPanel(showing: false, floating: false) }
      try await measure("opening") { app.setLeftPanel(showing: true, floating: false) }
      app.setLeftPanel(showing: true, floating: true)
      await ctx.sleep(1.0)
      try await measure("docking", inSight: false) { app.setLeftPanel(showing: true, floating: false) }
    }
  }
}
