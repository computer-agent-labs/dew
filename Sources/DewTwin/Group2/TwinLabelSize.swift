import AppKit

extension NSTextField {
  /// The frame size a one-line label needs to draw all of its text: its cell's size, the text plus the cell's 2 pt inset on
  /// each side. On macOS 27 `intrinsicContentSize.width` is the text's width alone (measured: "Got it" at 13 pt semibold,
  /// intrinsic 35.0, text 34.5, cell 38.5), so a label framed at it loses its last letter to "…". Frame a label at this
  /// width 2 pt left of where its text starts; its text alone is this width less 4.
  var twinFrameSize: CGSize {
    guard let cell else { return intrinsicContentSize }
    let size = cell.cellSize
    return CGSize(width: size.width, height: ceil(max(size.height, intrinsicContentSize.height)))
  }
}
