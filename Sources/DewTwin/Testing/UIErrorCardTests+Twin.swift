#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension RaccoonE2E {
  /// The error card alone at `size`, for "at 240×200 pt, the smallest card that offers Find the Raccoon"
  /// (UIErrorCardTests.swift): the twin's `TwinErrorPage` (today's `ErrorPageView`, UIErrorCardTests+SwiftUI.swift), with
  /// no band over it.
  static func smallCard(app: AppState, tab: BrowserTab, error: LoadError, size: CGSize) -> NSView {
    let card = TwinErrorPage(app: app, tab: tab, error: error)
    card.frame = NSRect(origin: .zero, size: size)
    card.autoresizingMask = [.width, .height]
    return card
  }
}
