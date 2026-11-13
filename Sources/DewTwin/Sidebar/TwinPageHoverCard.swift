import AppKit
import DewCore

/// The twin's Settings › Advanced row reads the switch by its earlier name (Workspace row) until it becomes Classic
/// sidebar (74c230b93) in the twin's own Settings.
extension AppPreference {
  static var enableWorkspaceRow: AppPreference { .classicSidebar }
}

// The twin's side of PageHoverCardController+SwiftUI.swift: the page preview card's view (`PageHoverCardBubble`).
//
// Not built yet: the card itself (`TwinStub`); the controller (when it shows, where, the glide and fade) is today's.

extension PageHoverCardController {
  func makeCardContent(resized: @escaping @MainActor (CGSize) -> Void) -> NSView {
    TwinStub.notBuilt("page preview card")
    let view = NSView()
    view.setAccessibilityElement(false)
    return view
  }

  func fadeCardContent(_ change: () -> Void) { change() }

  func measureCard(_ info: PageHoverCardInfo, cornerRadius: CGFloat) -> CGSize {
    CGSize(width: PageHoverCardMetrics.width, height: 60)
  }
}
