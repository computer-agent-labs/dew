import AppKit
import DewCore

// Names of today's SwiftUI views that shared code the twin compiles calls (main from 2afe87358): the twin
// leaves those views' files out, so it gives the names here, doing what the twin needs of them.

/// Today's `FindBarView` (Content/Feedback/FindBarView.swift) in AppKit: the commands open and close a page's find bar
/// through `setShown` (main a9153621f), under the bar's slide. A page card slides its bar only when the change comes
/// with it (opening or closing, not another page's bar shown); a mini-window and a Peek slide on every change.
enum FindBarView {
  /// The bar's slide in and out, the same over a page in a pane, a mini-window's page and a Peek.
  static let slide: Animation = .easeInOut(duration: 0.2)

  /// Opens or closes `find`'s bar, sliding (as the app's animations allow).
  @MainActor static func setShown(_ shown: Bool, for find: any FindInPageState) {
    withAppAnimation(slide) { find.isFinding = shown }
  }
}

/// Today's `SyncBrowserModalView` (Import/Views/SyncBrowserViews.swift): the import sheet's fixed height on every step and
/// its room under it in a short window (main d9b2829ed), which the command-bar track's import test reads and the twin's
/// sheet (`TwinSyncBrowserModalView`) is sized by.
enum SyncBrowserModalView {
  static let preferredHeight: CGFloat = 568
  static let bottomClearance: CGFloat = 24
}
