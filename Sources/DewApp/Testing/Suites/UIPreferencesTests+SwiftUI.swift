import AppKit
import DewCore
import SwiftUI

// The Settings suite's picture of the Dew logo as Dew's windows draw it (`DewLogoImage`, a SwiftUI view): in a file of
// its own, so UIPreferencesTests.swift builds in the AppKit twin, which draws the logo its own way
// (DewTwin/Testing/UIPreferencesTests+Twin.swift).
extension UISuites {
  /// The logo in Dew's windows, `points` across, at 1 px a point.
  @MainActor static func dewLogoPicture(points: CGFloat) -> NSImage? {
    ImageRenderer(content: DewLogoImage().frame(width: points, height: points)).nsImage
  }
}
