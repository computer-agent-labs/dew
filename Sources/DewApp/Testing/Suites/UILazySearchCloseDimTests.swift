#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Lazy Search's close (the dimmed background flickered in the AppKit app): the page beside the bar, as the window
/// server has it, brightens once from the dim to the page as the bar closes, by Esc and by a click out, light and
/// dark. Nothing flashes brighter than the page
/// or darker than the dim, and once the dim has started to lift it never comes back. Recorded with ScreenCaptureKit's window
/// stream, the frames the window server shows: a window image (`E2EScreenSampler`) has the window as of its last commit,
/// so a fade the AppKit app hands to Core Animation in one commit showed there only at its ends.
extension UISuites {
  func addLazySearchCloseDimTests(_ s: E2ESuite) {
    s.test("lazy search: the dim lifts once as the bar closes (Esc, a click out; light, dark), no flicker",
           timeout: 120, requires: [.shellDriver, .commandDriver, .fixtures, .captures]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission (the window stream needs it)") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let ids = try await ctx.workspace(d, "Close dim", tree: [("t", [])], urls: [try ctx.fixture("/theme/cream.html")])
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["t"], "tab"))
      try await ctx.waitUntil("its page in front", timeout: 3) { app.mainPaneTab?.id != nil }
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup {
        system.env.modals.dismiss()
        app.preferences.colorScheme = previousScheme
        app.updatePalette()
      }
      let content = try ctx.unwrap(w.contentView, "the window's content view")
      await ctx.sleep(1.0)

      for scheme in [ColorSchemeSetting.light, .dark] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        await ctx.sleep(0.6)
        for how in ["esc", "click-out"] {
          let what = "\(scheme)-\(how)"
          system.env.modals.dismiss()
          try await ctx.waitUntil("\(what): closed", timeout: 3) { system.currentLazySearchModel == nil }
          await ctx.sleep(0.6)
          system.env.presentLazySearch()
          try await ctx.waitUntil("\(what): the bar open", timeout: 3) { system.currentLazySearchModel != nil }
          try await ctx.waitUntil("\(what): the bar placed", timeout: 3) { (E2EViewFrames.frame("lazySearch.card", in: w)?.width ?? 0) > 100 }
          // The dim fully in (slowSmooth's spring settles well within a second).
          await ctx.sleep(1.2)
          let card = try ctx.unwrap(E2EViewFrames.frame("lazySearch.card", in: w), "the bar's frame")
          // The page beside the bar, right of it, along its height: dimmed while it shows, nothing of the bar's own.
          let left = card.maxX + 24
          let width = min(160, content.bounds.maxX - 24 - left)
          try ctx.require(width >= 40, "\(what): room beside the bar", "card \(card) in \(content.bounds)")
          let part = NSRect(x: left, y: max(card.minY, 40), width: width, height: min(card.height, 200))
          // Every frame the window server shows of the window: the part's mean colour in each, and the frames, for a look.
          let stream = try await E2EWindowStream.start(w, maxFrames: 200)
          // Stopped however the test ends (a failed step mustn't leave it recording into later tests).
          ctx.onCleanup { _ = await stream.stop() }
          try await ctx.waitUntil("\(what): the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
          await ctx.sleep(0.15)
          let t0 = ProcessInfo.processInfo.systemUptime
          if how == "esc" {
            await E2EInput.press(.escape, in: w)
          } else {
            await E2EInput.click(at: NSPoint(x: part.midX, y: part.midY), in: w)
          }
          let closed = await ctx.poll(timeout: 3) { system.env.modals.modal == nil }
          await ctx.sleep(0.8)
          // Stopped before a failed close's `require`, so it never records into later tests.
          let frames = await stream.stop()
          try ctx.require(closed, "\(what): the bar closes")
          let shotRect = NSRect(origin: .zero, size: w.frame.size)
          // Frames ScreenCaptureKit scaled down to fit (a child window past the window's bounds) map differently: left out.
          let levels: [(t: Double, l: Double)] = frames.filter { $0.contentScale == 1 }.compactMap { f in
            E2EScreenSampler.mean(of: f.image, part: part, of: shotRect, at: f.time).map { (($0.time - t0) * 1000, ($0.r + $0.g + $0.b) / 3) }
          }
          // The stream sends a frame only when the window changes: the dim is the frames before the close, the page the last
          // frame, once the dim has lifted (a page that stays still sends none after that).
          let before = levels.filter { $0.t < 0 }.map(\.l)
          let last = levels.last
          try ctx.require(!before.isEmpty && (last?.t ?? -1) > 0, "\(what): frames before and after the close",
                          "\(levels.count) frames, the last at \(last.map { String(format: "%.0f ms", $0.t) } ?? "none")")
          let dimmed = before.reduce(0, +) / Double(before.count)
          let page = last?.l ?? dimmed
          let lift = page - dimmed
          let after = levels.filter { $0.t >= 0 }
          // Once the dim has begun to lift (a tenth of the way), the level only rises: the largest fall below the highest
          // level seen so far.
          var high = -Double.infinity, fall = 0.0, lifting = false
          for sample in after {
            if sample.l >= dimmed + 0.1 * lift { lifting = true }
            high = max(high, sample.l)
            if lifting { fall = max(fall, high - sample.l) }
          }
          let brightest = after.map(\.l).max() ?? page, darkest = after.map(\.l).min() ?? dimmed
          let series = levels.map { String(format: "%7.1f ms  %6.1f", $0.t, $0.l) }.joined(separator: "\n")
          ctx.attach(Data("part \(part), dim \(dimmed), page \(page)\n\(series)\n".utf8), name: "\(what)-levels.txt", allowedWhenPrivate: true)
          // The frames of the close itself, for a look.
          var kept = 0
          for frame in frames where (frame.time - t0) >= -0.02 && (frame.time - t0) < 0.4 {
            guard kept < 30, let png = E2ECapture.pngData(frame.image) else { continue }
            kept += 1
            ctx.attach(png, name: String(format: "%@-%02d-%.0fms.png", what, kept, (frame.time - t0) * 1000))
          }
          ctx.log(String(format: "%@: dim %.1f → page %.1f (lift %.1f); fall after lifting %.1f; brightest %.1f, darkest %.1f; %d captures",
                         what, dimmed, page, lift, fall, brightest, darkest, levels.count))
          ctx.metric("lazy_search_close.\(what).fall", fall, unit: "levels")
          ctx.expect(lift > 6, "\(what): the page beside the bar was dimmed and the dim lifted", String(format: "%.1f → %.1f", dimmed, page))
          ctx.expect(fall <= 3, "\(what): once lifting, the dim never comes back", String(format: "fell %.1f levels", fall))
          ctx.expect(brightest <= page + 3, "\(what): no flash brighter than the page", String(format: "%.1f against %.1f", brightest, page))
          ctx.expect(darkest >= dimmed - 3, "\(what): no flash darker than the dim", String(format: "%.1f against %.1f", darkest, dimmed))
        }
      }
    }
  }
}
