import AppKit
import XCTest
@testable import DewCore

/// The contrast gate on the New Page's own search (glass, never solid; the selected row glass one level up; the page
/// frosts while typing): it reads on every backdrop it can lie on. Its text (placeholder, primary, secondary, the
/// highlighted row's on its raised key, and the placeholder in the carved well) reaches 4.5:1, which its icons (the
/// primary ink) then hold over their 3:1 (design rule C10), on exactly what's drawn. At rest (nothing typed): the clear
/// picture blurred under the glass's tint, the tint raised over the sharp picture while the blur is pending. While
/// typing (`TypingFrost`): the frosted page under each card (the picture's own color at 75 % over the blur; pending:
/// over the sharp picture) and the card's lifted tint over it, raised only as far as design rule C10 asks; in dark
/// solved over the picture under the cards where they really lie, with the brighter gray ink. The highlighted row's
/// tint one step up over the card in both. Over the daily pictures (each scene has light and dark art) and their
/// gradient fallbacks, with the palette's real background in light, dark and Magic, and the daily pictures under every
/// Custom preset's frame.
@MainActor
final class NewPageSearchContrastTests: XCTestCase {
  /// The 10 scenes' names, each shipped as a -light and a -dark picture: the 7 daily ones and 3 loud ones (setup's clouds
  /// and the captures' 2), which hold the gate to pictures far from paper.
  private static let scenes = ["calm-clouds", "calm-sunrise", "calm-mountains", "calm-planet", "calm-dusk",
                                "calm-wisps", "calm-rim", "D1-clouds", "D10-aurora", "D21-glitch"]

  private struct Case {
    var name: String
    var look: NewPageBackdrop.Look
    var dark: Bool
    var background: RGBA
  }

  /// The palette's background as the window resolves it while `look` shows: the theme's (`setting`), Magic's from the
  /// picture (`apply(wallpaper:)`, as `NewPage` feeds it), or the Custom theme's.
  private func background(_ setting: ColorSchemeSetting, look: NewPageBackdrop.Look, dark: Bool, custom: CustomTheme? = nil) -> RGBA {
    let palette = Palette(setting: setting, systemIsDark: dark, showsWallpaper: true)
    if let custom { palette.customTheme = custom }
    palette.apply(wallpaper: look.wallpaperColors, showsWallpaper: true)
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    let c = palette.background.rgba(for: appearance)
    return RGBA(r: c.r, g: c.g, b: c.b)
  }

  /// Every look the New Page can show with the backgrounds it can have: the daily pictures in the System theme and Magic, the
  /// daily backdrops' gradients without their art likewise, and the daily pictures with each Custom preset's frame.
  private func cases() -> [Case] {
    var out: [Case] = []
    for scene in Self.scenes {
      for dark in [false, true] {
        let art = "backdrop-\(scene)-\(dark ? "dark" : "light")"
        let look = NewPageBackdrop.Look(.linear(degrees: 160), [("808080", 0), ("808080", 1)], art: art)
        XCTAssertNotNil(look.picture, "\(art) ships")
        out.append(Case(name: art, look: look, dark: dark, background: background(.system, look: look, dark: dark)))
        out.append(Case(name: "\(art) Magic", look: look, dark: dark, background: background(.magic, look: look, dark: dark)))
      }
    }
    for backdrop in NewPageBackdrop.all {
      for dark in [false, true] {
        let withArt = backdrop.look(dark: dark)
        let gradient = NewPageBackdrop.Look(withArt.shape, withArt.stops.map { ($0.color.hex, $0.location) })
        let name = "\(backdrop.name) gradient \(dark ? "dark" : "light")"
        out.append(Case(name: name, look: gradient, dark: dark, background: background(.system, look: gradient, dark: dark)))
        out.append(Case(name: "\(name) Magic", look: gradient, dark: dark, background: background(.magic, look: gradient, dark: dark)))
      }
    }
    // The new page shows the day's picture in Personal too (the app's colors or a workspace's own): each preset's frame
    // color over each daily picture.
    for backdrop in NewPageBackdrop.all {
      for dark in [false, true] {
        let look = backdrop.look(dark: dark)
        for preset in CustomTheme.colorPresets + CustomTheme.gradientPresets {
          out.append(Case(name: "\(backdrop.name) Custom \(preset.name) \(dark ? "dark" : "light")", look: look, dark: dark,
                          background: background(.custom, look: look, dark: dark, custom: CustomTheme.default.taking(preset))))
        }
      }
    }
    return out
  }

