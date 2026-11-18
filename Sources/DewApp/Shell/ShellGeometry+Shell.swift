import AppKit
import DewCore

// Moved word for word out of RootView.swift (a SwiftUI file), so the AppKit twin and `dew ui state`
// (DewCommands+UIState.swift) compile it too.
extension ShellGeometry.Input {
  /// The shell's geometry inputs for a window of this size (the command layer's: `CommandLayerRoot`); the same as the
  /// root's (`shell(of:windowSize:)`).
  @MainActor init(app: AppState, size: CGSize) { self = .shell(of: app, windowSize: size) }

  /// What `RootView` lays the shell out with in a window `windowSize` big; `dew ui state` reads its frames from the
  /// same (`DewUIState.Layout`).
  @MainActor
  static func shell(of app: AppState, windowSize: CGSize) -> ShellGeometry.Input {
    ShellGeometry.Input(
      layout: app.layout,
      windowSize: windowSize,
      sidebarWidth: app.sidebar.liveResizeWidth,
      rightPanelWidth: app.rightPanel.showing ? app.rightPanel.width : 0,
      rightPanelOverlay: app.rightPanel.showHover,
      edgeToEdge: app.isFullScreen && app.focus.focusMode,
      hasNotch: NSScreen.main?.safeAreaInsets.top ?? 0 > 0)
  }
}
