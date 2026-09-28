import AppKit
import DewCore

/// Toasts take clicks and hover (shadow fix follow-up): the stack container used `.allowsHitTesting(false)`, which also
/// switched off the cards' ✕, action pills, hover fan-out and "Clear all". The toast is sticky so that only the ✕ can
/// remove it.
extension UISuites {
  func addToastTests(_ s: E2ESuite) {
    s.test("toasts: hovering fans the stack out and the ✕ dismisses its toast", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let id = "e2e.toast.dismiss"
      _ = app.toasts.post(Toast(id: id, title: "E2E toast", text: "Dismiss me with the ✕", sticky: true))
      defer { app.toasts.dismiss(id: id) }
      let dismiss = "toast.dismiss.\(id)"
      try await ctx.waitUntil("the toast's ✕ is on screen", timeout: 3) { E2EAccessibility.frame(of: dismiss, in: w) != nil }
      let before = try ctx.unwrap(E2EAccessibility.frame(of: dismiss, in: w), "✕ frame")
      await E2EInput.move(to: NSPoint(x: before.midX, y: before.midY), in: w)
      try await ctx.waitUntil("the stack reports hover", timeout: 2) { app.toasts.isHovered }
      await ctx.sleep(0.6)  // fan-out settles
      let target = try ctx.unwrap(E2EAccessibility.frame(of: dismiss, in: w), "✕ frame after hover")
      await E2EInput.click(at: NSPoint(x: target.midX, y: target.midY), in: w)
      try await ctx.waitUntil("the ✕ dismissed the sticky toast", timeout: 3) { !app.toasts.visibleToasts.contains { $0.id == id } }
    }
  }
}

/// Finds a SwiftUI element by its accessibility identifier (the attribute API, which every AppKit / SwiftUI element
/// answers) and returns its frame in window coordinates.
@MainActor enum E2EAccessibility {
  static func frame(of identifier: String, in window: NSWindow) -> NSRect? {
    guard let root = window.contentView, let element = find(identifier, in: root, depth: 0),
          let position = (element.accessibilityAttributeValue(.position) as? NSValue)?.pointValue,
          let size = (element.accessibilityAttributeValue(.size) as? NSValue)?.sizeValue,
          let primary = NSScreen.screens.first else { return nil }
    // Accessibility positions are top-left based on the primary screen; convert to Cocoa screen coordinates.
    let screenRect = NSRect(x: position.x, y: primary.frame.maxY - position.y - size.height, width: size.width, height: size.height)
    return window.convertFromScreen(screenRect)
  }

  private static func find(_ identifier: String, in element: NSObject, depth: Int) -> NSObject? {
    guard depth < 80 else { return nil }
    if element.accessibilityAttributeValue(.identifier) as? String == identifier { return element }
    for child in (element.accessibilityAttributeValue(.children) as? [NSObject]) ?? [] {
      if let found = find(identifier, in: child, depth: depth + 1) { return found }
    }
    return nil
  }
}
