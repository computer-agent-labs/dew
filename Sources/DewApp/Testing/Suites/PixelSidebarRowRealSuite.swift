#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pixel sweep, area sidebar-row, the rows that need a real screen (real pointer hover,
/// tooltips over a window, focus, real glass, 2x): run in the foreground on a Mac with a screen, two runs (main and a
/// change) on the same Mac. Same capture names as `pixel-sidebar-row` (`artifacts/pixel/sidebar-row/real-<surface>/<state>/…`), so
/// pixel_diff.py pairs them. Explicit only: `pixel-sidebar-row-real`.
final class PixelSidebarRowRealSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-sidebar-row-real", explicitOnly: true) { s in
      s.summary = "Pixel sweep, sidebar row on a real screen: tooltips, focused fields, the row over live glass, a page row's real hover and press."
      let needs: Set<E2ERequirement> = [.shellDriver, .captures, .fixtures, .foreground]
      s.test("tooltips: a tile's and the title's ⋯", timeout: 300, requires: needs) { ctx in try await PixelSidebarRowReal.tooltips(ctx) }
      s.test("focus: Workspace Settings' name and the icon picker's search", timeout: 300, requires: needs) { ctx in
        try await PixelSidebarRowReal.focus(ctx)
      }
      s.test("glass and pointer: the open row, a page row hovered and pressed", timeout: 300, requires: needs) { ctx in
        try await PixelSidebarRowReal.glassAndPointer(ctx)
      }
    }]
  }
}

@MainActor
enum PixelSidebarRowReal {
  typealias P = PixelSidebarRow

  static func tooltipWindow(_ rig: P.Rig) -> NSWindow? {
    NSApp.windows.first { $0 is ToolTipWindow && $0.isVisible && $0.alphaValue > 0 }
  }

  /// The tooltip's own window, with the main window's sidebar beside it for context.
  static func shootTip(_ rig: P.Rig, _ state: String, _ look: String) async throws {
    try await rig.ctx.waitUntil("\(state) \(look): a tooltip shows", timeout: 4) { tooltipWindow(rig) != nil }
    await rig.ctx.sleep(0.6)
    let tip = try rig.ctx.unwrap(tooltipWindow(rig), "the tooltip's window")
    P.shootWindow(rig, tip, "real-tooltip", state, look)
  }

  static func tooltips(_ ctx: E2EContext) async throws {
    let rig = try await P.rig(ctx)
    // A tile's tooltip is the grid's (the list's lines have their names).
    workspaceRowGrid(ctx, rig.row)
    for scheme in P.schemes {
      await P.setScheme(rig, scheme)
      let look = scheme.rawValue
      // A tile's: the row pinned out, the pointer on another workspace's tile.
      try await P.openRow(rig)
      let tile = try ctx.unwrap(P.tileFrame(rig, rig.others[1]), "a tile")
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: rig.w)
      try await shootTip(rig, "tile", look)
      await E2EInput.hover(to: rig.away, in: rig.w)
      try await P.closeRow(rig)
      try await ctx.waitUntil("\(look): the tile's tooltip goes", timeout: 3) { tooltipWindow(rig) == nil }

      // The title's ⋯.
      let t = try ctx.unwrap(P.frame(rig, "sidebar.workspaceTitle"), "the title")
      await E2EInput.hover(to: NSPoint(x: t.maxX - 30, y: t.midY), in: rig.w)
      try await ctx.waitUntil("\(look): the ⋯ shows", timeout: 2) { P.frame(rig, "workspaceRow.settings") != nil }
      let more = try ctx.unwrap(P.frame(rig, "workspaceRow.settings"), "the ⋯")
      await E2EInput.hover(to: NSPoint(x: more.midX, y: more.midY), in: rig.w)
      try await shootTip(rig, "more", look)
      P.shoot(rig, "real-title", "more-hover", look,
              rect: NSRect(x: 0, y: t.minY - 12, width: P.sidebarWidth + 16, height: t.height + 24))
      await E2EInput.hover(to: rig.away, in: rig.w)
      try await P.closeRow(rig)
      await ctx.sleep(0.4)
    }
  }

  static func focus(_ ctx: E2EContext) async throws {
    let rig = try await P.rig(ctx)
    let ws = rig.home
    ctx.onCleanup { ws.liveState.editingAttribute = nil }
    for scheme in P.schemes {
      await P.setScheme(rig, scheme)
      let look = scheme.rawValue
      // The name being typed: the field has the keyboard (its caret blinks: two captures 0.53 s apart, one is kept as is).
      ws.liveState.editingAttribute = .title
      try await ctx.waitUntil("\(look): Workspace Settings opens on the name", timeout: 3) {
        P.popoverWindow(rig, "workspaceSettings.name") != nil
      }
      await ctx.sleep(0.8)
      let pop = try ctx.unwrap(P.popoverWindow(rig, "workspaceSettings.name"), "Workspace Settings' window")
      P.shootWindow(rig, pop, "real-settings", "name-focused", look)
      ws.liveState.editingAttribute = nil
      try await ctx.waitUntil("\(look): it closes", timeout: 3) { P.popoverWindow(rig, "workspaceSettings.name") == nil }
      await ctx.sleep(0.4)

      // The icon picker's search with the keyboard.
      ws.liveState.editingAttribute = .icon
      try await ctx.waitUntil("\(look): the picker opens", timeout: 3) { P.popoverWindow(rig, "workspaceSettings.iconPicker") != nil }
      await ctx.sleep(0.8)
      let picker = try ctx.unwrap(P.popoverWindow(rig, "workspaceSettings.iconPicker"), "the picker's window")
      let frame = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.iconPicker", in: picker), "the picker")
      await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.maxY - 30 - 8 - 14), in: picker)
      await ctx.sleep(0.8)
      P.shootWindow(rig, picker, "real-picker", "search-focused", look)
      ws.liveState.editingAttribute = nil
      try await ctx.waitUntil("\(look): the picker closes", timeout: 3) { P.popoverWindow(rig, "workspaceSettings.iconPicker") == nil }
      await ctx.sleep(0.4)
    }
  }

  static func glassAndPointer(_ ctx: E2EContext) async throws {
    let rig = try await P.rig(ctx)
    for scheme in P.schemes {
      await P.setScheme(rig, scheme)
      let look = scheme.rawValue
      // The row out over the real desktop's glass.
      try await P.openRow(rig)
      P.shoot(rig, "real-row", "rest", look)
      try await P.closeRow(rig)

      // A page row under the real pointer, then pressed (held, let go off the list so nothing is picked).
      let second = rig.pages[1]
      let r = try ctx.unwrap(rig.d.e2eSidebarRowFrame(tabID: second.id.uuidString), "the second page's row")
      await E2EInput.hover(to: NSPoint(x: r.midX, y: r.midY), in: rig.w)
      await ctx.sleep(0.8)
      P.shoot(rig, "real-pages", "hover", look)
      let press = await E2EDragGesture.begin(at: NSPoint(x: r.midX, y: r.midY), in: rig.w, hold: 0.3)
      P.shoot(rig, "real-pages", "pressed", look)
      await press.release()
      if rig.app.currentWorkspace?.activeTab !== rig.pages[0] { try await ctx.clickRow(rig.d, rig.w, rig.pages[0].id.uuidString) }
      await E2EInput.hover(to: rig.away, in: rig.w)
      await ctx.sleep(0.5)
    }
  }
}
