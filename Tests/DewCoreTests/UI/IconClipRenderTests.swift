import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Icons are drawn whole: off-screen renders (`ImageRenderer`, no window) of the real icon views with the widest
/// glyphs that reach them. Found: `folder.badge.minus` (archive / delete workspace rows) lost the right of its
/// minus badge in the command bar, because `IconGlyph` clipped every glyph to its box (and the row clipped it again).
///
/// A glyph is whole when its ink in the real view has the same bounds as the same glyph drawn with no clip at all
/// (`GlyphClipAudit`), and none of that glyph's opaque pixels is missing (a clip that only rounds corners off keeps
/// the bounds). The glyphs below are the audit's worst cases: they overflow their box. `IconClipAuditTests` runs every
/// icon through every site (opt-in).
@MainActor
final class IconClipRenderTests: XCTestCase {
  private typealias A = GlyphClipAudit

  // MARK: Command bar

  /// The row glyph is fitted into its 20 × 17 box, so nothing overflows or is cut.
  func testCommandRowIconDrawsWideSymbolsWhole() throws {
    let box = CGSize(width: CommandRowIcon.size, height: CommandRowIcon.glyphHeight)
    for name in ["folder.badge.minus", "folder.badge.plus", "plus.rectangle.on.folder", "rectangle.stack.badge.plus",
                 "person.crop.circle.badge.plus", "tray.and.arrow.down.fill", "creditcard.and.123", "plus"] {
      let config = A.Config(style: A.Style(pointSize: 16, fitted: true), box: box)
      let whole = try XCTUnwrap(A.measure(name, config: config), name)
      try assertWhole(CommandRowIcon(icon: .symbol(name)), box: box, style: config.style, like: whole, name)
      let real = try XCTUnwrap(ink(of: CommandRowIcon(icon: .symbol(name)), box: box, style: config.style), name)
      // Fitted: inside the box, filling its width or its height.
      XCTAssertTrue(CGRect(origin: .zero, size: box).insetBy(dx: -0.5, dy: -0.5).contains(real), "\(name) \(real) outside its box")
      XCTAssertTrue(real.width >= box.width - 2 || real.height >= box.height - 2, "\(name) \(real) not fitted to its box")
    }
    // The whole badge: `folder.badge.minus` keeps its natural proportions (its badge was cut to a sliver).
    let natural = try XCTUnwrap(A.measure("folder.badge.minus", config: A.Config(style: A.Style(pointSize: 16), box: nil))).ink
    let real = try XCTUnwrap(ink(of: CommandRowIcon(icon: .symbol("folder.badge.minus")), box: box, style: A.Style(pointSize: 16)))
    XCTAssertEqual(real.width / real.height, natural.width / natural.height, accuracy: 0.12)
  }

  /// Emoji and custom symbols keep their 16 pt size in the row; nothing clips them either.
  func testCommandRowIconDrawsEmojiAndCustomSymbolsWhole() throws {
    let box = CGSize(width: CommandRowIcon.size, height: CommandRowIcon.glyphHeight)
    for (icon, spec) in [("🧹", IconSpec.symbol("🧹")), ("🇬🇧", .symbol("🇬🇧")), ("custom:dew.sparkle.filled", .custom("dew.sparkle.filled"))] {
      let config = A.Config(style: A.Style(pointSize: 16), box: box)
      let whole = try XCTUnwrap(A.measure(icon, config: config), icon)
      try assertWhole(CommandRowIcon(icon: spec), box: box, style: config.style, like: whole, icon)
    }
  }

  // MARK: IconGlyph sites

