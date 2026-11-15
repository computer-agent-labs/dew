import AppKit
import DewCore

// The workspace row suite's helpers (UIWorkspaceRowTests.swift's, which waits for its surface: Config/twin-waiting.txt),
// for the suites the twin compiles that use them (UISidebarCreateMenuTests.swift). Today's, word for word; they go when
// that file comes back.

/// A tagged view in whichever visible window holds it (popovers are windows of their own), and that window.
@MainActor func windowShowing(_ id: String) -> (NSWindow, NSRect)? {
  for window in NSApp.windows where window.isVisible {
    if let frame = E2EViewFrames.frame(id, in: window) { return (window, frame) }
  }
  return nil
}

/// The setting on, the sidebar docked and shown (restored after).
@MainActor
func workspaceRowOn(_ ctx: E2EContext, _ app: AppState) throws {
  let layout = app.layout
  if layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
  let (floating, shown, wasOn) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, app.preferences.enableWorkspaceRow)
  app.setLeftPanel(showing: true, floating: false)
  app.preferences.enableWorkspaceRow = true
  app.workspaceRowSettingChanged()
  ctx.onCleanup {
    app.preferences.enableWorkspaceRow = wasOn
    app.workspaceRowSettingChanged()
    app.setLeftPanel(showing: shown, floating: floating)
  }
}
