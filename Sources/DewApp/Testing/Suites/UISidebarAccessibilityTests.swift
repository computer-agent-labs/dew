#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An assistive app that first asks after the sidebar was built (VoiceOver turned on later, Accessibility Inspector,
/// the speed runner) found the column empty: no page rows, no New Page, until the sidebar was hidden and shown again.
///
/// It only shows while this app hasn't been asked for its elements yet: run it on its own (or first in a run). In a
/// longer run, such as `ui/sidebar*`, an earlier test can ask first, and then it passes either way.
extension UISuites {
  func addSidebarAccessibilityTests(_ s: E2ESuite) {
    // Foreground: its windows must be on a shown desktop (accessibility lists no others).
    s.test("sidebar: an assistive app asking late reads the column's pages",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, _) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "Reader", tree: [("a", []), ("b", [])])
      let a = try ctx.unwrap(ids["a"], "page a"), b = try ctx.unwrap(ids["b"], "page b")
      // Built and settled before anyone asks.
      await ctx.sleep(0.5)
      // An assistive app finds them with no sidebar hide and show and nothing else changed (with the fix, already at
      // the first request; without it, never: the wait only allows for a slow first answer).
      for (name, id) in [("page a's row", "tabRow.\(a)"), ("page b's row", "tabRow.\(b)"), ("New Page", "sidebar.newPage")] {
        try await ctx.waitUntil("an assistive app finds \(name)", timeout: 3) { Self.axHasIdentifier(id) }
      }
    }
  }

  /// Whether this app's accessibility tree, as an assistive app reads it (`AXUIElementCreateApplication`), holds an
  /// element with accessibility identifier `identifier`.
  @MainActor static func axHasIdentifier(_ identifier: String) -> Bool {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func find(_ e: AXUIElement, _ depth: Int) -> Bool {
      guard depth < 80 else { return false }
      if attr(e, kAXIdentifierAttribute) as? String == identifier { return true }
      return ((attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).contains { find($0, depth + 1) }
    }
    return find(AXUIElementCreateApplication(getpid()), 0)
  }

  /// The words (title, description, value) of every element an assistive app reads with `identifier`.
  @MainActor static func axWords(_ identifier: String) -> [String] {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    var found: [String] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
      guard depth < 80 else { return }
      if attr(e, kAXIdentifierAttribute) as? String == identifier {
        found.append([kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String }.joined(separator: " "))
      }
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
    }
    walk(AXUIElementCreateApplication(getpid()), 0)
    return found
  }
}