  /// Glyphs wider or taller than their box overflow it instead of being cut. The worst cases of the audit
  /// (`IconClipAuditTests`) at each `IconGlyph` site: dialog, list header after a choice, command bar header, row
  /// subtitle (workspace icon), shortcut remapping, save-password key, archived workspace card.
  func testIconGlyphNeverClipsGlyphs() throws {
    struct Case { let site: String; let icon: String; let font: Font; let style: A.Style; let size: CGFloat }
    let cases = [
      Case(site: "dialog", icon: "person.3.fill", font: .system(size: 30, weight: .semibold), style: A.Style(pointSize: 30, weight: .semibold), size: 30),
      Case(site: "dialog", icon: "bubble.left.and.bubble.right.fill", font: .system(size: 30, weight: .semibold),
           style: A.Style(pointSize: 30, weight: .semibold), size: 30),
      Case(site: "list header", icon: "photo.badge.plus.fill", font: .system(size: 20).weight(.medium), style: A.Style(pointSize: 20, weight: .medium), size: 20),
      Case(site: "command header", icon: "folder.badge.minus", font: .system(size: 18).weight(.medium), style: A.Style(pointSize: 18, weight: .medium), size: 20),
      Case(site: "row subtitle", icon: "person.3.fill", font: .system(size: 12, weight: .regular), style: A.Style(pointSize: 12), size: 16),
      Case(site: "shortcut remap", icon: "eyeglasses", font: .system(size: 14, weight: .medium), style: A.Style(pointSize: 14, weight: .medium), size: 16),
      Case(site: "shortcut remap", icon: "folder.badge.minus", font: .system(size: 14, weight: .medium), style: A.Style(pointSize: 14, weight: .medium), size: 16),
      Case(site: "save password", icon: "key.fill", font: .system(size: 20), style: A.Style(pointSize: 20), size: 18),
      Case(site: "archived workspace", icon: "bicycle", font: .system(size: 15, weight: .medium), style: A.Style(pointSize: 15, weight: .medium), size: 18),
    ]
    for c in cases {
      let label = "\(c.site) \(c.icon)"
      let box = CGSize(width: c.size, height: c.size)
      let whole = try XCTUnwrap(A.measure(c.icon, config: A.Config(style: c.style, box: box, clip: { A.Clip.box($0) })), label)
      XCTAssertTrue(whole.clipped, "\(label) should overflow its \(box) box (else this case tests nothing)")
      try assertWhole(IconGlyph(icon: .symbol(c.icon), font: c.font, size: c.size), box: box, style: c.style, like: whole, label)
    }
  }

  /// Grid tiles (Customize, onboarding, import) draw glyphs at their own size: 28 pt
  /// `key.icloud.fill` is 34 pt wide, and emoji / tall symbols overflow a 28 pt box too.
  func testGridTileGlyphsKeepTheirOwnSize() throws {
    let style = A.Style(pointSize: 28)
    for icon in ["key.icloud.fill", "star.fill", "bolt.fill", "💻"] {
      let inBox = try XCTUnwrap(A.measure(icon, config: A.Config(style: style, box: CGSize(width: 28, height: 28), clip: { A.Clip.box($0, .rounded(3)) })), icon)
      XCTAssertTrue(inBox.clipped, "\(icon) overflows a 28 pt box")
      let whole = try XCTUnwrap(A.measure(icon, config: A.Config(style: style, box: nil)), icon)
      try assertWhole(IconGlyph(icon: .symbol(icon), font: .system(size: 28), size: nil, imageCornerRadius: 3), box: whole.box, style: style,
                      like: whole, icon)
    }
  }

  /// An image icon's fallback glyph (image not loaded) is drawn whole: the circle mask and rounded corners are for
  /// loaded images only (the extension-default chooser masked `puzzlepiece.extension.fill` with a circle).
  func testImageFallbackGlyphIsNotMasked() throws {
    let missing = URL(fileURLWithPath: "/nonexistent/dew-icon.png")
    let style = A.Style(pointSize: 23)
    let box = CGSize(width: 30, height: 30)
    let whole = try XCTUnwrap(A.measure("puzzlepiece.extension.fill", config: A.Config(style: style, box: box, clip: { A.Clip.box($0, .circle) })))
    XCTAssertTrue(whole.clipped, "the glyph's corners are outside a 30 pt circle")
    let unclipped = try XCTUnwrap(A.measure("puzzlepiece.extension.fill", config: A.Config(style: style, box: box)))
    for glyph in [IconGlyph(icon: .image(missing, fallback: "puzzlepiece.extension.fill"), font: .system(size: 23), size: 30, applyCircleMask: true),
                  IconGlyph(icon: .image(missing, fallback: "puzzlepiece.extension.fill"), font: .system(size: 23), size: 30, imageCornerRadius: 15)] {
      try assertWhole(glyph.environment(\.commandImageCache, CommandImageCache()), box: box, style: style, like: unclipped, "fallback")
    }
  }

