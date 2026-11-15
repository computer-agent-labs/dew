import AppKit
import DewCore

// The Settings suite's picture of the Dew logo as the twin's windows draw it (`TwinDewMark`, today's
// `DewLogoImage`; UIPreferencesTests+SwiftUI.swift is today's).
extension UISuites {
  /// The logo in Dew's windows, `points` across, at 1 px a point.
  @MainActor static func dewLogoPicture(points: CGFloat) -> NSImage? {
    let size = CGSize(width: points, height: points)
    return TwinDewMark.image(points: points, appearance: NSAppearance.currentDrawing(), scale: 1)
      .map { NSImage(cgImage: $0, size: size) }
  }
}
