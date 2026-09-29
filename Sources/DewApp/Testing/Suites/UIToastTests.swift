import AppKit
import DewCore

/// Toasts take clicks and hover (shadow fix follow-up): the stack container used `.allowsHitTesting(false)`, which also
/// switched off the cards' ✕, action pills, hover fan-out and "Clear all". Two sticky toasts (only the ✕ removes them):
/// at rest the older card sits behind the newer one; hovering fans the stack out, and each ✕ removes its own toast.
/// Controls are found through `E2EViewFrames` (`.e2eFrame`): SwiftUI builds no accessibility elements without an
/// assistive client, so an accessibility walk never found the ✕.
extension UISuites {
  func addToastTests(_ s: E2ESuite) {
    s.test("toasts: hovering fans the stack out and the ✕ dismisses its toast", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)   // away from the stack
      let older = "e2e.toast.older", newer = "e2e.toast.newer"
      _ = app.toasts.post(Toast(id: older, title: "E2E toast 1", text: "Dismiss me with the ✕", sticky: true))
      _ = app.toasts.post(Toast(id: newer, title: "E2E toast 2", text: "Dismiss me with the ✕", sticky: true))
      defer { app.toasts.dismiss(id: older); app.toasts.dismiss(id: newer) }
      @MainActor func dismissFrame(_ id: String) -> NSRect? { E2EViewFrames.frame("toast.dismiss.\(id)", in: w) }
      @MainActor func center(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
      @MainActor func shown(_ id: String) -> Bool { app.toasts.visibleToasts.contains { $0.id == id } }

      try await ctx.waitUntil("both toasts' ✕ are on screen", timeout: 3) { dismissFrame(older) != nil && dismissFrame(newer) != nil }
      await ctx.sleep(0.6)   // slide-in settles
      let olderAtRest = try ctx.unwrap(dismissFrame(older), "older ✕ at rest")
      let newerAtRest = try ctx.unwrap(dismissFrame(newer), "newer ✕ at rest")
      ctx.expect(abs(olderAtRest.midY - newerAtRest.midY) < 20, "at rest the older card sits behind the newer one",
                 "older ✕ y \(Int(olderAtRest.midY)), newer ✕ y \(Int(newerAtRest.midY))")

      await E2EInput.hover(to: center(newerAtRest), in: w)
      try await ctx.waitUntil("the stack reports hover", timeout: 2) { app.toasts.isHovered }
      await ctx.sleep(0.6)   // fan-out settles
      let olderFanned = try ctx.unwrap(dismissFrame(older), "older ✕ after hover")
      ctx.expect(olderFanned.midY > newerAtRest.midY + 40, "hovering fans the stack out (the older card moves up above the newer one)",
                 "older ✕ y \(Int(olderAtRest.midY)) → \(Int(olderFanned.midY)), newer ✕ y \(Int(newerAtRest.midY))")
      ctx.capture(w, "toasts-fanned-out")

      await E2EInput.hover(to: center(olderFanned), in: w)
      await E2EInput.click(at: center(olderFanned), in: w)
      try await ctx.waitUntil("the older card's ✕ dismissed its toast", timeout: 3) { !shown(older) }
      ctx.expect(shown(newer), "the other toast stays")

      await ctx.sleep(0.5)
      let newerNow = try ctx.unwrap(dismissFrame(newer), "newer ✕")
      await E2EInput.hover(to: center(newerNow), in: w)
      await E2EInput.click(at: center(newerNow), in: w)
      try await ctx.waitUntil("the newer card's ✕ dismissed its toast", timeout: 3) { !shown(newer) }
    }
  }
}
