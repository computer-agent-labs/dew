#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The twin's side of UIUnseenRowFadeTests' yardstick (today's is UIUnseenRowFadeTests+SwiftUI.swift): the icon's fade
// plays in Core Animation (`TwinTabRow.layoutFaviconLook`), and the row lays out once, so the row layouts can't show it.
// Each new look of a row's icon is recorded with the opacity motion Core Animation got for it
// (`UnseenRowFade.iconLooksForTesting`): the half-second fade on screen, none while Dew is unseen and not in front.
extension UnseenRowFadeE2E {
  static var fadeLaysOutRowEachFrame: Bool { false }

  static func recordIconLooks(_ on: Bool) {
    UnseenRowFade.iconLooksForTesting = on ? [] : nil
  }

  static var iconLooks: [IconLook] {
    (UnseenRowFade.iconLooksForTesting ?? []).map { IconLook(page: $0.page, grey: $0.grey, fadeSeconds: $0.fadeSeconds) }
  }
}