  func testTheNewPagesOwnSearchReadsOnEveryBackdropAsGlass() {
    var failures: [String] = []
    var levels: [String] = []
    /// `tint` over `base` as drawn, every ink checked; glass, never solid; and the lowest level that passes from `low`.
    func gate(_ tint: NewPageSearchContrast.Tint, over base: [RGBA], low: Double, dark: Bool,
              secondary: Double = NewPageSearchContrast.secondaryInk, _ tag: String) {
      if tint.opacity > NewPageSearchContrast.ceiling + 0.0001 { failures.append("\(tag): tint \(tint.opacity) over the ceiling") }
      if tint.opacity < low - 0.0001 { failures.append("\(tag): tint \(tint.opacity) under its floor \(low)") }
      let face = NewPageSearchContrast.highlightFace(tint.color, dark: dark)
      check(NewPageSearchContrast.lowest(over: NewPageSearchContrast.glassSurfaces(base, tint: tint), dark: dark, face: face, secondary: secondary),
            tag, &failures)
      // The highlighted row is glass one level up, never a plate: the picture still shows through it.
      let showing = (1 - tint.opacity) * (1 - NewPageSearchContrast.raisedStep)
      if showing < 0.05 { failures.append("\(tag): the highlighted row is solid (\(showing) of the picture shows)") }
      // The lowest level that passes: a step less of the same color fails (or it's the floor).
      if tint.opacity > low + 0.0001 {
        let less = NewPageSearchContrast.Tint(color: tint.color, opacity: tint.opacity - 0.02)
        let l = NewPageSearchContrast.lowest(over: NewPageSearchContrast.glassSurfaces(base, tint: less), dark: dark, face: face,
                                             secondary: secondary)
        if [l.primary, l.secondary, l.highlighted, l.well].allSatisfy({ $0 >= Contrast.text }) {
          failures.append("\(tag): \(tint.opacity) is not the lowest level that passes")
        }
      }
    }
    for item in cases() {
      let tag = item.name
      let dark = item.dark
      // At rest: the clear picture's blur, and the sharp picture while it's pending.
      let rest = NewPageSearchContrast.tint(on: item.look, background: item.background, dark: dark)
      gate(rest, over: NewPageSearchContrast.frost(item.look), low: NewPageSearchContrast.floor(dark: dark), dark: dark, tag)
      let pending = NewPageSearchContrast.tint(on: item.look, background: item.background, dark: dark, pending: true)
      gate(pending, over: NewPageSearchContrast.sharp(item.look), low: NewPageSearchContrast.pendingOpacity(dark: dark), dark: dark, "\(tag) pending")
      // Typing: the picture's own color, never white or black, at 75 % over the blur (pending: the sharp picture), the
      // card's lifted tint over it from its floor, as far as design rule C10 asks. Light: over the whole picture; dark:
      // over the picture under the cards wherever they can be (the main pane, the captures' pane and a narrow Side
      // pane; six rows or the field alone; pending), with the brighter gray ink.
      let wash = NewPageSearchContrast.pictureWash(on: item.look, dark: dark)
      let washLightness = wash.hsluv.lightness
      if washLightness > 99 || washLightness < 1 { failures.append("\(tag): the typing wash is white or black (\(wash.hex))") }
      let low = TypingFrost.tintFloor(dark: dark)
      let ink = NewPageSearchContrast.typingSecondaryInk(dark: dark)
      let places: [(pane: Pane, rows: Bool, pending: Bool)] = dark
        ? Self.panes.map { ($0, true, false) } + [(Self.panes[0], false, false), (Self.panes[0], true, true)]
        : [(Self.panes[0], true, false), (Self.panes[0], true, true)]
      var typed: NewPageSearchContrast.Tint?
      for place in places {
        let cards = Self.reach(place.pane, rows: place.rows)
        let t = NewPageSearchContrast.typingTint(on: item.look, wash: wash, dark: dark, pending: place.pending,
                                                 size: place.pane.size, cards: cards)
        let region = dark ? NewPageSearchContrast.typingRegion(cards: cards, in: place.pane.size) : nil
        let base = NewPageSearchContrast.typingBase(item.look, wash: wash, pending: place.pending, size: place.pane.size, region: region)
        gate(t, over: base, low: low, dark: dark, secondary: ink,
             "\(tag) typing \(place.pane.name)\(place.rows ? "" : " field only")\(place.pending ? " pending" : "")")
        if typed == nil { typed = t }
      }
      if let typed {
        levels.append("\(tag): rest \(Int((rest.opacity * 100).rounded())) % \(rest.color.hex), typing \(Int((typed.opacity * 100).rounded())) % "
                      + "\(typed.color.hex) over \(wash.hex)")
      }
    }
    // An incognito New Page (no picture): the cards' plain tint, the incognito frame's ink at the dark start level
    // (`NewPageSearchHost.applyGlass` with no look), over the page's own glass, its ink at `InkGlass.glassFillOpacity` over
    // whatever desktop is behind it (white to black); the same tint while typing (no frost), so the brighter typing gray
    // passes with the resting one.
    let incognito = Palette(setting: .system, systemIsDark: false, showsWallpaper: false)
    incognito.incognito = true
    let darkAqua = NSAppearance(named: .darkAqua)!
    let ink = incognito.background.rgba(for: darkAqua)
    let plain = NewPageSearchContrast.Tint(color: RGBA(r: ink.r, g: ink.g, b: ink.b), opacity: NewPageSearchContrast.start(dark: true))
    let fill = InkGlass.newPage.rgba(for: darkAqua)
    let page = RGBA(r: fill.r, g: fill.g, b: fill.b)
    let desktops = [RGBA(r: 1, g: 1, b: 1), RGBA(r: 0.5, g: 0.5, b: 0.5), RGBA(r: 0, g: 0, b: 0)]
    let pageGlass = desktops.map { page.composited(over: $0, opacity: InkGlass.glassFillOpacity) }
    for secondary in [NewPageSearchContrast.secondaryInk, NewPageSearchContrast.typingSecondaryInk(dark: true)] {
      check(NewPageSearchContrast.lowest(over: NewPageSearchContrast.glassSurfaces(pageGlass, tint: plain), dark: true,
                                         face: NewPageSearchContrast.highlightFace(plain.color, dark: true), secondary: secondary),
            "incognito New Page, gray \(secondary)", &failures)
    }

    // The step: the page's color, and the card's step more on a card (none in dark).
    for dark in [false, true] {
      XCTAssertEqual(1 - (1 - TypingFrost.washOpacity) * (1 - TypingFrost.cardTintOpacity(dark: dark)),
                     TypingFrost.washOpacity + TypingFrost.cardStep(dark: dark), accuracy: 1e-9)
    }
    // The brighter gray in dark still reads apart from the main text; light keeps the gate's.
    XCTAssertLessThan(NewPageSearchContrast.typingSecondaryInk(dark: true), NewPageSearchContrast.primaryInk - 0.05)
    XCTAssertEqual(NewPageSearchContrast.typingSecondaryInk(dark: false), NewPageSearchContrast.secondaryInk)
    print("NewPageSearchContrast levels:\n" + levels.joined(separator: "\n"))
    XCTAssertEqual(failures, [], "every surface reaches C10 as glass")
  }

