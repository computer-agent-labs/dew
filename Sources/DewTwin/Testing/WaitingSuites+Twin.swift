import AppKit
import DewCore

// The `ui` suite's groups whose files wait for their surface (Config/twin-waiting.txt): registered as nothing in the
// twin, so they count as not done. Each goes when its file comes back.
extension UISuites {
  func addAgentCursorTests(_ s: E2ESuite) {}
  // UIAgentPointTests reads UIAgentCursorTests' CursorPage (waiting).
  func addAgentPointTests(_ s: E2ESuite) {}
  func addAppletsTests(_ s: E2ESuite) {}
  func addDragScrollTests(_ s: E2ESuite) {}
  func addNowPlayingTests(_ s: E2ESuite) {}
  func addSideSectionTests(_ s: E2ESuite) {}
  func addSidebarAnimationTests(_ s: E2ESuite) {}
  func addSidebarBottomTests(_ s: E2ESuite) {}
  func addQuickWorkspaceTests(_ s: E2ESuite) {}
  func addWorkspaceRowTests(_ s: E2ESuite) {}
  func addWindowsTests(_ s: E2ESuite) {}
  func addWindowsPersistWriteTest(_ s: E2ESuite) {}
  func addWindowsPersistVerifyTest(_ s: E2ESuite) {}
  func addNewPagePinTests(_ s: E2ESuite) {}
  func addLeftoverPagesTests(_ s: E2ESuite) {}
}

extension CommandTrackSuites {
  static func commandBarDogfoodTests(_ s: E2ESuite) {}
}

// The command-bar track's group whose file waits (CommandBarDogfoodSuites: it needs UIAppletsTests' applet fixtures):
// registered as nothing.
  // Waiting on others' files: UIAgentCursorTests calls UIAgentTests' `settledFrame` and `dewAs` (a SwiftUI file until its
  // agents panel window is split out); UIWindowsTests and UILeftoverPagesTests call UIAppletsTests'
  // `isolatePrivateAppletFixtures` (waiting).
