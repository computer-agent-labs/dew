import AppKit
import DewCore

// Out of RootView.swift, so `dew ui state` (DewCommands+UIState.swift) uses it too.
extension AppState {
  /// A hidden sidebar never creates a docked page toolbar. Focus still allows an explicit top-edge peek.
  var sidebarPageBars: Bool? {
    guard preferences.addressBarInSidebar, !layout.sidebarPlacement.isHorizontal, !buttonEditing.isEditing else { return nil }
    return splitScreenShowsSideTab
  }

  var pageToolbarVisible: Bool {
    guard let pageBars = sidebarPageBars else { return layout.currentShowTopBar }
    return pageBars || (!showsSidebarAddress && layout.showTopBar)
  }

  var showsSidebarAddress: Bool {
    preferences.addressBarInSidebar && !layout.sidebarPlacement.isHorizontal
      && layout.showLeftPanel && !layout.leftPanelFloatingEnabled && !focus.focusMode && !buttonEditing.isEditing
  }
}

extension ShellGeometry.Input {
  /// The shell's geometry inputs for a window of this size (the command layer's: `CommandLayerRoot`); the same as the
  /// root's (`shell(of:windowSize:)`).
  @MainActor init(app: AppState, size: CGSize) { self = .shell(of: app, windowSize: size) }

  /// What `RootView` lays the shell out with in a window `windowSize` big; `dew ui state` reads its frames from the
  /// same (`DewUIState.Layout`).
  @MainActor
  static func shell(of app: AppState, windowSize: CGSize, hasNotch: Bool? = nil) -> ShellGeometry.Input {
    var input = ShellGeometry.Input(
      layout: app.layout,
      windowSize: windowSize,
      sidebarWidth: app.sidebar.liveResizeWidth,
      rightPanelWidth: app.rightPanel.showing ? app.rightPanel.width : 0,
      rightPanelOverlay: app.rightPanel.showHover,
      edgeToEdge: app.isFullScreen && app.focus.focusMode,
      hasNotch: hasNotch ?? ((NSScreen.main?.safeAreaInsets.top ?? 0) > 0),
      stripRail: !app.workspaceRow.isOn)
    if let pageBars = app.sidebarPageBars {
      // Only a visible web split gets its own bars. A chat or an empty panel needs no duplicate navigation.
      // RootView samples state before it has a window size, so visibility must come from the pane state.
      input.topBarVisible = app.pageToolbarVisible
      input.topBarDocked = pageBars
    }
    return input
  }
}
