import Foundation
import SwiftUI

private enum PointerStylePolicy {
  static let hiddenDesktopTest = ProcessInfo.processInfo.arguments.contains("--e2e-background")
}

public extension View {
  /// Hidden-desktop tests never own the hardware pointer. On macOS 27, SwiftUI's pointer invalidation can trap
  /// while their windows move between Spaces. Omit cursor styling in that harness mode; normal app behavior is
  /// unchanged. Cursor appearance must be checked in a foreground run.
  @ViewBuilder
  func dewPointerStyle(_ style: PointerStyle?) -> some View {
    if PointerStylePolicy.hiddenDesktopTest {
      self
    } else {
      pointerStyle(style)
    }
  }
}
