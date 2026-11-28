import AppKit
import DewCore

/// A workspace's icon as an image (DewCore/UI/Icons/WorkspaceIconGlyph.swift's `WorkspaceIconGlyph` and
/// Rows/SidebarRowSupport.swift's `SidebarIconView`, in Core Graphics): an emoji as text, a letter as `<x>.circle.fill`,
/// an SF Symbol, the catalog's own symbols (`SidebarGlyph`, today's rules), at the font's size and never clipped; with
/// `maxGlyphWidth`, a symbol wider than that is fitted to 6 pt less; a loaded image or site icon filled into `size`
/// and rounded by `imageCornerRadius`, its fallback glyph until it loads.
@MainActor
enum TwinWorkspaceIcon {
  struct Drawn {
    let image: CGImage
    /// From the box's top left (a glyph overflows its box, centred).
    let frame: CGRect
    var scale: CGFloat = 2
    /// An SF Symbol at its own size: the symbol, and where its image is in `image` (points from the top left), so
    /// `apply(to:)` can show it as SwiftUI does (`TwinSymbols.Rendered`).
    var symbol: TwinSymbols.Rendered? = nil
    var symbolOrigin: CGPoint = .zero

    /// For an SF Symbol at its own size: where `frame` starts across so the symbol's own frame is centred on `midX`, as
    /// today's `SidebarIconView(ignoreSizeForIcons: true)` lays it out (`.frame(height:)` only, then centred in its
    /// column: the glyph's width, not the box's). Centring the box and snapping the glyph inside it put an odd-width glyph
    /// half a point over, a pixel right of today's on screen (house.fill, 21 pt, in the workspace
    /// title's 25 pt column). Nil for anything else.
    func ownWidthMinX(centredOn midX: CGFloat) -> CGFloat? {
      symbol.map { midX - $0.size.width / 2 - symbolOrigin.x }
    }

    /// Shows the icon in `layer`, sized to `frame`: an SF Symbol as `TwinSymbols` shows it (a shape layer with its
    /// outline, `DEW_TWIN_SYMBOLS=pdfpath`), anything else as `image`. Clear it with `TwinSymbols.clear(_:)` before the
    /// layer shows something else.
    func apply(to layer: CALayer) {
      if let symbol, symbol.isLayered {
        symbol.apply(to: layer, in: frame.size, at: symbolOrigin)
        layer.contentsScale = scale
        return
      }
      TwinSymbols.clear(layer)
      layer.contents = image
      layer.contentsScale = scale
    }
  }

