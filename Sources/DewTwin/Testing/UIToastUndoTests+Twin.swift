#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The twin's side of UIToastUndoTests' toast life checks (today's is UIToastUndoTests+SwiftUI.swift): the stack
// (`TwinToasts`, in the root's toast layer) keeps a card as a view until its slide down ends, the last one riding the
// stack's own slide.
extension UISuites {
  /// A toast card is drawn in `window`'s stack: a card view is in it (up, or sliding down).
  @MainActor
  static func toastCardDrawn(in window: NSWindow, app: AppState) -> Bool {
    guard let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) else {
      return !app.toasts.visibleToasts.isEmpty
    }
    func hasCard(_ view: NSView) -> Bool { view is TwinToasts.Card || view.subviews.contains(where: hasCard) }
    return hasCard(host.stack)
  }

  /// How far the card `toast.<id>` is drawn from where it rests, in points: the stack's clip sliding up (its layer's
  /// presentation position against its model's; the card that comes with the stack rides it); nil before it's made.
  @MainActor
  static func toastCardOffset(in window: NSWindow, id: String) -> CGFloat? {
    guard E2EViewFrames.frame("toast.\(id)", in: window) != nil, let content = window.contentView,
          let host = ToastHostingView.find(in: content.superview ?? content) else { return nil }
    func card(_ view: NSView) -> TwinToasts.Card? { (view as? TwinToasts.Card) ?? view.subviews.lazy.compactMap(card).first }
    guard let clip = card(host.stack)?.superview?.layer else { return nil }
    return abs((clip.presentation() ?? clip).position.y - clip.position.y)
  }

  /// The stack's slide up or down with it as set (`TwinToasts.e2eStackSlide`: the clip's frames), in points below where
  /// it rests: where it starts and ends; nil with no toast layer.
  @MainActor
  static func toastSlide(in window: NSWindow) -> (start: CGFloat, end: CGFloat)? {
    guard let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) else { return nil }
    return host.stack.e2eStackSlide
  }

  /// The stack's shadows are cast now: on the solid frame (`solid`) each of its three shadow views is shown with its shadow
  /// opacity on, casting from what's drawn (a nil path) or from a path or a shown part with something in it, never an
  /// empty path with no part. On glass they're off by design (the cards cast their own).
  @MainActor
  static func toastShadowsCast(in window: NSWindow, solid: Bool) -> Bool {
    guard solid else { return true }
    guard let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) else { return false }
    let shadows = host.stack.e2eShadows
    return shadows.count == 3 && shadows.allSatisfy { view, parts in
      guard let layer = view.layer, !view.isHiddenOrHasHiddenAncestor, layer.shadowOpacity > 0 else { return false }
      guard let path = layer.shadowPath else { return true }   // from what's drawn
      return !path.isEmpty || parts.contains { !$0.isHidden && $0.shadowOpacity > 0 && !($0.shadowPath?.isEmpty ?? true) }
    }
  }
}
