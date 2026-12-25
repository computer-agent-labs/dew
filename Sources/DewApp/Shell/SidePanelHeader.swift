import AppKit
import DewCore

/// The right panel's header, as Ask Dew, Downloads and Extensions share it: one row, with the title's font, the ✕'s place
/// and the icon buttons' height.
@MainActor
enum SidePanelHeader {
  /// The top for a control whose own middle sits `middle` down from its top, so that middle is on `line`, on a pixel.
  static func top(middle: CGFloat, on line: CGFloat, scale: CGFloat) -> CGFloat {
    Pixel.round(line - middle, scale: scale)
  }

  // Design exception K25: Ask Dew keeps Close in the former Back slot on the left, across from the chat actions.
  static func chatCloseFrame(in inner: CGRect, on line: CGFloat, scale: CGFloat) -> CGRect {
    let side = DewCloseButton.side
    return CGRect(x: inner.minX + 15, y: top(middle: side / 2, on: line, scale: scale), width: side, height: side)
  }

  /// The title of a header that is the card's row in the band (`SidePanelBandHeader`): the bar's 13 pt semibold, as an
  /// extension's side panel has there.
  static func trackBandTitle(_ label: NSControl) { DewType.track(label, 13, weight: .semibold) }

  /// The top for `title` with the middle of its capitals on `line`.
  static func titleTop(_ title: NSTextField, on line: CGFloat, scale: CGFloat) -> CGFloat {
    top(middle: title.firstBaselineOffsetFromTop - (title.font?.capHeight ?? 0) / 2, on: line, scale: scale)
  }

  /// Keep the existing icon row height for Downloads and Extensions.
  static func allChatsButton() -> BasicButton { BasicButton(workspaceGlyph: SpecialWorkspaceGlyphChoice.shared.agents, side: 22) }
  static func gearButton() -> BasicButton { BasicButton(symbol: "gearshape", pointSize: 15, weight: .medium) }
  static let listIconsHeight = max(BasicButton(symbol: "bubble.left.and.bubble.right", pointSize: 15, weight: .medium).fittingSize.height, gearButton().fittingSize.height)
}
