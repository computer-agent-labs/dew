import AppKit
import DewCore

// The `ui` suite's groups whose files wait for their surface (Config/twin-waiting.txt): registered as nothing in the
// twin, so they count as not done. Each goes when its file comes back.
extension UISuites {
  func addAgentCursorTests(_ s: E2ESuite) {}
  // UIAgentPointTests reads UIAgentCursorTests' CursorPage (waiting).
  func addAgentPointTests(_ s: E2ESuite) {}
  func addQuickWorkspaceTests(_ s: E2ESuite) {}
}

  // Waiting on others' files: UIAgentCursorTests calls UIAgentTests' `settledFrame` and `dewAs` (a SwiftUI file until its
  // agents panel window is split out); UIWindowsTests and UILeftoverPagesTests call UIAppletsTests'
  // `isolatePrivateAppletFixtures` (waiting).
