import AppKit
import DewCore

// AgentEdgeGlowLayer.swift's twin half: the card's shape for the shared glow picture (`AgentGlowPicture`), as
// AgentEdgeGlowLayer+SwiftUI.swift's `RoundedRectangle` in the window's corner style (`WindowCorners`) draws it.

extension AgentGlowPicture {
  /// The card's shape in `rect`, `inset` in on every side with its corner shrunk by the same (SwiftUI's `InsetShape` of a
  /// `RoundedRectangle`, `strokeBorder`'s shape).
  static func cardPath(_ rect: CGRect, cornerRadius: CGFloat, inset: CGFloat = 0) -> CGPath {
    inset == 0 ? TwinShapes.roundedRect(rect, radius: cornerRadius)
      : TwinShapes.roundedRect(rect.insetBy(dx: inset, dy: inset), radius: max(0, cornerRadius - inset))
  }
}
