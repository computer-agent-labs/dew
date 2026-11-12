import AppKit

// The twin's side of DragController+SwiftUI.swift: the drag previews are a later surface, so for
// now a drag shows no preview. Stub (TwinStub).

extension DragController {
  func showPanel(for subject: PreviewSubject, in window: NSWindow) {
    TwinStub.notBuilt("drag preview")
  }
}

/// The panel a drag preview rides in (DragController+SwiftUI.swift's): empty in the twin until previews are built.
final class DragPreviewPanel: NSPanel {
  func follow(_ screenPoint: CGPoint) {}
  func clear() {}
  func gulp(into target: @escaping @MainActor @Sendable () -> CGPoint?, duration: TimeInterval, landsAt: Double,
            landed: @escaping @MainActor @Sendable () -> Void) {
    landed()
    orderOut(nil)
  }
}
