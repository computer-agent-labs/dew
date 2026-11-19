import AppKit

/// A template image in a colour (SwiftUI's `.foregroundStyle` on a template image): the glyph at the colour's alpha,
/// then the colour, opaque, on its pixels. Filling a see-through colour `.sourceAtop` kept part of the glyph's own black
/// under it, so a 65 % ink came out darker than today's.
enum TwinTint {
  static func draw(_ image: NSImage, in rect: NSRect, color: NSColor) {
    let c = color.usingColorSpace(.extendedSRGB) ?? color
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: c.alphaComponent)
    c.withAlphaComponent(1).set()
    rect.fill(using: .sourceAtop)
  }

  /// `symbol` (an SF Symbol image, its configuration applied) in `color` as an image of its own, its alignment rect kept:
  /// for a symbol drawn somewhere that takes an image (a text attachment, a button). A one-colour palette configuration
  /// (`.applying(.init(paletteColors: [color]))`) puts a see-through colour's alpha on the glyph twice (a 50 % ink came out
  /// at about 25 %); this draws it once, as SwiftUI's `foregroundStyle` does.
  static func image(_ symbol: NSImage, color: NSColor) -> NSImage {
    let template = symbol.copy() as? NSImage ?? symbol
    template.isTemplate = true
    let tinted = NSImage(size: symbol.size, flipped: false) { rect in
      draw(template, in: rect, color: color)
      return true
    }
    tinted.alignmentRect = symbol.alignmentRect
    return tinted
  }
}
