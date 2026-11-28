#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

/// The panels' shadows as their callers draw them (design rules G9, X8), rendered off-screen in the app: the intro's
/// card keeps the old all-round shadow (`.intro`), Lazy Search's own shadow (both its paths: a card tall enough for the
/// 9-slice, and a header-only bar drawn live, at rest and pressed) and setup's app preview cast the downward one, with
/// nothing above the top edge, while the sign-in card's preview, which plays in the intro, keeps the intro's. And Lazy
/// Search opened in the window through its host (`CommandModalLayer`): exactly one shadow (its own, or with
/// `DEW_LAZY_SEARCH_LAYOUT_EVERY_KEY=1` the host's `glassPanelShadow` through the glass's frame preference) and nothing
/// above it, with rows, in a mode with fewer rows, and mid-press.
final class ShadowWiringTests: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("shadow-wiring") { s in
      s.test("each caller draws its own recipe: the intro's frozen, every other panel's nothing above", timeout: 120) { ctx in
        for dark in [false, true] {
          let look = dark ? "dark" : "light"

          // The intro's card: the old shadow, exactly (all round: some above the top edge).
          let card = CGSize(width: 300, height: 200), room: CGFloat = 48
          let model = SignInIntroModel()
          model.reveal = .shown
          let intro = ShadowRender(SignInIntroShadow(model: model, size: card, cornerRadius: 16)
            .frame(width: card.width, height: card.height), size: card, room: room, dark: dark)
          let reference = ShadowRender(GlassPanelShadow(shape: RoundedRectangle(cornerRadius: 16, style: .continuous), recipe: .intro),
                                       size: card, room: room, dark: dark)
          let introDiff = intro.flatMap { a in reference.map { a.largestDifference(from: $0) } } ?? 1
          ctx.expect(introDiff <= 1.0 / 255, "\(look): the intro's shadow is the frozen recipe", String(format: "%.4f", introDiff))
          ctx.expect((intro?.alpha(x: card.width / 2, y: -0.5) ?? 0) > 0.01, "\(look): the intro's shadow shows above its card (unchanged)",
                     String(format: "%.4f", intro?.alpha(x: card.width / 2, y: -0.5) ?? -1))

          // Lazy Search's own shadow: the slice (a card with rows) and the live path (header only), at rest and pressed.
          for (name, size) in [("rows", CGSize(width: 600, height: 300)), ("header-only", CGSize(width: 600, height: 58))] {
            for scale: CGFloat in [1, 0.985] {
              let bar = ShadowRender(PressedGlassPanelShadow(scale: scale, cornerRadius: 13), size: size, room: 40, dark: dark)
              let label = "\(look) Lazy Search \(name) at \(scale)"
              ctx.expect(bar.map { $0.largestAlphaAbove() } == 0, "\(label): nothing above the card",
                         String(format: "%.4f", bar?.largestAlphaAbove() ?? -1))
              ctx.expect((bar?.alpha(x: size.width / 2, y: size.height + 1) ?? 0) > 0.03, "\(label): a shadow under it",
                         String(format: "%.4f", bar?.alpha(x: size.width / 2, y: size.height + 1) ?? -1))
            }
          }

          // The app preview: setup's casts the downward shadow; the sign-in card's keeps the intro's.
          let window = SetupPreviewSpec.windowSize
          let preview = CGSize(width: 480, height: (480 * window.height / window.width).rounded())
          let setup = ShadowRender(SetupAppPreview(spec: .example), size: preview, room: 48, dark: dark)
          let signIn = ShadowRender(SignInAppPreview(), size: preview, room: 48, dark: dark)
          ctx.expect(setup.map { $0.largestAlphaAbove() } == 0, "\(look): setup's preview, nothing above it",
                     String(format: "%.4f", setup?.largestAlphaAbove() ?? -1))
          ctx.expect((setup?.alpha(x: preview.width / 2, y: preview.height + 1) ?? 0) > 0.03, "\(look): setup's preview, a shadow under it",
                     String(format: "%.4f", setup?.alpha(x: preview.width / 2, y: preview.height + 1) ?? -1))
          ctx.expect((signIn?.largestAlphaAbove() ?? 0) > 0.01, "\(look): the sign-in card's preview keeps the intro's shadow above it",
                     String(format: "%.4f", signIn?.largestAlphaAbove() ?? -1))
        }
      }

