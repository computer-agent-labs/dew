import AppKit
import DewCore

/// A key cap (DewCore/UI/Icons/KeycapView.swift, drawn in Core Graphics), line for line: at least as wide as a clear
/// `square.fill` at `size`, a 3 pt continuous rounded rect 1 pt in from the top and bottom, filled (or a 1.5 pt
/// outline), and the key 1 pt in: a single character (or a number) upper-cased at 75 % of the size, rounded medium,
/// kerned −0.75; `/` as a minus turned 120°; a symbol at 70 %, bold; a word (`shift`, `space`, `tab`…) at 70 %, rounded
/// medium, 5 pt each side and 2 pt up; 2 pt either side of the cap. Colours as today's: primary on the accent,
/// secondary on accentAlt (a step lighter highlighted), plain on secondary (70 % filled); popped out, on the frame
/// colour with its soft shadow.
///
/// Not built yet: the action-button style (`TwinStub`).
@MainActor
enum TwinKeycap {
  enum Style { case primary, secondary, plain, text }

  /// A drawn cap: `image` covers `layout` (the cap's layout box, its 2 pt sides included) and `margin` more on every
  /// side, for the popped-out shadow.
  struct Drawn {
    let image: CGImage
    let layout: CGSize
    let margin: CGFloat
  }

  /// KeycapView's `symbol`.
  static func symbol(_ token: String) -> String {
    switch token {
    case " ": return "space"
    case "\t": return "tab"
    case "\r": return "return"
    case "\u{7F}": return "delete.left"
    case "function": return "globe"
    case ">": return "chevron.right"
    case "<": return "chevron.left"
    case "→", "\u{F703}": return "arrow.right"
    case "←", "\u{F702}": return "arrow.left"
    case "↑", "\u{F700}": return "arrow.up"
    case "↓", "\u{F701}": return "arrow.down"
    case "+": return "plus"
    case "-": return "minus"
    case "?": return "questionmark"
    case "!": return "exclamationmark"
    case "$": return "dollarsign"
    case "@": return "at"
    case "click": return "cursorarrow.rays"
    default: return token.lowercased()
    }
  }

  private enum Kind { case singleCharacter, slash, symbol, special }

  private static func kind(_ s: String) -> Kind {
    if [";", "[", "]", ",", "space", "tab", "esc", "shift"].contains(s) { return .special }
    if s == "/" { return .slash }
    if s.count == 1 || s.allSatisfy(\.isNumber) { return .singleCharacter }
    return .symbol
  }

  /// KeycapView's style for a token list (`style(for:)`): ⇧ / → combos in the secondary (split screen) style.
  static func style(for tokens: [String]) -> Style {
    tokens.contains("shift") || tokens.contains("arrow.right") ? .secondary : .primary
  }

  private struct Key: Hashable {
    var token: String, highlighted: Bool, poppedOut: Bool, size: CGFloat, style: Int, filled: Bool, scale: CGFloat
    var colors: String
  }

  private static var cache: [Key: Drawn] = [:]

