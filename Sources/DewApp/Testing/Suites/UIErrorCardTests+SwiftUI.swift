#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

extension RaccoonE2E {
  /// The error card alone at `size`, on the window's background, for "at 240×200 pt, the smallest card that offers Find
  /// the Raccoon" (UIErrorCardTests.swift): today's `ErrorPageView` (the twin's `TwinErrorPage`,
  /// UIErrorCardTests+Twin.swift).
  static func smallCard(app: AppState, tab: BrowserTab, error: LoadError, size: CGSize) -> NSView {
    NSHostingView(rootView: ErrorPageView(tab: tab, error: error)
      .frame(width: size.width, height: size.height).environment(app).environment(app.palette)
      .background(Color(nsColor: .windowBackgroundColor)))
  }
}
