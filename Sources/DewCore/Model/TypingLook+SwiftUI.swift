import SwiftUI

extension TypingHaloLook {
  /// The look for the palette's resolved tone (`look(dark:)`).
  public static func look(for tone: ColorScheme) -> TypingHaloLook { look(dark: tone == .dark) }
}
