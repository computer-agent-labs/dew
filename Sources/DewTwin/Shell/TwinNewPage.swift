import AppKit
import CoreImage
import DewCore
import IOSurface

/// A new page's backdrop in its card (NewPageBackgroundView.swift's `NewPageBackgroundView` + `NewPageBackdropView`, on
/// Core Animation): today's dithered picture where its look has one (`look.picture`, `BackdropArt`: the 4 daily
/// backgrounds and 8 Custom presets), filling the space it reaches (aspect fill, centred) and scaled without smoothing
/// so its dots stay crisp; else today's gradient (`NewPageLook`), 33 samples along its ray so it mixes in sRGB like CSS, linear along
/// its angle or radial in its ellipse, the last colour carrying on past the end. Drawn by RenderBox as today's `Canvas`
/// fill is (`TwinSwiftUIGradient`), so its bytes, dither included, are today's; Core Graphics only where RenderBox can't
/// be reached. While it shows, the palette takes its
/// colours from it (`apply(wallpaper:)`, and `showsWallpaper` while any backdrop is counted shown); it's looked at again every minute, so one left on screen past
/// midnight moves on to the next day's. An incognito new page is `TwinIncognitoNewPage`'s.
///
/// Frosted (`NewPageFrost`, main b09137479: a Dew Agent chat's tab, where the picture's dots fought the words over it): the
/// picture blurred to its soft colours (28 pt, its edges normalised to keep the picture's colour: SwiftUI's `opaque` blur), under a
/// veil toward the window's appearance (white at 55 % in light, black at 50 % in dark). SwiftUI's radius 28 spreads like
/// a Gaussian of 26.5 pt's deviation (`frostBlurSigma`, fitted to today's captures), mixed in sRGB's encoded values as
/// Core Animation mixes them. A still picture, so it's blurred once per size (Core Image in sRGB, at a quarter of the screen's scale:
/// nothing finer survives the blur) and shown stretched smooth; a gradient has nothing a 28 pt blur changes, so it only
/// takes the veil.
///
/// Three ways to draw the gradient, picked by the twin's render flag (`DEW_TWIN_RENDER`, `TwinRenderPath`): `public`
/// (the default: the twin's own Metal shader doing RenderBox's arithmetic, public API only, the same bytes),
/// `renderbox` (a test arm) and `cg` (Core Graphics, 1-2 levels off).
/// Bounded cache of rendered `.public` Metal gradient surfaces (`IOSurface`, max 2 entries) shared across `TwinNewPage`
/// instances so repeated `⌘T` opens hit a cached `IOSurface` (0.05 ms) instead of blocking the main thread on
/// `MTLCommandBuffer.waitUntilCompleted()`. Exact same Metal bytes. Kept at file scope (outside `@MainActor`) so
/// background prewarm completions store directly without hopping isolation.
private struct TwinNewPageGradientCacheKey: Equatable, Sendable {
  var look: NewPageBackdrop.Look
  var pointWidthBits: UInt64
  var pointHeightBits: UInt64
  var width: Int
  var height: Int
  var scaleBits: UInt64
  var reachBits: UInt64
  var space: String

  init(look: NewPageBackdrop.Look, size: CGSize, pixels: (width: Int, height: Int), scale: CGFloat, reach: CGFloat) {
    self.look = look
    pointWidthBits = Double(size.width).bitPattern
    pointHeightBits = Double(size.height).bitPattern
    width = pixels.width
    height = pixels.height
    scaleBits = Double(scale).bitPattern
    reachBits = Double(reach).bitPattern
    space = TwinGradientMetal.surfaceSpace as String
  }
}

private final class TwinNewPageGradientCache: @unchecked Sendable {
  private final class Inflight: @unchecked Sendable {
    let key: TwinNewPageGradientCacheKey
    let group = DispatchGroup()
    var surface: IOSurface?
    init(key: TwinNewPageGradientCacheKey) { self.key = key }
  }

