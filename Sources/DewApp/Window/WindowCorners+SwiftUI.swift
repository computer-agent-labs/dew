import SwiftUI

// SwiftUI's side of `WindowCorners` (WindowCorners.swift): kept apart so the AppKit twin shares the
// radius and the layer curve without SwiftUI.

extension WindowCorners {
  /// The curve of the window's corners: continuous from macOS 26, circular before.
  static var style: RoundedCornerStyle {
    if #available(macOS 26, *) { return .continuous }
    return .circular
  }
}
