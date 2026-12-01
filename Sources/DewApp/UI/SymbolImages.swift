import AppKit
import DewCore

/// SF Symbols as layer contents (SwiftUI's `Image(systemName:)` with `.font(.system(size:weight:))` and a foreground
/// style): rendered once per symbol, size, weight, colour, appearance and scale.
///
/// SwiftUI puts most symbols on screen as a `CAShapeLayer` with the glyph's outline, and only a
/// shape layer gives its bytes: the same outline drawn into a bitmap, by Core Graphics or by Core Animation offscreen,
/// stays a level or more apart on the edges. So a layer showing a symbol takes it with `apply(to:)`, which hands it a
/// shape layer when `SymbolOutlines` has the outline. The other symbols SwiftUI draws as an image tinted on the
/// layer: `apply(to:)` gives those the glyph in the ink made opaque, with the ink's alpha as
/// the layer's opacity, which is SwiftUI's bytes for the system greys. `image` (the bitmap, always made) is for
/// drawing a symbol into something else.
@MainActor
enum SymbolImages {
  struct Rendered {
    let image: CGImage
    let size: CGSize
    let scale: CGFloat
    /// The glyph's outline in the image (points, y down), and its ink, when SwiftUI draws it as a shape
    /// (`SymbolOutlines`, `DEW_SYMBOLS=pdfpath`).
    let outline: CGPath?
    let ink: CGColor?
    /// Not a shape (`DEW_SYMBOLS=pdfpath`): the glyph in the ink made opaque, shown at `inkAlpha`.
    let opaqueImage: CGImage?
    let inkAlpha: CGFloat
    /// A single-layer picture's box in `size` (macOS 27, `SymbolOutlines.Placed.box`); nil otherwise.
    var pictureBox: CGRect? = nil
    /// A full-colour picture, not a glyph to tint: Dew Agent's mark (`DewMark.drawsMark`). Shown as it is, never as a mask.
    var isPicture = false

    /// Where the symbol's frame goes when SwiftUI centres the symbol in `container` (points, y down): a picture by its
    /// box, not its frame, the box's offset rounded to a pixel at `scale` in the container (on macOS 27 at 2x, 16 of
    /// the icon picker's 18 single-layer icons and the top bar's translator land where
    /// SwiftUI puts them; centred by the frame, 9 icons and the translator sat a pixel off). Otherwise the frame
    /// centred.
    func origin(centredIn container: CGRect, scale: CGFloat) -> CGPoint {
      guard let box = pictureBox else { return CGPoint(x: container.midX - size.width / 2, y: container.midY - size.height / 2) }
      return CGPoint(x: container.minX + Pixel.round((container.width - box.width) / 2, scale: scale) - box.minX,
                     y: container.minY + Pixel.round((container.height - box.height) / 2, scale: scale) - box.minY)
    }

    /// Shows the symbol in `layer`: a sublayer with the outline (or the opaque glyph at the ink's alpha), placed where
    /// the layer would show `image` as its contents (its contents gravity, at any size it's laid out at later); with
    /// `DEW_SYMBOLS=bitmap`, `image` as the contents. A layer given a symbol this way is cleared with
    /// `SymbolImages.clear(_:)` before it shows something else or nothing.
    func apply(to layer: CALayer) {
      guard isLayered else {
        SymbolImages.clear(layer)
        layer.contents = image
        layer.contentsScale = scale
        return
      }
      apply(to: layer, in: size, at: .zero)
    }

    /// Whether `apply(to:)` shows the symbol as a sublayer (an outline, or the opaque glyph at the ink's alpha) rather
    /// than as `image`.
    var isLayered: Bool { outline != nil || opaqueImage != nil }

