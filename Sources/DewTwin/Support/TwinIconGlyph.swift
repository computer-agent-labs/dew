import AppKit
import DewCore

/// An `IconSpec` drawn as an image (DewCore/UI/Icons/IconGlyph.swift's `IconGlyph`, in Core Graphics), by the same rules:
/// glyphs (SF Symbols, the catalog's own, emoji) in a `size` × `height` box and never clipped to it, a symbol at the
/// font's size (or, `templateRendering`, scaled to fit the box), a loaded remote image filled into the box and clipped to
/// `imageCornerRadius`; an image not loaded yet shows its fallback glyph.
///
/// Not built yet: the faint plate behind a see-through site icon, the shortcuts icon (`TwinStub`).
@MainActor
enum TwinIconGlyph {
  struct Drawn {
    let image: CGImage
    /// Where the image goes, from the box's top left (a glyph wider than its box overflows it, centred).
    let frame: CGRect
  }

  struct Style {
    var color: NSColor?
    var fontSize: CGFloat
    var weight: NSFont.Weight = .regular
    var size: CGFloat
    var height: CGFloat
    var imageCornerRadius: CGFloat?
    var templateRendering = false
    var wantsAccent = false
  }

  static func draw(_ icon: IconSpec, _ style: Style, cache: CommandImageCache?, offline: Bool, appearance: NSAppearance,
                   scale: CGFloat) -> Drawn? {
    switch icon {
    case .symbol(let name):
      return text(name, style, appearance: appearance, scale: scale)
    case .custom(let name):
      return custom(name, style, appearance: appearance, scale: scale)
    case .favicon(let page, let fallback):
      if let url = FaviconURL.forPage(page), let image = cache?.image(for: url, wantsAccent: style.wantsAccent, offline: offline) {
        TwinStub.notBuilt("favicon plate in command rows")
        return remote(image, style, scale: scale)
      }
      return text(fallback, style, appearance: appearance, scale: scale)
    case .image(let url, let fallback):
      if let image = cache?.image(for: url, wantsAccent: style.wantsAccent, offline: offline) { return remote(image, style, scale: scale) }
      return text(fallback, style, appearance: appearance, scale: scale)
    case .asset(let name):
      guard let image = NSImage(named: name) else { return nil }
      return fitted(image, in: CGSize(width: style.size, height: style.height), tint: nil, appearance: appearance, scale: scale)
    case .shortcuts:
      TwinStub.notBuilt("shortcuts icon")
      return nil
    }
  }

  private static func text(_ name: String, _ style: Style, appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    guard !name.isEmpty else { return nil }
    let box = CGSize(width: style.size, height: style.height)
    switch IconTextKind.classify(name) {
    case .emoji(let emoji):
      let string = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: style.fontSize)])
      let s = string.size()
      let canvas = CGSize(width: max(box.width, ceil(s.width)), height: max(box.height, ceil(s.height)))
      return render(canvas, box: box, appearance: appearance, scale: scale) { rect in
        string.draw(at: CGPoint(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2))
      }
    case .custom(let symbol):
      return custom(symbol.rawValue, style, appearance: appearance, scale: scale)
    case .symbol(let symbol):
      let config = NSImage.SymbolConfiguration(pointSize: style.fontSize, weight: style.weight)
      guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
      let tint = style.color ?? .labelColor
      if style.templateRendering {
        return fitted(image, in: box, tint: tint, appearance: appearance, scale: scale)
      }
      return natural(image, box: box, tint: tint, appearance: appearance, scale: scale)
    }
  }

  private static func custom(_ name: String, _ style: Style, appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    guard let image = DewImage.nsImage(named: name) else { return nil }
    // At the font's size (the catalog's symbols are drawn as text would be), never scaled to the box.
    let height = style.fontSize * 1.2
    let sized = NSImage(size: CGSize(width: image.size.width * height / max(1, image.size.height), height: height), flipped: false) { rect in
      image.draw(in: rect)
      return true
    }
    return natural(sized, box: CGSize(width: style.size, height: style.height), tint: style.color ?? .labelColor,
                   appearance: appearance, scale: scale)
  }

  /// A glyph at its own size, centred on the box (overflowing it when wider).
  private static func natural(_ image: NSImage, box: CGSize, tint: NSColor?, appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    let s = image.size
    let canvas = CGSize(width: max(box.width, s.width), height: max(box.height, s.height))
    return render(canvas, box: box, appearance: appearance, scale: scale) { rect in
      draw(image, in: CGRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height), tint: tint)
    }
  }

  /// `.resizable().aspectRatio(.fit)` in the box.
  private static func fitted(_ image: NSImage, in box: CGSize, tint: NSColor?, appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    let s = image.size
    guard s.width > 0, s.height > 0 else { return nil }
    let k = min(box.width / s.width, box.height / s.height)
    let w = s.width * k, h = s.height * k
    return render(box, box: box, appearance: appearance, scale: scale) { rect in
      draw(image, in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h), tint: tint)
    }
  }

  /// A loaded image `.fill`ed into the box, clipped to it and its corners.
  private static func remote(_ image: NSImage, _ style: Style, scale: CGFloat) -> Drawn? {
    let box = CGSize(width: style.size, height: style.height)
    let s = image.size
    guard s.width > 0, s.height > 0 else { return nil }
    let k = max(box.width / s.width, box.height / s.height)
    let w = s.width * k, h = s.height * k
    return render(box, box: box, appearance: NSAppearance(named: .aqua)!, scale: scale) { rect in
      if let radius = style.imageCornerRadius {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
      } else {
        NSBezierPath(rect: rect).addClip()
      }
      image.draw(in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
    }
  }

  private static func draw(_ image: NSImage, in rect: CGRect, tint: NSColor?) {
    guard let tint else { image.draw(in: rect); return }
    // A template's shape in the tint (`foregroundColor`).
    let tinted = NSImage(size: rect.size, flipped: false) { r in
      image.draw(in: r)
      tint.set()
      r.fill(using: .sourceAtop)
      return true
    }
    tinted.draw(in: rect)
  }

  /// Draws into a `canvas`-sized image (y up), `body` given the box centred in it.
  private static func render(_ canvas: CGSize, box: CGSize, appearance: NSAppearance, scale: CGFloat,
                             _ body: (CGRect) -> Void) -> Drawn? {
    guard canvas.width > 0, canvas.height > 0,
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(canvas.width * scale)), pixelsHigh: Int(ceil(canvas.height * scale)),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = canvas
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    appearance.performAsCurrentDrawingAppearance {
      body(CGRect(x: (canvas.width - box.width) / 2, y: (canvas.height - box.height) / 2, width: box.width, height: box.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let image = rep.cgImage else { return nil }
    return Drawn(image: image, frame: CGRect(x: (box.width - canvas.width) / 2, y: (box.height - canvas.height) / 2,
                                             width: canvas.width, height: canvas.height))
  }
}
