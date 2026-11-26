import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Off-screen renders (SwiftUI `ImageRenderer`) of the page cards' levitation shadow (`CardLevitationShadow`) for cards
/// with the window's 8 pt margin around them: quiet, below a card more than above it, the lift alone with no contact
/// line round it (design rule G2), outside every card only (two cards side by side as in split screen), faded out before
/// the window's edge, none edge to edge, and the stretched slice drawing what blurring the whole card would. And the
/// floating panels' shadow (`OuterShadowSlice`): downward only (design rule G9), the intro's kept as it was (design rule X8).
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
  }

  /// No contact line round the card (design rule G2): the shadow is the soft lift alone, the
  /// card's shape blurred and moved down, with nothing sharper at its edge.
  func testTheShadowIsTheLiftAloneWithNoContactLine() throws {
    let reach = CardLevitationShadow.reach
    let card = CGRect(origin: CGPoint(x: reach, y: reach), size: cardSize)
    let size = CGSize(width: cardSize.width + 2 * reach, height: cardSize.height + 2 * reach)
    let lift = CardLevitationShadow.lift
    for scheme in [ColorScheme.light, .dark] {
      let drawn = try render([.init(rect: card, cornerRadius: cornerRadius)], size: size, scheme)
      let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
      let liftAlone = try render(view: shape.fill(Color.black.opacity(scheme == .dark ? lift.darkOpacity : lift.lightOpacity))
        .blur(radius: lift.blur)
        .offset(y: lift.y)
        .frame(width: card.width, height: card.height)
        .maskedOutside(reach: reach) { shape }
        .padding(reach), size: size)
      var worst = 0.0
      for y in 0..<drawn.height {
        for x in 0..<drawn.width { worst = max(worst, abs(drawn.alpha(x: x, y: y) - liftAlone.alpha(x: x, y: y))) }
      }
      XCTAssertLessThanOrEqual(worst, 2.0 / 255, "\(scheme): differs from the lift alone by \(worst * 255) / 255")
    }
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
  /// for the floating sidebar's and glass panels' shadow and the intro's to within rounding.
  func testOuterShadowSliceMatchesLiveShadow() throws {
    let cases: [(name: String, spec: OuterShadowSlice.Spec, radius: CGFloat, size: CGSize)] = [
      ("floating-light", .floatingPanel(dark: false, reach: 48), 11, CGSize(width: 240, height: 320)),
      ("floating-dark", .floatingPanel(dark: true, reach: 48), 11, CGSize(width: 240, height: 320)),
      ("panel-light", .floatingPanel(dark: false, reach: 40), 13, CGSize(width: 320, height: 220)),
      ("panel-dark", .floatingPanel(dark: true, reach: 40), 13, CGSize(width: 320, height: 220)),
      ("intro-light", .introPanel(dark: false, reach: 40), 13, CGSize(width: 320, height: 220)),
      ("intro-dark", .introPanel(dark: true, reach: 40), 13, CGSize(width: 320, height: 220)),
    ]
    for item in cases {
      let reach = item.spec.reach
      let sliced = try renderSlice(item.spec, radius: item.radius, size: item.size)
      let totalSize = CGSize(width: item.size.width + 2 * reach, height: item.size.height + 2 * reach)
      let shape = RoundedRectangle(cornerRadius: item.radius, style: .continuous)
      let live = try render(
        view: shape.fill(Color.black)
          .outerShadow(item.spec)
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

  /// A floating panel's shadow falls under it and a little right (design rule G9): nothing above it,
  /// never all round, no contact line. Beside the panel it fades in from nothing at the top edge, softly (no step that
  /// would show as a line beside the top corners).
  func testTheFloatingPanelShadowFallsBelowOnly() throws {
    let size = CGSize(width: 320, height: 220), radius: CGFloat = 13, reach: CGFloat = 40
    let panel = CGRect(origin: CGPoint(x: reach, y: reach), size: size)
    for dark in [false, true] {
      let label = dark ? "dark" : "light"
      for (path, image) in [("slice", try renderSlice(.floatingPanel(dark: dark, reach: reach), radius: radius, size: size)),
                            ("live", try renderLive(.floatingPanel(dark: dark, reach: reach), radius: radius, size: size))] {
        func alpha(_ x: CGFloat, _ y: CGFloat) -> Double { image.pixel(at: CGPoint(x: x, y: y)).alpha }
        // Nothing above the top edge, anywhere across the image.
        var above = 0.0
        for y in 0..<Int(panel.minY * image.scale) {
          for x in 0..<image.width { above = max(above, image.alpha(x: x, y: y)) }
        }
        XCTAssertEqual(above, 0, "\(label) \(path): shadow above the panel")
        let below = alpha(panel.midX, panel.maxY + 0.5)
        let left = alpha(panel.minX - 0.5, panel.midY), right = alpha(panel.maxX + 0.5, panel.midY)
        XCTAssertGreaterThan(below, 0.05, "\(label) \(path): falls under the panel")
        XCTAssertGreaterThan(right, left, "\(label) \(path): a little right")
        XCTAssertGreaterThan(below, right, "\(label) \(path): under more than beside")
        // Beside the top corners: it grows from nothing down the side in small steps, never a jump (a line).
        for x in [panel.minX - 2, panel.maxX + 2] {
          var previous = alpha(x, panel.minY - 0.25)
          XCTAssertEqual(previous, 0, "\(label) \(path): beside the top edge at x \(x)")
          var y = panel.minY + 0.25
          while y < panel.minY + 30 {
            let value = alpha(x, y)
            XCTAssertGreaterThanOrEqual(value, previous - 1.5 / 255, "\(label) \(path): grows down the side at \(x), \(y)")
            XCTAssertLessThanOrEqual(value - previous, 4.0 / 255, "\(label) \(path): a step down the side at \(x), \(y)")
            previous = value
            y += 0.5
          }
        }
      }
    }
  }

  /// Where a window's edge would cut a panel's shadow (the floating sidebar 4 pt in, the theme picker 14 pt), it fades
  /// to nothing within the room left (`ShadowFade`), on both paths, rather than ending in a hard line there.
  func testTheShadowFadesOutWithinTheRoomLeft() throws {
    let size = CGSize(width: 240, height: 320), radius: CGFloat = 11, reach: CGFloat = 48
    let panel = CGRect(origin: CGPoint(x: reach, y: reach), size: size)
    for room: CGFloat in [4, 14] {
      let fade = ShadowFade(leading: room, bottom: room, trailing: room)
      for dark in [false, true] {
        let spec = OuterShadowSlice.Spec.floatingPanel(dark: dark, reach: reach)
        let open = try renderSlice(spec, radius: radius, size: size)
        let label = "\(dark ? "dark" : "light") room \(room)"
        for (path, image) in [("slice", try renderSlice(spec, radius: radius, size: size, fade: fade)),
                              ("live", try renderLive(spec, radius: radius, size: size, fade: fade))] {
          func alpha(_ image: RenderedImage, _ x: CGFloat, _ y: CGFloat) -> Double { image.pixel(at: CGPoint(x: x, y: y)).alpha }
          // At the room's end (the window's edge) and past it: nothing.
          XCTAssertEqual(alpha(image, panel.midX, panel.maxY + room + 0.25), 0, "\(label) \(path): below")
          XCTAssertEqual(alpha(image, panel.maxX + room + 0.25, panel.midY), 0, "\(label) \(path): right")
          XCTAssertEqual(alpha(image, panel.minX - room - 0.25, panel.midY), 0, "\(label) \(path): left")
          // Without the room, the shadow reaches there.
          XCTAssertGreaterThan(alpha(open, panel.midX, panel.maxY + room + 0.25), 0.02, "\(label): the open shadow reaches the edge")
          // From the panel's edge out, it only fades.
          var previous = alpha(image, panel.midX, panel.maxY + 0.25)
          var y = panel.maxY + 0.75
          while y < panel.maxY + room {
            let value = alpha(image, panel.midX, y)
            XCTAssertLessThanOrEqual(value, previous + 1.5 / 255, "\(label) \(path): grows again below at \(y)")
            previous = value
            y += 0.5
          }
        }
      }
    }
  }

  /// Each edge fades within its own gap: Quick Search on a short screen leaves no room below the bar and 12 pt on the
  /// right, and the right side's fade stays soft (no step), reaching nothing at the panel's edge, while the bottom ends
  /// at once.
  func testEachEdgeFadesWithinItsOwnGap() throws {
    let size = CGSize(width: 320, height: 220), radius: CGFloat = 13, reach: CGFloat = 40, right: CGFloat = 12
    let panel = CGRect(origin: CGPoint(x: reach, y: reach), size: size)
    let fade = ShadowFade(bottom: 0, trailing: right)
    for dark in [false, true] {
      let spec = OuterShadowSlice.Spec.floatingPanel(dark: dark, reach: reach)
      for (path, image) in [("slice", try renderSlice(spec, radius: radius, size: size, fade: fade)),
                            ("live", try renderLive(spec, radius: radius, size: size, fade: fade))] {
        let label = "\(dark ? "dark" : "light") \(path)"
        func alpha(_ x: CGFloat, _ y: CGFloat) -> Double { image.pixel(at: CGPoint(x: x, y: y)).alpha }
        let y = panel.midY
        var previous = alpha(panel.maxX + 0.25, y)
        XCTAssertGreaterThan(previous, 0.02, "\(label): a shadow beside the panel")
        var x = panel.maxX + 0.75
        while x < panel.maxX + right {
          let value = alpha(x, y)
          XCTAssertLessThanOrEqual(value, previous + 1.5 / 255, "\(label): grows again at \(x)")
          XCTAssertLessThanOrEqual(previous - value, 6.0 / 255, "\(label): a step at \(x) (\(previous) to \(value))")
          previous = value
          x += 0.5
        }
        XCTAssertEqual(alpha(panel.maxX + right + 0.25, y), 0, "\(label): nothing past the right gap")
        XCTAssertEqual(alpha(panel.midX, panel.maxY + 0.75), 0, "\(label): nothing below (no gap there)")
      }
    }
  }

  /// Where the room ends in a rounded corner (the floating sidebar 4 pt in from the window's rounded lower-left
  /// corner), the fade follows the curve: nothing is left where the window's corner cuts in, though that point lies
  /// inside the room's square edges.
  func testTheShadowFadesRoundTheWindowsCorner() throws {
    let size = CGSize(width: 240, height: 320), radius: CGFloat = 11, reach: CGFloat = 48, room: CGFloat = 4
    let windowRadius = radius + room + 1
    let panel = CGRect(origin: CGPoint(x: reach, y: reach), size: size)
    // The window's corner arc, at 45° on its lower-left corner and 2 pt outside it (past a continuous corner's bulge).
    let center = CGPoint(x: panel.minX - room + windowRadius, y: panel.maxY + room - windowRadius)
    let out = CGPoint(x: center.x - (windowRadius + 2) / 2.squareRoot(), y: center.y + (windowRadius + 2) / 2.squareRoot())
    for dark in [false, true] {
      let spec = OuterShadowSlice.Spec.floatingPanel(dark: dark, reach: reach)
      let square = try renderSlice(spec, radius: radius, size: size, fade: ShadowFade(leading: room, bottom: room))
      let rounded = try renderSlice(spec, radius: radius, size: size,
                                    fade: ShadowFade(leading: room, bottom: room, cornerRadius: windowRadius))
      let label = dark ? "dark" : "light"
      XCTAssertGreaterThan(square.pixel(at: out).alpha, 0.5 / 255, "\(label): square room leaves shadow where the corner cuts in")
      XCTAssertEqual(rounded.pixel(at: out).alpha, 0, "\(label): the rounded room leaves none there")
      // Along the bottom, well away from the corner, both fade the same.
      let mid = CGPoint(x: panel.midX, y: panel.maxY + room / 2)
      XCTAssertEqual(rounded.pixel(at: mid).alpha, square.pixel(at: mid).alpha, accuracy: 1.5 / 255, "\(label): the straight edge")
    }
  }

  /// The intro's card keeps the shadow it had before the floating panels' went downward only (design rule X8): a guard on
  /// the frozen numbers, which nothing else may use.
  func testTheIntroPanelShadowIsFrozen() {
    XCTAssertEqual(OuterShadowSlice.Spec.introPanel(dark: false, reach: 40),
                   .init(primaryOpacity: 0.11, primaryRadius: 16, primaryY: 3, secondaryOpacity: 0.07, secondaryRadius: 1.5,
                         secondaryY: 0.5, reach: 40))
    XCTAssertEqual(OuterShadowSlice.Spec.introPanel(dark: true, reach: 40),
                   .init(primaryOpacity: 0.32, primaryRadius: 16, primaryY: 3, secondaryOpacity: 0.3, secondaryRadius: 1.5,
                         secondaryY: 0.5, reach: 40))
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

  /// `spec`'s slice stretched to a `size` shape with `spec.reach` round it, as `GlassPanelShadow` draws it, with `fade`.
  private func renderSlice(_ spec: OuterShadowSlice.Spec, radius: CGFloat, size: CGSize, fade: ShadowFade = .none) throws -> RenderedImage {
    let reach = spec.reach
    let cap = reach + OuterShadowSlice.cornerExtent(spec: spec, cornerRadius: radius)
    let slice = try XCTUnwrap(OuterShadowSlice.slice(spec: spec, cornerRadius: radius, style: .continuous, scale: 2))
    let totalSize = CGSize(width: size.width + 2 * reach, height: size.height + 2 * reach)
    return try render(
      view: Image(decorative: slice, scale: 2)
        .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap), resizingMode: .stretch)
        .frame(width: totalSize.width, height: totalSize.height)
        .frame(width: size.width, height: size.height)
        .shadowFade(fade.within(reach: reach), reach: reach)
        .padding(reach),
      size: totalSize)
  }

  /// `spec`'s live shadow round a `size` shape (the small shapes' path), with `fade`.
  private func renderLive(_ spec: OuterShadowSlice.Spec, radius: CGFloat, size: CGSize, fade: ShadowFade = .none) throws -> RenderedImage {
    let reach = spec.reach
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return try render(
      view: shape.fill(Color.black)
        .outerShadow(spec)
        .maskedOutside(reach: reach) { shape.fill(Color.black) }
        .frame(width: size.width, height: size.height)
        .shadowFade(fade.within(reach: reach), reach: reach)
        .padding(reach),
      size: CGSize(width: size.width + 2 * reach, height: size.height + 2 * reach))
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
