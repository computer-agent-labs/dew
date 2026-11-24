import AppKit
import DewCore

/// UIScenarios' Tips scenarios (HintScenarios.swift, main 4b2f50d89): the Tips walkthrough is its own port (pending), so
/// these do nothing in the twin.
@MainActor
enum HintScenarios {
  static func perform(_ name: String, app: AppState, window: NSWindow) async {}
  static func reset(_ name: String, app: AppState, window: NSWindow?) async {}
  static func writeSnapshot(name: String, window: NSWindow, dir: URL) {}
}
