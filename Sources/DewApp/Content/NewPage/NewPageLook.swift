import DewCore
import Foundation

/// The new page's backdrop look for the theme (`NewPageBackgroundView.look`): SwiftUI-free, so the AppKit twin
/// shares it.
enum NewPageLook {
  @MainActor static func look(_ palette: Palette, on date: Date? = nil) -> NewPageBackdrop.Look {
    let dark = switch palette.setting {
    case .light: false
    case .dark: true
    case .system, .magic: palette.systemIsDark
    case .custom: palette.customTheme.appearance.isDark(systemIsDark: palette.systemIsDark)
    }
    // The Custom theme's new page is its own colours, softer (`CustomTheme.newPageColors`).
    if palette.setting == .custom { return palette.customTheme.newPageLook(dark: dark) }
    return NewPageBackdrop.pick(on: date ?? Date()).look(dark: dark)
  }
}
