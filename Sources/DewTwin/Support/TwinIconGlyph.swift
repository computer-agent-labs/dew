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
    /// The key caps' theme (`.shortcuts`); nil: the static colours.
    var palette: Palette? = nil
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
        return remote(image, style, scale: scale, plateOn: appearance)
      }
      return text(fallback, style, appearance: appearance, scale: scale)
    case .image(let url, let fallback):
      if let image = cache?.image(for: url, wantsAccent: style.wantsAccent, offline: offline) { return remote(image, style, scale: scale) }
      return text(fallback, style, appearance: appearance, scale: scale)
    case .asset(let name):
      guard let image = NSImage(named: name) else { return nil }
      return fitted(image, in: CGSize(width: style.size, height: style.height), tint: nil, appearance: appearance, scale: scale)
    case .shortcuts(let keys, let changedTo):
      return shortcuts(keys, changedTo: changedTo, style, appearance: appearance, scale: scale)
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
  /// `IconGlyph.shortcuts`: the keys as caps two thirds of the box (primary), 2 pt apart, and with `changedTo` "is now"
  /// (rounded semibold, half a cap, secondary, 4 pt either side) then the new keys; a sixth of a cap above and below. At
  /// its own width, centred on the box.
  private static func shortcuts(_ keys: [String], changedTo: [String]?, _ style: Style, appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    let keySize = style.size * (2 / 3)
    func caps(_ tokens: [String]) -> [TwinKeycap.Drawn] {
      tokens.compactMap { TwinKeycap.image($0, size: keySize, style: .primary, palette: style.palette, appearance: appearance, scale: scale) }
    }
    let before = caps(keys), after = changedTo.map(caps) ?? []
    var label: NSAttributedString?
    if changedTo != nil {
      let base = NSFont.systemFont(ofSize: keySize * 0.5, weight: .semibold)
      let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: keySize * 0.5) } ?? base
      var color = NSColor.secondaryLabelColor
      appearance.performAsCurrentDrawingAppearance { color = NSColor.secondaryLabelColor.usingColorSpace(.extendedSRGB) ?? color }
      label = NSAttributedString(string: "is now", attributes: [.font: font, .foregroundColor: color])
    }
    // The row's items: caps, the label with its 4 pt padding, caps; 2 pt between each.
    var widths: [CGFloat] = before.map(\.layout.width)
    if let label { widths.append(ceil(label.size().width) + 8) }
    widths += after.map(\.layout.width)
    guard !widths.isEmpty else { return nil }
    let rowWidth = widths.reduce(0, +) + CGFloat(widths.count - 1) * 2
    let capHeight = (before + after).map(\.layout.height).max() ?? keySize
    let canvas = CGSize(width: rowWidth, height: capHeight + keySize / 3)
    let box = CGSize(width: style.size, height: style.height)
    return render(canvas, box: canvas, appearance: appearance, scale: scale) { rect in
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      var x = rect.minX
      let midY = rect.midY
      func draw(_ cap: TwinKeycap.Drawn) {
        context.draw(cap.image, in: CGRect(x: x - cap.margin, y: midY - cap.layout.height / 2 - cap.margin,
                                           width: cap.layout.width + 2 * cap.margin, height: cap.layout.height + 2 * cap.margin))
        x += cap.layout.width + 2
      }
      before.forEach(draw)
      if let label {
        let s = label.size()
        label.draw(at: CGPoint(x: x + 4, y: midY - s.height / 2))
        x += ceil(s.width) + 8 + 2
      }
      after.forEach(draw)
    }.map { Drawn(image: $0.image, frame: CGRect(x: (box.width - canvas.width) / 2, y: (box.height - canvas.height) / 2,
                                                  width: canvas.width, height: canvas.height)) }
  }

  /// `plateOn`: a page's site icon (`.favicon`), which may get `FaviconPlate` on that appearance: a black (or white)
  /// see-through icon on a surface of its own lightness sits on a faint plate 1.5 pt bigger (white at 80 % under a dark
  /// icon, black at 70 % under a light one), its corners 1.5 pt rounder.
  private static func remote(_ image: NSImage, _ style: Style, scale: CGFloat, plateOn appearance: NSAppearance? = nil) -> Drawn? {
    let box = CGSize(width: style.size, height: style.height)
    let s = image.size
    guard s.width > 0, s.height > 0 else { return nil }
    let k = max(box.width / s.width, box.height / s.height)
    let w = s.width * k, h = s.height * k
    var plate: NSColor?
    if let appearance, let ink = FaviconInk.of(image), ink.plate(onDark: ColorMath.isDark(appearance)) != nil {
      plate = ink.luminance < 0.18 ? NSColor.white.withAlphaComponent(0.8) : NSColor.black.withAlphaComponent(0.7)
    }
    let canvas = plate == nil ? box : CGSize(width: box.width + 3, height: box.height + 3)
    return render(canvas, box: box, appearance: NSAppearance(named: .aqua)!, scale: scale) { rect in
      if let plate {
        let radius = (style.imageCornerRadius ?? 3) + 1.5
        plate.setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), xRadius: radius, yRadius: radius).fill()
      }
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
      TwinTint.draw(image, in: r, color: tint)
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

/// `FaviconInk` (UI/Icons/FaviconPlate.swift, a SwiftUI file the twin doesn't build), here as the next commit's
/// TwinFaviconInk has it: a see-through dark or light icon's mean luminance, nil for a colourful one or one with its own
/// background. Internal: TwinFavicon measures with it too.
struct FaviconInk {
  let luminance: Double

  static func of(_ image: NSImage) -> FaviconInk? {
    let side = 32
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
    guard let data = context.data else { return nil }
    let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
    var clear = 0, colourful = 0
    var luminances: [Double] = [], lightnesses: [Double] = []
    for i in stride(from: 0, to: side * side, by: 1) {
      let alpha = Double(pixels[i * 4 + 3]) / 255
      if 0.1 > alpha { clear += 1; continue }
      guard alpha >= 0.5 else { continue }
      let r = Double(pixels[i * 4]) / 255 / alpha, g = Double(pixels[i * 4 + 1]) / 255 / alpha, b = Double(pixels[i * 4 + 2]) / 255 / alpha
      if max(r, g, b) - min(r, g, b) > 0.2 { colourful += 1 }
      let colour = RGBA(r: r, g: g, b: b)
      luminances.append(colour.relativeLuminance)
      lightnesses.append(colour.lab.l)
    }
    let opaque = Double(luminances.count)
    guard opaque > 0, Double(clear) >= Double(side * side) / 5, opaque / 10 > Double(colourful) else { return nil }
    let meanLightness = lightnesses.reduce(0, +) / opaque
    guard opaque / 10 > Double(lightnesses.filter { abs($0 - meanLightness) > 15 }.count) else { return nil }
    return FaviconInk(luminance: luminances.reduce(0, +) / opaque)
  }

  func plate(onDark: Bool) -> NSColor? {
    let surface = onDark ? 0.03 : 0.85
    let contrast = (max(luminance, surface) + 0.05) / (min(luminance, surface) + 0.05)
    guard Contrast.icon > contrast else { return nil }
    return 0.18 > luminance ? NSColor.white.withAlphaComponent(0.8) : NSColor.black.withAlphaComponent(0.7)
  }
}
