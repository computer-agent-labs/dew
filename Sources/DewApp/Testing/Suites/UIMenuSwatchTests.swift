#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

// A menu's row of color dots (SwatchRow, the profile ⋯ menu's Color): each dot is a button to VoiceOver, enabled
// unless its item can't be picked. A plain accessibility element answers AXEnabled false unless told, so VoiceOver read
// every dot "dimmed".
extension UISuites {
  func addMenuSwatchTests(_ s: E2ESuite) {
    s.test("menu: a color row's dots are buttons, dimmed only when they can't be picked") { ctx in
      let row = Self.swatchRow()
      let dots = (row.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
      ctx.expect(dots.map { $0.accessibilityLabel() ?? "" } == ["Red", "Blue", "Green"], "a dot per color, named by it",
                 "\(dots.map { $0.accessibilityLabel() ?? "-" })")
      ctx.expect(dots.allSatisfy { $0.accessibilityRole() == .button }, "each dot is a button")
      ctx.expect(dots.map { $0.isAccessibilityEnabled() } == [true, true, false], "enabled but the one that can't be picked",
                 "\(dots.map { $0.isAccessibilityEnabled() })")
    }

    // Foreground: accessibility lists only windows on a shown desktop.
    s.test("menu: an assistive app reads a color row's dots enabled, the one that can't be picked dimmed",
           requires: [.foreground]) { ctx in
      let row = Self.swatchRow()
      let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: row.frame.width, height: row.frame.height),
                            styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.title = "Swatch row"
      window.contentView = row
      window.orderFrontRegardless()
      ctx.onCleanup { window.orderOut(nil) }
      do {
        try await ctx.waitUntil("an assistive app reads the three dots", timeout: 3) { Self.axSwatchDots().count == 3 }
      } catch {
        ctx.expect(false, "an assistive app reads the three dots", Self.axOutline())
        return
      }
      let read = Self.axSwatchDots()
      ctx.expect(read.map(\.enabled) == [true, true, false], "AXEnabled: enabled but the one that can't be picked",
                 "\(read)")
    }
  }

  /// A row of three colors, the last one not to be picked.
  @MainActor static func swatchRow() -> SwatchRow {
    var green = DewMenuItem.swatch("Green", color: .systemGreen, checked: false) {}
    green.enabled = false
    return SwatchRow(title: "Color", items: [
      .swatch("Red", color: .systemRed, checked: true) {}, .swatch("Blue", color: .systemBlue, checked: false) {}, green,
    ])
  }

  /// What an assistive app reads in this app (role "description" per element, windows' titles), for a failure's note.
  @MainActor static func axOutline() -> String {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    var lines: [String] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
      guard depth < 5, lines.count < 60 else { return }
      let role = attr(e, kAXRoleAttribute) as? String ?? "?"
      let words = (attr(e, kAXDescriptionAttribute) as? String) ?? (attr(e, kAXTitleAttribute) as? String) ?? ""
      lines.append(String(repeating: ".", count: depth) + "\(role) \"\(words)\"")
      guard role != "AXWebArea" else { return }
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
    }
    walk(AXUIElementCreateApplication(getpid()), 0)
    return lines.joined(separator: " | ")
  }

  /// The color row's dots as an assistive app reads them (`AXUIElementCreateApplication`): name and AXEnabled
  /// (nil: not reported), in the order read.
  @MainActor static func axSwatchDots() -> [(name: String, enabled: Bool?)] {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    var found: [(name: String, enabled: Bool?)] = []
    func walk(_ e: AXUIElement, _ depth: Int, inRow: Bool) {
      guard depth < 80 else { return }
      let role = attr(e, kAXRoleAttribute) as? String ?? ""
      let name = attr(e, kAXDescriptionAttribute) as? String ?? ""
      if inRow, role == "AXButton" { found.append((name, attr(e, kAXEnabledAttribute) as? Bool)) }
      guard role != "AXWebArea" else { return }
      let row = inRow || (role == "AXGroup" && name == "Color")
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1, inRow: row) }
    }
    walk(AXUIElementCreateApplication(getpid()), 0, inRow: false)
    return found
  }
}
