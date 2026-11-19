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
    return NewPageBackdrop.pick(on: pinnedDate ?? date ?? Date()).look(dark: dark)
  }

  /// DevTools: `--ui-date=YYYY-MM-DD` pins the day the new page's gradient is picked for (it changes by day), so two
  /// builds' pictures taken either side of midnight show the same one. Nil: today.
  static let pinnedDate: Date? = {
    guard let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-date=") }) else { return nil }
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    // Noon, so no time zone moves it to another day.
    return formatter.date(from: String(arg.dropFirst("--ui-date=".count))).map { $0.addingTimeInterval(12 * 3600) }
  }()
}
