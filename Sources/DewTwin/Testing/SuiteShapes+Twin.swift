#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The shapes' maths the shared E2E suites check the drawn page against (UIEmptyWorkspaceTests), under today's names:
// today declares it on a SwiftUI view the twin leaves out (NewPageBackgroundView.swift). The same maths, line for line;
// keep it in step with today's. The agent box and brackets (UIAgentCursorTests, UIAgentPointTests) need nothing here:
// both apps compile Content/Feedback/AgentBoxShapes.swift.

/// `NewPageBackgroundView.look`: New Page's backdrop for the palette.
enum NewPageBackgroundView {
  @MainActor static func look(_ palette: Palette, on date: Date? = nil) -> NewPageBackdrop.Look { NewPageLook.look(palette, on: date) }
}
