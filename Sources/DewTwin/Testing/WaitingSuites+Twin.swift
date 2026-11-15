import AppKit
import DewCore

// The `ui` suite's groups whose files wait for their surface (Config/twin-waiting.txt): registered as nothing in the
// twin, so they count as not done. Each goes when its file comes back.
extension UISuites {
  func addQuickWorkspaceTests(_ s: E2ESuite) {}
}
