import AppKit
import DewCore

/// How the Workspaces sheet opens. Its first frame shows this window's card with its pages, the other cards in view with
/// their name and page count; after that frame those cards draw their pages one a frame, nearest the middle first
/// (`WorkspaceOverviewState.beginDrawing`), and each one's pages fade in once they're first drawn (`CardView.fadeIn`), so the
/// cards fill one after another instead of popping in. The keys work from the first frame.
///
/// A card filled while the strip moves under a still pointer shows its pages at once (`WorkspaceOverviewState.fadesRows`):
/// a fade per card passing by would share the scroll's frames. The opening's own placement of the strip isn't such a
/// move (`WorkspaceOverviewState.openingPlaced`). No fade with Reduce Motion or with animations off.
enum WorkspaceOverviewOpening {
  /// Each card's pages fade in over this, as designed (`Motion` scales it), on ease in-out.
  static let fadeDuration: Double = 0.25

  /// How often, and how many times, a card whose pages were just built looks whether they're drawn before its fade starts
  /// (`CardView.fadeIn`): about half a second at most.
  static let drawnRetry: Double = 0.008
  static let drawnTries = 60

  /// Runs `body` once this run-loop pass's Core Animation commit is done (its observer is at order 2,000,000), waking the
  /// run loop so the pass reaches it.
  @MainActor static func afterCommit(_ body: @escaping @MainActor () -> Void) {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    guard let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_000_002, { _, _ in
      MainActor.assumeIsolated { body() }
    }) else { return body() }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  /// Whether the cards' pages fade in now.
  @MainActor static var fades: Bool {
    AnimationPolicy.app.enabled && !Motion.reduceMotion
  }
}
