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

  /// The stack's shadows are cast now: none of its shadow views (black, a shadow opacity) has an empty path with no
  /// part of it cast either (a nil path: from what's drawn; a path: from it; on glass they're off by design).
  @MainActor
  static func toastShadowsCast(in window: NSWindow) -> Bool {
    guard let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) else { return true }
    func cast(_ view: NSView) -> Bool {
      guard !(view is TwinToasts.Card) else { return true }
      if let layer = view.layer, layer.shadowOpacity > 0, !view.isHiddenOrHasHiddenAncestor, let path = layer.shadowPath, path.isEmpty,
         !(layer.sublayers ?? []).contains(where: { !$0.isHidden && $0.shadowOpacity > 0 && !($0.shadowPath?.isEmpty ?? true) }) {
        return false
      }
      return view.subviews.allSatisfy(cast)
    }
    return cast(host.stack)
  }
}
