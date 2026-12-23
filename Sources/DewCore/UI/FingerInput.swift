import CoreGraphics
import Foundation

// A touch display's finger on Dew's own views (the app's `TouchChrome`): AppKit hands a plain view a finger only as an
// emulated mouse (a tap is a move, a press and a release; a drag is a mouse drag) and marks none of those events as a
// finger's. What decides from the touches themselves, kept here without AppKit so it's tested on its own.

/// Which pointing input came last, and whether a mouse event is a finger's. A mouse event is a finger's while a finger
/// is down, or when it comes within `liftWindow` and `liftReach` of a finger's lift (the emulated release and any move
/// after it). Finger mode, "the last pointing input was a finger", starts with a finger and ends with the first mouse
/// move, scroll or press that isn't one.
public struct FingerSequence: Sendable {
  public static let liftWindow: TimeInterval = 0.3
  public static let liftReach: CGFloat = 4
  /// A finger down with no touch event this long, then a plain mouse move: its lift was missed (`missedLift`).
  public static let staleTouch: TimeInterval = 5

  /// Fingers down now.
  public private(set) var down = 0
  /// Where and when the last finger lifted (screen points, seconds).
  public private(set) var lift: (time: TimeInterval, point: CGPoint)?
  public private(set) var fingerMode = false
  /// When a finger last touched, moved or lifted.
  public private(set) var lastTouch: TimeInterval = 0
  /// The emulation's button is down for the fingers down now: its mouse-down came, its mouse-up not yet.
  public private(set) var pressed = false

  public init() {}

  /// A finger touched. Returns whether finger mode started now.
  @discardableResult
  public mutating func began(at point: CGPoint, time: TimeInterval) -> Bool {
    if down == 0 { pressed = false }
    down += 1
    lift = nil
    lastTouch = time
    return setMode(true)
  }

  /// A finger down moved.
  public mutating func moved(time: TimeInterval) {
    if down > 0 { lastTouch = time }
  }

  /// A finger lifted (or its touch was canceled). `point` is nil when there's no screen to place it on (its window
  /// went): no lift window then.
  public mutating func ended(at point: CGPoint?, time: TimeInterval) {
    down = max(0, down - 1)
    lastTouch = time
    if down == 0 {
      pressed = false
      lift = point.map { (time, $0) }
    }
  }

  /// The emulation's mouse-down for the fingers down now.
  public mutating func pressSeen() {
    if down > 0 { pressed = true }
  }

  /// The emulation's mouse-up with a finger still down (it let go of the press: a list's scroll took the touch, say).
  /// Moves may follow from the finger itself now, so only a stale touch says a lift was missed.
  public mutating func pressReleased() {
    pressed = false
  }

  /// A plain mouse move (no button) while a finger is down. The emulation sends none while its press is down, and none
  /// to a finger with no touch event for `staleTouch`, so it's a real pointer's and a finger's lift was missed: the
  /// window it was in went, or a modal loop (a menu, a pop-up button) took it. Every finger is forgotten, so the move and
  /// what follows are the mouse's again. Returns whether a lift was missed.
  public mutating func missedLift(moveAt time: TimeInterval) -> Bool {
    guard down > 0, pressed || time - lastTouch > Self.staleTouch else { return false }
    reset()
    return true
  }

  /// Every finger's touch ended at once without lifts to go by (the window closed, the touches were canceled).
  public mutating func reset() {
    down = 0
    lift = nil
    pressed = false
  }

  /// Whether a mouse event at `point` and `time` is a finger's emulation.
  public func isFinger(at point: CGPoint, time: TimeInterval) -> Bool {
    if down > 0 { return true }
    guard let lift, time >= lift.time, time - lift.time <= Self.liftWindow else { return false }
    return abs(point.x - lift.point.x) <= Self.liftReach && abs(point.y - lift.point.y) <= Self.liftReach
  }

  /// A mouse event: classifies it, and a real one ends finger mode. Returns whether it's a finger's, and whether finger
  /// mode changed.
  public mutating func mouse(at point: CGPoint, time: TimeInterval) -> (finger: Bool, modeChanged: Bool) {
    let finger = isFinger(at: point, time: time)
    if finger { return (true, false) }
    // Past the lift's window: the lift is no longer a reason.
    if let lift, time - lift.time > Self.liftWindow { self.lift = nil }
    return (false, setMode(false))
  }

