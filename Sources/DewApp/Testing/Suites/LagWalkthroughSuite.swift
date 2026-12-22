#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The lag fixes walked through like a person (explicit only: `scripts/run-e2e.sh lag-walkthrough --profile <snapshot>`):
/// pages switched by click and j/k, workspace tiles clicked, the sidebar and focus mode toggled, the split divider
/// dragged and the window live-resized, in 1 window and then with 4 open (the other 3 on the profile's own workspaces).
/// Each action's frames are captured back to back as the window server shows them (`E2EScreenSampler`); a few mid-action
/// frames and the settled one are kept. The actions run on fixture pages the walkthrough opens itself, and every shot has
/// the docked sidebar's band painted over (its tiles and favorites are the profile's): nothing of the profile's own is kept.
final class LagWalkthroughSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("lag-walkthrough", explicitOnly: true) { s in
      s.test("lag fixes: switch pages, click tiles, toggle the sidebar and focus mode, drag the divider, live-resize; 1 and 4 windows",
             timeout: 900, requires: [.shellDriver, .foreground, .realEngine, .fixtures, .inProcessGPU]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let restore = LagLayout.dock(app)
        defer { restore() }
        let frame = w.frame
        defer { w.setFrame(frame, display: true) }
        var kept = 0
        await ctx.sleep(0.5)
        let maskWidth = (app.sidebar.frameInWindow?.maxX ?? 320) + 8

        /// Runs `act` with the window's frames captured; keeps the frames at the given times after the input and the last.
        @MainActor func filmed(_ name: String, at times: [Double] = [0.05, 0.12, 0.2], settle: Double = 0.8, _ act: () async -> Void) async {
          guard let content = w.contentView, let sampler = E2EScreenSampler(window: w, rect: content.bounds, keepsImages: true) else {
            ctx.log("\(name): no screen sampler"); await act(); return
          }
          await ctx.sleep(0.05)
          let start = ProcessInfo.processInfo.systemUptime
          await act()
          await ctx.sleep(settle)
          let frames = sampler.stop().filter { $0.image != nil }
          var picks: [(String, E2EScreenSampler.Sample)] = []
          for t in times {
            if let f = frames.last(where: { $0.time <= start + t }), !picks.contains(where: { $0.1.time == f.time }) {
              picks.append((String(format: "+%03.0fms", t * 1000), f))
            }
          }
          if let last = frames.last { picks.append(("settled", last)) }
          for (label, f) in picks {
            guard let image = f.image, let png = E2ECapture.pngData(Self.masked(image, width: maskWidth, in: content.bounds.size)) else { continue }
            if ctx.attach(png, name: "\(name)-\(label).png", allowedWhenPrivate: true) != nil { kept += 1 }
          }
          ctx.log("\(name): \(frames.count) changed frames, kept \(picks.count)")
        }

        for count in [1, 4] {
          let tag = "w\(count)"
          if count == 4 {
            for _ in 0..<3 {
              try await ctx.env.ensureForeground(w)
              let before = windows.open.count
              await E2EInput.press("n", modifiers: .command, in: w)
              try await ctx.waitUntil("⌘N opens a window", timeout: 6) { windows.open.count == before + 1 }
              await ctx.sleep(1.5)
            }
            ctx.onCleanup { for other in windows.open where other !== app { other.window?.close() } }
            w.makeKeyAndOrderFront(nil)
            try await ctx.env.ensureForeground(w)
            await ctx.sleep(1)
          }
          // Three colored fixture pages (and a side one) in a workspace of the walkthrough's own.
          let t = try await ctx.workspace(d, "Walkthrough \(tag)", tree: [("red", []), ("green", []), ("blue", []), ("side", [])],
                                          urls: Array(repeating: try ctx.fixture("/theme/none.html"), count: 4))
          for (name, color) in [("red", "rgb(220, 0, 0)"), ("green", "rgb(0, 170, 60)"), ("blue", "rgb(30, 80, 220)"), ("side", "rgb(240, 180, 0)")] {
            try await ctx.clickRow(d, w, t[name])
            let b = try await ctx.readyBrowser(d, w, t[name], fixtureReady: false)
            _ = try await ctx.waitForJS(b, "document.readyState === 'complete' && !!document.body", timeout: 10)
            _ = try await ctx.js(b, "(document.body.innerHTML = '<h1 style=\"font: 48px -apple-system; color: white; margin: 40px\">\(name)</h1>', document.documentElement.style.background = document.body.style.background = '\(color)', true)")
          }
          try await ctx.clickRow(d, w, t["red"])
          await ctx.sleep(0.6)

          // Pages: by click, then j / k.
          await filmed("\(tag)-page-click-green") { try? await ctx.clickRow(d, w, t["green"]) }
          await filmed("\(tag)-page-click-blue") { try? await ctx.clickRow(d, w, t["blue"]) }
          if let next = app.commandSystem?.env.shortcuts.displayShortcut(for: .previousPage) {
            await E2EInput.press(.escape, in: w)
            await ctx.sleep(0.2)
            await filmed("\(tag)-page-key-previous") { await LagInput.press(next, in: w) }
          }
          // Workspace tiles, in the workspace row the box at the bottom left opens: away to another workspace (not filmed: its pages are the
          // profile's), back by its tile.
          if let other = app.library.regularVisibleWorkspaces.first(where: { $0.id.uuidString != t.ws && !app.library.isShownInOtherWindow($0) }),
             let away = try? await ctx.workspaceRowTile(d, w, other.id.uuidString, app: app) {
            await E2EInput.hover(to: NSPoint(x: away.midX, y: away.midY), in: w)
            await E2EInput.click(at: NSPoint(x: away.midX, y: away.midY), in: w)
            _ = await ctx.poll(timeout: 3) { app.currentWorkspace === other }
            await ctx.sleep(0.5)
            if let back = try? await ctx.workspaceRowTile(d, w, t.ws, app: app) {
              await E2EInput.hover(to: NSPoint(x: back.midX, y: back.midY), in: w)
              await ctx.sleep(0.15)
              await filmed("\(tag)-tile-click-back") { await E2EInput.click(at: NSPoint(x: back.midX, y: back.midY), in: w) }
            }
          }
          // The sidebar and focus mode.
          await filmed("\(tag)-sidebar-hide") { await E2EInput.press(.leftArrow, modifiers: .command, in: w) }
          await filmed("\(tag)-sidebar-show") { await E2EInput.press(.leftArrow, modifiers: .command, in: w) }
          if let focus = app.commandSystem?.env.shortcuts.shortcuts(for: .focusMode).first {
            await filmed("\(tag)-focus-on") { await LagInput.press(focus, in: w) }
            await filmed("\(tag)-focus-off") { await E2EInput.press(.escape, modifiers: .command, in: w) }
          }
          // The split screen's divider, dragged by hand.
          if let sideTab = app.library.workspaces.flatMap(\.tabs).first(where: { $0.id.uuidString == t["side"] }) {
            app.actions.toggleTabInSideView(sideTab)
            if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
            _ = await ctx.poll(timeout: 8) { app.runtime.browser(for: sideTab)?.view.window === w }
            await ctx.sleep(0.8)
            if let main = app.displayedPrimaryTab.flatMap({ app.runtime.browser(for: $0)?.view.superview }),
               let side = app.runtime.browser(for: sideTab)?.view.superview {
              let m = main.convert(main.bounds, to: nil), sd = side.convert(side.bounds, to: nil)
              let handle = NSPoint(x: (m.maxX + sd.minX) / 2, y: sd.midY)
              await filmed("\(tag)-divider-drag", at: [0.15, 0.25, 0.35]) {
                await E2EInput.drag(from: handle, to: NSPoint(x: handle.x - 120, y: handle.y), in: w, duration: 0.35, holdBeforeMove: 0.05, holdAtEnd: 0.02)
              }
            }
            app.effects.setSplitScreen(open: false)
            await ctx.sleep(0.6)
          }
          // Live resize by the window's corner, narrower and back.
          await filmed("\(tag)-resize-narrower", at: [0.1, 0.2, 0.3]) { _ = await LagInput.dragCorner(of: w, dx: -300, dy: 120) }
          await filmed("\(tag)-resize-wider", at: [0.1, 0.2, 0.3]) { _ = await LagInput.dragCorner(of: w, dx: 300, dy: -120) }
          w.setFrame(frame, display: true)
          await ctx.sleep(0.5)
        }
        ctx.log("kept \(kept) shots")
        ctx.expect(kept > 20, "the walkthrough's shots were kept", "\(kept)")
      }
    }]
  }

  /// The capture with the docked sidebar's band (`width` points from the left) painted over: wherever the sidebar is in
  /// its slide, it stays inside that band.
  @MainActor static func masked(_ image: CGImage, width: CGFloat, in size: CGSize) -> CGImage {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let scale = CGFloat(image.width) / max(1, size.width)
    context.setFillColor(CGColor(gray: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width * scale, height: CGFloat(image.height)))
    return context.makeImage() ?? image
  }
}
