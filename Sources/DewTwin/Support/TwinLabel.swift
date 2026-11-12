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
