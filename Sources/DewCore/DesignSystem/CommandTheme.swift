import SwiftUI

/// Palette values the command bar and modals draw with, read from the shell's environment `Palette` — falling back to
/// the static Dew colours when no palette is injected (previews, snapshots).
public struct CommandTheme {
  public var background: Color
  public var accent: Color
  public var accentAlt: Color
  public var accentHereModifier: Color
  public var isMagic: Bool

  @MainActor public init(_ palette: Palette?) {
    background = palette?.background ?? .staticBackground
    accent = palette?.accent ?? .accentMain
    accentAlt = palette?.accentAlt ?? .accentSide
    accentHereModifier = palette?.accentHereModifier ?? Swatch.raspberry
    isMagic = palette?.setting == .magic
  }
}
