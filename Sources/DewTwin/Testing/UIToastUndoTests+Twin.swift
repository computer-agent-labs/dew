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
}
