import CoreGraphics
import DewCore

// The maths of the box round what an agent acts on or points out, with no view in it: today's SwiftUI overlays
// (AgentCursorOverlay's box, AgentPointOverlay's `AgentCornerBrackets`), the AppKit twin's Core Graphics paths
// (`TwinAgentShapes.brackets`, TwinAgentCursorOverlay) and the E2E suites that check the drawn page (UIAgentCursorTests,
// UIAgentPointTests) all read it from here, so the two apps and their tests can't drift apart.

/// The box round what the agent acts on: the pointing box's outset and corner.
enum AgentCursorBox {
  static func frame(_ box: CGRect) -> CGRect { AgentPointingLayout.box(box) }
  static func radius(_ frame: CGRect) -> CGFloat { min(8, frame.height / 2, frame.width / 2) }
}

/// The corner brackets' arms: each arm (with its curve) is a quarter of its side, at least the curve and 4 pt and at most
/// the curve and 12 pt, and never over 32 % of the side, so on a small button the brackets don't nearly meet and read as
/// a broken box.
enum AgentBrackets {
  static func arm(side: CGFloat, radius: CGFloat) -> CGFloat {
    min(max(side * 0.25, radius + 4), radius + 12, side * 0.32)
  }
}