  /// Loaded images stay contained: drawn `.fill` in their box and clipped to it, its rounded corners, or a circle.
  func testLoadedImagesStayContainedAndRounded() throws {
    let url = URL(string: "https://example.test/wide.png")!
    let cache = CommandImageCache()
    cache.allowsNetwork = false
    cache.store(solidImage(CGSize(width: 64, height: 32)), for: url)
    let box = CGSize(width: 20, height: 20)
    let style = A.Style(pointSize: 16)
    for (label, glyph, cornerTransparent) in [
      ("rect", IconGlyph(icon: .image(url, fallback: "globe"), size: 20), false),
      ("r5", IconGlyph(icon: .image(url, fallback: "globe"), size: 20, imageCornerRadius: 5), true),
      ("circle", IconGlyph(icon: .image(url, fallback: "globe"), size: 20, applyCircleMask: true), true),
    ] {
      let image = try XCTUnwrap(render(glyph.environment(\.commandImageCache, cache), box: box, style: style), label)
      let margin = A.margin(for: style)
      let ink = try XCTUnwrap(image.boundingBox { $0.alpha >= A.inkAlpha }, label).offsetBy(dx: -margin, dy: -margin)
      assertSameInk(ink, CGRect(origin: .zero, size: box), "\(label) image fills exactly its box")
      let corner = image.pixel(at: CGPoint(x: margin + 0.5, y: margin + 0.5)).alpha
      if cornerTransparent { XCTAssertLessThan(corner, 0.2, label) } else { XCTAssertGreaterThan(corner, 0.9, label) }
    }
  }

  // MARK: Workspace icons

  /// Workspace icons in the tile, header and breadcrumb: glyphs are never clipped (the callers used to clip the glyph's
  /// own box with r0 / r5 / r4, rounding off square symbols and emoji).
  func testWorkspaceIconGlyphNeverClipsGlyphs() throws {
    let sites: [(String, Font, A.Style, CGFloat, Bool)] = [
      ("tile", .system(size: 18).weight(.medium), A.Style(pointSize: 18, weight: .medium), 24, true),
      ("header", .system(size: 20), A.Style(pointSize: 20), 25, true),
      ("breadcrumb", .body.weight(.medium), A.Style(pointSize: 13, weight: .medium), 20, false),
    ]
    for (site, font, style, size, ignoreSize) in sites {
      for icon in ["folder.fill", "creditcard.fill", "y", "person.3.fill", "💼", "🇫🇷"] {
        let config = A.Config(style: style, box: ignoreSize ? nil : CGSize(width: size, height: size))
        let whole = try XCTUnwrap(A.measure(icon, config: config), "\(site) \(icon)")
        let view = WorkspaceIconGlyph(icon: .symbolOrEmoji(icon), font: font, size: size, ignoreSizeForIcons: ignoreSize, imageCornerRadius: 5)
        try assertWhole(view, box: whole.box, style: style, like: whole, "\(site) \(icon)")
      }
    }
  }

  /// An emoji in a box smaller than its own size is whole on screen: the mini-window's "Open in" list (15 pt in 18 pt)
  /// and button (13 pt in 16 pt) drew workspace emoji cut flat at the top. Drawn in a window: `ImageRenderer` doesn't
  /// show that cut.
  func testWorkspaceEmojiInASmallBoxIsWholeOnScreen() throws {
    for (pointSize, box) in [(CGFloat(15), CGFloat(18)), (13, 16)] {
      for emoji in ["📖", "🆕"] {
        let label = "\(emoji) \(pointSize) pt in \(box) pt"
        let margin: CGFloat = 24
        let canvas = CGSize(width: box + 2 * margin, height: box + 2 * margin)
        let glyph = WorkspaceIconGlyph(icon: .symbolOrEmoji(emoji), font: .system(size: pointSize), size: box)
          .frame(width: box, height: box).padding(margin)
        let real = try XCTUnwrap(renderInWindow(glyph, size: canvas).flatMap(A.inkBounds), label)
        let whole = try XCTUnwrap(renderInWindow(Text(emoji).font(.system(size: pointSize)), size: canvas).flatMap(A.inkBounds), label)
        assertSameInk(real, whole, label)
      }
    }
  }

