import AppKit
import DewCore

// The twin's side of the workspace row (WorkspaceRowView.swift, WorkspaceSwipe.swift): the row's controller, its slot
// plan and its swipe state are today's. Its views draw SwiftUI tiles today; the twin's native tiles are an M1 surface
//, so until then these are empty views that answer the controller (`TwinStub`).

final class WorkspaceRowView: NSView {
  func planChanged() { TwinStub.notBuilt("workspace row") }
  var dripTimeScale: Double = 1
  func layoutMovedWhileOpen() {}
  func revealCurrent() {}
  func reveal(_ workspace: Workspace) {}
  func registerDropFrames() {}
  func tile(at point: CGPoint) -> UUID? { nil }
  func scrollRow(with event: NSEvent) {}
  func finishListSlide() {}
  func animateOpen(generation: UInt64) {}
  func animateClose(generation: UInt64) {}
  func snapHidden() {}
  func nudgeEnd(_ step: Int) {}
  func stopAutoscroll() {}
  func autoscroll(atWindowTopLeft point: CGPoint) {}
}

final class WorkspaceSwipeView: NSView {
  func begin(previous: Workspace?, next: Workspace?) { TwinStub.notBuilt("workspace swipe") }
  func move(to x: CGFloat) {}
  func land(previous: Bool) {}
  func coverLive(with workspace: Workspace) {}
  func uncover(_ id: UUID) {}
  func prepareLive() {}
  func end() {}
  var isCovered: Bool { false }
}
