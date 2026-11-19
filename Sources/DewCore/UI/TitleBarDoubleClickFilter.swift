import AppKit

/// macOS 27's own title-bar double-click (the window frame's double-click gesture: zoom, or whatever "double-click a
/// window's title bar" is set to) counts two clicks anywhere in the title-bar strip, each by its own time and place,
/// whichever views took them. A window whose header holds buttons there filled the screen when one of them was clicked
/// twice within the double-click time, and the second click missed the moved button: the mini-window's ⌄ opening its
/// list and closing it again (Dew's own popover opens and closes in about 0.1 s; Apple's took 0.5 s each way, so its
/// clicks were never that close). Here only clicks the window says count go to that gesture; a window whose header
/// handles its own double-click (`TopBarChromeNSView`) lets none through, so the header zooms once, never twice.
@MainActor
public final class TitleBarDoubleClickFilter: NSObject, NSGestureRecognizerDelegate {
  private weak var window: NSWindow?
  /// Whether a click on this view (the one under it) may count towards the double-click.
  private let counts: @MainActor (NSView?) -> Bool
  /// The title bar's double-click gestures (none before macOS 27) and the delegates they had.
  private var guarded: [(recognizer: NSGestureRecognizer, delegate: NSGestureRecognizerDelegate?)] = []
  private var searched = false
  /// One was found once (macOS 27): while none is guarded, every click looks again (the frame mid-rebuild).
  private var found = false

  public init(window: NSWindow, counts: @escaping @MainActor (NSView?) -> Bool) {
    self.window = window
    self.counts = counts
    super.init()
  }

  /// A title-bar double-click gesture was found and is filtered.
  public var isGuarding: Bool { !guarded.isEmpty }

  /// Finds the gestures at the window's first click (its frame has its title bar by then), and again if one it found has
  /// left this window or been given another delegate (the frame rebuilt, as around full screen).
  public func prepare() {
    guard let window, let frame = window.contentView?.superview else { return }
    func live(_ entry: (recognizer: NSGestureRecognizer, delegate: NSGestureRecognizerDelegate?)) -> Bool {
      entry.recognizer.view?.window === window && entry.recognizer.delegate === self
    }
    if searched, guarded.allSatisfy(live), !(found && guarded.isEmpty) { return }
    searched = true
    // Gone from this window: its own delegate back. Given another delegate: found again below, with that one.
    for entry in guarded where entry.recognizer.delegate === self && !live(entry) { entry.recognizer.delegate = entry.delegate }
    guarded.removeAll { !live($0) }
    let content = window.contentView
    func visit(_ view: NSView) {
      for recognizer in view.gestureRecognizers where Self.isDoubleClick(recognizer) && recognizer.delegate !== self {
        guarded.append((recognizer, recognizer.delegate))
        recognizer.delegate = self
      }
      // The window's content is Dew's: its own gestures stay as they are.
      for subview in view.subviews where subview !== content { visit(subview) }
    }
    visit(frame)
    found = found || !guarded.isEmpty
  }

  /// The frame's double-click gesture (macOS 27): its action says so (it ends in
  /// `-[NSTitledFrame _handlePossibleDoubleClickWithModifiers:]`; the action itself isn't that name).
  static func isDoubleClick(_ recognizer: NSGestureRecognizer) -> Bool {
    recognizer.action.map(NSStringFromSelector)?.localizedCaseInsensitiveContains("doubleclick") == true
  }

  /// Every gesture in the window's frame outside its content, "class action" (E2E: what macOS 27 has there).
  public var frameGestures: [String] {
    guard let frame = window?.contentView?.superview else { return [] }
    let content = window?.contentView
    func visit(_ view: NSView) -> [String] {
      view.gestureRecognizers.map { "\(type(of: $0)) \($0.action.map(NSStringFromSelector) ?? "-")" }
        + view.subviews.filter { $0 !== content }.flatMap(visit)
    }
    return visit(frame)
  }

  private func original(_ recognizer: NSGestureRecognizer) -> NSGestureRecognizerDelegate? {
    guarded.first { $0.recognizer === recognizer }?.delegate
  }

  public func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
    if let frame = window?.contentView?.superview, !counts(frame.hitTest(event.locationInWindow)) { return false }
    return original(recognizer)?.gestureRecognizer?(recognizer, shouldAttemptToRecognizeWith: event) ?? true
  }

  public func gestureRecognizerShouldBegin(_ recognizer: NSGestureRecognizer) -> Bool {
    original(recognizer)?.gestureRecognizerShouldBegin?(recognizer) ?? true
  }

  public func gestureRecognizer(_ recognizer: NSGestureRecognizer,
                                shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool {
    original(recognizer)?.gestureRecognizer?(recognizer, shouldRecognizeSimultaneouslyWith: other) ?? false
  }

  public func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldRequireFailureOf other: NSGestureRecognizer) -> Bool {
    original(recognizer)?.gestureRecognizer?(recognizer, shouldRequireFailureOf: other) ?? false
  }

  public func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldBeRequiredToFailBy other: NSGestureRecognizer) -> Bool {
    original(recognizer)?.gestureRecognizer?(recognizer, shouldBeRequiredToFailBy: other) ?? false
  }
}
