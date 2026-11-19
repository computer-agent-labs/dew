import AppKit
import DewCore
import Observation
import SwiftUI

// SwiftUI's side of AppIconController (AppIconController.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

/// The Dew logo in Dew's windows (the sign-in card and its intro, setup): the full tile of the icon picked in Settings ›
/// App icon, in the Mac's Light or Dark as on the Dock. A dev build's Dock wears the dev icon; its logo stays the pick.
struct DewLogoImage: View {
  var body: some View {
    let icons = AppIconController.shared
    DewImage.logoIcon(icons.choice.rawValue).resizable().interpolation(.high).aspectRatio(1, contentMode: .fit)
      .environment(\.colorScheme, icons.macDark ? .dark : .light)
  }
}

/// The Dew mark (`DewMark`) of the icon picked in Settings › App icon, `size` points across: its sun and glass wave
/// without the tile, in the Light or Dark look of the surface it's on (unlike `DewLogoImage`, which goes with the Mac's
/// mode as the Dock does). Follows a new pick at once.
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