  /// A pane the New Page's search can lie in: the main pane at 1200 × 760, the captures' New Page (the 1200 × 760
  /// window's page card), and a narrow Side Page.
  private struct Pane {
    var name: String
    var size: CGSize
    /// The top bar's band over the page: the search's room starts under it.
    var band: CGFloat
  }
  private static let panes = [Pane(name: "main 1200x760", size: CGSize(width: 1200, height: 760), band: 0),
                              Pane(name: "captures 876x742", size: CGSize(width: 876, height: 742), band: 40),
                              Pane(name: "Side 420x742", size: CGSize(width: 420, height: 742), band: 40)]

  /// Where the cards lie in `pane` (`Spec.frames` and `Spec.cards`, as `NewPageSearchHost` lays them out): the field card
  /// at its top and, with `rows`, the rows' card for six rows (45 pt each) under it; their union.
  private static func reach(_ pane: Pane, rows: Bool) -> CGRect {
    let cards = Self.cards(pane, rows: rows)
    return cards.rows.map { cards.field.union($0) } ?? cards.field
  }
  private static func cards(_ pane: Pane, rows: Bool) -> (field: CGRect, rows: CGRect?) {
    let spec = NewPageSearchLook.spec
    let area = CGRect(x: 0, y: pane.band, width: pane.size.width, height: pane.size.height - pane.band)
    let frames = spec.frames(in: area, barHeight: spec.fieldHeight + (rows ? spec.listGap + 6 * 45 + NewPageSearchLook.Spec.pad : 0))
    return spec.cards(field: frames.well, bar: frames.bar, rowsShown: rows)
  }

