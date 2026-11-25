import CoreGraphics
import Foundation

/// Find-in-page copy.
public enum FindInPageCopy {
  /// Counting stops at 1000; past it the label says "More than 1000 matches".
  public static let maxMatches = 1000

  /// Match label next to the field: "N of M matches" / "No matches" / "More than 1000 matches";
  /// `nil` before the first result (no label, no ‹ › buttons).
  public static func matchLabel(for result: FindResult?) -> String? {
    guard let result else { return nil }
    if result.matchCount > maxMatches { return "More than \(maxMatches) matches" }
    if result.matchCount <= 0 { return "No matches" }
    let ordinal = min(max(result.activeMatchOrdinal, 1), result.matchCount)
    return "\(ordinal) of \(result.matchCount) matches"
  }

  /// ‹ › are disabled with no match.
  public static func canStep(_ result: FindResult?) -> Bool {
    (result?.matchCount ?? 0) > 0
  }
}

/// Depth layout of the toast stack.
///
/// Toasts are listed oldest first; `position` counts from the newest (0 = front card). At rest older cards
/// shrink by 5 % per step, peek `amount · scale` points above the next one and fade out beyond the third;
/// hovering fans them out with 10 pt gaps at full size.
public enum ToastStackLayout {
  /// `PresentedViewModel.APP_MARGIN`.
  public static let margin: CGFloat = 8
  public static let hoveredSpacing: CGFloat = 10

  public static func position(index: Int, count: Int) -> Int { count - 1 - index }

  public static func scale(position: Int, hovered: Bool) -> CGFloat {
    hovered ? 1 : 1 - 0.05 * CGFloat(position)
  }

  public static func opacity(position: Int, hovered: Bool) -> Double {
    if hovered { return 1 }
    return position > 2 ? 0 : Double(scale(position: position, hovered: false))
  }

  /// Visible strip of an older card above the next one (before scaling).
  public static func peekAmount(position: Int) -> CGFloat {
    position == 0 ? margin : max(-5, margin - margin * 0.5 * CGFloat(position - 1))
  }

  /// Bottom padding of the card at `index` (negative = the next card overlaps it); `height` is its unscaled height.
  public static func bottomPadding(index: Int, count: Int, hovered: Bool, height: CGFloat) -> CGFloat {
    guard index != count - 1 else { return 0 }
    if hovered { return hoveredSpacing }
    let position = position(index: index, count: count)
    return peekAmount(position: position) * scale(position: position, hovered: false) - height
  }
}

/// Relative time of download rows.
public enum RelativeTimeCopy {
  public static func string(for date: Date, now: Date = Date(), locale: Locale = .current) -> String {
    if abs(date.timeIntervalSince(now)) < 60 { return "a few seconds ago" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    formatter.locale = locale
    return formatter.localizedString(for: date, relativeTo: now.addingTimeInterval(1))
  }
}

/// Where the toast stack sits: at the window's bottom centre, moved up just enough that its cards keep clear of a chat's
/// composer (a toast never covers a composer; a page closed with Undo, then New
/// chat, left "Marked as done" over its agent menu). Elsewhere it stays where it was.
public enum ToastPlacement {
  /// Something at a chat's bottom a toast keeps clear of: its frame, and the area it's part of (a chat's composer and the
  /// suggestion chips above it, while they show: one area, so a toast never sits between them).
  public struct Avoid: Equatable, Sendable {
    public var frame: CGRect
    public var group: String?
    public init(frame: CGRect, group: String? = nil) {
      self.frame = frame
      self.group = group
    }
  }

  /// The areas a toast keeps clear of: each group's frames as one (their union), the others each on its own; empty
  /// frames (a view not laid out, chips with nothing to show) left out.
  public static func areas(_ avoids: [Avoid]) -> [CGRect] {
    var alone: [CGRect] = []
    var grouped: [String: CGRect] = [:]
    for avoid in avoids where avoid.frame.width > 0 && avoid.frame.height > 0 {
      if let group = avoid.group {
        grouped[group] = grouped[group].map { $0.union(avoid.frame) } ?? avoid.frame
      } else {
        alone.append(avoid.frame)
      }
    }
    return alone + grouped.keys.sorted().compactMap { grouped[$0] }
  }

  /// The stack's cards: `width` wide, centred, their bottom `margin` above the window's bottom, moved up by `lift`.
  public static func cardsFrame(in size: CGSize, cardsHeight: CGFloat, lift: CGFloat = 0, width: CGFloat = 350,
                                margin: CGFloat = ToastStackLayout.margin + 5) -> CGRect {
    CGRect(x: (size.width - width) / 2, y: size.height - margin - lift - cardsHeight, width: width, height: cardsHeight)
  }

  /// How far the stack moves up so its cards cover none of `avoiding` (composers' frames, top-left origin, the window's
  /// coordinates): their bottom `margin` above the top of the highest one they'd cover (the gap they keep from the
  /// window's bottom). 0 when they cover none.
  public static func lift(in size: CGSize, cardsHeight: CGFloat, avoiding: [CGRect], width: CGFloat = 350,
                          margin: CGFloat = ToastStackLayout.margin + 5) -> CGFloat {
    guard cardsHeight > 0 else { return 0 }
    var lift: CGFloat = 0
    // Moved up past one, it can meet another above it: one round each at most.
    for _ in 0...avoiding.count {
      let cards = cardsFrame(in: size, cardsHeight: cardsHeight, lift: lift, width: width, margin: margin)
      let covered = avoiding.filter { $0.width > 0 && $0.height > 0 && $0.intersects(cards) }
      guard let top = covered.map(\.minY).min() else { return lift }
      lift = max(lift, size.height - top)
    }
    return lift
  }
}
