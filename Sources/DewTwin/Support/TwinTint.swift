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
}