  private func check(_ low: (primary: Double, secondary: Double, highlighted: Double, well: Double), _ tag: String, _ failures: inout [String]) {
    if low.primary < Contrast.text { failures.append("\(tag): primary and icons \(low.primary)") }
    if low.secondary < Contrast.text { failures.append("\(tag): secondary and placeholder \(low.secondary)") }
    if low.highlighted < Contrast.text { failures.append("\(tag): highlighted \(low.highlighted)") }
    if low.well < Contrast.text { failures.append("\(tag): placeholder in the well \(low.well)") }
  }

  /// The cards' sizes: the field card 46 pt tall round the field's 38 pt well; the rows' card centered under it, 2.5 % of
  /// the column past it on each side (760 → 798 pt of rows), the same both sides; a narrow pane shrinks the overhang first,
  /// never below the field card's width; the last row's drop shadow never cut.
  func testTheCardsAndTheirSizes() {
    let spec = NewPageSearchLook.spec
    // Rows only once something is typed.
    XCTAssertEqual(spec.shownRows(9, typing: false), 0)
    XCTAssertEqual(spec.shownRows(9, typing: true), 6)
    // No width floor: a 200 pt Side Page keeps margins and a field.
    XCTAssertEqual(spec.columnWidth(in: 200), 176)
    XCTAssertEqual(spec.columnWidth(in: 1400), 760)
    // The carved mark: centered over the field's card, clear of it and the band, lifted by the tour's line; none where a
    // short pane has no room, and none pressed against a narrow one's sides.
    let pane = CGRect(x: 0, y: 40, width: 1200, height: 760)
    let card = spec.cards(field: spec.frames(in: pane, barHeight: spec.fieldHeight).well, bar: .zero, rowsShown: false).field
    let mark = spec.markFrame(in: pane)
    XCTAssertEqual(mark?.midX, card.midX)
    XCTAssertEqual(mark?.maxY, card.minY - NewPageSearchLook.Spec.markGap)
    XCTAssertEqual(spec.markFrame(in: pane, lift: 46)?.maxY, card.minY - 46 - NewPageSearchLook.Spec.markGap)
    XCTAssertNil(spec.markFrame(in: CGRect(x: 0, y: 40, width: 1200, height: 380)))
    XCTAssertNotNil(spec.markFrame(in: CGRect(x: 0, y: 40, width: 200, height: 760)))
    XCTAssertNil(spec.markFrame(in: CGRect(x: 0, y: 40, width: 70, height: 760)))
    // The well 4 pt into its card; the rows' card 10 pt under it, 8 pt round the bar; the first row 8 pt into it.
    let field = CGRect(x: 216, y: 252, width: 768, height: 38)
    let bar = CGRect(x: 201, y: 252, width: 798, height: 38 + spec.listGap + 270 + 8)
    let cards = spec.cards(field: field, bar: bar, rowsShown: true)
    let rows = try? XCTUnwrap(cards.rows)
    XCTAssertEqual(cards.field, CGRect(x: 212, y: 248, width: 776, height: 46))
    XCTAssertEqual(rows?.minX, bar.minX - NewPageSearchLook.Spec.pad)
    XCTAssertEqual(rows?.width, bar.width + 2 * NewPageSearchLook.Spec.pad)
    XCTAssertEqual(rows?.minY, cards.field.maxY + NewPageSearchLook.Spec.cardGap)
    XCTAssertEqual(field.maxY + spec.listGap, (rows?.minY ?? 0) + NewPageSearchLook.Spec.pad, "the first row 8 pt into the rows' card")
    XCTAssertEqual(rows?.maxY, bar.maxY, "and as much under the last row: the bar's 8 pt foot")
    XCTAssertNil(spec.cards(field: field, bar: field, rowsShown: false).rows)
    // The last row's drop shadow is never cut. With every row shown, the list reaches into the foot far enough for the
    // highlighted last row's shadow, and the card keeps its size; with more rows than shown, the last visible row gets the
    // same room as an inset under the scrolling (rows still scroll on whole rows), and the card keeps its size too.
    let two = spec.list(rowsBottom: 90, contentHeight: 98, everyRowShown: true)
    XCTAssertGreaterThanOrEqual(two.height - 90, NewPageSearchLook.Spec.rowShadowReach, "room for the last row's shadow inside the list")
    XCTAssertEqual(two.height + two.foot, 90 + NewPageSearchLook.Spec.pad, "the card as tall as before")
    XCTAssertEqual(two.inset, 0)
    let cut = spec.list(rowsBottom: 270, contentHeight: 413, everyRowShown: false)
    XCTAssertEqual(cut.height - 270, NewPageSearchLook.Spec.rowShadowReach, "room for the last visible row's shadow")
    XCTAssertEqual(cut.inset, cut.height - 270, "under the scrolling: the visible rows end on a whole row")
    XCTAssertEqual(cut.height + cut.foot, 270 + NewPageSearchLook.Spec.pad, "the card as tall as before")
    // Nothing typed, with rows waiting (history, open pages): no list at all, so no thin rows' card under the field.
    let rest = spec.list(rowsBottom: 0, contentHeight: 413, everyRowShown: false)
    XCTAssertEqual(rest.height, 0, "no list at rest, so no rows' card")
    XCTAssertEqual(rest.inset, 0)

    // As `NewPageSearchHost` lays them out, in the main pane, the captures' pane, panes just past the field and a narrow
    // Side pane: the rows' card centered under the field card, past it by exactly the same on both sides, never narrower,
    // inside the narrow-pane margins.
    let overhangs: [String: CGFloat] = ["main 1200x760": 19, "captures 876x742": 19, "840": 8, "780": 0, "Side 420x742": 0, "Side 200": 0]
    for pane in Self.panes + [Pane(name: "840", size: CGSize(width: 840, height: 742), band: 40),
                              Pane(name: "780", size: CGSize(width: 780, height: 742), band: 40),
                              Pane(name: "Side 200", size: CGSize(width: 200, height: 600), band: 40)] {
      let placed = Self.cards(pane, rows: true)
      guard let rows = placed.rows else {
        XCTFail("\(pane.name): no rows' card")
        continue
      }
      let tag = pane.name
      XCTAssertEqual(placed.field.height, 46, tag)
      XCTAssertEqual(placed.field.midX, pane.size.width / 2, accuracy: 0.5, tag)
      let left = placed.field.minX - rows.minX, right = rows.maxX - placed.field.maxX
      XCTAssertEqual(left, right, "\(tag): the same overhang both sides")
      XCTAssertEqual(left, overhangs[tag] ?? -1, "\(tag): the overhang")
      XCTAssertGreaterThanOrEqual(left, 0, "\(tag): never narrower than the field card")
      XCTAssertEqual(rows.midX, placed.field.midX, tag)
      let margin = NewPageSearchLook.Spec.margin(in: pane.size.width)
      XCTAssertGreaterThanOrEqual(rows.minX + NewPageSearchLook.Spec.pad, margin, tag)
      XCTAssertLessThanOrEqual(rows.maxX - NewPageSearchLook.Spec.pad, pane.size.width - margin, tag)
    }
    // At full width: the field card 776 × 46; the rows 1.05 × the 760 pt column (798 pt), their card 814.
    let main = Self.cards(Self.panes[0], rows: true)
    XCTAssertEqual(main.field.size, CGSize(width: 776, height: 46))
    XCTAssertEqual(main.rows?.width, 776 + 2 * 19)
    XCTAssertEqual((main.rows?.width ?? 0) - 2 * NewPageSearchLook.Spec.pad, 760 * 1.05, accuracy: 0.001)
    // A narrower pane: the overhang goes first (the column keeps its 760), then the narrow-pane margins and the field.
    XCTAssertEqual(spec.columnWidth(in: 840), 760)
    XCTAssertEqual(spec.columnWidth(in: 420), 380)
    // The well keeps the field card's shape: 4 pt of glass round a 38 pt well, as wide as the card less its glass.
    XCTAssertEqual(main.field.insetBy(dx: spec.fieldPad, dy: spec.fieldPad).height, spec.fieldHeight)
    XCTAssertEqual(spec.wellWidth(column: 760) + 2 * spec.fieldPad, 776)
  }
}
