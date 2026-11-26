import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Off-screen renders (SwiftUI `ImageRenderer`) of the page cards' levitation shadow (`CardLevitationShadow`) for cards
/// with the window's 8 pt margin around them: quiet, below a card more than above it, outside every card only (two cards
/// side by side as in split screen), faded out before the window's edge, none edge to edge, and the stretched slice
/// drawing what blurring the whole card would.
///
/// Set `DEW_RENDER_DIR` (xcodebuild: `TEST_RUNNER_DEW_RENDER_DIR=/tmp`) to also write the renders as PNGs into
/// `<dir>/card-levitation/`.
@MainActor
final class CardLevitationShadowRenderTests: XCTestCase {
  private let margin = ShellGeometry.margin
  private let cardSize = CGSize(width: 300, height: 200)
  private let cornerRadius = ShellGeometry.cardCornerRadius(windowCornerRadius: 16)
  private var card: CGRect { CGRect(origin: CGPoint(x: margin, y: margin), size: cardSize) }
  private var canvas: CGSize { CGSize(width: cardSize.width + 2 * margin, height: cardSize.height + 2 * margin) }

  func testTheShadowIsQuietAndFallsBelowTheCard() throws {
    let image = try render([.init(rect: card, cornerRadius: cornerRadius)], size: canvas, .light, save: "card-levitation/light.png")
    let below = image.pixel(at: CGPoint(x: card.midX, y: card.maxY + 0.5)).alpha
    let right = image.pixel(at: CGPoint(x: card.maxX + 0.5, y: card.midY)).alpha
    let above = image.pixel(at: CGPoint(x: card.midX, y: card.minY - 0.5)).alpha
    // Visible, but quiet: no more than 7 % black anywhere.
    XCTAssertGreaterThan(below, 0.04, "shadow under the card")
    XCTAssertLessThanOrEqual(maxAlpha(image), 0.075)
    // Lit from above: the card seems lifted off the frame, its shadow falling below it.
    XCTAssertGreaterThan(below, right * 1.3)
    XCTAssertGreaterThan(right, above)
    XCTAssertGreaterThan(above, 0.01, "a faint contact edge above the card too")
  }

  /// Split screen: two page cards with the 8 pt gutter between them, the page clipped a touch sharper than the outline.
  /// Neither card's shadow shows on either card (the side card's lift reaches past the gutter onto the main page when
  /// each card cuts out only its own shadow), and both shadows fill the gutter. A card's shadow cut out by the other card
  /// too (`cutouts`: how the root draws the main card's, the side card's being on its host's layers) draws its share of
  /// the one layer for both: two such layers match it.
  func testTheShadowIsOutsideTheCardsOnly() throws {
    let left = CGRect(x: margin, y: margin, width: 200, height: cardSize.height)
    let right = CGRect(x: left.maxX + ShellGeometry.handleColumn, y: margin, width: 160, height: cardSize.height)
    let size = CGSize(width: right.maxX + margin, height: canvas.height)
    let cards = [left, right].map { CardLevitationShadow.Card(rect: $0, cornerRadius: cornerRadius, coverRadius: cornerRadius - 1) }
    for scheme in [ColorScheme.light, .dark] {
      let image = try render(cards, size: size, scheme, save: "card-levitation/split-\(scheme).png")
      for card in cards {
        let cover = RoundedRectangle(cornerRadius: card.coverRadius, style: .continuous).path(in: card.rect.insetBy(dx: 0.5, dy: 0.5))
        var drawn = 0
        for y in 0..<image.height {
          for x in 0..<image.width {
            let p = CGPoint(x: (CGFloat(x) + 0.5) / image.scale, y: (CGFloat(y) + 0.5) / image.scale)
            if cover.contains(p), image.alpha(x: x, y: y) > 0 { drawn += 1 }
          }
        }
        XCTAssertEqual(drawn, 0, "\(scheme): shadow pixels inside the card at \(card.rect)")
        // But right outside its rounded corner, where the card's rectangle isn't covered.
        XCTAssertGreaterThan(image.pixel(at: CGPoint(x: card.rect.maxX - 1, y: card.rect.maxY - 1)).alpha, 0.01, "\(scheme): corner")
      }
      XCTAssertGreaterThan(image.pixel(at: CGPoint(x: left.maxX + 4, y: left.midY)).alpha, 0.02, "\(scheme): gutter")
      let layered = try render(view: ZStack(alignment: .topLeading) {
        CardLevitationShadow(cards: [cards[0]], cutouts: [cards[1]])
        CardLevitationShadow(cards: [cards[1]], cutouts: [cards[0]])
      }.environment(\.colorScheme, scheme), size: size)
      var worst = 0.0
      for y in 0..<image.height {
        for x in 0..<image.width { worst = max(worst, abs(image.alpha(x: x, y: y) - layered.alpha(x: x, y: y))) }
      }
      XCTAssertLessThanOrEqual(worst, 2.0 / 255, "\(scheme): two layers differ from one by \(worst * 255) / 255")
    }
  }

