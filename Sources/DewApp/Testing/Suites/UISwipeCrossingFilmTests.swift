#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Swipes between a dark page's workspace and a light page's (Magic on a light Mac), filmed as the window server shows
/// them: one swipe alone, and a quick chain dark to light to dark. Each frame is kept with its time
/// (`film-<case>/frames.ffconcat` for ffmpeg, `times.txt`), with stills at each swipe's halfway and around each change of
/// the window's light or dark: the frame before, the first frame after, and the one after that. Checks nothing.
extension UISuites {
  func addSwipeCrossingFilmTests(_ s: E2ESuite) {
    s.test("sidebar: film of swipes across light and dark (capture only)",
           timeout: 300, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording: the swipe can't be filmed") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row: WorkspaceRowController = app.workspaceRow
      let (scheme, appearance) = (app.colorScheme, NSApp.appearance)
      ctx.onCleanup {
        NSApp.appearance = appearance
        app.colorScheme = scheme
      }
      NSApp.appearance = NSAppearance(named: .aqua)
      try await ctx.waitUntil("the palette has the Mac's appearance (light)", timeout: 3) { !app.palette.systemIsDark }
      app.colorScheme = .magic
      var crossing: [Workspace] = []
      for (k, page) in ["/theme/night.html", "/theme/cream.html", "/theme/night.html"].enumerated() {
        let tree = try await ctx.workspace(d, "Crossing film \(k)", tree: [("crossing page \(k)", [])], urls: [try ctx.fixture(page)])
        await d.e2eSelectWorkspace(id: tree.ws)
        let tab = try ctx.unwrap(UUID(uuidString: tree.order[0]).flatMap(app.findTab), "crossing page \(k)")
        app.actions.goToTab(tab)
        try await ctx.waitUntil("crossing page \(k) told its colors", timeout: 10) {
          tab.liveState.themeColor != nil && tab.liveState.pageTopColor != nil
        }
        crossing.append(try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: tree.ws)!), "crossing workspace \(k)"))
      }

      @MainActor func film(_ name: String, swipes: Int) async throws {
        app.actions.goToWorkspace(crossing[0])
        let built = await ctx.poll(timeout: 5) {
          guard let view = row.swipe.view else { return false }
          return view.previewsSettledForTesting && view.debugPreviewID(at: 1) == crossing[1].id
        }
        try ctx.require(built, "\(name): on the first dark one, the next one's preview waiting")
        let content = try ctx.unwrap(w.contentView, "content view").bounds
        await E2EInput.hover(to: NSPoint(x: content.maxX - 60, y: content.midY), in: w)
        await ctx.sleep(1)
        let stream = try await E2EWindowStream.start(w, maxFrames: 900)
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("\(name): the stream's first frame", timeout: 3) { stream.frameCount > 0 }
        await ctx.sleep(0.25)
        SwitchCost.reset()
        let t0 = ProcessInfo.processInfo.systemUptime
        var dark = ColorMath.isDark(w.effectiveAppearance)
        var halfways: [TimeInterval] = []
        var turns: [(at: TimeInterval, dark: Bool)] = []
        var handoff = t0
        func watchLook() {
          let now = ColorMath.isDark(w.effectiveAppearance)
          if now != dark {
            dark = now
            turns.append((ProcessInfo.processInfo.systemUptime, now))
          }
        }
        // As the perf spec's swipes: ~200 ms of movement, the lift past halfway; a chained one is caught settling by the
        // next, the last completes at once.
        for k in 1...swipes {
          let token = try ctx.unwrap(row.debugBeginSwipe(), "\(name): swipe \(k) began")
          for step in 1...12 {
            row.debugSwipe(token, amount: -0.05 * CGFloat(step))
            if step == 10 { halfways.append(ProcessInfo.processInfo.systemUptime) }
            watchLook()
            await ctx.sleep(0.016)
          }
          row.debugSwipe(token, amount: -0.6, ended: true)
          for _ in 0..<8 {
            watchLook()
            await ctx.sleep(0.004)
          }
          if k == swipes {
            row.debugSwipe(token, amount: -1, complete: true)
            let started = ProcessInfo.processInfo.systemUptime
            while row.swipe.isActive || row.swipe.view?.isCovered == true, ProcessInfo.processInfo.systemUptime - started < 5 {
              watchLook()
              await ctx.sleep(0.002)
            }
            handoff = ProcessInfo.processInfo.systemUptime
          }
        }
        try ctx.require(app.currentWorkspace === crossing[swipes], "\(name): landed on crossing workspace \(swipes)")
        let settled = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - settled < 1.2 {
          watchLook()
          await ctx.sleep(0.002)
        }
        let costs = ["blend.frame", "blend.appearance", "blend.underlay", "preview.colors"].compactMap { part in
          SwitchCost.stats[part].map { String(format: "%@ %d × %.3f ms avg, worst %.3f", part, $0.count, $0.count > 0 ? $0.ms / Double($0.count) : 0, $0.max) }
        }
        ctx.log("\(name): cost \(costs.isEmpty ? "none timed" : costs.joined(separator: "; "))")
        let frames = await stream.stop().filter { $0.contentScale == 1 }
        let dir = ctx.artifactDirectory.appendingPathComponent("film-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var concat = "ffconcat version 1.0\n"
        var times = ""
        for (i, f) in frames.enumerated() {
          guard let jpeg = NSBitmapImageRep(cgImage: f.image).representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { continue }
          let file = String(format: "frame-%04d.jpg", i)
          try jpeg.write(to: dir.appendingPathComponent(file))
          let next = i + 1 < frames.count ? frames[i + 1].time : f.time + 0.1
          concat += "file '\(file)'\nduration \(String(format: "%.5f", max(0.001, next - f.time)))\n"
          times += String(format: "%@ %+.1f ms from the swipe, %+.1f from the hand-off\n", file, (f.time - t0) * 1000, (f.time - handoff) * 1000)
        }
        if let lastIndex = frames.indices.last { concat += String(format: "file 'frame-%04d.jpg'\n", lastIndex) }
        try concat.write(to: dir.appendingPathComponent("frames.ffconcat"), atomically: true, encoding: .utf8)
        try times.write(to: dir.appendingPathComponent("times.txt"), atomically: true, encoding: .utf8)
        func still(_ label: String, _ f: E2EWindowStream.Frame?) {
          guard let f, let png = NSBitmapImageRep(cgImage: f.image).representation(using: .png, properties: [:]) else { return }
          ctx.attach(png, name: String(format: "film-%@-%@-%+05.0fms.png", name, label, (f.time - t0) * 1000), allowedWhenPrivate: true)
        }
        for (k, at) in halfways.enumerated() { still("swipe\(k + 1)-halfway", frames.first { $0.time >= at }) }
        for (k, turn) in turns.enumerated() {
          let after = frames.firstIndex { $0.time >= turn.at }
          still("turn\(k + 1)-\(turn.dark ? "dark" : "light")-a-before", frames.last { $0.time < turn.at })
          still("turn\(k + 1)-\(turn.dark ? "dark" : "light")-b-first", after.map { frames[$0] })
          still("turn\(k + 1)-\(turn.dark ? "dark" : "light")-c-next", after.flatMap { $0 + 1 < frames.count ? frames[$0 + 1] : nil })
        }
        still("handoff-first", frames.first { $0.time >= handoff })
        let turnText = turns.map { String(format: "%@ at %+.0f ms", $0.dark ? "dark" : "light", ($0.at - t0) * 1000) }
        ctx.log("\(name): \(frames.count) frames, swipe to hand-off \(String(format: "%.0f", (handoff - t0) * 1000)) ms; " +
                "halfways at \(halfways.map { String(format: "%+.0f", ($0 - t0) * 1000) }.joined(separator: ", ")) ms; " +
                "window turned \(turnText.isEmpty ? "never" : turnText.joined(separator: ", "))")
      }

      try await film("single", swipes: 1)
      try await film("chain", swipes: 2)
    }
  }
}
