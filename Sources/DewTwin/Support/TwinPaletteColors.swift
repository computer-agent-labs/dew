import AppKit
import DewCore

/// The palette's colours as plain values, for the port rule: a view reads them through a
/// value-compared `TwinObservation` (`TwinPaletteColors.observe`) into a stored copy and lays out and draws from that
/// copy, never from the @Observable palette. A palette write that changes none of them lays nothing out.
struct TwinPaletteColors: Equatable {
  var background: NSColor = .staticBackground
  var accent: NSColor = .accentMain
  var accentAlt: NSColor = .accentSide
  var incognito = false
  var glassFrame = false
  var frameGlassBoost: Double = 0
  var resolvedColorScheme: ColorScheme = .light

  init() {}

  @MainActor init(_ palette: Palette?) {
    guard let palette else { return }
    background = palette.background
    accent = palette.accent
    accentAlt = palette.accentAlt
    incognito = palette.incognito
    glassFrame = palette.glassFrame
    frameGlassBoost = palette.frameGlassBoost
    resolvedColorScheme = palette.resolvedColorScheme
  }

  /// `Palette.frameFill`.
  var frameFill: NSColor { glassFrame ? .clear : background }

  /// `Palette.frameGlassFillOpacity(dark:)`.
  @MainActor func frameGlassFillOpacity(dark: Bool) -> Double {
    #if DEW_MAX_GLASS
    if !incognito, let fill = MaxGlass.fill { return fill.opacity(dark: dark) }
    #endif
    return incognito ? InkGlass.glassFillOpacity : min(1, Palette.glassFillOpacity(dark: dark) + frameGlassBoost)
  }

  /// Follows `palette()`'s colours: `apply` gets the new copy each time one of them changes (not at the start: the view
  /// takes `TwinPaletteColors(palette())` itself as it's made).
  @MainActor static func observe(_ palette: @escaping @MainActor () -> Palette?, fileID: String = #fileID, line: Int = #line,
                                 _ apply: @escaping @MainActor (TwinPaletteColors) -> Void) -> TwinObservation {
    TwinObservation(value: { TwinPaletteColors(palette()) }, changed: { _ in apply(TwinPaletteColors(palette())) },
                    fileID: fileID, line: line)
  }
}