      s.test("Lazy Search through its host: one shadow, nothing above it", timeout: 180,
             requires: [.shellDriver, .commandDriver, .fixtures, .realEngine, .captures]) { ctx in
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let ids = try await ctx.workspace(d, "Shadow host", tree: [("a", [])])
        let tabID = try ctx.unwrap(ids["a"], "tab")
        try await ctx.clickRow(d, w, tabID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let scheme = app.colorScheme
        ctx.onCleanup {
          env.modals.dismiss()
          app.colorScheme = scheme
        }
        let preferencePath = LazySearchView.layoutEveryKey
        ctx.log("Lazy Search's shadow path this run: \(preferencePath ? "the host's glassPanelShadow (frame preference)" : "its own")")

        @MainActor func check(_ label: String) {
          let own = UIAnchors.frame("lazySearch.shadow", in: w) != nil
          let host = UIAnchors.frame("glassPanel.shadow", in: w) != nil
          ctx.expect(own != host, "\(label): exactly one shadow", "own \(own), host's \(host)")
          ctx.expect(host == preferencePath, "\(label): the path this run takes", "host's \(host)")
          guard let card = UIAnchors.frame("lazySearch.card", in: w), let image = E2ECapture.windowImage(w),
                let pixels = WindowPixels(image, window: w) else {
            ctx.expect(false, "\(label): the card and a capture")
            return
          }
          ctx.log(String(format: "\(label): card %.0f x %.0f", card.width, card.height))
          // Just above the card against the page further up (window coordinates, y up): the same, so no shadow there.
          let xs = stride(from: card.midX - card.width / 3, through: card.midX + card.width / 3, by: 4).map { $0 }
          let near = pixels.meanLevel(xs: xs, ys: [card.maxY + 1, card.maxY + 3, card.maxY + 6])
          let far = pixels.meanLevel(xs: xs, ys: [card.maxY + 44, card.maxY + 48, card.maxY + 52])
          ctx.expect(abs(near - far) <= 1.5, "\(label): nothing above the card",
                     String(format: "just above %.2f, further up %.2f (levels)", near, far))
        }

        for dark in [false, true] {
          let look = dark ? "dark" : "light"
          app.colorScheme = dark ? .dark : .light
          await ctx.sleep(0.8)
          env.modals.present(.lazySearch(LazySearchRequest()))
          try await ctx.waitUntil("Lazy Search open", timeout: 3) { app.commandSystem?.currentLazySearchModel != nil }
          try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
          let model = try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "Lazy Search")
          let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
          editor.insertText(ShadowLookProbe.query, replacementRange: editor.selectedRange())
          var last = -1, steady = 0
          try await ctx.waitUntil("its rows settle", timeout: 8, poll: 0.25) {
            let count = model.flatOptions.count
            steady = count == last && count > 0 ? steady + 1 : 0
            last = count
            return steady >= 3
          }
          await ctx.sleep(0.4)
          check("\(look) with rows")
          // Into a mode: the bar bounces (pressed in, then back), and lists fewer rows.
          model.enterMode(.filter(.askDew))
          await ctx.sleep(0.05)
          check("\(look) mid-press")
          await ctx.sleep(0.8)
          check("\(look) in Ask mode")
          env.modals.dismiss()
          await ctx.sleep(0.6)
        }
      }
      // In a window little wider than the bar, its shadow ended at the window's side in a hard line.
      s.test("Lazy Search in a narrow window: its shadow fades out before the window's side", timeout: 120,
             requires: [.shellDriver, .commandDriver, .fixtures, .realEngine, .captures]) { ctx in
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let ids = try await ctx.workspace(d, "Shadow narrow", tree: [("a", [])])
        let tabID = try ctx.unwrap(ids["a"], "tab")
        try await ctx.clickRow(d, w, tabID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let saved = w.frame, scheme = app.colorScheme
        ctx.onCleanup {
          env.modals.dismiss()
          w.setFrame(saved, display: true)
          app.colorScheme = scheme
        }
        app.colorScheme = .light
        // A known wide start, so the card's own width is measured, not one the window already cut.
        let visible = try ctx.unwrap(w.screen?.visibleFrame, "the screen")
        w.setFrame(NSRect(x: visible.minX, y: saved.minY, width: min(visible.width, 1200), height: saved.height), display: true)
        await ctx.sleep(0.8)
        env.modals.present(.lazySearch(LazySearchRequest()))
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { UIAnchors.frame("lazySearch.card", in: w) != nil }
        let wide = try ctx.unwrap(UIAnchors.frame("lazySearch.card", in: w), "the card")
        try ctx.require(wide.width + 20 < min(visible.width, 1200), "the card is narrower than the wide window")
        // 10 pt each side: well inside the shadow's reach (blur 12, 2 right).
        w.setFrame(NSRect(x: visible.minX, y: saved.minY, width: wide.width + 20, height: saved.height), display: true)
        await ctx.sleep(1)
        let card = try ctx.unwrap(UIAnchors.frame("lazySearch.card", in: w), "the card")
        let side = w.contentLayoutRect.width
        ctx.expect(abs(card.width - wide.width) <= 0.5 && abs(card.minX - 10) <= 1.5 && abs((side - card.maxX) - 10) <= 1.5,
                   "the bar keeps its width with 10 pt each side",
                   String(format: "card %.0f wide (was %.0f), %.1f left, %.1f right", card.width, wide.width, card.minX, side - card.maxX))
        guard let image = E2ECapture.windowImage(w), let pixels = WindowPixels(image, window: w) else {
          ctx.expect(false, "a capture")
          return
        }
        // Each side's last column beside the card against the same column well under the card (y up). A shadow only
        // darkens, so only darker counts; the frosted backdrop's own colour drifts up to about 2 levels down the window
        // (1.5 lighter and 1.8 darker seen with the fade), where the cut shadow was 5.2 darker on a test Mac.
        let ys = stride(from: card.minY + 20, through: card.maxY - 20, by: 6).map { $0 }
        for (name, x) in [("left", CGFloat(1.5)), ("right", side - 1.5)] {
          let beside = pixels.meanLevel(xs: [x], ys: ys)
          let under = pixels.meanLevel(xs: [x], ys: [card.minY - 70, card.minY - 76, card.minY - 82])
          ctx.expect(beside >= 0 && under >= 0 && under - beside <= 3, "no shadow left at the window's \(name) side",
                     String(format: "beside the card %.2f, under it %.2f (levels)", beside, under))
        }
      }
    }]
  }
}

