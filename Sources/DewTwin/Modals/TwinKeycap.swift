import AppKit
import DewCore

/// A key cap (DewCore/UI/Icons/KeycapView.swift, drawn in Core Graphics): a 3 pt continuous rounded rect 1 pt in from the
/// top and bottom of its `size`, filled (or outlined 1.5 pt), and the key: a single character upper-cased at 75 % of the
/// size, SF Rounded medium, kerned −0.75; a symbol at 70 %, rounded bold; a word at 70 %, rounded medium, 5 pt each side.
/// `plain` keys are secondary at 70 % with secondary ink; `secondary` ones fig.
///
/// Not built yet: the popped-out shadow, the action-button style, the slash key (`TwinStub`).
@MainActor
enum TwinKeycap {
  enum Style { case plain, secondary }

  /// The key's symbol name or text (KeycapView's `symbol`).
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
    default: return token
    }
  }

  /// One key, `size` tall, as an image (in `appearance`).
  static func image(_ token: String, size: CGFloat, style: Style, appearance: NSAppearance, scale: CGFloat) -> (CGImage, CGSize)? {
    let symbolName = symbol(token)
    let isSymbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) != nil && symbolName.count > 1
    let single = symbolName.count == 1
    let fontSize = single ? size * 0.75 : size * 0.7
    let rounded: (NSFont.Weight) -> NSFont = { weight in
      let base = NSFont.systemFont(ofSize: fontSize, weight: weight)
      return NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: fontSize) ?? base
    }
    let background = style == .secondary ? NSColor.accentSide : NSColor.secondaryLabelColor.opacity(0.7)
    let foreground = NSColor.secondaryLabelColor
    var text: NSAttributedString?
    var symbolImage: NSImage?
    if isSymbol {
      let config = NSImage.SymbolConfiguration(pointSize: fontSize, weight: .bold).applying(.init(paletteColors: [foreground]))
      symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    } else {
      text = NSAttributedString(string: single ? symbolName.uppercased() : symbolName,
                                attributes: [.font: rounded(.medium), .kern: single ? -0.75 : 0, .foregroundColor: foreground])
    }
    let contentWidth = symbolImage?.size.width ?? ceil(text?.size().width ?? 0) + (single ? 0 : 10)
    // At least square: KeycapView's clear `square.fill` at `size` keeps its width.
    let width = max(size, contentWidth + 2)
    let box = CGSize(width: width, height: size)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(box.width * scale)), pixelsHigh: Int(ceil(box.height * scale)),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = box
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    appearance.performAsCurrentDrawingAppearance {
      let rect = CGRect(x: 0, y: 1, width: box.width, height: box.height - 2)
      let path = NSBezierPath(cgPath: TwinShapes.continuous(rect, radius: 3))
      background.setFill()
      path.fill()
      if let symbolImage {
        let s = symbolImage.size
        symbolImage.draw(in: CGRect(x: (box.width - s.width) / 2, y: (box.height - s.height) / 2, width: s.width, height: s.height))
      } else if let text {
        let s = text.size()
        text.draw(at: CGPoint(x: (box.width - s.width) / 2, y: (box.height - s.height) / 2 + (single ? 0 : 1)))
      }
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let cg = rep.cgImage else { return nil }
    return (cg, box)
  }
}
