import AppKit
import DewCore

// The Agents hub composer's tests (UIAgentComposerTests.swift) and its glass captures (DewAgentsGlassScreensTests.swift),
// both on Config/twin-waiting.txt: they drive today's composer views. None on the twin until it has the hub's composer;
// the explicit-only captures suite keeps its name there, empty.
extension UISuites {
  func addAgentComposerTests(_ s: E2ESuite) {}
}