    /// The symbol as a sublayer of `layer` when the layer's contents would be a picture of `canvas` points with the
    /// symbol's image at `origin` in it (from its top left, y down): `IconGlyph` / `WorkspaceIconImage` pictures
    /// with a symbol in them. `isLayered` only; the caller shows its own picture otherwise.
    func apply(to layer: CALayer, in canvas: CGSize, at origin: CGPoint) {
      layer.contents = nil
      let shape = layer.sublayers?.first(where: { $0 is Shape }) as? Shape ?? {
        let shape = Shape()
        layer.insertSublayer(shape, at: 0)
        return shape
      }()
      shape.place(in: canvas, at: origin)
      if let outline, let ink {
        shape.show(outline, size: size, ink: ink, scale: scale)
      } else if let opaqueImage {
        shape.show(opaqueImage, size: size, opacity: inkAlpha, scale: scale)
      }
    }
  }

  /// SwiftUI's `Image(systemName: name).resizable().font(.system(size: pointSize, weight: weight))
  /// .aspectRatio(contentMode: .fit).frame(box)` as a shape (y down, in `box`'s space), measured (SwiftUI's
  /// layers for multiply, minus, the zoom arrows, chevron.left and xmark, heavy and regular, at nine sizes from 6 to
  /// 20 pt; the rule below gives every frame and path box to 0.001 pt):
  /// - The symbol's own size is its glyph's box at `pointSize`, each side rounded up to a pixel, no margins (multiply
  ///   at 12 pt heavy: 9 × 9; minus 11 × 3; the zoom arrows 12 × 12). AppKit's image (11 × 11, 13 × 5, 14 × 14) has
  ///   margins.
  /// - It's fitted into `box` keeping that shape and centred; then each edge of that frame goes to the nearest pixel.
  /// - The glyph is stretched to the rounded frame on each axis on its own (minus at 6 pt: 6/11 across, 2/3 down), from
  ///   the frame's top left, but sits below the top by its own box's rounding at `pointSize`, not stretched (multiply:
  ///   9 − 8.62 = 0.38 pt at every size).
  ///
  /// nil where the symbol isn't one outline of the table (`SymbolOutlines`).
  static func resizable(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, in box: CGRect,
                        scale: CGFloat) -> (frame: CGRect, path: CGPath)? {
    guard SymbolOutlines.route == .pdfpath, scale > 0,
          let entry = SymbolOutlines.entry(name, weight: weight), entry.fills == 1, !entry.picture, entry.drawing == nil
    else { return nil }
    let unit = entry.outline.boundingBoxOfPath
    guard unit.width > 0, unit.height > 0, box.width > 0, box.height > 0 else { return nil }
    let k = pointSize / 100
    func cell(_ v: CGFloat) -> CGFloat { (k * v * scale - 0.0001).rounded(.up) / scale }
    let cw = cell(unit.width), ch = cell(unit.height)
    let fit = min(box.width / cw, box.height / ch)
    let w = cw * fit, h = ch * fit
    let x0 = box.midX - w / 2, y0 = box.midY - h / 2
    let left = Pixel.round(x0, scale: scale), right = Pixel.round(x0 + w, scale: scale)
    let top = Pixel.round(y0, scale: scale), bottom = Pixel.round(y0 + h, scale: scale)
    let frame = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    guard frame.width > 0, frame.height > 0 else { return nil }
    let slack = ch - k * unit.height
    // In the frame's own space.
    var move = CGAffineTransform(translationX: 0, y: slack)
      .scaledBy(x: frame.width / cw * k, y: frame.height / ch * k)
      .translatedBy(x: -unit.minX, y: -unit.minY)
    guard let path = entry.outline.copy(using: &move) else { return nil }
    return (frame, path)
  }

  /// Takes a symbol `apply(to:)` gave `layer` off it.
  nonisolated static func clear(_ layer: CALayer) {
    layer.sublayers?.first { $0 is Shape }?.removeFromSuperlayer()
  }

  /// A symbol's outline over its layer: where the layer's contents would be drawn (`contentsGravity` in its bounds,
  /// refitted whenever they change), y down, flipped for a layer that isn't. Never animated.
  final class Shape: CAShapeLayer {
    private var outline: CGPath?
    private var flippedOutline: CGPath?
    private var size: CGSize = .zero
    /// The picture the symbol sits in (its layer's contents' size; zero: the symbol's own) and where in it (y down).
    private var canvas: CGSize = .zero
    private var offset: CGPoint = .zero
    /// A fit while in no view's tree waits for the next turn of the run loop to be done again.
    private var refitPending = false

