import AppKit
import DewCore

// The sidebar suites' (UISidebarDragScrollTests, UISidebarSideSectionTests, UISidebarNewPagePinTests, UINowPlayingTests,
// UISidebarAnimationTests) names for today's SwiftUI views' sizes, which live in SwiftUI files the twin leaves out: the
// same numbers, from the shared metrics those views read (`TabListRowMetrics`) or the twin's own view of them.

/// `TabListDividerView.height(atTop:)` (Rows/TabListRowsViews.swift): a section label's row.
enum TabListDividerView {
  static func height(atTop: Bool) -> CGFloat { TabListRowMetrics.dividerHeight(atTop: atTop) }
}

/// `LockDropAreaView.height(width:)` (Rows/TabListRowsViews.swift): "Drop here to lock" in its outline.
enum LockDropAreaView {
  // On the main actor, as main's `TabListRowMetrics.lockDropAreaHeight` now is (the twin's Debug build stopped here).
  @MainActor static func height(width: CGFloat) -> CGFloat { TabListRowMetrics.lockDropAreaHeight(width: width) }
}

/// `WorkspaceActionsRow.rowHeight(atTop:)` (Rows/WorkspaceActionsRow.swift): the Tidy and Clear hairline's row.
enum WorkspaceActionsRow {
  static let height = TabListRowMetrics.actionsHeight
  static let roomBelow = TabListRowMetrics.actionsRoomBelow
  static func rowHeight(atTop: Bool) -> CGFloat { TabListRowMetrics.actionsRowHeight(atTop: atTop) }
}

/// Today's player card (NowPlaying/NowPlayingCard.swift) is the twin's (`TwinNowPlayingCard`): its sizes by that name.
typealias NowPlayingCard = TwinNowPlayingCard

/// `FadingDropTargetView`'s fade record (Shell/ShellChrome.swift): the split screen's drop target's fades, counted where
/// they're scheduled (`TwinSplitDropTarget` records each one), for UISidebarAnimationTests.
@MainActor
enum FadingDropTargetView {
  private(set) static var fadeCount = 0
  private(set) static var lastFade: (from: Float, to: Float, duration: CFTimeInterval)?

  static func record(from: Float, to: Float, duration: CFTimeInterval) {
    fadeCount += 1
    lastFade = (from, to, duration)
  }
}

/// `NowPlayingNotes`' box and the notes' start in it (NowPlaying/NowPlayingNotes.swift): the shared view's.
@MainActor
enum NowPlayingNotes {
  static let size = NowPlayingNotesView.size
  static let origin = NowPlayingNotesView.origin
}
