#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import SwiftUI

// Today's side of the twin's row-wake and label-size checks (UIRowWakeTests+Twin.swift): today's page rows are
// SwiftUI views, which SwiftUI diffs and draws again only for a changed value, and its labels are `Text`, so it has no
// `TwinLabel` size or `TwinTabRow` observation to count. Nothing is registered here.
extension UISuites {
  func addRowWakeTests(_ s: E2ESuite) {}
}