    override init() {
      super.init()
      actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(),
                 "anchorPoint": NSNull(), "contents": NSNull(), "contentsScale": NSNull(), "hidden": NSNull(), "opacity": NSNull()]
      anchorPoint = .zero
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func place(in canvas: CGSize, at offset: CGPoint) {
      self.canvas = canvas
      self.offset = offset
    }

    func show(_ outline: CGPath, size: CGSize, ink: CGColor, scale: CGFloat) {
      if self.outline !== outline {
        self.outline = outline
        var flip = CGAffineTransform(translationX: 0, y: size.height).scaledBy(x: 1, y: -1)
        flippedOutline = outline.copy(using: &flip)
      }
      self.size = size
      contents = nil
      opacity = 1
      fillColor = ink
      contentsScale = scale
      fit()
    }

    func show(_ image: CGImage, size: CGSize, opacity: CGFloat, scale: CGFloat) {
      outline = nil
      flippedOutline = nil
      self.size = size
      contents = image
      self.opacity = Float(opacity)
      contentsScale = scale
      fit()
    }

    override func resize(withOldSuperlayerSize size: CGSize) { fit() }

    /// Whether `layer`'s space runs down the screen in its window, read from the view tree (`Shadow.runsDown`'s rule:
    /// the nearest view's `isFlipped`, turned by each geometry-flipped plain layer on the way), and whether a view was
    /// found. `contentsAreFlipped()` gives that only once AppKit has flipped the view's layer in its window: read while a
    /// row was still being built, it turned the symbol upside down for good (the workspace title's
    /// house and the top bar's search glyph, upside down in the first light capture).
    private static func runsDown(_ layer: CALayer) -> (down: Bool, inView: Bool) {
      var flips = false
      var current: CALayer? = layer
      while let l = current {
        if let view = l.delegate as? NSView {
          let id = ObjectIdentifier(l)
          let own = MainActor.assumeIsolated { view.layer.map(ObjectIdentifier.init) == id ? view.isFlipped : nil }
          if let own { return (own != flips, true) }
        }
        if l.isGeometryFlipped { flips.toggle() }
        current = l.superlayer
      }
      return (flips, false)
    }

    private func fit() {
      guard let superlayer, size.width > 0, size.height > 0 else { return }
      let own = Self.runsDown(self), host = Self.runsDown(superlayer)
      let flipped = own.inView ? own.down : contentsAreFlipped()
      let superFlipped = host.inView ? host.down : superlayer.contentsAreFlipped()
      if !own.inView, !refitPending {
        // In no view's tree yet (its layer not added): fitted again on the next turn of the run loop, once it is.
        refitPending = true
        nonisolated(unsafe) weak var shape = self
        DispatchQueue.main.async {
          shape?.refitPending = false
          if let shape, Self.runsDown(shape).inView { shape.fit() }
        }
      }
      let picture = canvas.width > 0 && canvas.height > 0 ? canvas : size
      let r = SymbolImages.gravityRect(superlayer.contentsGravity, content: picture, in: superlayer.bounds, flipped: superFlipped)
      let kx = r.width / picture.width, ky = r.height / picture.height
      // The symbol's image in the picture: `offset` from its top left (y down), "top" being maxY in an unflipped layer.
      let x = r.minX + offset.x * kx
      let y = superFlipped ? r.minY + offset.y * ky : r.maxY - (offset.y + size.height) * ky
      bounds = CGRect(origin: .zero, size: size)
      position = CGPoint(x: x, y: y)
      setAffineTransform(kx == 1 && ky == 1 ? .identity : CGAffineTransform(scaleX: kx, y: ky))
      path = flipped ? outline : flippedOutline
    }
  }

