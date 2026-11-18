import AppKit
import DewCore

// The `ui` suite's groups whose files the twin can't compile yet (they import SwiftUI): registered as nothing in the
// twin, so they count as not done. Each goes when its file compiles in the twin.
extension UISuites {
  func addYourButtonsTests(_ s: E2ESuite) {}
  func addPopoverHoverTests(_ s: E2ESuite) {}
}
