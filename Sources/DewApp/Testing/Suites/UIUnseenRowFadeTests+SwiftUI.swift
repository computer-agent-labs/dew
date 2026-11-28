#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// Today's side of UIUnseenRowFadeTests' yardstick (the twin's is UIUnseenRowFadeTests+Twin.swift): `TabRowIcon` fades
// with SwiftUI's `.opacity` / `.saturation` on `.easeInOut(duration: 0.5)`, and the row's hosting view lays out each
// frame of it, so the row layouts during the half second show the fade played; nothing records the icon's looks here.
extension UnseenRowFadeE2E {
  static var fadeLaysOutRowEachFrame: Bool { true }
  static func recordIconLooks(_ on: Bool) {}
  static var iconLooks: [IconLook] { [] }
}
