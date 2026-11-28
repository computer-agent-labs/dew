#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pixel captures, motion frames: three motions captured every 15 ms
/// of animation time with the window's clocks held and stepped by hand (`captureMotion`, E2EMotionFrames.swift), light
/// and dark, so frame N of today's app is the same moment as frame N of the twin's:
/// - the command bar (⌘T) opening over a white page: `pixel/modals/bar/open-15ms/fNN-<look>` (whole window);
/// - a page switch in the sidebar's column mode, the two rows' titles easing their dim:
///   `pixel/sidebar-column/page-switch/down-15ms/fNN-<look>` (the sidebar);
/// - the workspace row pouring out of its title (the drip, its own display-link timeline, stepped through `dripHeldAt`):
///   `pixel/sidebar-row/drip/open-15ms/fNN-<look>` (the sidebar).
/// Run by name only (`pixel-motion`). Each fixture is the area suite's own (PixelModals, PixelSidebar, PixelSidebarRow).
final class PixelMotionSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-motion", explicitOnly: true) { s in
      s.summary = "Pixel sweep, motion frames at fixed animation-clock steps (15 ms): the bar's open, a page switch, the row's drip."

      s.test("modal open: the command bar, every 15 ms", timeout: 600,
             requires: [.shellDriver, .commandDriver, .captures, .realEngine]) { ctx in
        let p = try await PixelModals(ctx)
        let w = p.window
        let saved = NSApp.appearance
        ctx.onCleanup { NSApp.appearance = saved }
        for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          p.env.modals.dismiss()
          NSApp.appearance = NSAppearance(named: name)
          await ctx.sleep(1.5)
          // One fixed content size in every run (the modals fixture's comes from the screen's visible frame, which in a
          // run's first test was once 2 pt shorter): 1200 × 600 at the visible frame's bottom left.
          let visible = PixelScreen.area(of: w, fallback: NSRect(x: 0, y: 0, width: 1280, height: 700))
          let content = NSRect(x: visible.minX + 20, y: visible.minY + 20, width: 1200, height: 600)
          for _ in 0..<5 where w.frame != w.frameRect(forContentRect: content) {
            w.setFrame(w.frameRect(forContentRect: content), display: true)
            await ctx.sleep(0.4)
          }
          try await ctx.captureMotion(w, "pixel/modals/bar/open-15ms", appearance: look,
                                      frames: E2EMotionFrames.every(through: 450), before: { PixelMotion.hideCaret(in: w) }) {
            // ⌘T's bar (`newPageCommand`'s request) without the New Page it makes first: the white page stays behind it.
            p.env.modals.present(.lazySearch(LazySearchRequest(createLastTab: true)))
          }
          await ctx.sleep(0.6)
          p.env.modals.dismiss()
          await ctx.sleep(0.6)
        }
      }

      s.test("page switch: the rows' titles, every 15 ms", timeout: 300, requires: [.shellDriver, .fixtures, .captures]) { ctx in
        let px = try await PixelSidebar(ctx)
        let t = try await px.workspace([("a", []), ("b", []), ("c", []), ("d", [])])
        // Every page loaded once, so the switch itself is what moves (no first load).
        for name in ["d", "c", "b", "a"] { try await px.select(t[name]); await ctx.sleep(0.4) }
        for (look, scheme) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
          px.app.colorScheme = scheme
          try await px.select(t["a"])
          await px.rest(1.2)
          let sidebar = E2EViewFrames.frame("sidebar", in: px.w) ?? NSRect(x: 0, y: 0, width: 260, height: px.w.frame.height)
          let rect = NSRect(x: 0, y: sidebar.minY, width: sidebar.maxX + 1, height: sidebar.height)
          let target = try px.tab(t["b"])
          try await ctx.captureMotion(px.w, "pixel/sidebar-column/page-switch/down-15ms", appearance: look,
                                      frames: E2EMotionFrames.every(through: 180), rect: rect) {
            px.app.actions.goToTab(target)
          }
          await px.rest(0.8)
        }
        px.app.colorScheme = .light
      }

      s.test("row drip: the workspace row opening, every 15 ms", timeout: 300,
             requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
        let rig = try await PixelSidebarRow.rig(ctx)
        let view = try ctx.unwrap(rig.row.view, "row view")
        ctx.onCleanup { view.dripHeldAt = nil }
        // The drip's timeline runs at its opening speed: timeline seconds per second of the clock.
        let speed = WorkspaceRowView.timelineSpeeds.open
        for scheme in PixelSidebarRow.schemes {
          await PixelSidebarRow.setScheme(rig, scheme)
          try await ctx.captureMotion(rig.w, "pixel/sidebar-row/drip/open-15ms", appearance: scheme.rawValue,
                                      frames: E2EMotionFrames.every(through: 435), rect: PixelSidebarRow.sidebarRect(rig),
                                      also: [{ s in view.dripHeldAt = min(WorkspaceDripGeometry.duration, s * speed) }]) {
            rig.row.iconClicked()
          }
          view.dripHeldAt = nil
          try await ctx.waitUntil("\(scheme.rawValue): the row is out", timeout: 4) { rig.row.isInteractive }
          await ctx.sleep(0.5)
          try await PixelSidebarRow.closeRow(rig)
          await ctx.sleep(0.4)
        }
      }
    }]
  }
}

@MainActor
enum PixelMotion {
  /// The field's caret off (it blinks on its own clock), as PixelModals' captures have it.
  static func hideCaret(in window: NSWindow) {
    guard let editor = window.firstResponder as? NSTextView else { return }
    editor.insertionPointColor = .clear
    if #available(macOS 14.0, *) {
      func walk(_ view: NSView) {
        if let indicator = view as? NSTextInsertionIndicator { indicator.displayMode = .hidden }
        view.subviews.forEach(walk)
      }
      walk(editor)
    }
  }
}
