import CoreGraphics

/// The page list scrolls under a dragged page held on its top or bottom edge, as in Safari on the iPhone. Each
/// scrolling part of the list (Main's, and the Side section's when it scrolls on its own) has a zone along its top and
/// bottom edges, inside the part: the slot under the pointer follows the rows as they go by, and what's under the
/// pointer stays where a release drops the page. The deeper into a zone, the faster.
///
/// A zone only scrolls once the pointer moves toward its edge (`activationTravel`): coming into it from the rows does
/// at once, but a pointer brought there from past the edge (up from the split screen's drop area under Main, down from
/// the workspace's name), or put there by the list moving under it (a drag starting on the last row, `DragStartShift`),
/// leaves the list where it is.
public enum DragEdgeScroll {
  public enum Edge: Equatable, Sendable { case top, bottom }

  /// The zone's height, from the part's edge in (a row is 40 pt).
  public static let zoneHeight: CGFloat = 24
  /// How far toward the edge the pointer moves in a zone before it scrolls (`Tracker`).
  public static let activationTravel: CGFloat = 4
  /// Points per second at the zone's inner edge (2 rows) and on the part's edge (20 rows).
  public static let minimumSpeed: CGFloat = 80
  public static let maximumSpeed: CGFloat = 800
  /// A part shorter than this has no zones (they would take most of it).
  public static let minimumPartHeight: CGFloat = 3 * zoneHeight

  /// One scrolling part of the list, top to bottom in the window (y grows down).
  public struct Part: Equatable, Sendable {
    public var id: Int
    public var top: CGFloat
    public var bottom: CGFloat
    public init(id: Int, top: CGFloat, bottom: CGFloat) {
      self.id = id
      self.top = top
      self.bottom = bottom
    }

    /// The zone `y` is in, or nil (outside the part, in its middle, or the part too short for zones).
    func edge(at y: CGFloat) -> Edge? {
      guard y >= top, y <= bottom, bottom - top >= DragEdgeScroll.minimumPartHeight else { return nil }
      if y < top + DragEdgeScroll.zoneHeight { return .top }
      if y > bottom - DragEdgeScroll.zoneHeight { return .bottom }
      return nil
    }

    /// How deep `y` is in the zone at `edge`: 0 on its inner edge, `zoneHeight` on the part's edge; negative inside the
    /// part, more than `zoneHeight` past its edge.
    func depth(of y: CGFloat, in edge: Edge) -> CGFloat {
      switch edge {
      case .top: return top + DragEdgeScroll.zoneHeight - y
      case .bottom: return y - (bottom - DragEdgeScroll.zoneHeight)
      }
    }
  }

  /// Points per second `depth` points into a zone: slow at its inner edge, quickening toward the part's edge.
  public static func speed(depth: CGFloat) -> CGFloat {
    let t = min(1, max(0, depth / zoneHeight))
    return minimumSpeed + (maximumSpeed - minimumSpeed) * t * t
  }

  /// Follows the pointer through one drag and says how fast the list scrolls under it.
  public struct Tracker: Sendable {
    /// The zone the pointer is in (its part's id and edge).
    private var zone: (part: Int, edge: Edge)?
    /// The shallowest the pointer has been in that zone, counting where it came from.
    private var shallowest: CGFloat = 0
    /// The pointer's last y, nil before the first.
    private var lastY: CGFloat?
    public private(set) var isScrolling = false

    public init() {}

    /// The scroll velocity for the pointer at `y` over `parts` (nil when it's off the list's column): points per second,
    /// negative up the list, for the part `part`; nil when the list stays.
    public mutating func update(pointerY y: CGFloat, parts: [Part]?) -> (part: Int, velocity: CGFloat)? {
      defer { lastY = y }
      guard let part = parts?.first(where: { $0.edge(at: y) != nil }), let edge = part.edge(at: y) else {
        zone = nil
        isScrolling = false
        return nil
      }
      let depth = part.depth(of: y, in: edge)
      if let zone, zone.part == part.id, zone.edge == edge {
        shallowest = min(shallowest, depth)
      } else {
        // Entering it: from where the pointer was (inside the part when it came from the rows, past the edge when it came
        // over the edge), or from here when the list moved under a still pointer or the drag starts in it.
        zone = (part.id, edge)
        shallowest = min(depth, lastY.map { part.depth(of: $0, in: edge) } ?? depth)
        isScrolling = false
      }
      if !isScrolling, depth >= shallowest + DragEdgeScroll.activationTravel { isScrolling = true }
      guard isScrolling else { return nil }
      let speed = DragEdgeScroll.speed(depth: depth)
      return (part.id, edge == .top ? -speed : speed)
    }
  }
}

/// A page picked up low in the list moves the list up as the drag starts, by the room the split screen's drop area
/// takes on the list's bottom edge. The drop area used to cover the page's own place and the pages around it, and a
/// page could only go a few rows down by way of the split screen. The
/// pointer stays where it is, over the rows that were under it lower down or over the drop area (which then waits a
/// moment before it takes the page, `DragController.splitDropAreaDelay`).
public enum DragStartShift {
  /// The bottom quarter of Main's part.
  public static let bottomFraction: CGFloat = 0.25

  /// How far Main scrolls down as the drag starts, before it's clamped to the list's end; nil to stay.
  /// - Parameters:
  ///   - rowMidY: the middle of the picked-up page's row, from the top of Main's part, before the drag.
  ///   - partHeight: Main's part's height before the drag.
  ///   - rowShift: how far the drag's rows moved that row down in the list (the Main header coming in above it).
  ///   - partShrink: how much shorter Main's part is with the drag's Side section under it (the drop area's room).
  /// Every row then shows `partShrink` higher than before the drag.
  public static func scroll(rowMidY: CGFloat, partHeight: CGFloat, rowShift: CGFloat, partShrink: CGFloat) -> CGFloat? {
    guard partHeight > 0, rowMidY >= partHeight * (1 - bottomFraction), rowMidY <= partHeight else { return nil }
    let scroll = rowShift + partShrink
    return scroll > 0.5 ? scroll : nil
  }
}
