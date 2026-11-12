import AppKit
import DewCore

// The twin's side of MainWindowController (MainWindowController+SwiftUI.swift's, in AppKit): the window's root is the
// twin's shell view (`TwinRootView`), and the shell's motion goes through `TwinMotion`.

extension MainWindowController {
  /// The window's content: the whole shell (`TwinRootView`).
  static func makeRootView(app: AppState) -> NSView {
    TwinRootView(app: app)
  }

  /// Runs `body` with the shell's animations off (a live resize follows the window's edge instead of a spring).
  func withoutShellAnimation(_ body: () -> Void) {
    TwinMotion.withoutAnimations(body)
  }
}
