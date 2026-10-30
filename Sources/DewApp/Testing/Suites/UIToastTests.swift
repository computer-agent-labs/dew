import AppKit
import DewCore

/// Toasts take clicks and hover (shadow fix follow-up): the stack container used `.allowsHitTesting(false)`, which also
/// switched off the cards' ✕, action pills, hover fan-out and "Clear all". Two sticky toasts (only the ✕ removes them):
/// at rest the older card sits behind the newer one; hovering fans the stack out, and each ✕ removes its own toast.
/// Controls are found through `E2EViewFrames` (`.e2eFrame`): SwiftUI builds no accessibility elements without an
/// assistive client, so an accessibility walk never found the ✕.
extension UISuites {
  func addToastTests(_ s: E2ESuite) {
    // Hover and clicks only: runs in background mode too (`E2EVirtualPointer`).
    s.test("toasts: hovering fans the stack out and the ✕ dismisses its toast", requires: [.shellDriver, .fixtures]) { ctx in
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

    // A shortcut nudge names its key (onboarding walkthrough, 2026-10-30): ⌘N in Modern showed "Next time, try the
    // Dew way!" with no key, because the app's toast bridge dropped the request's shortcut.
    s.test("toasts: a shortcut nudge shows its key caps", requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let id = "e2e.toast.keys"
      app.showToast(ToastRequest(id: id, title: "Next time, try the Dew way!", icon: "keyboard.fill", decaying: true,
                                 shortcut: Shortcut("n", [.option]), shortcutText: "Hit"))
      defer { app.toasts.dismiss(id: id) }
      let toast = try ctx.unwrap(app.toasts.visibleToasts.first { $0.id == id }, "the nudge is posted")
      ctx.expectEqual(toast.keys, Shortcut("n", [.option]).strings, "the toast carries the shortcut's key caps")
      ctx.expectEqual(toast.keysLabel, "Hit", "and its label")
      try await ctx.waitUntil("the key caps are on screen", timeout: 3) { E2EViewFrames.frame("toast.keys.\(id)", in: w) != nil }
    }

    // Toasts follow the Liquid Glass design (2026-10-28): on the glass frame a card is the floating sidebar's
    // glass over the page, so a striped page shows through it, blurred; on the solid frame it's the flat frame colour.
    // Read from the card's empty right half, beside its short text, between the title row and the bottom edge.
    s.test("toasts: a card is glass over the page on the glass frame, the frame colour on the solid one",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      let id = "e2e.toast.glass"
      defer {
        app.toasts.dismiss(id: id)
        app.forcesSolidFrame = false
        app.colorScheme = previousScheme
      }
      let t = try await ctx.workspace(d, "Toast glass", tree: [("page", [])])
      try await ctx.clickRow(d, w, t["page"])
      let b = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      // Blue and orange stripes, 80 px each, across the whole page.
      _ = try await ctx.js(b, """
        (() => { document.documentElement.style.cssText = 'height:100%;background:repeating-linear-gradient(90deg,#1060ff 0 80px,#ff7020 80px 160px)';
        document.body.style.cssText = 'background:transparent;visibility:hidden'; return true })()
        """)
      _ = app.toasts.post(Toast(id: id, title: "Download complete!", text: "file.dmg", icon: "arrow.down.circle.fill", sticky: true))
      try await ctx.waitUntil("the toast is on screen", timeout: 3) { E2EViewFrames.frame("toast.\(id)", in: w) != nil }
      await ctx.sleep(0.8)   // slide-in settles

      @MainActor func cardInside(_ name: String) throws -> E2ERegion {
        let card = try ctx.unwrap(E2EViewFrames.frame("toast.\(id)", in: w), "\(name): card frame")
        let image = try ctx.unwrap(ctx.capture(w, "toast-\(name)"), "\(name): window capture")
        let rect = NSRect(x: card.maxX - 150, y: card.minY + 14, width: 130, height: 4)
        return try ctx.unwrap(E2ERegion(image, rect, windowHeight: w.frame.height, scale: CGFloat(image.width) / w.frame.width),
                              "\(name): card region")
      }

      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        ctx.expect(app.palette.glassFrame, "\(scheme.title): the frame is glass")
        let glass = try cardInside("glass-\(scheme.rawValue)")
        let varies = glass.fractionDiffering(fromDominant: 6)
        ctx.log("\(scheme.title) glass: card \(glass.dominant), \(String(format: "%.0f", varies * 100))% off it")
        ctx.expect(varies > 0.2, "\(scheme.title): the page's stripes show through the card", String(format: "%.1f%% off the dominant colour", varies * 100))
      }

      app.colorScheme = .light
      app.forcesSolidFrame = true
      await ctx.sleep(0.8)
      ctx.expect(!app.palette.glassFrame, "the solid frame")
      let solid = try cardInside("solid")
      let frameColour = app.palette.background.srgbRGBA(for: w.effectiveAppearance)
      let expected = E2ECapture.Pixel(r: Int(frameColour.r * 255), g: Int(frameColour.g * 255), b: Int(frameColour.b * 255))
      let varies = solid.fractionDiffering(fromDominant: 6)
      ctx.log("solid: card \(solid.dominant), expected \(expected), \(String(format: "%.0f", varies * 100))% off it")
      ctx.expect(varies < 0.02, "solid, the card is one flat colour", String(format: "%.1f%% off", varies * 100))
      ctx.expect(solid.dominant.close(to: expected, tolerance: app.isKeyWindow ? 10 : 32), "solid, the card is the frame colour",
                 "card \(solid.dominant), palette \(expected)")
    }

    // At rest the older cards sit under the newest one, only a strip of each peeking out above it. Solid cards hid the
    // rest; glass shows what's under it, so on glass an older card shows only that strip: the
    // newest card reads the same over the striped page with two older toasts under it as alone.
    s.test("toasts: at rest, older glass cards don't show through the newest one",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      let ids = ["e2e.toast.stack.1", "e2e.toast.stack.2", "e2e.toast.stack.3"]
      defer {
        for id in ids { app.toasts.dismiss(id: id) }
        app.colorScheme = previousScheme
      }
      let t = try await ctx.workspace(d, "Toast stack", tree: [("page", [])])
      try await ctx.clickRow(d, w, t["page"])
      let b = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      _ = try await ctx.js(b, """
        (() => { document.documentElement.style.cssText = 'height:100%;background:repeating-linear-gradient(90deg,#1060ff 0 80px,#ff7020 80px 160px)';
        document.body.style.cssText = 'background:transparent;visibility:hidden'; return true })()
        """)
      // The pointer may still be where an earlier test left it, over the stack: hovering would fan it out.
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)
      let newest = ids[2]

      /// The newest card's empty right part, halfway down: an older card's body lies under it there.
      @MainActor func newestMiddle(_ name: String, posting posted: [String]) async throws -> E2ERegion {
        for id in ids { app.toasts.dismiss(id: id) }
        try await ctx.waitUntil("\(name): no toasts", timeout: 3) { app.toasts.visibleToasts.isEmpty }
        for id in posted {
          _ = app.toasts.post(Toast(id: id, title: "Toast \(id.suffix(1))", text: "file.dmg", icon: "arrow.down.circle.fill", sticky: true))
        }
        try await ctx.waitUntil("\(name): the newest toast is on screen", timeout: 3) { E2EViewFrames.frame("toast.\(newest)", in: w) != nil }
        app.toasts.isHovered = false
        await ctx.sleep(0.9)   // slide-in and the stack's spring settle
        ctx.expect(app.toasts.visibleToasts.count == posted.count && !app.toasts.isHovered, "\(name): \(posted.count) toast(s) at rest")
        let card = try ctx.unwrap(E2EViewFrames.frame("toast.\(newest)", in: w), "\(name): newest card frame")
        let image = try ctx.unwrap(ctx.capture(w, "toast-stack-\(name)"), "\(name): window capture")
        let rect = NSRect(x: card.maxX - 150, y: card.midY - 2, width: 130, height: 4)
        return try ctx.unwrap(E2ERegion(image, rect, windowHeight: w.frame.height, scale: CGFloat(image.width) / w.frame.width),
                              "\(name): card region")
      }

      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        ctx.expect(app.palette.glassFrame, "\(scheme.title): the frame is glass")
        let alone = try await newestMiddle("\(scheme.rawValue)-alone", posting: [newest])
        let stacked = try await newestMiddle("\(scheme.rawValue)-stacked", posting: ids)
        let changed = stacked.fractionDiffering(from: alone, by: 8)
        let shift = zip(stacked.meanRGB, alone.meanRGB).map { abs($0 - $1) }.max() ?? 0
        ctx.log("\(scheme.title): newest card alone \(alone.dominant), over two older \(stacked.dominant); \(String(format: "%.0f", changed * 100))% changed, mean shift \(String(format: "%.1f", shift))")
        ctx.expect(changed < 0.1 && shift < 4, "\(scheme.title): the older cards don't show through the newest one",
                   String(format: "%.1f%% of pixels changed, mean shift %.1f levels", changed * 100, shift))
      }
    }
  }
}
