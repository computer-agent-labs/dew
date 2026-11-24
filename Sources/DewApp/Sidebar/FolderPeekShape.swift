import DewCore
import SwiftUI

// The folder peek's bubble is a popover's (`PopoverBubbleShape`, DewCore), placed beside its row.

typealias FolderPeekMetrics = PopoverBubbleMetrics
typealias FolderPeekTip = PopoverBubbleTip
typealias FolderPeekShape = PopoverBubbleShape

/// The bubble's window frame and its tip, for a body of a given size beside its row (all in screen points).
struct FolderPeekLayout: Equatable {
  /// Window frame, outline room included.
  var frame: CGRect
  /// The bubble's edge facing the row.
  var side: Edge
  var tip: FolderPeekTip

  /// On the row's trailing side, level with it and slid along to stay on the screen; on its leading side with no room
  /// there. `cornerRadius`: the bubble's. `leadingFirst`: the sidebar is on the window's right, so the page side is
  /// the leading one, tried first.
  static func place(body: CGSize, anchor a: CGRect, screen s: CGRect, cornerRadius: CGFloat, leadingFirst: Bool = false) -> Self {
    let m = FolderPeekMetrics.self
    let margin = m.screenMargin, length = m.tipLength
    // A soft tip needs the flat part of the edge on both sides of its point (a continuous corner is flat from 0.8 radii
    // in); off it, the nearer corner is the tip.
    let cornerFlat = cornerRadius * 0.8
    let fitsTrailing = a.maxX + length + body.width <= s.maxX - margin
    let fitsLeading = a.minX - length - body.width >= s.minX + margin
    let trailing = leadingFirst ? !fitsLeading && fitsTrailing : fitsTrailing || !fitsLeading
    let y = max(min(a.midY - body.height / 2, s.maxY - margin - body.height), s.minY + margin)
    let offset = y + body.height - a.midY
    let fits = offset >= cornerFlat + m.tipHalfWidth && offset <= body.height - cornerFlat - m.tipHalfWidth
    let tip: FolderPeekTip = fits ? .centered(offset) : .corner(atEnd: offset > body.height / 2)
    let bubble = CGRect(x: trailing ? a.maxX : a.minX - body.width - length, y: y, width: body.width + length, height: body.height)
    return .init(frame: bubble.insetBy(dx: -m.outline, dy: -m.outline), side: trailing ? .leading : .trailing, tip: tip)
  }
}
