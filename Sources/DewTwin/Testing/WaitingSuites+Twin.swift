import AppKit
import DewCore

// The `ui` suite's groups whose files wait for their surface (Config/twin-waiting.txt): registered as nothing in the
// twin, so they count as not done. Each goes when its file comes back.
extension UISuites {
  func addPreferencesTests(_ s: E2ESuite) {}
  func addTweaksTests(_ s: E2ESuite) {}
  func addDewCoveredWindowTests(_ s: E2ESuite) {}
  func addDewCommandLineTests(_ s: E2ESuite) {}
  func addDewPageTextTests(_ s: E2ESuite) {}
  func addAgentTests(_ s: E2ESuite) {}
  func addMiniWindowReturnTests(_ s: E2ESuite) {}
  func addSidebarFolderTests(_ s: E2ESuite) {}
  func addAgentCursorTests(_ s: E2ESuite) {}
  func addAgentPointTests(_ s: E2ESuite) {}
  func addAirTrafficTests(_ s: E2ESuite) {}
  func addAppletsTests(_ s: E2ESuite) {}
  func addComebackTests(_ s: E2ESuite) {}
  func addCrashNoteTests(_ s: E2ESuite) {}
  func addDewAgentPageTests(_ s: E2ESuite) {}
  func addDewAgentPermissionTests(_ s: E2ESuite) {}
  func addDewAgentSwitchTests(_ s: E2ESuite) {}
  func addDewCDPTests(_ s: E2ESuite) {}
  func addDewConnectTests(_ s: E2ESuite) {}
  func addDewMCPTests(_ s: E2ESuite) {}
  func addDragScrollTests(_ s: E2ESuite) {}
  func addEmptyWorkspaceTests(_ s: E2ESuite) {}
  func addLagTests(_ s: E2ESuite) {}
  func addMiniWindowDisplayTests(_ s: E2ESuite) {}
  func addMiniWindowDropdownPerfTests(_ s: E2ESuite) {}
  func addMiniWindowLeftoverTests(_ s: E2ESuite) {}
  func addMiniWindowPolishTests(_ s: E2ESuite) {}
  func addMiniWindowWorkspaceListTests(_ s: E2ESuite) {}
  func addNowPlayingTests(_ s: E2ESuite) {}
  func addLazySearchKeysTests(_ s: E2ESuite) {}
  func addPeekTests(_ s: E2ESuite) {}
  func addReportsTests(_ s: E2ESuite) {}
  func addSendToAgentTests(_ s: E2ESuite) {}
  func addSideSectionTests(_ s: E2ESuite) {}
  func addSidebarAnimationTests(_ s: E2ESuite) {}
  func addSidebarBottomTests(_ s: E2ESuite) {}
  func addSidebarHoverTests(_ s: E2ESuite) {}
  func addSiteDeviceMoveTests(_ s: E2ESuite) {}
  func addSiteDeviceTests(_ s: E2ESuite) {}
  func addQuickWorkspaceTests(_ s: E2ESuite) {}
  func addToolTipTests(_ s: E2ESuite) {}
  func addUnifiedTopBarTests(_ s: E2ESuite) {}
  func addWindowFullScreenTests(_ s: E2ESuite) {}
  func addWorkspaceRowTests(_ s: E2ESuite) {}
  func addFloatingSidebarPanelTests(_ s: E2ESuite) {}
  func addWindowsTests(_ s: E2ESuite) {}
  func addWindowsPersistWriteTest(_ s: E2ESuite) {}
  func addWindowsPersistVerifyTest(_ s: E2ESuite) {}
  func addNewPagePinTests(_ s: E2ESuite) {}
  func addLeftoverPagesTests(_ s: E2ESuite) {}
  func addLazySearchAnswerTests(_ s: E2ESuite) {}
}

// The account suite's groups whose files wait (SetupFlowTests, SigmaOSMoveTests): registered as nothing.
extension DewAccountSuites {
  func addSetupTests(_ s: E2ESuite) {}
  func addSigmaOSMoveTests(_ s: E2ESuite) {}
}

// The command-bar track's groups whose files wait (ExtensionActionTests, KeyboardTypingSuites, KeyboardLayoutSuites,
// InlineMenuSuites, CommandBarFieldSuites, CommandBarDogfoodSuites): registered as nothing.
extension CommandTrackSuites {
  static func addExtensionActionTests(_ s: E2ESuite, requires web: Set<E2ERequirement>) {}
  static func keyboardTests(_ s: E2ESuite) {}
  static func keyboardLayoutTests(_ s: E2ESuite) {}
  static func inlineMenuTests(_ s: E2ESuite) {}
  static func commandBarFieldTests(_ s: E2ESuite) {}
  static func commandBarDogfoodTests(_ s: E2ESuite) {}
}
