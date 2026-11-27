import CoreGraphics

// Moved from TabDragPreview.swift (no behaviour change): SwiftUI-free, so the AppKit twin (docs/app-ui.md) shares it.

/// Geometry of the floating tab-drag preview (the row card and the mini-window card).
///
/// The panel leaves room for everything the preview draws past its cards: the row card's shadow, the stacked card
/// behind a multi-drag and the count badge centred on the card's right edge. Clipped to the card's own rectangle, in a
/// panel exactly as wide as the card, the badge is cut to a sliver, the stacked card disappears and the shadow only
/// shows in the card's corners (a light box behind the rounded card).
public enum TabDragPreviewLayout {
  public static let rowHeight: CGFloat = Metrics.tabPillHeight
  public static let rowCornerRadius: CGFloat = 10
  /// Stacked card behind a multi-drag row.
  public static let rowStackOffset: CGFloat = 5
  public static let badgeDiameter: CGFloat = 20
  /// Room beside the row card: the badge, centred on the card's right edge and
  /// top-aligned with it, overhangs by half its diameter; 2 pt more keep its antialiased edge off the panel's edge.
  public static let rowSideInset: CGFloat = badgeDiameter / 2 + 2
  /// Room above the row card for its shadow (a panel starting at the card's top edge cuts it off).
  public static let rowTopInset: CGFloat = 8
  /// Mini-window mock shown once the pointer leaves the window.
  public static let miniWindowSize = CGSize(width: 170, height: 165)
  public static let miniWindowCornerRadius: CGFloat = 5
  /// Stacked mini-window behind a multi-drag.
  public static let miniWindowStackOffset: CGFloat = 8
  /// Badge inset from the mini window's top-right corner.
  public static let miniWindowBadgeInset: CGFloat = 2
  /// The mini window sits 10 pt below the row's top.
  public static let miniWindowTop: CGFloat = rowTopInset + 10
  /// Room past the cards for their `radius: 3` shadows (they fade out within ~5.5 pt).
  public static let shadowMargin: CGFloat = 8

  /// Row card width: `min(250, sidebar − 58)`, at least 120.
  public static func rowWidth(sidebarWidth: CGFloat) -> CGFloat {
    min(250, max(120, sidebarWidth - 58))
  }

  /// Panel size for a row card `rowWidth` wide (the mini window and its stacked copy fit as well).
  public static func panelSize(rowWidth: CGFloat) -> CGSize {
    let miniWidth = miniWindowSize.width + 2 * (miniWindowStackOffset + shadowMargin)
    return CGSize(width: max(rowWidth + 2 * rowSideInset, miniWidth),
                  height: miniWindowTop + miniWindowSize.height + miniWindowStackOffset + shadowMargin)
  }

  /// Distance from the panel's top edge down to the cursor: the row card's vertical midpoint (old panel origin
  /// `mouse − (w/2, h − 18)` with the card at the panel's top).
  public static let cursorOffsetFromTop: CGFloat = rowTopInset + rowHeight / 2

  /// Row card frame in panel coordinates (top-left origin); the row is centred horizontally.
  public static func rowCardFrame(rowWidth: CGFloat) -> CGRect {
    let panel = panelSize(rowWidth: rowWidth)
    return CGRect(x: (panel.width - rowWidth) / 2, y: rowTopInset, width: rowWidth, height: rowHeight)
  }

  /// Count badge frame in panel coordinates: centred on the row card's right edge, top-aligned with the card.
  public static func rowBadgeFrame(rowWidth: CGFloat) -> CGRect {
    let card = rowCardFrame(rowWidth: rowWidth)
    return CGRect(x: card.maxX - badgeDiameter / 2, y: card.minY, width: badgeDiameter, height: badgeDiameter)
  }

  /// Mini-window frame in panel coordinates (centred horizontally).
  public static func miniWindowFrame(rowWidth: CGFloat) -> CGRect {
    let panel = panelSize(rowWidth: rowWidth)
    return CGRect(x: (panel.width - miniWindowSize.width) / 2, y: miniWindowTop,
                  width: miniWindowSize.width, height: miniWindowSize.height)
  }
}