  func testTheShadowFadesOutInsideTheWindowMargin() throws {
    let room: CGFloat = 24
    let card = CGRect(origin: CGPoint(x: room, y: room), size: cardSize)
    let size = CGSize(width: cardSize.width + 2 * room, height: cardSize.height + 2 * room)
    for scheme in [ColorScheme.light, .dark] {
      let image = try render([.init(rect: card, cornerRadius: cornerRadius)], size: size, scheme)
      // What the window's bottom and right edges, `margin` away, would cut: barely anything.
      let atBottomEdge = image.pixel(at: CGPoint(x: card.midX, y: card.maxY + margin - 0.25)).alpha
      let atRightEdge = image.pixel(at: CGPoint(x: card.maxX + margin - 0.25, y: card.midY)).alpha
      XCTAssertLessThanOrEqual(atBottomEdge, scheme == .dark ? 0.05 : 0.02, "\(scheme) bottom")
      XCTAssertLessThanOrEqual(atRightEdge, scheme == .dark ? 0.02 : 0.008, "\(scheme) right")
      // And it fades smoothly from the card's edge (no step).
      for (label, start, step) in [("down", CGPoint(x: card.midX, y: card.maxY + 0.5), CGVector(dx: 0, dy: 0.5)),
                                   ("right", CGPoint(x: card.maxX + 0.5, y: card.midY), CGVector(dx: 0.5, dy: 0)),
                                   ("up", CGPoint(x: card.midX, y: card.minY - 0.5), CGVector(dx: 0, dy: -0.5))] {
        assertFallsOff(image, from: start, step: step, "\(scheme) \(label)")
      }
    }
  }

  /// Black shows less on a dark frame: the shadow is stronger there, still a shadow rather than an outline.
  func testTheShadowIsStrongerOnADarkFrame() throws {
    let cards = [CardLevitationShadow.Card(rect: card, cornerRadius: cornerRadius)]
    let light = try render(cards, size: canvas, .light), dark = try render(cards, size: canvas, .dark, save: "card-levitation/dark.png")
    let point = CGPoint(x: card.midX, y: card.maxY + 2)
    XCTAssertGreaterThan(dark.pixel(at: point).alpha, light.pixel(at: point).alpha * 2)
    XCTAssertLessThanOrEqual(maxAlpha(dark), 0.25)
  }

  /// Full screen in focus mode: no margins, radius 0, no shadow.
  func testNoShadowEdgeToEdge() throws {
    let image = try render([.init(rect: CGRect(origin: .zero, size: canvas), cornerRadius: 0)], size: canvas, .light)
    XCTAssertEqual(maxAlpha(image), 0)
  }

  /// The slice stretched to a card draws what blurring the whole card's shapes would, to within rounding.
  func testTheStretchedSliceDrawsTheBlurredCard() throws {
    let reach = CardLevitationShadow.reach
    let card = CGRect(origin: CGPoint(x: reach, y: reach), size: cardSize)
    let size = CGSize(width: cardSize.width + 2 * reach, height: cardSize.height + 2 * reach)
    for scheme in [ColorScheme.light, .dark] {
      let sliced = try render([.init(rect: card, cornerRadius: cornerRadius)], size: size, scheme)
      let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
      let blurred = try render(view: CardLevitationShadow.Cast(cornerRadius: cornerRadius, style: .continuous, dark: scheme == .dark)
        .frame(width: card.width, height: card.height)
        .maskedOutside(reach: reach) { shape }
        .padding(reach), size: size)
      var worst = 0.0
      for y in 0..<sliced.height {
        for x in 0..<sliced.width { worst = max(worst, abs(sliced.alpha(x: x, y: y) - blurred.alpha(x: x, y: y))) }
      }
      XCTAssertLessThanOrEqual(worst, 2.0 / 255, "\(scheme): largest difference \(worst * 255) / 255")
    }
  }