  static let shared = TwinNewPageGradientCache()
  private let lock = NSLock()
  private var entries: [(key: TwinNewPageGradientCacheKey, surface: IOSurface)] = []
  private var inflight: [Inflight] = []

  /// Returns a cached surface, awaiting an in-flight prewarm for the exact same key and reading its result directly
  /// so cache eviction between completion and wake never forces a second render.
  func surface(for key: TwinNewPageGradientCacheKey) -> IOSurface? {
    lock.lock()
    if let hit = entries.first(where: { $0.key == key })?.surface {
      lock.unlock()
      return hit
    }
    let pending = inflight.first(where: { $0.key == key })
    lock.unlock()
    if let pending {
      pending.group.wait()
      return pending.surface
    }
    return nil
  }

  func store(_ surface: IOSurface, for key: TwinNewPageGradientCacheKey) {
    lock.lock()
    defer { lock.unlock() }
    entries.removeAll { $0.key == key }
    entries.append((key, surface))
    if entries.count > 2 { entries.removeFirst(entries.count - 2) }
  }

  func beginPrewarm(_ key: TwinNewPageGradientCacheKey) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if entries.contains(where: { $0.key == key }) || inflight.contains(where: { $0.key == key }) { return false }
    let job = Inflight(key: key)
    job.group.enter()
    inflight.append(job)
    return true
  }

  func endPrewarm(_ key: TwinNewPageGradientCacheKey, surface: IOSurface?) {
    lock.lock()
    var finished: [Inflight] = []
    inflight.removeAll { job in
      if job.key == key {
        job.surface = surface
        finished.append(job)
        return true
      }
      return false
    }
    if let surface {
      entries.removeAll { $0.key == key }
      entries.append((key, surface))
      if entries.count > 2 { entries.removeFirst(entries.count - 2) }
    }
    lock.unlock()
    for job in finished { job.group.leave() }
  }
}

@MainActor
final class TwinNewPage: NSView {
  private let app: AppState
  /// The gradient: today's `Canvas` fill through RenderBox (`TwinSwiftUIGradient`, byte for byte, its dither tile
  /// anchored at this layer's origin as today's is at the Canvas's), or a picture Core Graphics draws when RenderBox
  /// can't be reached (1-2 levels off all over: no dither).
  private let gradient: CALayer = TwinGradientPath.chosen == .renderbox ? TwinSwiftUIGradient.layer() ?? TwinStillLayer() : TwinStillLayer()
  private var drawsWithRenderBox: Bool { !(gradient is TwinStillLayer) }
  /// Today's Canvas bytes: through RenderBox, or the public route's own shader.
  private var drawsTodaysBytes: Bool { drawsWithRenderBox || TwinGradientPath.chosen == .public }
  /// The dithered picture (`look.picture`), over the gradient's layer while the look has one: nearest-neighbour both ways
  /// (`.interpolation(.none)`), aspect fill in the box the backdrop reaches, its edges on device pixels (`filledFrame`).
  private let picture = TwinStillLayer()
  /// The frost's veil (`NewPageFrost`), over the picture or gradient while `frosted`.
  private let veil = TwinStillLayer()
  /// Under frosted glass (`NewPageBackgroundView(frosted:)`): a Dew Agent chat's tab.
  var frosted = false {
    didSet {
      guard frosted != oldValue else { return }
      drawn = nil
      needsLayout = true
      // A view reused for a page of the other kind (`NewPageBackgroundView`'s `onChange(of: frosted)`): counted again by
      // kind, and its colours reported again.
      if shown, countedFrosted != frosted {
        countedFrosted = frosted
        app.palette.backdropChangedKind(frosted: frosted)
        report(NewPageLook.look(app.palette))
      }
    }
  }
  /// The kind it was counted as while shown (`Palette.backdropAppeared(frosted:)`), so it leaves as the kind it came.
  private var countedFrosted = false
  /// What the picture was drawn for: drawn again only when one of these changes.
  private var drawn: (look: NewPageBackdrop.Look, size: CGSize, scale: CGFloat, reach: CGFloat)?

