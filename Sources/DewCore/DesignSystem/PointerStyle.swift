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

// MARK: - Buttons

public extension View {
  /// A button's pointer, carried by every Dew button style (and `.dewPlain`): the pointing hand while the button can be
  /// clicked, the arrow while it's disabled (the Update card's ↑ showed the arrow). `enabled`: the style's own disabled
  /// look says it can't be.
  func dewButtonPointer(enabled: Bool = true) -> some View { modifier(DewButtonPointerModifier(enabled: enabled)) }
}

private struct DewButtonPointerModifier: ViewModifier {
  let enabled: Bool
  @Environment(\.isEnabled) private var isEnabled

  func body(content: Content) -> some View {
    content.dewPointerStyle(enabled && isEnabled ? .link : nil)
  }
}

/// SwiftUI's `.plain` button, with the pointing hand (`dewButtonPointer`). Use it in place of `.plain`, except on a
/// `.menuStyle(.button)` Menu: that takes only a `ButtonStyle`, and this primitive style leaves it its default bezel. Such
/// a Menu keeps `.plain` with `.dewPointerStyle(.link)` (`make lint` checks it).
public struct DewPlainButtonStyle: PrimitiveButtonStyle {
  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    Button(configuration)
      .buttonStyle(.plain)
      .dewButtonPointer()
  }
}

public extension PrimitiveButtonStyle where Self == DewPlainButtonStyle {
  /// `.plain` with the pointing hand.
  static var dewPlain: DewPlainButtonStyle { DewPlainButtonStyle() }
}
