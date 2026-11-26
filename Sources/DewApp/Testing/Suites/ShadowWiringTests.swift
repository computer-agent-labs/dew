import AppKit
import DewCore
import SwiftUI

/// The panels' shadows as their callers draw them (design rules G9, X8), rendered off-screen in the app: the intro's
/// card keeps the old all-round shadow (`.intro`), Lazy Search's own shadow (both its paths: a card tall enough for the
/// 9-slice, and a header-only bar drawn live, at rest and pressed) and setup's app preview cast the downward one, with
/// nothing above the top edge, while the sign-in card's preview, which plays in the intro, keeps the intro's.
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