  private mutating func setMode(_ on: Bool) -> Bool {
    guard fingerMode != on else { return false }
    fingerMode = on
    return true
  }
}

/// A finger held on Dew's own view past the press time (0.5 s): lifted without moving, the item's menu; moved, the
/// item picked up and carried as a mouse drag carries it.
public struct FingerHold: Sendable {
  /// How far the held finger moves before the item is picked up.
  public static let pickUpDistance: CGFloat = 10

  public enum Step: Equatable, Sendable {
    /// Nothing to do yet.
    case none
    /// Pick the item up at the hold's point, then carry it to this point.
    case pickUp(CGPoint)
    /// Carry the picked-up item to this point.
    case carry(CGPoint)
    /// Drop the carried item at this point.
    case drop(CGPoint)
    /// Open the menu at the hold's point.
    case menu(CGPoint)
  }

  public let start: CGPoint
  public private(set) var carrying = false
  public private(set) var last: CGPoint

  public init(at point: CGPoint) {
    start = point
    last = point
  }

  public mutating func moved(to point: CGPoint) -> Step {
    last = point
    if carrying { return .carry(point) }
    guard hypot(point.x - start.x, point.y - start.y) >= Self.pickUpDistance else { return .none }
    carrying = true
    return .pickUp(point)
  }

  /// The finger lifted.
  public func ended() -> Step { carrying ? .drop(last) : .menu(start) }

  /// The touch was taken away (a list's scroll, the window closing): what's carried drops where it is; no menu.
  public func canceled() -> Step { carrying ? .drop(last) : .none }
}

/// A finger swiping in from a window's edge (the hidden sidebar's, or the top for the hidden top bar).
public struct EdgeSwipe: Sendable {
  /// How close to the edge the finger lands.
  public static let edgeWidth: CGFloat = 16
  /// How far in it goes to reveal.
  public static let revealDistance: CGFloat = 24
  /// How far it can go another way before it isn't the edge's.
  public static let slop: CGFloat = 10

  public enum Result: Equatable, Sendable { case tracking, reveal, failed }

  /// `inward` and `across` measure from the edge: in from it, and along it.
  private let startInward: CGFloat
  private let startAcross: CGFloat
  public private(set) var result: Result

  /// A finger down `inward` points in from the edge, `across` along it. Nil: not on the edge.
  public init?(inward: CGFloat, across: CGFloat) {
    guard inward >= 0, inward <= Self.edgeWidth else { return nil }
    startInward = inward
    startAcross = across
    result = .tracking
  }

  public mutating func moved(inward: CGFloat, across: CGFloat) -> Result {
    guard result == .tracking else { return result }
    let din = inward - startInward
    let dacross = abs(across - startAcross)
    if din <= -Self.slop || (dacross >= Self.slop && dacross >= din) {
      result = .failed
    } else if din >= Self.revealDistance, din > dacross {
      result = .reveal
    }
    return result
  }
}

/// A finger's press that lands on nothing that takes it goes to the nearest small target within reach.
public enum FingerReach {
  /// How far beyond its frame a small target takes a finger.
  public static let reach: CGFloat = 6
  /// A resize edge (the split divider, the sidebar's edge): on each side of its frame.
  public static let edgeReach: CGFloat = 12

  /// The target `point` goes to, by index: one whose frame holds it, else the nearest within its reach (the first of
  /// equals). Nil: none.
  public static func nearest(to point: CGPoint, in targets: [(frame: CGRect, reach: CGFloat)]) -> Int? {
    var best: (index: Int, distance: CGFloat)?
    for (index, target) in targets.enumerated() {
      let d = distance(from: point, to: target.frame)
      if d == 0 { return index }
      guard d <= target.reach else { continue }
      if best == nil || d < best!.distance { best = (index, d) }
    }
    return best?.index
  }

  static func distance(from p: CGPoint, to r: CGRect) -> CGFloat {
    let dx = max(r.minX - p.x, 0, p.x - r.maxX)
    let dy = max(r.minY - p.y, 0, p.y - r.maxY)
    return hypot(dx, dy)
  }
}
