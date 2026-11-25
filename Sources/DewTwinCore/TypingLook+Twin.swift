import Foundation

extension TypingHaloLook {
  /// The look for the palette's resolved tone, as today's `TypingLook+SwiftUI.swift` (the twin's `ColorScheme`).
  public static func look(for tone: ColorScheme) -> TypingHaloLook { look(dark: tone == .dark) }
}
