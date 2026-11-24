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

/// UIMiniWindowPromptTests counts the views that take a page question's keys in the mini-window (today's
/// `ContentKeyMonitor.MonitorView`, in the card SwiftUI put in the window): in the twin the card itself takes them
/// (`TwinPromptCard`).
enum ContentKeyMonitor {
  typealias MonitorView = TwinPromptCard
}

/// UIHintsTests.swift waits for the twin's Tips (Config/twin-waiting.txt): its suite adds nothing here, and its tests
/// count as not done.
extension UISuites {
  func addHintsTests(_ s: E2ESuite) {}
}