  /// Bounded cache of frosted wallpaper images (max 2 entries) shared across `TwinNewPage` instances so reopening an
  /// Dew Agent new-page tab skips a full `CIContext.createCGImage` Gaussian blur pass when art, box, scale and colour space match.
  private struct FrostCacheEntry {
    let art: CGImage
    let boxWidthBits: UInt64
    let boxHeightBits: UInt64
    let width: Int
    let height: Int
    let scaleBits: UInt64
    let space: String
    let image: CGImage

    func matches(art: CGImage, boxWidthBits: UInt64, boxHeightBits: UInt64, width: Int, height: Int,
                 scaleBits: UInt64, space: String) -> Bool {
      self.art === art && self.boxWidthBits == boxWidthBits && self.boxHeightBits == boxHeightBits
        && self.width == width && self.height == height && self.scaleBits == scaleBits && self.space == space
    }
  }
  private static var frostImageCache: [FrostCacheEntry] = []

  /// Pre-renders the `.public` Metal gradient surface for `look` at `size` off the main thread so the first `⌘T` hits
  /// `TwinNewPageGradientCache` instead of stalling on synchronous Metal render+wait.
  static func prewarm(look: NewPageBackdrop.Look, size: CGSize, scale: CGFloat, reach: CGFloat) {
    guard !TwinGradientPath.timesDraws, TwinGradientPath.chosen == .public, look.art == nil,
          size.width > 0, size.height > 0, scale > 0 else { return }
    let pixels = (width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)))
    guard pixels.width > 0, pixels.height > 0 else { return }
    let key = TwinNewPageGradientCacheKey(look: look, size: size, pixels: pixels, scale: scale, reach: reach)
    guard TwinNewPageGradientCache.shared.beginPrewarm(key) else { return }
    var fill = Self.fill(look, in: CGSize(width: size.width, height: size.height + reach))
    fill.origin = CGPoint(x: 0, y: -reach)
    let immutableFill = fill
    DispatchQueue.global(qos: .userInitiated).async {
      let out = TwinGradientMetal.render(immutableFill, pixels: pixels, scale: scale)
      TwinNewPageGradientCache.shared.endPrewarm(key, surface: out?.surface)
    }
  }
  /// The frosted picture's contexts (`frostedPicture`), one per window colour space, each working in that space's own
  /// encoded values, not Core Image's default linear light: SwiftUI's `.blur` (Core Animation's) mixes the encoded values
  /// of the window's backing, so a light cloud spreads less into a dark sky. Blurred in linear light, a dark picture came
  /// out about 3-4 levels lighter all over (3.9M px a capture).
  private static var frostContexts: [String: CIContext] = [:]

  private static func frostContext(_ space: CGColorSpace) -> CIContext {
    let key = space.name.map { $0 as String } ?? "\(space)"
    if let known = frostContexts[key] { return known }
    let context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
    frostContexts[key] = context
    return context
  }
  /// The frost's blur, in points (`NewPageFrost.blurRadius`), and the veil's share (`NewPageFrost.veilOpacity`): both
  /// `NewPageBackdrop.Frost`'s, which the palette's frosted colour takes too.
  static let frostBlurRadius: CGFloat = NewPageBackdrop.Frost.blurRadius
  /// The Gaussian's standard deviation that spreads as SwiftUI's blur of `frostBlurRadius` does, in points. Core
  /// Animation's blur isn't an exact Gaussian: fitted to today's captures (macOS 27, 2x, the clouds light and dark), its
  /// 28 spreads like a 26.5 pt deviation (53 px; at 28 the twin's clouds came out about 1 % flatter).
  static let frostBlurSigma: CGFloat = 26.5
  static func frostVeilOpacity(dark: Bool) -> CGFloat { CGFloat(NewPageBackdrop.Frost.veilOpacity(dark: dark)) }
  /// What it draws: read when it appears, on a theme change and each minute, never in layout or drawing (port rule 1).
  private var look: NewPageBackdrop.Look
  private var timer: Timer?
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    look = NewPageLook.look(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    gradient.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "contentsScale": NSNull()]
    if TwinGradientPath.chosen == .public {
      // As SwiftUI's drawing layer (and the RenderBox one, 13756541e): never opaque, its picture pinned top-left. An
      // opaque layer is composited differently into a wide-gamut screen (1-level flips at 2x on a P3 display).
      gradient.isOpaque = false
      gradient.contentsGravity = .topLeft
      TwinGradientMetal.warmUp()
    } else if !drawsWithRenderBox {
      gradient.contentsGravity = .resize
    }
    layer?.addSublayer(gradient)
    picture.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
    picture.contentsGravity = .resize
    picture.magnificationFilter = .nearest
    picture.minificationFilter = .nearest
    picture.masksToBounds = true
    picture.isHidden = true
    layer?.addSublayer(picture)
    veil.isHidden = true
    layer?.addSublayer(veil)
    setAccessibilityIdentifier("content.newPageBackground")
    E2EViewFramesTwin.tag(self, "content.newPageBackground")
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.app.palette.setting
      _ = self.app.palette.systemIsDark
      _ = self.app.palette.customTheme
    }, changed: { [weak self] _ in self?.refresh() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Shown (`onAppear`) or gone (`onDisappear`): the palette's wallpaper follows. Gone also when its card leaves the window
  /// or is hidden above it (the side card's new page while a split closes): it only heard its own `isHidden` and
  /// `removeFromSuperview`, so the wallpaper look stayed on and every page after it showed the light Magic look.
  private var shown = false

  private func updateShown() {
    let visible = window != nil && !isHiddenOrHasHiddenAncestor
    guard visible != shown else { return }
    shown = visible
    if visible { appeared() } else { disappeared() }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateShown()
  }

  override func viewDidHide() {
    super.viewDidHide()
    updateShown()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    updateShown()
  }

  override var isHidden: Bool {
    didSet { if isHidden != oldValue { updateShown() } }
  }

  override func removeFromSuperview() {
    if shown {
      shown = false
      disappeared()
    }
    super.removeFromSuperview()
  }

  /// What a New Page appearing writes to the palette (`NewPageBackgroundView.onAppear`: its look's wallpaper colours, then
  /// `showsWallpaper`). Also ahead of it, from the page card's update (`TwinPageCard.updatePage`), so the palette changes in
  /// the update flush and not in the root's layout. A colour already fed in changes nothing (`Palette.recompute` compares
  /// its inputs), and `showsWallpaper` is set only when off, so writing again as it appears wakes no reader.
  /// - Returns: whether it turned `showsWallpaper` on.
  @discardableResult
  static func writePalette(_ app: AppState) -> Bool {
    let look = NewPageLook.look(app.palette)
    let turnedOn = !app.palette.showsWallpaper
    app.palette.apply(wallpaper: look.wallpaperColors, showsWallpaper: true)
    return turnedOn
  }

  private func appeared() {
    look = NewPageLook.look(app.palette)
    if frosted { app.palette.frostVeilDark = ColorMath.isDark(effectiveAppearance) }
    Self.writePalette(app)
    // Counted (`Palette.backdropAppeared`, main 5cf3d3a35): two backdrops can show at once (a Dew Agent chat's tab and the
    // one replacing it, a page beside another), and one going away mustn't turn the wallpaper off under the other. By
    // kind: a plain one on screen keeps the frame on the picture's raw colours.
    countedFrosted = frosted
    app.palette.backdropAppeared(frosted: frosted)
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
    needsLayout = true
  }

  private func disappeared() {
    timer?.invalidate()
    timer = nil
    // `NewPageBackgroundView.onDisappear`'s `backdropDisappeared`: off only when no other backdrop still shows.
    app.palette.backdropDisappeared(frosted: countedFrosted)
  }

  private func refresh() {
    guard window != nil, !isHidden else { return }
    let look = NewPageLook.look(app.palette)
    guard look != self.look else { return }
    self.look = look
    report(look)
    needsLayout = true
  }

  /// Its picture's colours to the palette, and for a frosted one the veil's appearance (`NewPageBackgroundView.report`).
  private func report(_ look: NewPageBackdrop.Look) {
    if frosted { app.palette.frostVeilDark = ColorMath.isDark(effectiveAppearance) }
    app.palette.apply(wallpaper: look.wallpaperColors)
  }

  /// The picture's box: the card's, reaching up to the window's top as the backdrop does (`reachUp`).
  private func pictureBox(_ size: CGSize) -> CGRect {
    CGRect(x: 0, y: -reachUp, width: size.width, height: size.height + reachUp)
  }

  /// The picture layer's frame: the frost's blurred picture fills the box; the dithered one lands where today's image
  /// does (`filledFrame`).
  private func pictureFrame(_ size: CGSize) -> CGRect {
    let box = pictureBox(size)
    guard !frosted, let art = look.picture?.image else { return box }
    return Self.filledFrame(width: art.width, height: art.height, in: box, scale: window?.backingScaleFactor ?? 2)
  }

  /// The corner the card's clip has, and the frame, moved with the card (`TwinLayerMotion`).
  func place(_ frame: CGRect, cornerRadius: CGFloat, animation: Animation?) {
    layer?.cornerRadius = cornerRadius
    TwinLayerMotion.set(self, frame: frame, animation: animation)
    TwinLayerMotion.set(gradient, frame: CGRect(origin: .zero, size: frame.size), animation: animation)
    if !picture.isHidden { TwinLayerMotion.set(picture, frame: pictureFrame(frame.size), animation: animation) }
    TwinLayerMotion.set(veil, frame: CGRect(origin: .zero, size: frame.size), animation: animation)
    draw(in: frame.size)
  }

  override func layout() {
    super.layout()
    draw(in: bounds.size)
    // The frost's veil, toward the window's appearance (`NewPageFrost`'s colorScheme), over the whole backdrop.
    veil.isHidden = !frosted
    if veil.frame.size == .zero { veil.frame = bounds }
    if frosted {
      let dark = ColorMath.isDark(effectiveAppearance)
      veil.backgroundColor = (dark ? NSColor.black : NSColor.white).withAlphaComponent(Self.frostVeilOpacity(dark: dark)).cgColor
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    guard frosted else { return }
    needsLayout = true
    // The veil's appearance, for the palette's frosted colour (`NewPageBackgroundView`'s `onChange(of: colorScheme)`).
    if shown { app.palette.frostVeilDark = ColorMath.isDark(effectiveAppearance) }
  }

  /// The window's colour space, the frost's blur is mixed in (`frostedPicture`); sRGB before it has a window.
  private var frostSpace: CGColorSpace {
    window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  }

  /// A new screen's colour space (or scale): the frosted picture is blurred again in it.
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    guard frosted else { return }
    drawn = nil
    needsLayout = true
  }

  /// `art` as the picture layer draws it in `box` (aspect fill, centred, no smoothing), blurred by the frost's radius with
  /// its edges kept (normalised: they don't fade toward clear), at `scale` / 4. Blurred and handed back
  /// in `space`, the window's: today's picture is matched into the window's colour space before its blur, and the result
  /// rounded once; an sRGB picture blurred, rounded, then matched by Core Animation came out about half a level darker.
  private static func frostedPicture(_ art: CGImage, box: CGSize, scale: CGFloat, space window: CGColorSpace) -> CGImage? {
    let work = max(0.5, scale / 4)
    let width = Int((box.width * work).rounded(.up)), height = Int((box.height * work).rounded(.up))
    let spaceKey = window.name.map { $0 as String } ?? "\(window)"
    let scaleBits = Double(scale).bitPattern
    let boxWidthBits = Double(box.width).bitPattern
    let boxHeightBits = Double(box.height).bitPattern
    if let hit = frostImageCache.first(where: {
      $0.matches(art: art, boxWidthBits: boxWidthBits, boxHeightBits: boxHeightBits, width: width, height: height,
                 scaleBits: scaleBits, space: spaceKey)
    })?.image {
      return hit
    }
    guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let fill = max(CGFloat(width) / CGFloat(art.width), CGFloat(height) / CGFloat(art.height))
    let drawn = CGSize(width: CGFloat(art.width) * fill, height: CGFloat(art.height) * fill)
    context.interpolationQuality = .none
    context.draw(art, in: CGRect(x: (CGFloat(width) - drawn.width) / 2, y: (CGFloat(height) - drawn.height) / 2,
                                 width: drawn.width, height: drawn.height))
    guard let still = context.makeImage() else { return nil }
    let extent = CGRect(x: 0, y: 0, width: width, height: height)
    // Normalised at the edges, as Core Animation's blur is under SwiftUI's `opaque`: nothing outside the box, and each
    // point divided by the share of the blur that fell inside it (premultiplied, then unpremultiplied, then opaque), so
    // an edge keeps the picture's colour without the edge's dots weighing as if repeated beyond it (a clamp darkened
    // today's light clouds near the right and top edges by up to 6 levels).
    let blurred = CIImage(cgImage: still).applyingGaussianBlur(sigma: Double(frostBlurSigma * work)).cropped(to: extent)
      .unpremultiplyingAlpha().settingAlphaOne(in: extent)
    guard let image = frostContext(window).createCGImage(blurred, from: extent, format: .RGBA8, colorSpace: window) else { return nil }
    frostImageCache.removeAll {
      $0.matches(art: art, boxWidthBits: boxWidthBits, boxHeightBits: boxHeightBits, width: width, height: height,
                 scaleBits: scaleBits, space: spaceKey)
    }
    frostImageCache.append(FrostCacheEntry(art: art, boxWidthBits: boxWidthBits, boxHeightBits: boxHeightBits, width: width,
                                           height: height, scaleBits: scaleBits, space: spaceKey, image: image))
    if frostImageCache.count > 2 { frostImageCache.removeFirst(frostImageCache.count - 2) }
    return image
  }

  /// Where today's `.resizable().aspectRatio(contentMode: .fill)` image lands in `box`: the picture scaled to cover it
  /// (the larger of the two ratios), centred, then each edge put on the nearest device pixel, as SwiftUI places every
  /// frame, and the picture stretched to that rounded frame. So the axis that overflows by under a pixel is squashed a
  /// hair (a 1016 × 671 pt card: 3.6286 px a dot across, 3.6270 down). Core Animation's aspect fill kept both ratios
  /// equal, its picture 0.9 px narrower, and its dots' columns fell on other pixels than today's every 10-30 px (
  /// ~100k px a light capture of the update-ready card).
  static func filledFrame(width: Int, height: Int, in box: CGRect, scale: CGFloat) -> CGRect {
    guard width > 0, height > 0, box.width > 0, box.height > 0, scale > 0 else { return box }
    let fill = max(box.width / CGFloat(width), box.height / CGFloat(height))
    let size = CGSize(width: CGFloat(width) * fill, height: CGFloat(height) * fill)
    let pixel = { (v: CGFloat) in (v * scale).rounded() / scale }
    let minX = pixel(box.midX - size.width / 2), maxX = pixel(box.midX + size.width / 2)
    let minY = pixel(box.midY - size.height / 2), maxY = pixel(box.midY + size.height / 2)
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  private func draw(in size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    let look = self.look
    let scale = window?.backingScaleFactor ?? 2
    let reach = drawsTodaysBytes ? reachUp : 0
    if let drawn, drawn.look == look, drawn.size == size, drawn.scale == scale, drawn.reach == reach { return }
    if let art = look.picture {
      // Today's `Image(decorative:).resizable().interpolation(.none).aspectRatio(contentMode: .fill)` in the backdrop's
      // GeometryReader, which reaches up past the card as the gradient's Canvas does (clipped to the card).
      gradient.contents = nil
      let box = pictureBox(size)
      if frosted, let frost = Self.frostedPicture(art.image, box: box.size, scale: scale, space: frostSpace) {
        picture.contents = frost
        picture.contentsGravity = .resize
        picture.magnificationFilter = .linear
        picture.minificationFilter = .linear
        picture.frame = box
      } else {
        picture.contents = art.image
        picture.contentsGravity = .resize
        picture.magnificationFilter = .nearest
        picture.minificationFilter = .nearest
        picture.frame = Self.filledFrame(width: art.image.width, height: art.image.height, in: box, scale: scale)
      }
      picture.contentsScale = scale
      picture.isHidden = false
      drawn = (look, size, scale, reach)
      return
    }
    picture.isHidden = true
    picture.contents = nil
#if DEW_E2E
    E2EBackdropPath.current = drawsWithRenderBox ? "RenderBox" : TwinSwiftUIGradient.pathName
#endif
    if drawsWithRenderBox {
      gradient.contentsScale = scale
      // Today's `NewPageBackgroundView` ignores the safe area: its Canvas reaches up past the card to the window's top
      // (through the title bar's safe area) and is clipped to the card, so its gradient is laid out over that taller box
      // and drawn moved up by `reach` (seen in RenderBox: the display list's (0, -9) under a card 9 pt down).
      var fill = Self.fill(look, in: CGSize(width: size.width, height: size.height + reach))
      fill.origin = CGPoint(x: 0, y: -reach)
      TwinSwiftUIGradient.set(fill, on: gradient)
      drawn = (look, size, scale, reach)
      return
    }
    if TwinGradientPath.chosen == .public {
      let pixels = (width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)))
      let useCache = !TwinGradientPath.timesDraws
      let cacheKey = TwinNewPageGradientCacheKey(look: look, size: size, pixels: pixels, scale: scale, reach: reach)
      if useCache, let cached = TwinNewPageGradientCache.shared.surface(for: cacheKey) {
        gradient.contents = cached
        gradient.contentsScale = scale
        drawn = (look, size, scale, reach)
        return
      }
      var fill = Self.fill(look, in: CGSize(width: size.width, height: size.height + reach))
      fill.origin = CGPoint(x: 0, y: -reach)
      TwinGradientPath.draw(pixels) {
        if let out = TwinGradientMetal.render(fill, pixels: pixels, scale: scale) {
          if useCache { TwinNewPageGradientCache.shared.store(out.surface, for: cacheKey) }
          gradient.contents = out.surface
          return "metal"
        }
        // A shape the GPU route doesn't port (a rotated or tiny rect): the CPU, about 1 pixel in 100,000 off by 1.
        gradient.contents = TwinPublicGradient.image(fill, pixels: pixels, scale: scale)
        return "cpu"
      }
      gradient.contentsScale = scale
      drawn = (look, size, scale, reach)
      return
    }
    let pixels = (width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)))
    // Without RenderBox: drawn at half-float precision in extended sRGB, then rounded once into 8-bit sRGB, the nearest
    // Core Graphics gets (68 % of pixels 1 level off, max 2: today's has RenderBox's dither). Never a float picture on
    // the layer itself (Core Animation dithers those its own way).
    guard let space = CGColorSpace(name: CGColorSpace.sRGB), let wide = CGColorSpace(name: CGColorSpace.extendedSRGB),
          let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 16, bytesPerRow: 0, space: wide,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                    | CGBitmapInfo.byteOrder16Little.rawValue) else { return }
    // Top-left origin in points, as the Canvas draws.
    context.translateBy(x: 0, y: CGFloat(pixels.height))
    context.scaleBy(x: scale, y: -scale)
    // `NewPageBackdropView.gradient`'s 33 samples over the ray, mixed in sRGB.
    let count = 33
    let colors = (0..<count).map { index -> CGColor in
      let c = look.color(at: Double(index) / Double(count - 1))
      return CGColor(colorSpace: space, components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), CGFloat(c.a)]) ?? CGColor(gray: 0, alpha: 1)
    }
    let locations = (0..<count).map { CGFloat($0) / CGFloat(count - 1) }
    guard let cg = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) else { return }
    let past: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    switch look.shape {
    case .linear(let degrees):
      let (ray, length) = NewPageBackdrop.Look.ray(degrees: degrees, in: size)
      let half = CGVector(dx: ray.dx * length / 2, dy: ray.dy * length / 2)
      let center = CGPoint(x: size.width / 2, y: size.height / 2)
      context.drawLinearGradient(cg, start: CGPoint(x: center.x - half.dx, y: center.y - half.dy),
                                 end: CGPoint(x: center.x + half.dx, y: center.y + half.dy), options: past)
    case let .radial(center, radii):
      // A circle of radius rx squashed to the ellipse, as the Canvas draws it.
      let rx = radii.width * size.width, ry = radii.height * size.height
      guard rx > 0, ry > 0 else { return }
      context.translateBy(x: center.x * size.width, y: center.y * size.height)
      context.scaleBy(x: 1, y: ry / rx)
      context.drawRadialGradient(cg, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: rx, options: past)
    }
    guard let float = context.makeImage(),
          let eight = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    eight.draw(float, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
    guard let image = eight.makeImage() else { return }
    gradient.contents = image
    gradient.contentsScale = scale
    drawn = (look, size, scale, 0)
  }

  /// How far today's Canvas reaches above this view: up to the window's top, within the title bar's height (the safe
  /// area SwiftUI's `ignoresSafeArea` extends it into); 0 outside a window.
  private var reachUp: CGFloat {
    guard let window, let content = window.contentView else { return 0 }
    let rect = content.convert(bounds, from: self)
    let gap = content.isFlipped ? rect.minY : content.bounds.height - rect.maxY
    // `contentLayoutRect` is in the window's own space (y up), as the content view's bounds are under a full-size one.
    let titleBar = content.bounds.height - window.contentLayoutRect.maxY
    return max(0, min(gap, titleBar)).rounded()
  }

  /// `NewPageBackdropView`'s fill for `look` in a `size` box, as its `Canvas` records it: 33 samples over the ray, mixed in
  /// sRGB; linear between the ray's ends across the box, or radial: a circle of radius rx squashed to the ellipse by the
  /// drawing's transform, filling the box's rect in the squashed space.
  static func fill(_ look: NewPageBackdrop.Look, in size: CGSize) -> TwinSwiftUIGradient.Fill {
    let count = 33
    let stops = (0..<count).map { index -> TwinSwiftUIGradient.Stop in
      let t = Double(index) / Double(count - 1), c = look.color(at: t)
      return .init(location: t, r: c.r, g: c.g, b: c.b, a: c.a)
    }
    switch look.shape {
    case .linear(let degrees):
      let (ray, length) = NewPageBackdrop.Look.ray(degrees: degrees, in: size)
      let half = CGVector(dx: ray.dx * length / 2, dy: ray.dy * length / 2)
      let center = CGPoint(x: size.width / 2, y: size.height / 2)
      return .init(rect: CGRect(origin: .zero, size: size),
                   shading: .axial(start: CGPoint(x: center.x - half.dx, y: center.y - half.dy), end: CGPoint(x: center.x + half.dx, y: center.y + half.dy)),
                   stops: stops)
    case let .radial(center, radii):
      let rx = radii.width * size.width, ry = radii.height * size.height
      guard rx > 0, ry > 0 else { return .init(rect: .zero, shading: .radial(center: .zero, startRadius: 0, endRadius: 0), stops: []) }
      let cover = CGRect(x: -center.x * size.width, y: -center.y * size.height * rx / ry, width: size.width, height: size.height * rx / ry)
      return .init(rect: cover, transform: CGAffineTransform(translationX: center.x * size.width, y: center.y * size.height).scaledBy(x: 1, y: ry / rx),
                   shading: .radial(center: .zero, startRadius: 0, endRadius: rx), stops: stops)
    }
  }
}

