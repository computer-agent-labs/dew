import AppKit

/// What SwiftUI leaves out of the accessibility tree that an AppKit view keeps: a control that isn't drawn. SwiftUI
/// drops a view at opacity 0 (the page rows' hover buttons, a faded-out top bar button); AppKit only drops hidden ones,
/// so the twin's tree had 594 nodes against today's 216 (accessibility dumps, 14 Nov).
@MainActor
enum TwinAccessibility {
  /// Drawn: not hidden, and neither it nor its layer faded out, nor any view it's in (SwiftUI drops what's under an
  /// opacity 0 too: a faded-out card's buttons and texts).
  static func isDrawn(_ view: NSView) -> Bool {
    guard !view.isHiddenOrHasHiddenAncestor else { return false }
    var next: NSView? = view
    while let current = next {
      if current.alphaValue <= 0.01 || (current.layer?.opacity ?? 1) <= 0.01 { return false }
      next = current.superview
    }
    return true
  }

  /// VoiceOver's "show menu" (AXShowMenu) on an element whose context menu `host` builds (`menu(for:)`): the menu pops up
  /// on the element as a right-click there would. SwiftUI's `.contextMenu` gives every element under it the action
  /// (today's page, folder and divider rows, workspace tiles and title, and each part of the title pill). It opens after
  /// the accessibility call has returned: the menu's tracking runs until it closes.
  static func showContextMenu(of host: NSView, at element: NSView? = nil) -> Bool {
    let view = element ?? host
    guard view.window != nil else { return false }
    DispatchQueue.main.async { [weak host, weak view] in
      guard let host, let view, let window = view.window,
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
                                           modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
            let menu = host.menu(for: event) else { return }
      NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
    return true
  }
}
