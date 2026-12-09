import DewCore

/// Which web areas dim while the override key is held (`OverrideDimView` draws it, and the app's `OverrideDimView`): both, while holding it is what gives Dew the keys
/// (`CommandEnvironment.overrideGivesDewTheKeys`), it has been held past the sidebar's reveal delay (`AppFocusState.overrideShowing`:
/// a tap, the Globe key switching the input source, dims nothing) and the sidebar is showing. Where Dew has the keys anyway, nothing dims.
enum OverrideDim {
  enum Area { case main, side }

  @MainActor static func dimmed(_ area: Area, env: CommandEnvironment, focus: AppFocusState) -> Bool {
    focus.overrideShowing && env.overrideGivesDewTheKeys && env.context.chrome.leftPanelShowing
  }
}