  /// Where a layer draws contents of `content` points in `bounds` for `gravity` (Core Animation's rule; `flipped`: the
  /// layer's y runs down, so "top" is its minY).
  nonisolated static func gravityRect(_ gravity: CALayerContentsGravity, content: CGSize, in bounds: CGRect, flipped: Bool) -> CGRect {
    let w = content.width, h = content.height
    switch gravity {
    case .resize: return bounds
    case .resizeAspect, .resizeAspectFill:
      let k = gravity == .resizeAspect ? min(bounds.width / w, bounds.height / h) : max(bounds.width / w, bounds.height / h)
      return CGRect(x: bounds.midX - w * k / 2, y: bounds.midY - h * k / 2, width: w * k, height: h * k)
    default:
      let g = gravity.rawValue.lowercased()
      let x = g.hasSuffix("left") || g == "left" ? bounds.minX : g.hasSuffix("right") || g == "right" ? bounds.maxX - w : bounds.midX - w / 2
      let top = g.hasPrefix("top"), bottom = g.hasPrefix("bottom")
      // Unflipped, "top" is maxY.
      let y = top ? (flipped ? bounds.minY : bounds.maxY - h) : bottom ? (flipped ? bounds.maxY - h : bounds.minY) : bounds.midY - h / 2
      return CGRect(x: x, y: y, width: w, height: h)
    }
  }

  private struct Key: Hashable {
    var name: String
    var pointSize: CGFloat
    var weight: CGFloat
    var color: String
    var scale: CGFloat
    /// Drawn in dark, for the symbols drawn differently there (`SymbolOutlines.drawnDifferentlyInDark`) only.
    var dark = false
  }

  private static var cache: [Key: Rendered] = [:]

  private static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!

  private static var spoken: [String: (isSymbol: Bool, name: String?)] = [:]

  /// Whether `name` is an SF Symbol, and what VoiceOver calls it (its description: "Search", "Forward"); not a symbol
  /// (an emoji, a letter), or one with no description: nil. Looked up once per name.
  static func spokenName(_ name: String) -> (isSymbol: Bool, name: String?) {
    if let known = spoken[name] { return known }
    // Dew's own pin (`DewSymbol.pin`…) is the system's pin turned: VoiceOver says the system symbol's name ("Pin").
    if name.hasPrefix("dew."), DewSymbol(rawValue: name) != nil { return spokenName(String(name.dropFirst(4))) }
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    let found = (isSymbol: image != nil, name: image?.accessibilityDescription.map(titleCased))
    spoken[name] = found
    return found
  }

  /// A symbol's description with each word capitalised: AppKit says "split view horizontally left", "report", "link";
  /// this gives "Split View Horizontally Left", "Report", "Link". A name SwiftUI gave a symbol of
  /// its own ("Paste" for doc.on.clipboard) isn't carried.
  static func titleCased(_ text: String) -> String {
    var out = ""
    var upper = true
    for character in text {
      out += upper ? character.uppercased() : String(character)
      upper = character == " " || character == "-"
    }
    return out
  }

  /// AppKit's `symbol` drawn at the top left of SwiftUI's `frame` in a given ink, when its glyph lines up with `outline`
  /// filled there, its cut-outs taken out (every pixel within two levels); nil when it doesn't.
  private static func appKitFill(_ symbol: NSImage, in frame: CGSize, scale: CGFloat, appearance: NSAppearance,
                                 outline: SymbolOutlines.Placed) -> ((CGColor) -> CGImage?)? {
    let size = symbol.size
    let w = Int((frame.width * scale).rounded(.up)), h = Int((frame.height * scale).rounded(.up))
    guard w > 0, h > 0 else { return nil }
    let at = CGRect(x: 0, y: frame.height - size.height, width: size.width, height: size.height)
    let appKit = SymbolOutlines.coverage(w: w, h: h, scale: scale) { _ in
      Tint.draw(symbol, in: at, color: .black)
    }
    let filled = SymbolOutlines.coverage(w: w, h: h, scale: scale) { ctx in
      ctx.translateBy(x: 0, y: frame.height)
      ctx.scaleBy(x: 1, y: -1)
      SymbolOutlines.fill(outline, in: ctx, color: CGColor(gray: 0, alpha: 1))
    }
    guard zip(appKit, filled).allSatisfy({ abs(Int($0) - Int($1)) <= 2 }) else { return nil }
    return { color in
      Raster.draw(size: frame, scale: scale, appearance: appearance) {
        Tint.draw(symbol, in: at, color: NSColor(cgColor: color) ?? .black)
      }
    }
  }

