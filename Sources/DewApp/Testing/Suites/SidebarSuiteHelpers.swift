#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The sidebar suites' (UISidebarDragScrollTests, UISidebarSideSectionTests, UISidebarNewPagePinTests,
// UINowPlayingTests, UISidebarAnimationTests) names for row sizes: the numbers from the shared metrics
// (`TabListRowMetrics`) or the app's own view of them.

/// `TabListDividerView.height(atTop:)` (Rows/TabListRowsViews.swift): a section label's row.
enum TabListDividerView {
  static func height(atTop: Bool) -> CGFloat { TabListRowMetrics.dividerHeight(atTop: atTop) }
}

/// `LockDropAreaView.height(width:)` (Rows/TabListRowsViews.swift): "Drop here to lock" in its outline.
enum LockDropAreaView {
  static func height(width: CGFloat, explains: Bool = false) -> CGFloat {
    TabListRowMetrics.lockDropAreaHeight(width: width, explains: explains)
  }
}

/// `WorkspaceActionsRow.rowHeight(atTop:)` (Rows/WorkspaceActionsRow.swift): the Tidy and Clear hairline's row.
enum WorkspaceActionsRow {
  static let height = TabListRowMetrics.actionsHeight
  static let roomBelow = TabListRowMetrics.actionsRoomBelow
  static func rowHeight(atTop: Bool) -> CGFloat { TabListRowMetrics.actionsRowHeight(atTop: atTop) }
}


/// `NowPlayingNotes`' box and the notes' start in it (NowPlaying/NowPlayingNotes.swift): the shared view's.
@MainActor
enum NowPlayingNotes {
  static let size = NowPlayingNotesView.size
  static let origin = NowPlayingNotesView.origin
}
