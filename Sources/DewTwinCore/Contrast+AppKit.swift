import AppKit

// The twin's side of the contrast maths (Contrast+SwiftUI.swift's, on NSColor; docs/app-ui.md).

public extension NSColor {
  /// This ink, to be drawn at `opacity`, where it reads on `fill` (`minimum`, text by default); else with its lightness
  /// moved until it does, else near-black or white (`RGBA.readableInk`). Resolved per appearance; a translucent fill is
  /// taken over the appearance's window background.
  func readable(on fill: NSColor, minimum: Double = Contrast.text, opacity: Double = 1) -> NSColor {
    let ink = self
    return .dynamic { appearance in
      guard let rawFill = fill.srgbRGBA(in: appearance) else { return ink }
      let base = ColorMath.isDark(appearance) ? RGBA(r: 0.12, g: 0.12, b: 0.12) : RGBA(r: 1, g: 1, b: 1)
      let surface = rawFill.composited(over: base)
      let preferred = ink.srgbRGBA(in: appearance)
      let chosen = ReadableInkCache.shared.ink(on: surface, preferring: preferred, minimum: minimum, opacity: opacity)
      return chosen == preferred ? ink : chosen.nsColor
    }
  }

  /// This colour laid over `base` (itself over the appearance's window background), as one opaque colour.
  func flattened(over base: NSColor) -> NSColor {
    let top = self, bottom = base
    return .dynamic { appearance in
      guard let t = top.srgbRGBA(in: appearance), let b = bottom.srgbRGBA(in: appearance) else { return top }
      let window = ColorMath.isDark(appearance) ? RGBA(r: 0.12, g: 0.12, b: 0.12) : RGBA(r: 1, g: 1, b: 1)
      return t.composited(over: b.composited(over: window)).nsColor
    }
  }
}
