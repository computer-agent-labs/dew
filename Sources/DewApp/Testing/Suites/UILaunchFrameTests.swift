#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A window takes its frame before its content is laid out (`MainWindowController.init`; launch split
/// 2026-11-15). The root's layout passes up to the window's first frame (`MainWindow.rootLayoutsToFirstFrame`, an in-app
/// counter, not a score) are all at the frame it opens at, the first (costly) one too, and that frame is the saved one
/// (fitted to a screen). The runs log 4-6 passes by the first frame: the first ~7-15 ms, the rest cheap (≤0.5 ms), all at
/// the final size. `DEW_LAUNCH_FRAME_OLD=1` keeps the old order (content at 1440×900, laid out there in `init`, ~11-21
/// ms, then cheap passes at the saved frame), which these tests expect in that arm: the first pass at 1440×900.
extension UISuites {
  func addLaunchFrameTests(_ s: E2ESuite) {
    /// The root's passes up to the window's first frame: the first at `content`, and none at another size (the old order:
    /// the first at 1440×900).
    @MainActor func expectFinalSizePasses(_ ctx: E2EContext, _ window: MainWindow, content: CGSize, _ what: String) {
      let passes = window.rootLayoutsToFirstFrame
      let detail = passes.map { "\(Int($0.size.width))×\(Int($0.size.height)) \(String(format: "%.1f", $0.ms)) ms" }.joined(separator: ", ")
      ctx.log("\(what): root layouts to the first frame: [\(detail)]")
      if MainWindowController.launchFrameOld {
        ctx.expect(passes.count >= 2 && passes.first?.size == CGSize(width: 1440, height: 900),
                   "\(what), old order: laid out at 1440×900 first, then again", detail)
        return
      }
      let wanted = "\(Int(content.width))×\(Int(content.height)) wanted; \(detail)"
      if let first = passes.first {
        ctx.expect(first.size == content, "\(what): the first root layout is at the frame it opens at", wanted)
      } else {
        ctx.log("\(what): no root layout counted by its first frame (none at another size)")
      }
      ctx.expect(passes.allSatisfy { $0.size == content }, "\(what): no root layout at another size by its first frame", wanted)
    }

    s.test("launch frame: the first window's root is laid out at its saved frame first, and at no other size, by its first frame", timeout: 30,
           requires: [.shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
      let main = try ctx.unwrap(w as? MainWindow, "main window")
      try await ctx.waitUntil("the first window has drawn its first frame", timeout: 5) { main.firstFrameCommitted }
      let controller = try ctx.unwrap(app.services.windows?.controller(of: app), "its controller")
      let launch = controller.launchFrame
      expectFinalSizePasses(ctx, main, content: main.contentRect(forFrameRect: launch.frame).size, "the first window")
      if let saved = launch.saved {
        if NSScreen.screens.contains(where: { $0.visibleFrame.contains(saved) }) {
          ctx.expectEqual(launch.frame, saved, "the restored frame is the saved one")
        } else {
          ctx.log("saved frame \(NSStringFromRect(saved)) is off every screen; fitted to \(NSStringFromRect(launch.frame))")
        }
      } else {
        ctx.log("no saved frame at launch; opened at \(NSStringFromRect(launch.frame))")
      }
    }

    s.test("launch frame: a window from a saved frame, none, or one on a display that's gone takes it before its content is laid out",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let defaults = app.services.defaults
      let savedKey = defaults.string(forKey: MainWindowController.frameKey)
      let savedFullScreen = defaults.object(forKey: MainWindowController.fullScreenKey)
      let workspace = app.actions.createWorkspace(title: "E2E Launch Frame", icon: "🪟", goTo: false)
      ctx.onCleanup {
        if let savedKey { defaults.set(savedKey, forKey: MainWindowController.frameKey) } else {
          defaults.removeObject(forKey: MainWindowController.frameKey)
        }
        defaults.set(savedFullScreen, forKey: MainWindowController.fullScreenKey)
        await d.e2eDeleteWorkspace(id: workspace.id.uuidString)
      }
      let screen = try ctx.unwrap(w.screen ?? NSScreen.main, "a screen")
      let visible = screen.visibleFrame
      let saved = NSRect(x: visible.minX + 80, y: visible.minY + 60, width: 980, height: 660).integral
      let cases: [(String, NSRect?)] = [
        ("saved frame", saved),
        ("no saved frame (first-ever launch)", nil),
        ("saved frame on a display that's gone", NSRect(x: -60_000, y: -60_000, width: 980, height: 660)),
      ]
      for (what, frame) in cases {
        if let frame { defaults.set(NSStringFromRect(frame), forKey: MainWindowController.frameKey) } else {
          defaults.removeObject(forKey: MainWindowController.frameKey)
        }
        // Behind the first window, not made key: it doesn't become the active window, so it doesn't save its own frame.
        let second = windows.openWindow(showing: workspace, frame: nil, makeKey: false)
        let w2 = try ctx.unwrap(second.window as? MainWindow, "\(what): its window")
        ctx.env.registerOwnWindow(w2)
        let controller = try ctx.unwrap(windows.controller(of: second), "\(what): its controller")
        let opened = controller.launchFrame.frame
        switch frame {
        case .some(let f) where f == saved:
          ctx.expectEqual(controller.launchFrame.saved, f, "\(what): read from the saved key")
          ctx.expectEqual(opened, f, "\(what): the frame it took is the saved one")
        case .some:
          let fitted = NSScreen.screens.contains { $0.visibleFrame.contains(opened) }
          ctx.expect(fitted, "\(what): brought onto a screen", NSStringFromRect(opened))
        case .none:
          ctx.expectEqual(opened, try ctx.unwrap(NSScreen.main, "main screen").visibleFrame, "\(what): the main screen's frame")
        }
        try await ctx.waitUntil("\(what): its first frame", timeout: 5) { w2.firstFrameCommitted }
        ctx.expectEqual(w2.frame, opened, "\(what): still at that frame once shown")
        expectFinalSizePasses(ctx, w2, content: w2.contentRect(forFrameRect: opened).size, what)
        if !second.isClosed { w2.close() }
        try await ctx.waitUntil("\(what): its window closes", timeout: 5) { second.isClosed }
      }
    }
  }
}