/// A view laid out at `size` with `room` round it, rendered at 2x with nothing behind, read back as alpha.
@MainActor
private struct ShadowRender {
  let size: CGSize
  let room: CGFloat
  let width: Int
  let height: Int
  let pixels: [UInt8]

  init?(_ view: some View, size: CGSize, room: CGFloat, dark: Bool) {
    let content = view
      .frame(width: size.width, height: size.height)
      .padding(room)
      .environment(\.colorScheme, dark ? .dark : .light)
      .environment(\.displayScale, 2)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    renderer.isOpaque = false
    guard let image = renderer.cgImage else { return nil }
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    self.size = size
    self.room = room
    self.width = width
    self.height = height
    self.pixels = pixels
  }

  /// Alpha at (`x`, `y`) in the view's points (top-left origin, 0 at its top edge; negative above it).
  func alpha(x: CGFloat, y: CGFloat) -> Double {
    let px = Int(((x + room) * 2).rounded(.down)), py = Int(((y + room) * 2).rounded(.down))
    guard px >= 0, py >= 0, px < width, py < height else { return 0 }
    return Double(pixels[(py * width + px) * 4 + 3]) / 255
  }

  /// The strongest alpha anywhere above the view's top edge.
  func largestAlphaAbove() -> Double {
    var peak = 0.0
    for py in 0..<Int(room * 2) {
      for px in 0..<width { peak = max(peak, Double(pixels[(py * width + px) * 4 + 3]) / 255) }
    }
    return peak
  }

  func largestDifference(from other: ShadowRender) -> Double {
    guard width == other.width, height == other.height else { return 1 }
    var worst = 0
    for i in stride(from: 3, to: pixels.count, by: 4) { worst = max(worst, abs(Int(pixels[i]) - Int(other.pixels[i]))) }
    return Double(worst) / 255
  }
}

/// A window capture's pixels, read in window coordinates (points, y up).
@MainActor
private struct WindowPixels {
  let width: Int
  let height: Int
  let scale: CGFloat
  let windowHeight: CGFloat
  let pixels: [UInt8]

  init?(_ image: CGImage, window: NSWindow) {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn, window.frame.width > 0 else { return nil }
    self.width = width
    self.height = height
    self.scale = CGFloat(width) / window.frame.width
    self.windowHeight = window.frame.height
    self.pixels = pixels
  }

  /// The mean of R, G and B (0-255) over the points `xs` × `ys`.
  func meanLevel(xs: [CGFloat], ys: [CGFloat]) -> Double {
    var total = 0.0, count = 0
    for y in ys {
      for x in xs {
        let px = Int(x * scale), py = Int((windowHeight - y) * scale)
        guard px >= 0, py >= 0, px < width, py < height else { continue }
        let i = (py * width + px) * 4
        total += (Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2])) / 3
        count += 1
      }
    }
    return count > 0 ? total / Double(count) : -1
  }
}