  /// `OuterShadowSlice` (9-slice pre-rendered shadow with cutout baked in) matches live `.shadow().maskedOutside()`
  /// for both the floating sidebar and glass panel shadow specs to within rounding.
  func testOuterShadowSliceMatchesLiveShadow() throws {
    let cases: [(name: String, spec: OuterShadowSlice.Spec, radius: CGFloat, size: CGSize)] = [
      ("floating-light", .init(primaryOpacity: 0.14, primaryRadius: 18, primaryY: 4, secondaryOpacity: 0.08, secondaryRadius: 2, secondaryY: 1, reach: 48), 11, CGSize(width: 240, height: 320)),
      ("floating-dark", .init(primaryOpacity: 0.35, primaryRadius: 18, primaryY: 4, secondaryOpacity: 0.30, secondaryRadius: 2, secondaryY: 1, reach: 48), 11, CGSize(width: 240, height: 320)),
      ("panel-light", .init(primaryOpacity: 0.11, primaryRadius: 16, primaryY: 3, secondaryOpacity: 0.07, secondaryRadius: 1.5, secondaryY: 0.5, reach: 40), 13, CGSize(width: 320, height: 220)),
      ("panel-dark", .init(primaryOpacity: 0.32, primaryRadius: 16, primaryY: 3, secondaryOpacity: 0.30, secondaryRadius: 1.5, secondaryY: 0.5, reach: 40), 13, CGSize(width: 320, height: 220)),
    ]
    for item in cases {
      let reach = item.spec.reach
      let extent = OuterShadowSlice.cornerExtent(spec: item.spec, cornerRadius: item.radius)
      let cap = reach + extent
      let slice = try XCTUnwrap(OuterShadowSlice.slice(spec: item.spec, cornerRadius: item.radius, style: .continuous, scale: 2), item.name)
      let totalSize = CGSize(width: item.size.width + 2 * reach, height: item.size.height + 2 * reach)
      let sliced = try render(
        view: Image(decorative: slice, scale: 2)
          .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap), resizingMode: .stretch)
          .frame(width: totalSize.width, height: totalSize.height),
        size: totalSize)
      let shape = RoundedRectangle(cornerRadius: item.radius, style: .continuous)
      let live = try render(
        view: shape.fill(Color.black)
          .shadow(color: .black.opacity(item.spec.primaryOpacity), radius: item.spec.primaryRadius, y: item.spec.primaryY)
          .shadow(color: .black.opacity(item.spec.secondaryOpacity), radius: item.spec.secondaryRadius, y: item.spec.secondaryY)
          .maskedOutside(reach: reach) { shape.fill(Color.black) }
          .frame(width: item.size.width, height: item.size.height)
          .padding(reach),
        size: totalSize)
      var worst = 0.0
      for y in 0..<sliced.height {
        for x in 0..<sliced.width { worst = max(worst, abs(sliced.alpha(x: x, y: y) - live.alpha(x: x, y: y))) }
      }
      XCTAssertLessThanOrEqual(worst, 2.5 / 255, "\(item.name): largest difference \(worst * 255) / 255")
    }
  }

  /// Native Core Animation `CardLevitationShadowCanvasView` draws the exact same shadow orientation and cutout mask
  /// as SwiftUI's `CardLevitationShadow` (single card and split-screen cards, light and dark).
  func testNativeCardLevitationShadowMatchesSwiftUI() throws {
    let left = CGRect(x: margin, y: margin, width: 200, height: cardSize.height)
    let right = CGRect(x: left.maxX + ShellGeometry.handleColumn, y: margin, width: 160, height: cardSize.height)
    let splitSize = CGSize(width: right.maxX + margin, height: canvas.height)
    let splitCards = [left, right].map { CardLevitationShadow.Card(rect: $0, cornerRadius: cornerRadius, coverRadius: cornerRadius - 1) }

    for scheme in [ColorScheme.light, .dark] {
      let swiftUI = try render(splitCards, size: splitSize, scheme)
      let view = CardLevitationShadowCanvasView(frame: CGRect(origin: .zero, size: splitSize))
      view.update(cards: splitCards, style: .continuous, dark: scheme == .dark, scale: 2)
      view.layoutSubtreeIfNeeded()
      let scale = 2
      let w = Int(splitSize.width) * scale, h = Int(splitSize.height) * scale
      let ctx = try XCTUnwrap(CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      // `view.isFlipped == true` puts layer y = 0 at the top; flip the CGContext so row 0 of `makeImage()` is the top.
      ctx.translateBy(x: 0, y: CGFloat(h))
      ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
      try XCTUnwrap(view.layer).render(in: ctx)
      let cg = try XCTUnwrap(ctx.makeImage())
      let native = try XCTUnwrap(RenderedImage(cg, scale: CGFloat(scale)))

      // Orientation: shadow falls more below than outer side, more outer side than above (catches vertical flip bugs).
      // Sample `right`'s outer right edge (`+ 0.5`, matching `testTheShadowIsQuietAndFallsBelowTheCard`) rather than the
      // 8 pt split gutter or a `- 0.5` left edge (whose floored pixel center sits 0.25 pt instead of 0.75 pt out).
      let below = native.pixel(at: CGPoint(x: right.midX, y: right.maxY + 0.5)).alpha
      let side = native.pixel(at: CGPoint(x: right.maxX + 0.5, y: right.midY)).alpha
      let above = native.pixel(at: CGPoint(x: right.midX, y: right.minY - 0.5)).alpha
      XCTAssertGreaterThan(below, side * 1.3, "\(scheme): native shadow should fall below card")
      XCTAssertGreaterThan(side, above, "\(scheme): native shadow should be stronger on side than top")

      // Inside every card must remain completely transparent (even-odd mask cutout).
      for card in splitCards {
        XCTAssertEqual(native.pixel(at: CGPoint(x: card.rect.midX, y: card.rect.midY)).alpha, 0, "\(scheme): center clear")
      }
      var worst = 0.0
      for y in 0..<swiftUI.height {
        for x in 0..<swiftUI.width { worst = max(worst, abs(native.alpha(x: x, y: y) - swiftUI.alpha(x: x, y: y))) }
      }
      // `CAShapeLayer` CPU raster AA on rounded-corner boundaries vs SwiftUI Metal AA differs by up to ~4/255 in dark.
      XCTAssertLessThanOrEqual(worst, 4.5 / 255, "\(scheme): native vs SwiftUI diff \(worst * 255) / 255")
    }
  }

  // MARK: Rendering

  private func render(_ cards: [CardLevitationShadow.Card], size: CGSize, _ scheme: ColorScheme, save name: String? = nil) throws -> RenderedImage {
    try render(view: CardLevitationShadow(cards: cards).environment(\.colorScheme, scheme), size: size, save: name)
  }

  private func render(view: some View, size: CGSize, save name: String? = nil) throws -> RenderedImage {
    let content = view
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .environment(\.displayScale, 2)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    renderer.isOpaque = false
    let image = try XCTUnwrap(renderer.cgImage, "render failed")
    if let name, let dir = ProcessInfo.processInfo.environment["DEW_RENDER_DIR"] {
      let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
    return try XCTUnwrap(RenderedImage(image, scale: 2))
  }

  private func maxAlpha(_ image: RenderedImage) -> Double {
    var peak = 0.0
    for y in 0..<image.height {
      for x in 0..<image.width { peak = max(peak, image.alpha(x: x, y: y)) }
    }
    return peak
  }

  /// Walking out from the card in `step`s for `margin` points, alpha never rises (beyond rounding).
  private func assertFallsOff(_ image: RenderedImage, from start: CGPoint, step: CGVector, _ label: String,
                              file: StaticString = #filePath, line: UInt = #line) {
    var previous = image.pixel(at: start).alpha
    let steps = Int(margin / max(abs(step.dx), abs(step.dy)))
    for i in 1...steps {
      let p = CGPoint(x: start.x + step.dx * CGFloat(i), y: start.y + step.dy * CGFloat(i))
      let alpha = image.pixel(at: p).alpha
      XCTAssertLessThanOrEqual(alpha, previous + 1.5 / 255, "\(label): shadow grows again at \(p)", file: file, line: line)
      previous = alpha
    }
  }
}