  /// `name` at `pointSize` in `color`, resolved in `appearance`; nil for an unknown symbol.
  static func image(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor,
                    appearance: NSAppearance, scale: CGFloat) -> Rendered? {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("symbols.image", launchTally) }
    // Dew Agent's icon: the picked app icon's mark in its own colours, never tinted (`DewMark.drawsMark`).
    if DewMark.drawsMark(name) {
      let side = DewMark.side(forPointSize: pointSize)
      guard let mark = DewMarkImage.image(points: side, appearance: appearance, scale: scale) else { return nil }
      return Rendered(image: mark, size: CGSize(width: side, height: side), scale: scale, outline: nil, ink: nil, opaqueImage: nil, inkAlpha: 1, isPicture: true)
    }
    var resolved = color
    appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.extendedSRGB) ?? color }
    // SwiftUI draws a few symbols differently under the dark colour scheme (macOS 27): the table's dark drawing then.
    let dark = SymbolOutlines.route == .pdfpath && SymbolOutlines.drawnDifferentlyInDark.contains(name)
      && appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let key = Key(name: name, pointSize: pointSize, weight: weight.rawValue,
                  color: "\(resolved.redComponent),\(resolved.greenComponent),\(resolved.blueComponent),\(resolved.alphaComponent)",
                  scale: scale, dark: dark)
    if let cached = cache[key] { return cached }
    // Monochrome: one colour over the whole glyph, its cut-outs left clear (a one-colour palette painted every layer:
    // `questionmark.circle.fill` came out a plain disc with no "?").
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight, scale: .medium)
    // An SF Symbol, else one of Dew's own (`DewSymbol`, DewCore's catalog: Dew Agent's sparkle).
    let system = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    guard let symbol = (system ?? DewImage.nsImage(named: name))?.withSymbolConfiguration(config) else {
      return nil
    }
    symbol.isTemplate = true
    let size = symbol.size
    let pixels = CGSize(width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up))
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    appearance.performAsCurrentDrawingAppearance {
      // The template's coverage at the colour's alpha, then the colour over it (`Tint`).
      Tint.draw(symbol, in: CGRect(origin: .zero, size: size), color: resolved)
    }
    NSGraphicsContext.restoreGraphicsState()
    guard var cg = rep.cgImage else { return nil }
    // Dew's own symbols too (Dew Agent's sparkle, the incognito hat: DewCore's catalog), from the same table (symgen's
    // `bundle=`), drawn as shapes like SF Symbols.
    let placed = SymbolOutlines.placed(name, pointSize: pointSize, weight: weight, symbol: symbol, scale: scale, dark: dark)
    let outline = placed.flatMap { $0.isShape ? $0.path : nil }
    func cgInk(_ color: NSColor) -> CGColor? {
      CGColor(colorSpace: extendedSRGB, components: [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent])
    }
    let ink = outline == nil ? nil : cgInk(resolved)
    // macOS 27: the symbol takes SwiftUI's frame, not AppKit's image (SymbolOutlines.Frame), and its bitmaps are the
    // outline filled in it, as SwiftUI's pictures are there.
    var frameSize = size
    var swiftFill: ((CGColor) -> CGImage?)?
    if let placed, let swiftFrame = placed.size {
      frameSize = swiftFrame
      swiftFill = { color in
        Raster.draw(size: swiftFrame, scale: scale, appearance: appearance) {
          guard let ctx = NSGraphicsContext.current?.cgContext else { return }
          ctx.translateBy(x: 0, y: swiftFrame.height)
          ctx.scaleBy(x: 1, y: -1)
          // Its cut-outs taken out (photo.fill's sun, terminal.fill's >_, a slash's gap).
          SymbolOutlines.fill(placed, in: ctx, color: color)
        }
      }
      // A multi-layer symbol: AppKit's image at the frame's top left where its glyph lines up with SwiftUI's (within two
      // levels of the outline filled), as SwiftUI's picture of it is AppKit's there (a test Mac: circle.circle,
      // arrow.down.circle and ellipsis at 16 pt exact); else the outline filled (ellipsis at 13 pt: AppKit's sits
      // elsewhere in its box, 204 levels off).
      if placed.layers > 1, let symbolFill = appKitFill(symbol, in: swiftFrame, scale: scale, appearance: appearance, outline: placed) {
        swiftFill = symbolFill
      }
      if let filled = cgInk(resolved).flatMap({ swiftFill?($0) }) { cg = filled }
    }
    // Not a shape: the glyph in the ink made opaque, for the layer's opacity (a see-through ink only; an opaque one is
    // `image` already).
    var opaque: CGImage? = nil
    if outline == nil, system != nil, SymbolOutlines.route == .pdfpath, resolved.alphaComponent < 1 {
      if let swiftFill {
        opaque = cgInk(resolved.withAlphaComponent(1)).flatMap { swiftFill($0) }
      } else {
        opaque = Raster.draw(size: size, scale: scale, appearance: appearance) {
          Tint.draw(symbol, in: CGRect(origin: .zero, size: size), color: resolved.withAlphaComponent(1))
        }
      }
    }
    let rendered = Rendered(image: cg, size: frameSize, scale: scale, outline: outline, ink: ink, opaqueImage: opaque,
                            inkAlpha: resolved.alphaComponent, pictureBox: placed?.box)
    cache[key] = rendered
    return rendered
  }
}