  /// Today's `grayedOutWorkspaceIcon` on an always-there workspace's icon while it's empty (Quick, `Workspace.isGrayedOut`),
  /// baked once into the picture: `.saturation(0)` (its colours' saturation blended to none, its shape (alpha) kept) and,
  /// on a light theme (`light`), `.brightness(-0.45)`, darkened toward the "+" beside it (a pale gray vanished there;
  /// 2026-11-18). No filter on the layer; the caller's layer opacity (`grayedOpacity`) does the rest.
  static func grayed(_ drawn: Drawn, light: Bool = false) -> Drawn {
    let image = drawn.image
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return drawn }
    ctx.draw(image, in: rect)
    ctx.setBlendMode(.saturation)
    ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
    ctx.fill(rect)
    // Back to the icon's own shape: the grey fill covered its transparent parts too.
    ctx.setBlendMode(.destinationIn)
    ctx.draw(image, in: rect)
    if light { darken(ctx, by: 0.45) }
    guard let out = ctx.makeImage() else { return drawn }
    // The picture itself, never the symbol's shape: the gray is baked into it.
    return Drawn(image: out, frame: drawn.frame, scale: drawn.scale)
  }

  /// `.brightness(-amount)` on the context's pixels, as `TwinShelfPlaceholder.dimmed` reads it (Core Image's
  /// `CIColorControls` brightness in its linear working space: each channel less `amount`, clamped at 0), alpha kept.
  private static func darken(_ ctx: CGContext, by amount: CGFloat) {
    guard let data = ctx.data else { return }
    let p = data.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * ctx.height)
    var table = [UInt8](repeating: 0, count: 256)
    for i in 0..<256 {
      let c = CGFloat(i) / 255
      let lin = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
      let shifted = max(0, lin - amount)
      let enc = shifted <= 0.0031308 ? shifted * 12.92 : 1.055 * pow(shifted, 1 / 2.4) - 0.055
      table[i] = UInt8(max(0, min(255, (enc * 255).rounded())))
    }
    for y in 0..<ctx.height {
      let row = p + y * ctx.bytesPerRow
      for x in 0..<ctx.width {
        let px = row + x * 4
        let a = Int(px[3])
        guard a > 0 else { continue }
        // Premultiplied: the colour itself shifts, then is multiplied by its alpha again.
        for c in 0..<3 {
          let straight = min(255, Int(px[c]) * 255 / a)
          px[c] = UInt8(Int(table[straight]) * a / 255)
        }
      }
    }
  }

  /// The grayed icon's opacity (`grayedOutWorkspaceIcon`): 45 % (60 % on a light theme), a little more (70 %, 80 % light)
  /// while it's the one shown or under the pointer.
  static func grayedOpacity(emphasized: Bool, light: Bool) -> CGFloat {
    emphasized ? (light ? 0.8 : 0.7) : (light ? 0.6 : 0.45)
  }

  /// The image the icon shows, if loaded (`SidebarIconView.imageURL`); reading it follows the loader.
  static func loadedImage(_ icon: WorkspaceIcon) -> NSImage? {
    let url: URL? = switch icon {
    case .symbolOrEmoji: nil
    case .image(let url, _): url
    case .favicon(let site, _): FaviconLoader.faviconURL(forSite: site)
    }
    return url.flatMap { FaviconLoader.shared.entry(for: $0).image }
  }

  /// The icon drawn, with `loaded` (`loadedImage(icon)` as its view's observation read it) for an image or site icon:
  /// drawing reads no state of its own, so a view that draws it in `layout()` reads the loader only in its
  /// observation, which also draws it again once the image loads.
  /// With `glyph` (`SpecialWorkspaceGlyph.glyph(for:)`, read with the icon), Dew's own workspaces draw their tile's glyph at
  /// rest in its place, `fontSize` × 4/3 square as the tiles' (15 pt → 20), centred on the box, in `color` or the label's
  /// (today's `WorkspaceIconOrGlyph`; 2026-11-28: the Agent hub's title still showed the Dew Agent sparkle).
  static func draw(_ icon: WorkspaceIcon, glyph special: SpecialWorkspaceGlyph? = nil, loaded: NSImage?, color: NSColor?, fontSize: CGFloat,
                   weight: NSFont.Weight, box: CGFloat, imageCornerRadius: CGFloat?, maxGlyphWidth: CGFloat?, appearance: NSAppearance,
                   scale: CGFloat) -> Drawn? {
    if let special { return still(special, color: color, side: fontSize * 4 / 3, box: box, appearance: appearance, scale: scale) }
    switch icon {
    case .symbolOrEmoji(let s):
      return glyph(s, color: color, fontSize: fontSize, weight: weight, box: box, maxGlyphWidth: maxGlyphWidth, appearance: appearance, scale: scale)
    case .image(_, let fallback), .favicon(_, let fallback):
      if let image = loaded {
        return render(CGSize(width: box, height: box), box: CGSize(width: box, height: box), appearance: appearance, scale: scale) { rect in
          NSBezierPath(roundedRect: rect, xRadius: imageCornerRadius ?? 0, yRadius: imageCornerRadius ?? 0).addClip()
          let s = image.size
          let k = max(rect.width / max(1, s.width), rect.height / max(1, s.height))
          image.draw(in: CGRect(x: rect.midX - s.width * k / 2, y: rect.midY - s.height * k / 2, width: s.width * k, height: s.height * k))
        }
      }
      return glyph(fallback, color: color, fontSize: fontSize, weight: weight, box: box, maxGlyphWidth: maxGlyphWidth, appearance: appearance, scale: scale)
    }
  }

  /// For callers not yet handed the image (their files' owners move them to `draw(_:loaded:…)`): reads the loader here.
  static func draw(_ icon: WorkspaceIcon, glyph special: SpecialWorkspaceGlyph? = nil, color: NSColor?, fontSize: CGFloat, weight: NSFont.Weight,
                   box: CGFloat, imageCornerRadius: CGFloat?, maxGlyphWidth: CGFloat?, appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    draw(icon, glyph: special, loaded: loadedImage(icon), color: color, fontSize: fontSize, weight: weight, box: box,
         imageCornerRadius: imageCornerRadius, maxGlyphWidth: maxGlyphWidth, appearance: appearance, scale: scale)
  }

  /// A special workspace's glyph at rest, `side` square, centred on the box, in `color` or the label's.
  private static func still(_ glyph: SpecialWorkspaceGlyph, color: NSColor?, side: CGFloat, box: CGFloat, appearance: NSAppearance,
                            scale: CGFloat) -> Drawn? {
    let ink = color ?? .labelColor
    return render(CGSize(width: side, height: side), box: CGSize(width: side, height: side), appearance: appearance, scale: scale) { rect in
      guard let c = NSGraphicsContext.current?.cgContext else { return }
      c.saveGState()
      // Today's canvas: points, y down.
      c.translateBy(x: 0, y: rect.height)
      c.scaleBy(x: 1, y: -1)
      TwinSpringGlyph.drawStill(glyph, in: c, size: rect.size)
      c.restoreGState()
      // Its ink over its shape only.
      ink.setFill()
      rect.fill(using: .sourceIn)
    }.map { drawn in
      Drawn(image: drawn.image, frame: CGRect(x: (box - side) / 2, y: (box - side) / 2, width: side, height: side), scale: scale)
    }
  }

  private static func glyph(_ s: String, color: NSColor?, fontSize: CGFloat, weight: NSFont.Weight, box: CGFloat, maxGlyphWidth: CGFloat?,
                            appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    let boxSize = CGSize(width: box, height: box)
    let ink = color ?? .labelColor
    switch SidebarGlyph.resolve(s) {
    case .emoji(let emoji):
      let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: weight)])
      let t = text.size()
      // Today's emoji is a `Text` at its natural size centred in the box: its frame is the text's size rounded up to whole
      // points (shared causes 29, 33), its origin on the pixel grid with a half going right and DOWN (cause 2). The
      // twin centred the unrounded size, so the bitmap glyph was drawn on a fraction of a pixel: resampled, its ink a
      // row high (every sidebar's workspace tile). The line sits at the frame's top.
      let frame = CGSize(width: ceil(t.width), height: ceil(t.height))
      return render(CGSize(width: max(box, frame.width), height: max(box, frame.height)), box: boxSize, appearance: appearance, scale: scale) { rect in
        // The context's y runs up: the frame's top is its maxY; a half pixel goes down the screen, to the smaller y.
        let x = ((rect.midX - frame.width / 2) * scale + 0.5).rounded(.down) / scale
        let top = ((rect.midY + frame.height / 2) * scale - 0.5).rounded(.up) / scale
        text.draw(at: CGPoint(x: x, y: top - t.height))
      }
    case .symbol(let name):
      guard var image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: fontSize, weight: weight)) else { return nil }
      // Monochrome, as SwiftUI's foreground colour draws it (a one-colour palette filled a symbol's cut-outs).
      image.isTemplate = true
      if let maxGlyphWidth, image.size.width > maxGlyphWidth {
        // Too wide: today's `Image(systemName:).resizable().aspectRatio(contentMode: .fit)` at 6 pt less. SwiftUI fits a
        // resizable symbol by (w − 4) : (h − 2) of its image's size, the image 2 pt in at each side and 1 pt at the top
        // and bottom of that frame (a rule that held 8 of 8; house.fill 12.5 pt in 15 pt 186 against
        // the ink fit's 5,007, the `</>` tile glyph and star.fill closer too). The frame's origin on a pixel, as SwiftUI
        // places a view.
        let target = maxGlyphWidth - 6
        let s = image.size
        let k = target / max(1, s.width - 4)
        let fitted = CGSize(width: target, height: (s.height - 2) * k)
        let at = CGPoint(x: TwinIconGlyph.halfUp((box - fitted.width) / 2, scale: scale), y: TwinIconGlyph.halfUp((box - fitted.height) / 2, scale: scale))
        // The whole image, from the box's top left (y down).
        let whole = CGRect(x: at.x - 2 * k, y: at.y - k, width: s.width * k, height: s.height * k)
        let px = { (v: CGFloat, up: Bool) in ((v * scale).rounded(up ? .up : .down)) / scale }
        let frame = CGRect(x: min(0, px(whole.minX, false)), y: min(0, px(whole.minY, false)), width: 0, height: 0)
        let canvas = CGSize(width: max(box, px(whole.maxX, true)) - frame.minX, height: max(box, px(whole.maxY, true)) - frame.minY)
        guard let drawn = render(canvas, box: canvas, appearance: appearance, scale: scale, { rect in
          // The picture's y runs up.
          TwinTint.draw(image, in: CGRect(x: rect.minX + whole.minX - frame.minX, y: rect.maxY - (whole.minY - frame.minY) - whole.height,
                                          width: whole.width, height: whole.height), color: ink)
        }) else { return nil }
        return Drawn(image: drawn.image, frame: CGRect(origin: frame.origin, size: canvas), scale: scale)
      }
      // At its own size, centred on the box with its origin on a pixel as SwiftUI places a view (a half going right and
      // down; drawn on the half, the glyph came out blurred a pixel left, measured 20 Nov). Its size is the symbol's
      // own frame (`TwinSymbols`: SwiftUI's from the table on macOS 27, AppKit's image elsewhere), never AppKit's image
      // on 27: that one came out a point smaller in some launches (star 18 pt medium 24 × 23 against 25 × 24 in others),
      // and every tile's and title's glyph then fell back to AppKit's bitmap for that whole launch.
      let symbol = TwinSymbols.image(name, pointSize: fontSize, weight: weight, color: ink, appearance: appearance, scale: scale)
      let s = symbol?.size ?? image.size
      let at = CGPoint(x: TwinIconGlyph.halfUp((box - s.width) / 2, scale: scale), y: TwinIconGlyph.halfUp((box - s.height) / 2, scale: scale))
      let frame = CGRect(x: min(0, at.x), y: min(0, at.y), width: max(box, at.x + s.width) - min(0, at.x),
                         height: max(box, at.y + s.height) - min(0, at.y))
      guard let drawn = render(frame.size, box: frame.size, appearance: appearance, scale: scale, { rect in
        // The picture's y runs up.
        let target = CGRect(x: rect.minX + at.x - frame.minX, y: rect.maxY - (at.y - frame.minY) - s.height, width: s.width, height: s.height)
        if let symbol, !symbol.isLayered, let ctx = NSGraphicsContext.current?.cgContext {
          // A picture, not a shape: the symbol's own picture in its frame (already in the ink).
          ctx.draw(symbol.image, in: target)
        } else {
          TwinTint.draw(image, in: target, color: ink)
        }
      }) else { return nil }
      return Drawn(image: drawn.image, frame: frame, scale: scale, symbol: symbol,
                   symbolOrigin: CGPoint(x: at.x - frame.minX, y: at.y - frame.minY))
    case .custom(let symbol):
      guard let image = DewImage.nsImage(named: symbol.rawValue) else { return nil }
      let height = fontSize * 1.2
      let size = CGSize(width: image.size.width * height / max(1, image.size.height), height: height)
      return render(CGSize(width: max(box, ceil(size.width)), height: max(box, ceil(size.height))), box: boxSize, appearance: appearance,
                    scale: scale) { rect in
        let target = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        TwinTint.draw(image, in: target, color: ink)
      }
    }
  }

  private static func render(_ canvas: CGSize, box: CGSize, appearance: NSAppearance, scale: CGFloat, _ body: (CGRect) -> Void) -> Drawn? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(canvas.width * scale)), pixelsHigh: Int(ceil(canvas.height * scale)),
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
                                             width: canvas.width, height: canvas.height), scale: scale)
  }
}