  /// Fixed workspace-icon slots (`maxGlyphWidth`): the header's 35 pt button (20 pt glyphs, symbols wider than 33 pt)
  /// and the 38 pt tile (18 pt medium, wider than 38 pt). Wider symbols are scaled down to fit, whole and never
  /// enlarged; narrower ones keep their natural size.
  func testWorkspaceIconSlotsScaleWideSymbolsDown() throws {
    let slots: [(String, Font, A.Style, CGFloat, CGFloat)] = [
      ("header", .system(size: 20), A.Style(pointSize: 20), 35, 33),
      ("tile", .system(size: 18).weight(.medium), A.Style(pointSize: 18, weight: .medium), 38, 38),
    ]
    for (slotName, font, style, slot, limit) in slots {
      for icon in ["person.3.fill", "textformat.characters.ml", "minus.plus.batteryblock.stack.arrowtriangle.right.and.arrowtriangle.left",
                   "graduationcap.fill", "folder.fill", "🇫🇷"] {
        let label = "\(slotName) \(icon)"
        let natural = try XCTUnwrap(A.measure(icon, config: A.Config(style: style, box: nil)), label)
        let view = WorkspaceIconGlyph(icon: .symbolOrEmoji(icon), font: font, size: 25, ignoreSizeForIcons: true, imageCornerRadius: 5,
                                      maxGlyphWidth: limit)
        let real = try XCTUnwrap(ink(of: view, box: CGSize(width: slot, height: slot), style: style), label)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: slot, height: slot).contains(real), "\(label): \(real) outside the \(slot) pt slot")
        if natural.box.width > limit {
          XCTAssertLessThanOrEqual(real.width, limit - WorkspaceIconGlyph.fittedWidthInset + 0.5, label)
          XCTAssertLessThan(real.width, natural.ink.width, "\(label) scaled down, not up")
          XCTAssertEqual(real.height, real.width * natural.ink.height / natural.ink.width, accuracy: 1, "\(label) keeps its proportions")
        } else {
          XCTAssertEqual(real.width, natural.ink.width, accuracy: 0.5, label)
          XCTAssertEqual(real.height, natural.ink.height, accuracy: 0.5, label)
        }
      }
    }
  }

  /// The workspace header button rounds only its background (`clipsLabel: false`): a badge that reaches into the r10
  /// corners stays whole. With the default clip it is cut, which is what the header did.
  func testStandardButtonCanRoundOnlyItsBackground() throws {
    let style = A.Style(pointSize: 20)
    let slot = CGSize(width: 35, height: 35)
    for icon in ["person.2.badge.plus", "rectangle.badge.sparkles.fill"] {
      let whole = try XCTUnwrap(A.measure(icon, config: A.Config(style: style, box: slot, clip: { A.Clip.box($0, .rounded(10)) })), icon)
      XCTAssertTrue(whole.clipped, "\(icon) reaches into the r10 corners (else this case tests nothing)")
      func button(clips: Bool) -> some View {
        Button {} label: { Image(systemName: icon).font(.system(size: 20)).frame(width: 35, height: 35) }
          .buttonStyle(.standard(color: .clear, radius: 10, horizontalPadding: 0, verticalPadding: 0, clipsLabel: clips))
      }
      try assertWhole(button(clips: false), box: slot, style: style, like: whole, icon)
      XCTAssertGreaterThan(try missingPixels(button(clips: true), box: slot, style: style, like: whole), 1, "\(icon): the default style clips")
    }
  }

  // MARK: Kept clips

  /// `TopBarButtonStyle` keeps its r5 clip (≤ 35 × 28): the widest glyphs that reach it are whole.
  func testTopBarButtonGlyphsAreWhole() throws {
    let style = A.Style(pointSize: Metrics.topBarSymbolSize)
    for name in ["rectangle.righthalf.inset.fill.arrow.right", "sidebar.left", "arrow.down.circle"] {
      let whole = try XCTUnwrap(A.measure(name, config: A.Config(style: style, box: nil)), name)
      let button = Button {} label: { Image(systemName: name) }.buttonStyle(TopBarButtonStyle())
      let size = CGSize(width: Metrics.topBarButtonMaxWidth, height: Metrics.topBarButtonHeight)
      let image = try XCTUnwrap(render(button, box: size, style: style), name)
      let margin = A.margin(for: style)
      let real = try XCTUnwrap(A.inkBounds(image), name).offsetBy(dx: -margin, dy: -margin)
      XCTAssertEqual(real.width, whole.ink.width, accuracy: 0.5, "\(name) width")
      XCTAssertEqual(real.height, whole.ink.height, accuracy: 0.5, "\(name) height")
    }
  }

  // MARK: Helpers

  private func render(_ view: some View, box: CGSize, style: A.Style) -> RenderedImage? {
    let margin = A.margin(for: style)
    let content = view.foregroundStyle(Color.black).frame(width: box.width, height: box.height).padding(margin)
    return A.render(content, size: CGSize(width: box.width + 2 * margin, height: box.height + 2 * margin))
  }

  /// `view` drawn by AppKit in a window (`cacheDisplay`), as the screen shows it.
  private func renderInWindow(_ view: some View, size: CGSize) -> RenderedImage? {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .light))
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep.cgImage.flatMap { RenderedImage($0, scale: CGFloat(rep.pixelsWide) / size.width) }
  }

  /// Ink bounds (box coordinates) of `view` drawn in `box`, with the style's margin of room around it.
  private func ink(of view: some View, box: CGSize, style: A.Style) -> CGRect? {
    let margin = A.margin(for: style)
    return render(view, box: box, style: style).flatMap(A.inkBounds)?.offsetBy(dx: -margin, dy: -margin)
  }

  /// The real view draws the whole glyph: same ink bounds as the glyph drawn unclipped in the same box, and none of that
  /// glyph's opaque pixels missing (a clip that only rounds corners off keeps the bounds).
  private func assertWhole(_ view: some View, box: CGSize, style: A.Style, like whole: A.Measurement, _ name: String,
                           file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertEqual(box, whole.box, "\(name): compare in the same box", file: file, line: line)
    let realInk = try XCTUnwrap(ink(of: view, box: box, style: style), name, file: file, line: line)
    assertSameInk(realInk, whole.ink, name, file: file, line: line)
    let missing = try missingPixels(view, box: box, style: style, like: whole)
    XCTAssertLessThanOrEqual(missing, 1, "\(name): \(missing) of the glyph's pixels are cut", file: file, line: line)
  }

  /// Opaque pixels of the glyph drawn unclipped in `box` that `view` doesn't draw. Colours differ (`.primary` vs
  /// black): alpha is compared relative to each image's most opaque pixel.
  private func missingPixels(_ view: some View, box: CGSize, style: A.Style, like whole: A.Measurement) throws -> Int {
    let margin = A.margin(for: style)
    let canvas = CGSize(width: box.width + 2 * margin, height: box.height + 2 * margin)
    let real = try XCTUnwrap(render(view, box: box, style: style))
    let reference = try XCTUnwrap(A.render(A.unclippedView(whole.icon, config: A.Config(style: style, box: box), box: box), size: canvas))
    func peak(_ image: RenderedImage) -> Double {
      var p = 0.0
      for y in 0..<image.height { for x in 0..<image.width { p = max(p, image.alpha(x: x, y: y)) } }
      return p
    }
    let (realPeak, referencePeak) = (peak(real), peak(reference))
    var missing = 0
    for y in 0..<min(real.height, reference.height) {
      for x in 0..<min(real.width, reference.width)
      where reference.alpha(x: x, y: y) / referencePeak >= A.inkAlpha && real.alpha(x: x, y: y) / realPeak < 0.1 {
        missing += 1
      }
    }
    return missing
  }

  private func solidImage(_ size: CGSize) -> NSImage {
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.systemBlue.setFill()
    NSRect(origin: .zero, size: size).fill()
    image.unlockFocus()
    return image
  }

  private func assertSameInk(_ real: CGRect, _ whole: CGRect, _ name: String, tolerance: CGFloat = 0.5,
                             file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(real.minX, whole.minX, accuracy: tolerance, "\(name): left edge (\(real) vs whole \(whole))", file: file, line: line)
    XCTAssertEqual(real.maxX, whole.maxX, accuracy: tolerance, "\(name): right edge (\(real) vs whole \(whole))", file: file, line: line)
    XCTAssertEqual(real.minY, whole.minY, accuracy: tolerance, "\(name): top edge (\(real) vs whole \(whole))", file: file, line: line)
    XCTAssertEqual(real.maxY, whole.maxY, accuracy: tolerance, "\(name): bottom edge (\(real) vs whole \(whole))", file: file, line: line)
  }
}
