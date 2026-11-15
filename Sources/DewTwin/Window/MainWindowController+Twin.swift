import AppKit
import DewCore

// The twin's side of MainWindowController (MainWindowController+SwiftUI.swift's, in AppKit): the window's root is the
// twin's shell view (`TwinRootView`), and the shell's motion goes through `TwinMotion`.

extension MainWindowController {
  /// The window's content: the whole shell (`TwinRootView`).
  static func makeRootView(app: AppState) -> NSView {
    // In-app snapshots draw the twin's glass as today's capture draws SwiftUI's (`TwinInAppGlassCapture`).
    TwinInAppGlassCapture.install()
    // Today's marks (only with DEW_LAUNCH_MARKS=1): the twin has no root value apart from its view, so the value
    // is "made" as the view starts and the view ("hosting") once it's made.
    LaunchMarks.mark("root.rootValueMade")
    let root = TwinRootView(app: app)
    LaunchMarks.mark("root.hostingMade")
    return root
  }

  /// Runs `body` with the shell's animations off (a live resize follows the window's edge instead of a spring).
  func withoutShellAnimation(_ body: () -> Void) {
    TwinMotion.withoutAnimations(body)
  }
}
