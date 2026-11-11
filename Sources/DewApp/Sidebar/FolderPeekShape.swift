import SwiftUI

// The folder peek's bubble: a continuous rounded rectangle with a tip on the edge facing its row. It was the old
// tooltips' shape (`TopBarToolTip`); tooltips have none now (`DewToolTip`), the peek keeps its own: it points at the
// row whose pages it lists.

/// The peek's bubble measurements.
enum FolderPeekMetrics {
  /// From the body's edge to the tip's point.
  static let tipLength: CGFloat = 7
  /// Half the tip's base, its soft feet included.
  static let tipHalfWidth: CGFloat = 9
  /// Along the edge, from where a corner tail leaves it to the corner (past the corner's curve).
  static let tailLength: CGFloat = 22
  /// Room around the bubble for its outline.
  static let outline: CGFloat = 1
  /// Closest the bubble comes to the screen's edge.
  static let screenMargin: CGFloat = 4
}

/// Where the tip sits on the bubble's edge facing the row.
enum FolderPeekTip: Equatable {
  /// Soft tip at this distance from the edge's start (its top).
  case centered(CGFloat)
  /// The corner at the edge's end (bottom) or start becomes the point.
  case corner(atEnd: Bool)
}

/// The bubble's window frame and its tip, for a body of a given size beside its row (all in screen points).
struct FolderPeekLayout: Equatable {
  /// Window frame, outline room included.
  var frame: CGRect
  /// The bubble's edge facing the row.
  var side: Edge
  var tip: FolderPeekTip

  /// On the row's trailing side, level with it and slid along to stay on the screen; on its leading side with no room
  /// there. `cornerRadius`: the bubble's.
  static func place(body: CGSize, anchor a: CGRect, screen s: CGRect, cornerRadius: CGFloat) -> Self {
    let m = FolderPeekMetrics.self
    let margin = m.screenMargin, length = m.tipLength
    // A soft tip needs the flat part of the edge on both sides of its point (a continuous corner is flat from 0.8 radii
    // in); off it, the nearer corner is the tip.
    let cornerFlat = cornerRadius * 0.8
    let fitsTrailing = a.maxX + length + body.width <= s.maxX - margin
    let fitsLeading = a.minX - length - body.width >= s.minX + margin
    let trailing = fitsTrailing || !fitsLeading
    let y = max(min(a.midY - body.height / 2, s.maxY - margin - body.height), s.minY + margin)
    let offset = y + body.height - a.midY
    let fits = offset >= cornerFlat + m.tipHalfWidth && offset <= body.height - cornerFlat - m.tipHalfWidth
    let tip: FolderPeekTip = fits ? .centered(offset) : .corner(atEnd: offset > body.height / 2)
    let bubble = CGRect(x: trailing ? a.maxX : a.minX - body.width - length, y: y, width: body.width + length, height: body.height)
    return .init(frame: bubble.insetBy(dx: -m.outline, dy: -m.outline), side: trailing ? .leading : .trailing, tip: tip)
  }
}

/// Bubble outline: a continuous rounded rectangle, with the tip merged into the edge facing the row (a
/// soft tip whose feet curve into the edge), or the corner squared off into a tail.
struct FolderPeekShape: Shape {
  let side: Edge
  let tip: FolderPeekTip
  let cornerRadius: CGFloat

  func path(in rect: CGRect) -> Path {
    let m = FolderPeekMetrics.self
    let along = side == .top || side == .bottom ? rect.width : rect.height
    // Drawn as if the tip were on top (`u` along the edge, `v` down from the point), then mapped onto `side`.
    func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
      switch side {
      case .top: CGPoint(x: rect.minX + u, y: rect.minY + v)
      case .bottom: CGPoint(x: rect.minX + u, y: rect.maxY - v)
      case .leading: CGPoint(x: rect.minX + v, y: rect.minY + u)
      case .trailing: CGPoint(x: rect.maxX - v, y: rect.minY + u)
      }
    }
    let t = m.tipLength
    let body: CGRect = switch side {
    case .top: CGRect(x: rect.minX, y: rect.minY + t, width: rect.width, height: rect.height - t)
    case .bottom: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - t)
    case .leading: CGRect(x: rect.minX + t, y: rect.minY, width: rect.width - t, height: rect.height)
    case .trailing: CGRect(x: rect.minX, y: rect.minY, width: rect.width - t, height: rect.height)
    }
    let path = Path(roundedRect: body, cornerRadius: cornerRadius, style: .continuous)
    // The tip reaches 2 pt into the body so the two merge without a seam.
    var extra = Path()
    switch tip {
    case .centered(let c):
      let hw = m.tipHalfWidth
      extra.move(to: p(c - hw, t + 2))
      extra.addLine(to: p(c - hw, t))
      extra.addCurve(to: p(c, 0), control1: p(c - hw * 0.5, t), control2: p(c - hw * 0.35, 0))
      extra.addCurve(to: p(c + hw, t), control1: p(c + hw * 0.35, 0), control2: p(c + hw * 0.5, t))
      extra.addLine(to: p(c + hw, t + 2))
    case .corner(let atEnd):
      // Squares the corner off (past where it starts to bend) and runs the side edge straight up to the point.
      let u = { (x: CGFloat) in atEnd ? along - x : x }
      let tail = max(m.tailLength, cornerRadius * 2.2), square = cornerRadius * 2
      extra.move(to: p(u(tail), t))
      extra.addCurve(to: p(u(0), 0), control1: p(u(tail * 0.45), t), control2: p(u(1.5), t * 0.4))
      extra.addLine(to: p(u(0), t + square))
      extra.addLine(to: p(u(tail), t + square))
    }
    extra.closeSubpath()
    return path.union(extra)
  }
}
