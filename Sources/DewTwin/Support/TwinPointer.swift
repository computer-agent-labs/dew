import AppKit

/// The pointing hand over a view (`dewPointerStyle(.link)`) through a cursor-update tracking area, not a cursor rect:
/// every frame change of a view with cursor rects made the window rebuild them all, and with hundreds of sidebar rows
/// that was one long frame in each slide (the shell-perf runs: about 12 times today's cursor-rect invalidations).
@MainActor
final class TwinPointer: NSResponder {
  private let wants: () -> Bool

  /// Puts the area on `view` (it follows the view's visible rect by itself); `wants` says whether the hand shows now.
  init(on view: NSView, wants: @escaping () -> Bool = { true }) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("pointer.init", launchTally) }
    self.wants = wants
    super.init()
    // Pointer action: none — the pointer's look
    view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func cursorUpdate(with event: NSEvent) {
    (wants() ? NSCursor.pointingHand : NSCursor.arrow).set()
  }

  /// A button's pointer (`dewButtonPointer`, which every Dew button style carries since 2778bffdd): the pointing hand
  /// over `view` while `enabled` says it can be clicked, the arrow while it's disabled. Kept alive by the view.
  static func button(_ view: NSView, enabled: @escaping () -> Bool = { true }) {
    objc_setAssociatedObject(view, &buttonKey, TwinPointer(on: view, wants: enabled), .OBJC_ASSOCIATION_RETAIN)
  }

  /// The pointing hand over the part of `view` where `contains` (in the view's points) says a button is, the arrow
  /// elsewhere on it: set on entry and as the pointer moves. Kept alive by the view.
  static func region(_ view: NSView, contains: @escaping (NSPoint) -> Bool) {
    objc_setAssociatedObject(view, &regionKey, Region(on: view, contains: contains), .OBJC_ASSOCIATION_RETAIN)
  }

  /// Sets the cursor again for `view`'s pointers (`button`, `region`) when what they read changed: a cursor update
  /// comes only as the pointer enters. Only while the pointer is on the view in the key window.
  static func refresh(_ view: NSView) {
    // (A hidden view isn't under the pointer: another view's cursor stands.)
    guard let window = view.window, window.isKeyWindow, !view.isHiddenOrHasHiddenAncestor else { return }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    let point = view.convert(windowPoint, from: nil)
    guard view.visibleRect.contains(point), owns(view, at: windowPoint) else { return }
    if let region = objc_getAssociatedObject(view, &regionKey) as? Region {
      region.set(at: point)
    } else if let pointer = objc_getAssociatedObject(view, &buttonKey) as? TwinPointer {
      (pointer.wants() ? NSCursor.pointingHand : NSCursor.arrow).set()
    }
  }

  /// Whether the cursor at `windowPoint` is `view`'s to set: going up from the view hit there, `view` comes before any
  /// other view with a pointer of its own (a scrim over it, or a button inside it with its own pointer, wins). With no
  /// pointer on the way up, `view` still has it when the hit view holds it (a busy button lets its clicks through to
  /// its parent).
  private static func owns(_ view: NSView, at windowPoint: NSPoint) -> Bool {
    guard let content = view.window?.contentView else { return false }
    let root = content.superview ?? content
    guard let hit = root.hitTest(root.superview?.convert(windowPoint, from: nil) ?? windowPoint) else { return false }
    var next: NSView? = hit
    while let candidate = next {
      if candidate === view { return true }
      if objc_getAssociatedObject(candidate, &buttonKey) != nil || objc_getAssociatedObject(candidate, &regionKey) != nil { return false }
      next = candidate.superview
    }
    return view.isDescendant(of: hit)
  }

  private nonisolated(unsafe) static var buttonKey: UInt8 = 0
  private nonisolated(unsafe) static var regionKey: UInt8 = 0

  /// `region`'s area: the cursor follows `contains` on entry and on every move.
  @MainActor
  private final class Region: NSResponder {
    private weak var view: NSView?
    private let contains: (NSPoint) -> Bool

    init(on view: NSView, contains: @escaping (NSPoint) -> Bool) {
      self.view = view
      self.contains = contains
      super.init()
      // Pointer action: none — the pointer's look
      view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func cursorUpdate(with event: NSEvent) { set(event) }
    // Pointer action: none — the pointer's look
    override func mouseMoved(with event: NSEvent) { set(event) }

    private func set(_ event: NSEvent) {
      guard let view, TwinPointer.owns(view, at: event.locationInWindow) else { return }
      set(at: view.convert(event.locationInWindow, from: nil))
    }

    func set(at point: NSPoint) {
      (contains(point) ? NSCursor.pointingHand : NSCursor.arrow).set()
    }
  }
}
