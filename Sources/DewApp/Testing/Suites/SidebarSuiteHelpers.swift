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

/// `PinDropAreaView.height(width:)` (Rows/TabListRowsViews.swift): "Drop here to lock" in its outline.
enum PinDropAreaView {
  static func height(width: CGFloat, explains: Bool = false) -> CGFloat {
    TabListRowMetrics.pinDropAreaHeight(width: width, explains: explains)
  }
}

/// `WorkspaceActionsRow.rowHeight(atTop:)` (Rows/WorkspaceActionsRow.swift): the Tidy and Clear hairline's row.
enum WorkspaceActionsRow {
  static let height = TabListRowMetrics.actionsHeight
  static func rowHeight(atTop: Bool, followsHeader: Bool = false) -> CGFloat {
    TabListRowMetrics.actionsRowHeight(atTop: atTop, followsHeader: followsHeader)
  }
}


/// `NowPlayingNotes`' box and the notes' start in it (NowPlaying/NowPlayingNotes.swift): the shared view's.
@MainActor
enum NowPlayingNotes {
  static let size = NowPlayingNotesView.size
  static let origin = NowPlayingNotesView.origin
}
