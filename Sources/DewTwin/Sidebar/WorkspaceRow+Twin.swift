import AppKit
import DewCore

// The twin's side of the workspace row (WorkspaceRowView.swift, WorkspaceSwipe.swift): the row's controller, its slot
// plan and its swipe state are today's; the views they talk to are the twin's (Group2), under today's names.
typealias WorkspaceRowView = TwinWorkspaceRowView
typealias WorkspaceSwipeView = TwinWorkspaceSwipeView

/// The title's lifted circle under today's name (WorkspaceRowTitleView.swift's `WorkspaceRowTitleView.bubble`), for the
/// shared E2E that work out the drip's shape (`UIGlassLegibilityTests`' pour and shadow cases): the twin's title is
/// `TwinWorkspaceRowTitle`, the same 30 pt circle.
@MainActor
enum WorkspaceRowTitleView {
  static var bubble: CGFloat { TwinWorkspaceRowTitle.bubble }
}