  static func image(_ token: String, highlighted: Bool = false, poppedOut: Bool = false, size: CGFloat = 24, style: Style = .primary,
                    filled: Bool = true, palette: Palette?, appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    let theme = (background: palette?.background ?? .staticBackground, accent: palette?.accent ?? .accentMain,
                 accentAlt: palette?.accentAlt ?? .accentSide)
    // The colours, resolved in the appearance.
    let background: NSColor
    if poppedOut {
      background = theme.background
    } else {
      switch style {
      case .primary: background = theme.accent.highlighted(highlighted ? .mild : nil)
      case .secondary: background = theme.accentAlt.highlighted(highlighted ? .mild : nil)
      case .plain: background = filled ? NSColor.secondaryLabelColor.opacity(0.7) : .secondaryLabelColor
      case .text: background = .clear
      }
    }
    let foreground: NSColor
    switch style {
    case .primary, .secondary:
      if poppedOut {
        foreground = (style == .primary ? theme.accent : theme.accentAlt).highlighted(highlighted ? .mild : nil)
      } else {
        foreground = theme.background.highlighted(highlighted ? .low : nil)
      }
    case .text, .plain:
      foreground = highlighted ? .labelColor : .secondaryLabelColor
    }
    let ink = filled ? foreground : background
    let backgroundCG = background.cgColor(in: appearance), inkCG = ink.cgColor(in: appearance)
    let key = Key(token: token, highlighted: highlighted, poppedOut: poppedOut, size: size,
                  style: [Style.primary, .secondary, .plain, .text].firstIndex(of: style) ?? 0, filled: filled, scale: scale,
                  colors: "\(backgroundCG.components ?? [])|\(inkCG.components ?? [])|\(appearance.name.rawValue)")
    if let cached = cache[key] { return cached }

    let name = symbol(token)
    let kind = kind(name)
    let fontSize = kind == .special || kind == .symbol ? size * 0.7 : size * 0.75
    let rounded: (NSFont.Weight) -> NSFont = { weight in
      let base = NSFont.systemFont(ofSize: fontSize, weight: weight)
      return NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: fontSize) ?? base
    }
    // The key's content, with its padding (1 pt; a word's 5 pt sides and 2 pt below on top of it).
    var text: NSAttributedString?
    var glyph: NSImage?
    var rotation: CGFloat = 0
    var pad = NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1)
    switch kind {
    case .singleCharacter:
      text = NSAttributedString(string: name.uppercased(), attributes: [.font: rounded(.medium), .kern: -0.75])
    case .slash:
      glyph = NSImage(systemSymbolName: "minus", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: fontSize, weight: .medium))
      rotation = 120
    case .symbol:
      glyph = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: fontSize, weight: .bold))
    case .special:
      text = NSAttributedString(string: name, attributes: [.font: rounded(.medium)])
      pad.left += 5; pad.right += 5; pad.bottom += 2
    }
    let contentSize: CGSize = {
      if let text { let s = text.size(); return CGSize(width: ceil(s.width), height: ceil(s.height)) }
      return glyph?.size ?? .zero
    }()
    // The clear square that sets the cap's least size (`square.fill` at the size).
    let square = NSImage(systemSymbolName: "square.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: size, weight: .regular))?.size ?? CGSize(width: size, height: size)
    let capWidth = max(square.width, contentSize.width + pad.left + pad.right)
    let capHeight = max(square.height, size, contentSize.height + pad.top + pad.bottom)
    let side: CGFloat = style == .text ? 0 : 2
    let layout = CGSize(width: capWidth + 2 * side, height: capHeight)
    let margin: CGFloat = poppedOut ? 6 : 0
    let canvas = CGSize(width: layout.width + 2 * margin, height: layout.height + 2 * margin)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(canvas.width * scale)), pixelsHigh: Int(ceil(canvas.height * scale)),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = canvas
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    appearance.performAsCurrentDrawingAppearance {
      guard let cg = NSGraphicsContext.current?.cgContext else { return }
      // Drawn with y up: the cap's box, centred in the canvas.
      let box = CGRect(x: margin + side, y: margin, width: capWidth, height: capHeight)
      if poppedOut {
        // PoppedOutShadow: `compositingGroup().shadow(black 2 %, r2).shadow(primary 50 %, r1, 1 down).shadow(black 2 %, r2)`,
        // each shadow under everything before it: three groups, the outermost's shadow set first (a group's shadow falls
        // when it's composited; inside, the shadow is off).
        let faint = NSColor.black.withAlphaComponent(0.02).cgColor
        cg.setShadow(offset: .zero, blur: 2 * 2, color: faint)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        cg.setShadow(offset: CGSize(width: 0, height: -1), blur: 1 * 2, color: NSColor.labelColor.opacity(0.5).cgColor(in: appearance))
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        cg.setShadow(offset: .zero, blur: 2 * 2, color: faint)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
      }
      // The rect: the cap's height, 1 pt in from top and bottom, centred.
      let rectHeight = size
      let rect = CGRect(x: box.minX, y: box.midY - rectHeight / 2 + 1, width: box.width, height: rectHeight - 2)
      if style != .text {
        let path = TwinShapes.continuous(filled ? rect : rect.insetBy(dx: 0.75, dy: 0.75), radius: 3)
        cg.addPath(path)
        if filled {
          cg.setFillColor(backgroundCG)
          cg.fillPath()
        } else {
          cg.setStrokeColor(backgroundCG)
          cg.setLineWidth(1.5)
          cg.strokePath()
        }
      }
      // The key, centred in the box less its padding.
      let inner = CGRect(x: box.minX + pad.left, y: box.minY + pad.bottom, width: box.width - pad.left - pad.right,
                         height: box.height - pad.top - pad.bottom)
      if let text {
        let ink = NSMutableAttributedString(attributedString: text)
        ink.addAttribute(.foregroundColor, value: NSColor(cgColor: inkCG) ?? .labelColor, range: NSRange(location: 0, length: ink.length))
        let s = ink.size()
        ink.draw(at: CGPoint(x: inner.midX - s.width / 2, y: inner.midY - s.height / 2))
      } else if let glyph {
        let tinted = glyph.withSymbolConfiguration(.init(paletteColors: [NSColor(cgColor: inkCG) ?? .labelColor])) ?? glyph
        let s = tinted.size
        cg.saveGState()
        cg.translateBy(x: inner.midX, y: inner.midY)
        // SwiftUI turns clockwise on screen; y is up here.
        cg.rotate(by: -rotation * .pi / 180)
        tinted.draw(in: CGRect(x: -s.width / 2, y: -s.height / 2, width: s.width, height: s.height))
        cg.restoreGState()
      }
      if poppedOut {
        cg.endTransparencyLayer()
        cg.endTransparencyLayer()
        cg.endTransparencyLayer()
      }
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let image = rep.cgImage else { return nil }
    let drawn = Drawn(image: image, layout: layout, margin: margin)
    cache[key] = drawn
    return drawn
  }

  /// A row of caps as layers in `parent`, from `origin` (their layout boxes' top left), centred on `midY`: today's
  /// `HStack(spacing: 0)` of `KeycapView`s. Returns the row's width.
  @discardableResult
  static func place(_ drawn: [Drawn], in layers: inout [CALayer], parent: CALayer, x: CGFloat, midY: CGFloat, scale: CGFloat,
                    spacing: CGFloat = 0) -> CGFloat {
    var cx = x
    for (i, cap) in drawn.enumerated() {
      if i > 0 { cx += spacing }
      let layer = TwinStillLayer()
      layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer.contents = cap.image
      layer.contentsScale = scale
      layer.frame = CGRect(x: cx - cap.margin, y: midY - cap.layout.height / 2 - cap.margin,
                           width: cap.layout.width + 2 * cap.margin, height: cap.layout.height + 2 * cap.margin)
      parent.addSublayer(layer)
      layers.append(layer)
      cx += cap.layout.width
    }
    return cx - x
  }
}
