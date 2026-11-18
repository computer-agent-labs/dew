import SwiftUI

// A popover's bubble: a continuous rounded rectangle with a tip on the edge facing what it points at. It was the old
// tooltips' shape (`TopBarToolTip`); tooltips have none now (`DewToolTip`). The folder peek (`FolderPeekShape`) and
// Dew's own popovers (`DewPopover`) keep it: they point at the row or control they belong to.

/// The bubble's measurements (the macOS 14 popover tip).
public enum PopoverBubbleMetrics {
  /// From the body's edge to the tip's point.
  public static let tipLength: CGFloat = 7
  /// Half the tip's base, its soft feet included.
  public static let tipHalfWidth: CGFloat = 9
  /// Along the edge, from where a corner tail leaves it to the corner (past the corner's curve).
  public static let tailLength: CGFloat = 22
  /// Room around the bubble for its outline.
  public static let outline: CGFloat = 1
  /// Closest the bubble comes to the screen's edge.
  public static let screenMargin: CGFloat = 4
}

/// Where the tip sits on the bubble's edge facing what it points at.
public enum PopoverBubbleTip: Equatable, Sendable {
  /// Soft tip at this distance from the edge's start (its left, or its top).
  case centered(CGFloat)
  /// The corner at the edge's end (right or bottom) or start becomes the point.
  case corner(atEnd: Bool)
}

/// Bubble outline: a continuous rounded rectangle, with the tip merged into the edge facing what it points at (a soft
/// tip whose feet curve into the edge), or the corner squared off into a tail.
public struct PopoverBubbleShape: Shape {
  public let side: Edge
  public let tip: PopoverBubbleTip
  public let cornerRadius: CGFloat

  public init(side: Edge, tip: PopoverBubbleTip, cornerRadius: CGFloat) {
    self.side = side
    self.tip = tip
    self.cornerRadius = cornerRadius
  }

  public func path(in rect: CGRect) -> Path {
    let m = PopoverBubbleMetrics.self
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

/// The part of a bubble that isn't its body: the tip, or the squared-off corner tail (`PopoverBubbleShape` minus its body's
/// rounded rectangle).
public struct PopoverTipArea: Shape {
  public let bubble: PopoverBubbleShape

  public init(bubble: PopoverBubbleShape) { self.bubble = bubble }

  /// The bubble's body in `rect`: the bubble without its tip.
  public static func body(of bubble: PopoverBubbleShape, in rect: CGRect) -> CGRect {
    let t = PopoverBubbleMetrics.tipLength
    return switch bubble.side {
    case .top: CGRect(x: rect.minX, y: rect.minY + t, width: rect.width, height: rect.height - t)
    case .bottom: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - t)
    case .leading: CGRect(x: rect.minX + t, y: rect.minY, width: rect.width - t, height: rect.height)
    case .trailing: CGRect(x: rect.minX, y: rect.minY, width: rect.width - t, height: rect.height)
    }
  }

  public func path(in rect: CGRect) -> Path {
    let rounded = Path(roundedRect: Self.body(of: bubble, in: rect), cornerRadius: bubble.cornerRadius, style: .continuous)
    return bubble.path(in: rect).subtracting(rounded)
  }
}
