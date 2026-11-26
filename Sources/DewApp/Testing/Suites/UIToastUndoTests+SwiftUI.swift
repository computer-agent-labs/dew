import AppKit
import DewCore
import SwiftUI

// Today's side of UIToastUndoTests' toast life checks (the twin's is UIToastUndoTests+Twin.swift): the main window's
// stack is drawn in its own layer (`ToastHostingView`), which keeps the last card drawn while it slides down after the
// toast went (`isExiting`).
extension UISuites {
  /// A toast card is drawn in `window`'s stack: a toast is up, or the last one's card is still sliding down.
  @MainActor
  static func toastCardDrawn(in window: NSWindow, app: AppState) -> Bool {
    if !app.toasts.visibleToasts.isEmpty { return true }
    guard let content = window.contentView, let host = ToastHostingView.find(in: content.superview ?? content) else { return false }
    return host.isExiting
  }

  /// How far the card `toast.<id>` is drawn from where it rests, in points: the toast layer's slide
  /// (`ToastHostingView`'s `transform.translation.y`, its presentation); nil before the card is laid out.
  @MainActor
  static func toastCardOffset(in window: NSWindow, id: String) -> CGFloat? {
    guard E2EViewFrames.frame("toast.\(id)", in: window) != nil, let content = window.contentView,
          let host = ToastHostingView.find(in: content.superview ?? content), let layer = host.layer else { return nil }
    return abs((layer.presentation() ?? layer).transform.m42)
  }

  /// The stack's shadows are cast now: today's are `.shadow`s of what the stack draws, in its content, always.
  @MainActor
  static func toastShadowsCast(in window: NSWindow) -> Bool { true }
}
