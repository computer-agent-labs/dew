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
}
