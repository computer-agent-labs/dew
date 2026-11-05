import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of AppIconController (AppIconController.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

/// The Dew mark (`DewMark`) of the icon picked in Settings › App icon, `size` points across: its sun and glass wave
/// without the tile, in the Light or Dark look of the surface it's on. Follows a new pick at once.
struct DewMarkImage: View {
  var size: CGFloat

  var body: some View {
    // The mark's picture by name (`DewImage.markName`), drawn from DewCore's bundle.
    Group {
      if let image = DewImage.nsImage(named: DewImage.markName(AppIconController.shared.choice.rawValue, points: size)) {
        Image(nsImage: image)
          .resizable()
          .interpolation(.high)
          .aspectRatio(1, contentMode: .fit)
      }
    }
    .frame(width: size, height: size)
  }
}
