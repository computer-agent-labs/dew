#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The shapes' maths the shared E2E suites check the drawn page against (UIEmptyWorkspaceTests), under the names the
// suites use. The agent box and brackets (UIAgentCursorTests, UIAgentPointTests) need nothing here: they use
// Content/Feedback/AgentBoxShapes.swift.

/// `NewPageBackgroundView.look`: New Page's backdrop for the palette.
enum NewPageBackgroundView {
  @MainActor static func look(_ palette: Palette, on date: Date? = nil) -> NewPageBackdrop.Look { NewPageLook.look(palette, on: date) }
}