/// The app's E2E click targets and UI anchors (UIAnchors.swift's registry, which the specs and Help's guides read): a
/// view registers under its id.
@MainActor
enum ViewAnchors {
  /// Tags `view` under `id` while it's in a window, for E2E tests only (under `--e2e`, not a perf run's
  /// `--e2e-frames=off`).
  ///
  /// A view tagged again from the same place with another id drops the id it had from there: a reused row (a divider
  /// shown for another one, a send button that became Stop) no longer reports its old id. Ids it got from other places
  /// stay (a view can carry two), and so do ids from the same place in the same run-loop turn (a loop giving one view
  /// several ids).
  ///
  /// An id Help's guides may point at (`UIAnchors.catalogue`): tagged under one, the view is tagged in every build, as
  /// `anchor` does.
  ///
  /// A setup button keeps the id in every build as its `focusKey`: a list made again gives the focus to the new view
  /// with the same id.
  static func tag(_ view: NSView, _ id: String, fileID: StaticString = #fileID, line: UInt = #line) {
    (view as? SetupButton)?.focusKey = id
    guard isAnchor(id) ? UIAnchors.enabled : UIAnchors.underE2E else { return }
    place(view, id, site: "\(fileID):\(line)")
  }

  /// The catalogue's ids and its patterns' fixed parts, read once.
  private static let catalogued: (ids: Set<String>, prefixes: [String]) = {
    let entries = UIAnchors.catalogue
    return (Set(entries.filter { !$0.isPattern }.map(\.id)), entries.filter(\.isPattern).map(\.prefix))
  }()

  /// `settings.<key>` for a Settings row titled `title` (`UIAnchors.settingPlaces`' label, or an AI feature's switch
  /// that syncs, `when: feature.syncs`). "Search from any app" carries its keys in its title ("… with ⌥Space"). A row
  /// with no setting of its own that Settings' search jumps to (Default browser, Site Search, App icon, Folders…) is
  /// `preferences.find.<id>`, by the same titles.
  static func settingAnchor(forRowTitle title: String) -> String? {
    if let key = settingTitles[title] { return "settings.\(key)" }
    if title.hasPrefix("Search from anywhere") { return "settings.search-from-any-app" }
    return SettingsSearch.rowAnchor(forTitle: title).map { "preferences.find.\($0)" }
  }

  private static let settingTitles: [String: String] = {
    var byTitle: [String: String] = [:]
    for (key, place) in UIAnchors.settingPlaces where place.category != nil { byTitle[place.label] = key }
    for feature in AIFeature.synced { byTitle[feature.title] = feature.settingKey }
    return byTitle
  }()

  /// `id` is one Help's guides may point at (`UIAnchors.Entry.matches`).
  static func isAnchor(_ id: String) -> Bool {
    catalogued.ids.contains(id) || catalogued.prefixes.contains { id.hasPrefix($0) && id.count > $0.count }
  }

