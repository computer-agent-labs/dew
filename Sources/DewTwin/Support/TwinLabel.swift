import AppKit

/// A one-line label whose natural width is its cell's: the text and the label's 2 pt inset either side. The twin lays
/// labels out from that (framed 2 pt left of the text, its glyphs `width − 4` wide), as `TwinLabel(labelWithString:)`
/// measured up to macOS 26; from macOS 27 its intrinsic width is the bare text's, which cut the last letter to "…".
final class TwinLabel: NSTextField {
  /// In a popover, vibrant, as SwiftUI's `.primary` and `.secondary` are there (measured: 57 grey against 29 on the
  /// light popover).
  override var allowsVibrancy: Bool {
    guard let window else { return false }
    return String(describing: type(of: window)).contains("Popover")
  }

  override var intrinsicContentSize: NSSize {
    let size = super.intrinsicContentSize
    guard let cell, size.width != NSView.noIntrinsicMetric else { return size }
    return NSSize(width: max(size.width, ceil(cell.cellSize.width)), height: size.height)
  }
}

/// A wrapping label that breaks lines as SwiftUI's `Text` does: `lineBreakStrategy` `.standard` (it includes `.pushOut`,
/// which keeps a lone word off a last line). An `NSTextField`'s default is none, which broke a word later than today's.
final class TwinWrapLabel: NSTextField {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    lineBreakStrategy = .standard
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    lineBreakStrategy = .standard
  }

  override var attributedStringValue: NSAttributedString {
    get { super.attributedStringValue }
    set {
      // A paragraph style of its own would override the field's strategy: give it the same.
      let m = NSMutableAttributedString(attributedString: newValue)
      m.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: m.length)) { value, range, _ in
        guard let style = value as? NSParagraphStyle, style.lineBreakStrategy != .standard else { return }
        let copy = style.mutableCopy() as! NSMutableParagraphStyle
        copy.lineBreakStrategy = .standard
        m.addAttribute(.paragraphStyle, value: copy, range: range)
      }
      super.attributedStringValue = m
    }
  }
}
