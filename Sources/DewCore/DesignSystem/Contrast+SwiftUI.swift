import AppKit
import SwiftUI
import Synchronization

// SwiftUI's side of the contrast maths (Contrast.swift): kept apart so the AppKit twin shares the
// maths without SwiftUI.

extension Color {
  /// This ink, to be drawn at `opacity`, where it reads on `fill` (`minimum`, text by default); else with its lightness
  /// moved until it does, else near-black or white (`RGBA.readableInk`). Resolved per appearance; a translucent fill is
  /// taken over the appearance's window background.
  public func readable(on fill: Color, minimum: Double = Contrast.text, opacity: Double = 1) -> Color {
    let ink = NSColor(self), fill = NSColor(fill)
    return .dynamic { appearance in
      guard let rawFill = fill.srgbRGBA(in: appearance) else { return ink }
      let base = ColorMath.isDark(appearance) ? RGBA(r: 0.12, g: 0.12, b: 0.12) : RGBA(r: 1, g: 1, b: 1)
      let surface = rawFill.composited(over: base)
      let preferred = ink.srgbRGBA(in: appearance)
      let chosen = ReadableInkCache.shared.ink(on: surface, preferring: preferred, minimum: minimum, opacity: opacity)
      return chosen == preferred ? ink : chosen.nsColor
    }
  }
}

extension Color {
  /// This (translucent) colour over `base` as one opaque colour, per appearance: the surface a chip's ink is read on.
  public func flattened(over base: Color) -> Color {
    let top = NSColor(self), bottom = NSColor(base)
    return .dynamic { appearance in
      guard let t = top.srgbRGBA(in: appearance), let b = bottom.srgbRGBA(in: appearance) else { return top }
      let window = ColorMath.isDark(appearance) ? RGBA(r: 0.12, g: 0.12, b: 0.12) : RGBA(r: 1, g: 1, b: 1)
      return t.composited(over: b.composited(over: window)).nsColor
    }
  }
}

/// Memo of `RGBA.readableInk` for dynamic colours, which resolve on every draw (a pure-function cache, like
/// `ColorOperationCache`).
final class ReadableInkCache: Sendable {
  private struct Key: Hashable {
    var surface: RGBA
    var preferred: RGBA?
    var minimum: Double
    var opacity: Double
  }

  private let storage = Mutex<[Key: RGBA]>([:])

  func ink(on surface: RGBA, preferring preferred: RGBA?, minimum: Double, opacity: Double) -> RGBA {
    let key = Key(surface: surface, preferred: preferred, minimum: minimum, opacity: opacity)
    if let hit = storage.withLock({ $0[key] }) { return hit }
    let value = surface.readableInk(preferring: preferred, minimum: minimum, opacity: opacity)
    storage.withLock { table in
      if table.count >= 1000 { table.removeAll(keepingCapacity: true) }
      table[key] = value
    }
    return value
  }

  static let shared = ReadableInkCache()
}
