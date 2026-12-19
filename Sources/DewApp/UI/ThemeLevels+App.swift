import AppKit
import DewCore

extension ThemeLevels {
  /// The app's theme's levels, for a small shared view no owner hands a palette to (a row's action button, a copy
  /// field): read when it draws, so a hover or a press takes the theme's level (design rule C18). A view that has its
  /// app reads `app.palette.levels` instead, and one that must change with the theme at once observes the palette.
  @MainActor static var app: ThemeLevels { (NSApp.delegate as? AppDelegate)?.appState?.palette.levels ?? .fixed }

  /// The app's theme's light for a key on its glass (a keycap in a toast, a prompt or a row: design rule G2).
  @MainActor static func keyLight(in appearance: NSAppearance) -> RimLight {
    app.rim(dark: ColorMath.isDark(appearance), on: app.background1.rgba(for: appearance))
  }
}
