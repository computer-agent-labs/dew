#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The window shell's tagged frames, per state (explicit only: `ax-shell`): every `uiAnchor` / `e2eFrame` id's frame in
/// the window, in the sidebar's column and row modes, split screen, focus mode and with the sidebar hidden or floating,
/// written as `ax-shell-<state>-anchors.txt`. The same spec runs in today's app and the AppKit twin and the two runs diff
/// line for line (ids that carry a page's or workspace's UUID differ by it). Nothing is checked. The accessibility tree of
/// the same states is `axdump`'s.
final class AXShellSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("ax-shell", explicitOnly: true) { s in
      s.summary = "The shell's tagged frames per state (no checks): today's app vs the twin, diffed as text"
      s.test("ax-shell: column, folder, split, focus mode, sidebar hidden and floating, row mode", timeout: 240,
             requires: [.shellDriver, .fixtures]) { ctx in
        try await AXShellRun.run(ctx)
      }
    }]
  }
}

@MainActor
private enum AXShellRun {
  static func run(_ ctx: E2EContext) async throws {
    let px = try await PixelSidebar(ctx)
    let app = px.app
    let t = try await px.workspace([("a", []), ("b", ["c"]), ("d", []), ("e", [])])
    let actions = app.actions
    let folder = try ctx.unwrap(actions.createFolder(in: px.ws, name: "Reading"), "a folder")
    actions.move([try px.tab(t["d"]), try px.tab(t["e"])], into: folder)
    try await px.select(t["a"])
    await px.rest(1.0)
    dump(ctx, "column", px.w)

    // The split: a side page beside the main one.
    let panel = app.rightPanel
    let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
    let side = actions.createTab(in: px.ws, url: try ctx.fixture("/tab", ["n": "Side"]), switchToTab: true, displayInSideView: true)
    ctx.onCleanup {
      if panel.isShowingOrOpening { app.toggleSplitScreen() }
      panel.sideViewType = wasType
      if wasShowing { panel.showing = true }
    }
    if side != nil {
      try? await ctx.waitUntil("the split shows", timeout: 10) { panel.showing }
      await px.rest(1.2)
      dump(ctx, "split", px.w)
      if panel.isShowingOrOpening { app.toggleSplitScreen() }
      await px.rest(1.0)
    } else {
      ctx.log("ax-shell: no side page made")
    }

    // Focus mode.
    if let env = app.commandSystem?.env {
      env.run(.focusMode)
      ctx.onCleanup { if app.focus.focusMode { env.run(.focusMode) } }
      await px.rest(1.2)
      dump(ctx, "focus-mode", px.w)
      env.run(.focusMode)
      await px.rest(1.2)
    }

    // The sidebar hidden (the breadcrumb in the bar), then floating and shown.
    app.setLeftPanel(showing: false, floating: false)
    await px.rest(1.0)
    dump(ctx, "sidebar-hidden", px.w)
    app.setLeftPanel(showing: true, floating: true)
    await px.rest(1.0)
    dump(ctx, "sidebar-floating", px.w)
    app.setLeftPanel(showing: true, floating: false)
    await px.rest(1.0)

    // Row mode: the workspace row above the pages.
    try workspaceRowOn(ctx, app)
    await px.rest(1.2)
    dump(ctx, "row", px.w)
    // The row opened: the workspaces' tiles under the title.
    if let row = app.workspaceRow {
      if !row.isVisible { row.iconClicked() }
      await px.rest(1.2)
      dump(ctx, "row-open", px.w)
      if row.isVisible { row.iconClicked() }
      await px.rest(0.8)
    }
  }

  /// Every tagged view's frame (`uiAnchor` / `e2eFrame`, one registry) in the window, to the hundredth: where the two
  /// apps lay a surface out differently, before any pixel is drawn (the accessibility tree is `axdump`'s).
  static func dump(_ ctx: E2EContext, _ state: String, _ window: NSWindow) {
    let anchors = UIAnchors.ids(prefix: "", in: window).compactMap { id -> String? in
      guard let f = UIAnchors.frame(id, in: window) else { return nil }
      return String(format: "%@ x %.2f y %.2f w %.2f h %.2f", id, f.minX, f.minY, f.width, f.height)
    }
    ctx.log("ax-shell \(state): \(anchors.count) anchors")
    _ = ctx.attach(Data((anchors.joined(separator: "\n") + "\n").utf8), name: "ax-shell-\(state)-anchors.txt")
  }
}