  /// Tags `view` under `id` in every build (`.uiAnchor`: what Help's guides may point at, `UIAnchors.catalogue`); none with
  /// `--ui-anchors=off`. Ids, reuse and places as `tag`'s.
  static func anchor(_ view: NSView, _ id: String, fileID: StaticString = #fileID, line: UInt = #line) {
    guard UIAnchors.enabled else { return }
    place(view, id, site: "\(fileID):\(line)")
  }

  /// `anchor` only while `shown` (`.uiAnchor(_:when:)`: a row's buttons, on the row in front or under the pointer), so a
  /// long list doesn't carry a probe per row; not shown, this place's probe goes.
  static func anchor(_ view: NSView, _ id: String, when shown: Bool, fileID: StaticString = #fileID, line: UInt = #line) {
    let site = "\(fileID):\(line)"
    guard UIAnchors.enabled, shown else {
      for case let probe as Probe in view.subviews where probe.site == site { probe.removeFromSuperview() }
      return
    }
    place(view, id, site: site)
  }

  private static func place(_ view: NSView, _ id: String, site: String) {
    let now = turn
    var has = false
    for case let probe as Probe in view.subviews {
      if probe.id == id {
        has = true
        if probe.site == site { probe.turn = now }
      } else if probe.site == site, probe.turn != now {
        probe.removeFromSuperview()
      }
    }
    // Tagging again under the same id keeps one probe.
    if has { return }
    let probe = Probe(id: id, site: site, turn: now)
    probe.frame = view.bounds
    probe.autoresizingMask = [.width, .height]
    view.addSubview(probe)
  }

  /// Takes every tag off `view` (what it marked isn't shown any more).
  static func untag(_ view: NSView) {
    for probe in view.subviews where probe is Probe { probe.removeFromSuperview() }
  }

  /// Takes the tag `id` off `view`, keeping its others (a row's button that is also a Help anchor).
  static func untag(_ view: NSView, id: String) {
    for case let probe as Probe in view.subviews where probe.id == id { probe.removeFromSuperview() }
  }

  /// The run-loop turn tags are made in: it moves on once the turn that tagged ends.
  private static var currentTurn = 0
  private static var turnEnding = false
  private static var turn: Int {
    if !turnEnding {
      turnEnding = true
      DispatchQueue.main.async {
        currentTurn += 1
        turnEnding = false
      }
    }
    return currentTurn
  }

  private final class Probe: NSView {
    let id: String
    /// Where it was tagged from and in which turn (`tag`).
    let site: String
    var turn: Int
    init(id: String, site: String, turn: Int) {
      self.id = id
      self.site = site
      self.turn = turn
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    nonisolated(unsafe) private var sizeObserver: NSObjectProtocol?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { UIAnchors.register(self, id: id) } else { UIAnchors.unregister(self, id: id) }
    }

    /// Its view's whole bounds, always: an NSScrollView tiles its own subviews and never resizes others by their
    /// autoresizing mask, so a probe on one (the Workspaces sheet's strip, a Settings page's `preferences.<page>.list`)
    /// stayed as wide as the view was when tagged, or zero, and was never found.
    override func viewDidMoveToSuperview() {
      super.viewDidMoveToSuperview()
      if let sizeObserver { NotificationCenter.default.removeObserver(sizeObserver) }
      sizeObserver = nil
      guard let host = superview else { return }
      frame = host.bounds
      host.postsFrameChangedNotifications = true
      sizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host,
                                                            queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let host = self.superview, self.frame != host.bounds else { return }
          self.frame = host.bounds
        }
      }
    }

    deinit {
      if let sizeObserver { NotificationCenter.default.removeObserver(sizeObserver) }
    }
  }
}

extension NSImage {
  /// An SF Symbol by name, else one of Dew's own symbols (`DewSymbol`, DewCore's catalog: the diagonal pin), for code that
  /// takes a symbol's name and draws it itself (menus, Settings' shortcut rows, `IconGlyph`).
  static func symbol(named name: String) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? DewImage.nsImage(named: name)
  }
}
