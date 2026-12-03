#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The sidebar's size and mode as a test found them, put back whole. Saving only `leftPanelWidth` misses the width the
/// sidebar opens at (`savedLeftPanelWidth`): any width of 180 pt or more set in between becomes it, and putting back a
/// hidden sidebar's 0 doesn't touch it. A test that set 240 from a hidden sidebar (a narrow window) left every later
/// test of a full run with a 240 pt sidebar.
@MainActor
struct E2ESidebarLayout {
  let width: CGFloat
  let opensAt: CGFloat
  let floating: Bool

  init(_ layout: LayoutState) {
    width = layout.leftPanelWidth
    opensAt = layout.savedLeftPanelWidth
    floating = layout.leftPanelFloatingEnabled
  }

  func restore(_ layout: LayoutState) {
    // A width the sidebar can show at becomes the one it opens at; then the mode and the live width, as they were.
    if opensAt >= LayoutState.minLeftPanelWidth { layout.leftPanelWidth = opensAt }
    layout.leftPanelFloatingEnabled = floating
    layout.leftPanelWidth = width
  }
}
