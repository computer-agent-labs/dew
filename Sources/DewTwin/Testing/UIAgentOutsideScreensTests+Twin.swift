import AppKit
import DewCore

// The explicit-only `agents-outside-screens` captures (UIAgentOutsideScreensTests.swift, on Config/twin-waiting.txt: they
// launch through today's AgentStarter): an empty suite of that name on the twin until it has the hub's runs.
extension UISuites {
  func agentOutsideScreens() -> E2ESuite {
    E2ESuite("agents-outside-screens", explicitOnly: true) { _ in }
  }
}
