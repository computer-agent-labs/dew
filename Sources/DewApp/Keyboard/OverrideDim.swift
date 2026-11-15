import DewCore

/// Which areas dim while the override key is held (`OverrideDimView` draws it, and the AppKit twin's
/// `TwinOverrideDim`): in prefer-website mode every area except the focused one dims; in prefer-Dew mode the web areas dim.
enum OverrideDim {
  enum Area { case background, main, side }

  @MainActor static func dimmed(_ area: Area, env: CommandEnvironment) -> Bool {
    guard env.keyboard.overrideMode else { return false }
    guard area == .background || env.context.chrome.leftPanelShowing else { return false }
    let focused: Area? = env.context.focusedArea == .primary ? .main : env.context.focusedArea == .secondary ? .side : nil
    if env.currentShortcutMode == .preferWebsite { return area != focused }
    return area != .background
  }
}
