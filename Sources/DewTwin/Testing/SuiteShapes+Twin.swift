import AppKit
import DewCore

// The shapes' maths the shared E2E suites check the drawn page against (UIAgentCursorTests, UIAgentPointTests,
// UIEmptyWorkspaceTests), under today's names: today declares them on SwiftUI views the twin leaves out
// (AgentPointOverlay.swift's `AgentCornerBrackets`, AgentCursorOverlay.swift's `AgentCursorBox`,
// NewPageBackgroundView.swift). The same maths, line for line; keep them in step with today's.

/// `AgentCornerBrackets.arm`: one corner bracket's arm along a side of `side` points with corners of `radius`.
enum AgentCornerBrackets {
  static func arm(side: CGFloat, radius: CGFloat) -> CGFloat {
    min(max(side * 0.25, radius + 4), radius + 12, side * 0.32)
  }
}

/// `AgentCursorBox`: the target box's frame round a page box, and its corner.
enum AgentCursorBox {
  static func frame(_ box: CGRect) -> CGRect { AgentPointingLayout.box(box) }
  static func radius(_ frame: CGRect) -> CGFloat { min(8, frame.height / 2, frame.width / 2) }
}

/// `NewPageBackgroundView.look`: New Page's backdrop for the palette.
enum NewPageBackgroundView {
  @MainActor static func look(_ palette: Palette, on date: Date? = nil) -> NewPageBackdrop.Look { NewPageLook.look(palette, on: date) }
}
