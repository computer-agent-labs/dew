import AppKit
import DewCore

// The sidebar suites' (UISidebarDragScrollTests, UISidebarSideSectionTests, UISidebarNewPagePinTests, UINowPlayingTests,
// UISidebarAnimationTests) names for today's SwiftUI views' sizes, which live in SwiftUI files the twin leaves out: the
// same numbers, from the shared metrics those views read (`TabListRowMetrics`) or the twin's own view of them.

/// `TabListDividerView.height(atTop:)` (Rows/TabListRowsViews.swift): a section label's row.
enum TabListDividerView {
  static func height(atTop: Bool) -> CGFloat { TabListRowMetrics.dividerHeight(atTop: atTop) }
}

/// `LockDropAreaView.height(width:explains:)` (Rows/TabListRowsViews.swift): "Drop here to lock" in its outline; explaining
/// (the tour's sidebar step), as tall as its words need. On the main actor, as the metric it reads (main 4b2f50d89).
@MainActor
enum LockDropAreaView {
  static func height(width: CGFloat, explains: Bool = false) -> CGFloat { TabListRowMetrics.lockDropAreaHeight(width: width, explains: explains) }
}

/// `WorkspaceActionsRow.rowHeight(atTop:)` (Rows/WorkspaceActionsRow.swift): the Tidy and Clear hairline's row.
enum WorkspaceActionsRow {
  static let height = TabListRowMetrics.actionsHeight
  static let roomBelow = TabListRowMetrics.actionsRoomBelow
  static func rowHeight(atTop: Bool) -> CGFloat { TabListRowMetrics.actionsRowHeight(atTop: atTop) }
}

/// Today's player card (NowPlaying/NowPlayingCard.swift) is the twin's (`TwinNowPlayingCard`): its sizes by that name.
typealias NowPlayingCard = TwinNowPlayingCard

/// `NowPlayingNotes`' box and the notes' start in it (NowPlaying/NowPlayingNotes.swift): the shared view's.
@MainActor
enum NowPlayingNotes {
  static let size = NowPlayingNotesView.size
  static let origin = NowPlayingNotesView.origin
}
