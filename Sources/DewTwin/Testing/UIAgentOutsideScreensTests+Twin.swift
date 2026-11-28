import AppKit
import DewCore

// The explicit-only `agents-outside-screens` captures (UIAgentOutsideScreensTests.swift, on Config/twin-waiting.txt: they
// start a run from the composer, whose AppKit side comes with its port): an empty suite of that name on the twin
// until then.
extension UISuites {
  func agentOutsideScreens() -> E2ESuite {
    E2ESuite("agents-outside-screens", explicitOnly: true) { _ in }
  }
}
