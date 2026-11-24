import AppKit
import Accelerate
import CoreImage
import DewCore
import QuartzCore

/// The page cards' levitation shadow (Surfaces.swift's `CardLevitationShadow`, on Core Animation): a soft lift below each
/// card and a faint contact edge all around it, black, stronger on a dark frame. The same design: the blurred shapes are
/// drawn once per radius, appearance and scale for a card just big enough for both corners (the slice), and each card's
/// layer stretches it between the corners (eight pieces: four corners, four edges), so a card that resizes or slides is
/// never blurred again. Each card's cut-out is baked into its pieces; a mask cutting out every card is put on only while
/// one card's shadow can fall on its neighbour (split screen), and there only while the cards move: once they have
/// settled, every card's cut-out is baked into each piece's own picture and the mask comes off.
///
/// The numbers are today's (`lift`: 7 % light / 22 % dark, blur 6, 3 down; `contact`: 4 % / 14 %, blur 1.5, 0.5 down).
/// The blur is Core Image's Gaussian with SwiftUI's radius as its sigma; checked against today's pixels.
@MainActor
final class TwinCardShadow: NSView {
  struct Card: Equatable {
    var rect: CGRect
    var cornerRadius: CGFloat
    var coverRadius: CGFloat
  }

  struct Layer: Hashable {
    var lightOpacity: Double
    var darkOpacity: Double
    var blur: CGFloat
    var y: CGFloat
  }

  /// The shadow's layers: the cards' levitation, or a floating glass panel's (LiquidGlass.swift's `GlassPanelShadow`:
  /// 11 % light / 32 % dark, blur 16, 3 down; 7 % / 30 %, blur 1.5, 0.5 down; outside the panel only).
  struct Style: Hashable {
    var layers: [Layer]
    /// Today's layers are chained `.shadow`s on the filled shape (`GlassPanelShadow`'s `.shadow(…).shadow(…)`), not side
    /// by side as `Cast`'s ZStack: each shadow is cast by everything before it, the shape and the shadows already on it,
    /// so the contact shadow also darkens the soft one (about 1.3 × it past the edge). Measured on macOS 27 at 2x:
    /// side by side, the ⌘K panel's shadow was 5-9 levels lighter than today's next to its edge.
    var stacked = false
    /// How far past a card its shadow reaches: an offset plus three blur radii.
    var reach: CGFloat { (layers.map { $0.y + 3 * $0.blur }.max() ?? 0).rounded(.up) }
    func cornerExtent(cornerRadius: CGFloat) -> CGFloat { cornerRadius + reach }

    static let levitation = Style(layers: [Layer(lightOpacity: 0.07, darkOpacity: 0.22, blur: 6, y: 3),
                                           Layer(lightOpacity: 0.04, darkOpacity: 0.14, blur: 1.5, y: 0.5)])
    /// The floating sidebar panel's (LiquidGlass.swift's `FloatingSidebarShadow`): 14 % light / 35 % dark, blur 18, 4
    /// down; 8 % / 30 %, blur 2, 1 down. Chained there too (`.shadow(…).shadow(…)`), so stacked: measured on macOS 27 at
    /// 2x (dark captures), today's shadow on the page next to the panel is 1.21-1.33 × the twin's side
    /// by side one, the stacked model's 1 + 0.3 × (1 − s).
    static let floatingSidebar = Style(layers: [Layer(lightOpacity: 0.14, darkOpacity: 0.35, blur: 18, y: 4),
                                                Layer(lightOpacity: 0.08, darkOpacity: 0.3, blur: 2, y: 1)], stacked: true)
    static let glassPanel = Style(layers: glassPanelLayers, stacked: true)
    /// The sign-in card's glass and its app picture, which the first-launch intro reveals: `glassPanel` with its layers
    /// side by side, as before (the intro's look doesn't change in a sweep). The setup's app picture is
    /// `glassPanel`.
    static let glassPanelIntro = Style(layers: glassPanelLayers)
    private static let glassPanelLayers = [Layer(lightOpacity: 0.11, darkOpacity: 0.32, blur: 16, y: 3),
                                           Layer(lightOpacity: 0.07, darkOpacity: 0.3, blur: 1.5, y: 0.5)]
  }

  let style: Style
  private var reach: CGFloat { style.reach }

  /// Each card's eight pieces: its four corners at their own size, its four edges stretched along it, outside the card.
  private var pieceLayers: [[CALayer]] = []
  /// The cards' corner pieces (the only ones that reach into a card), under today's cut (`showCut`) while no card's shadow
  /// reaches another.
  private let cornerHolder = TwinStillLayer()
  /// Today's cut (`CardLevitationShadow`'s `maskedOutside`): an opaque layer composited `CISourceOutCompositing` over one
  /// cover per card (`showCut`).
  private let cutMask = TwinStillLayer()
  private let cutRest = TwinStillLayer()
  private var cutCovers: [CALayer] = []
  private let maskLayer = TwinStillShapeLayer()
  private var cards: [Card] = []

  /// What the pieces were last laid out for: a `show` of the same changes nothing.
  private struct Shown: Equatable {
    var cards: [Card]
    var cutouts: [Card] = []
    var dark: Bool
    var scale: CGFloat
    var size: CGSize
  }
  private var shown: Shown?
  /// The mask's path is where the cards are now (it's kept while the pieces carry the cut themselves, so the next motion
  /// starts the mask from there).
  private var maskPathCurrent = false
  /// When the last motion of a piece or the mask ends (media time).
  private var motionEnds: CFTimeInterval = 0
  private var settleGeneration = 0
  /// How long the cards stay put before the cut is baked (a split drag's pauses, a live resize's steps keep the mask).
  private static let settleQuiet: Double = 0.2
  /// `DEW_TWIN_SHADOW_TIMING=1`: a measuring switch. Each bake prints its main-thread time and size to
  /// stderr as `twin.shadow.bake ms=… px=… cards=…`, and each new slice `twin.shadow.slice ms=… px=… route=…`.
  private static let bakeTiming = ProcessInfo.processInfo.environment["DEW_TWIN_SHADOW_TIMING"] == "1"

  init(style: Style = .levitation) {
    self.style = style
    super.init(frame: .zero)
    wantsLayer = true
    maskLayer.fillRule = .evenOdd
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The cards casting the shadow, in this view's coordinates; `animation` moves them on the shell's curve.
  ///
  /// Each card's own cut-out (its cover shape) is baked into its pieces, and the pieces never cover the card past its
  /// corners: nothing is masked while one card shows, and the page's frames never reach a layer of this view. Only where
  /// a card's shadow can fall on another card (split screen: the gap is narrower than the shadow's reach) does one mask
  /// cut every card out, as it did for every window, and only while the cards move: `settleQuiet` after the last motion
  /// each piece carries that cut in a picture of its own and the mask comes off (`settle`).
  ///
  /// `gated`: whether "Enable animations" off makes the move instant (`TwinLayerMotion`'s rule). A shadow following a raw
  /// `withAnimation` of today's (the command bar's Tab press) passes false, so it keeps moving with its card.
  ///
  /// `cutouts`: cards that cut the shadow out but cast none here (`CardLevitationShadow`'s `cutouts`: theirs is drawn in
  /// another layer, the sliding side card's in its own host, `SideCardHostView`).
  func show(_ newCards: [Card], cutouts newCutouts: [Card] = [], animation: Animation?, gated: Bool = true) {
    let cards = newCards.filter { $0.cornerRadius > 0 }
    let cutouts = newCutouts.filter { $0.cornerRadius > 0 }
    self.cards = cards
    guard let layer else { return }
    let dark = ColorMath.isDark(effectiveAppearance)
    let scale = window?.backingScaleFactor ?? 2
    // Nothing new: every set below would change nothing (a motion under way goes on), and baked pieces stay baked.
    let now = Shown(cards: cards, cutouts: cutouts, dark: dark, scale: scale, size: bounds.size)
    guard now != shown else { return }
    shown = now
    if cornerHolder.superlayer !== layer { layer.addSublayer(cornerHolder) }
    cornerHolder.frame = layer.bounds
    while pieceLayers.count < cards.count {
      let pieces = (0..<8).map { index -> CALayer in
        let piece = TwinStillLayer()
        piece.actions = ["contents": NSNull()]
        (index < 4 ? cornerHolder : layer).addSublayer(piece)
        return piece
      }
      pieceLayers.append(pieces)
    }
    while pieceLayers.count > cards.count { pieceLayers.removeLast().forEach { $0.removeFromSuperlayer() } }
    let reach = self.reach
    // A card's shadow reaching another card: the one mask, cutting every card out.
    let all = cards + cutouts
    let overlaps = cards.indices.contains { i in
      all.indices.contains { j in i != j && cards[i].rect.insetBy(dx: -reach, dy: -reach).intersects(all[j].rect) }
    }
    // The cards' own shadow, no card near another: the corner pieces are today's uncut slice under today's cut, on the
    // GPU (`showCut`).
    let ownCut = style == .levitation && !overlaps
    var cutCards: [Card] = []
    for (layers, card) in zip(pieceLayers, cards) {
      guard let slice = Self.slice(style, cornerRadius: card.cornerRadius, coverRadius: card.coverRadius, dark: dark, scale: scale),
            card.rect.width >= 2 * slice.extent, card.rect.height >= 2 * slice.extent else {
        // A card smaller than two corners (a Lazy Search with one or two rows: 107 pt for the 128 the slices need) had no
        // shadow at all: its whole shadow drawn at its own size, on the first piece.
        layers.forEach { $0.isHidden = true }
        if let whole = Self.whole(style, size: card.rect.size, cornerRadius: card.cornerRadius, coverRadius: card.coverRadius, dark: dark,
                                  scale: scale), let piece = layers.first {
          piece.isHidden = false
          piece.contents = whole.image
          piece.contentsScale = scale
          TwinLayerMotion.set(piece, frame: card.rect.insetBy(dx: -whole.reach, dy: -whole.reach), animation: animation, gated: gated)
        }
        continue
      }
      let frames = Self.pieceFrames(card.rect, reach: slice.reach, cap: slice.reach + slice.extent)
      for (index, piece) in layers.enumerated() {
        piece.isHidden = false
        if ownCut, index < 4 {
          piece.contents = slice.uncut[index]
        } else {
          piece.contents = slice.pieces[index]
        }
        piece.contentsScale = scale
        TwinLayerMotion.set(piece, frame: frames[index], animation: animation, gated: gated)
      }
      if ownCut { cutCards.append(card) }
    }
    showCut(ownCut ? cutCards : nil, reach: reach, animation: animation, gated: gated)
    guard overlaps else {
      settleGeneration &+= 1
      settleTask?.cancel()
      settleTask = nil
      maskPathCurrent = false
      if layer.mask != nil { layer.mask = nil }
      return
    }
    let path = CGMutablePath()
    path.addRect(bounds.insetBy(dx: -reach, dy: -reach))
    for card in all {
      path.addPath(TwinShapes.roundedRect(card.rect, radius: card.coverRadius))
    }
    // Put on now. Its path moves with the cards from where they were when it was on, or the pieces carried the cut (it was
    // kept there); otherwise it's out of date and takes where the cards are going, at once.
    let attached = layer.mask === maskLayer
    if !attached { layer.mask = maskLayer }
    TwinLayerMotion.set(maskLayer, path: path, animation: attached || maskPathCurrent ? animation : nil, gated: gated)
    maskPathCurrent = true
    if let animation, !gated || AnimationPolicy.app.enabled {
      motionEnds = max(motionEnds, CACurrentMediaTime() + animation.duration)
    }
    scheduleSettle()
  }

  /// Today's cut over the corner pieces (`CardLevitationShadow`'s `maskedOutside`: an opaque rectangle with each card's
  /// cover shape taken out, `.destinationOut` in a compositing group, as the shadow's one mask): `cornerHolder`'s mask is an
  /// opaque layer composited `CISourceOutCompositing` over a cover per card, a layer in Core Animation's own corner
  /// (SwiftUI's `RoundedRectangle` fill is that layer byte for byte), moving with its card. Nil: no cut
  /// here (the pieces carry it, or the view's own mask does). Measured (1x, macOS 26.6.2): today's cut pixels
  /// exactly, radius 10 and 11, light, frame and dark grounds, every alpha, a card the window's size; the same cut put on
  /// each corner piece by a mask of its own was 1-3 levels off on 11-16 px a corner, and the slice cut in Core Graphics
  /// (`cut`) 1 level on 8-98 px.
  private func showCut(_ cards: [Card]?, reach: CGFloat, animation: Animation?, gated: Bool) {
    guard let cards else {
      if cornerHolder.mask != nil { cornerHolder.mask = nil }
      return
    }
    if cutRest.superlayer == nil {
      cutRest.backgroundColor = CGColor(gray: 0, alpha: 1)
      cutRest.compositingFilter = CIFilter(name: "CISourceOutCompositing")
      cutMask.addSublayer(cutRest)
    }
    // The mask reaches past the view by the shadow's reach, as today's (`Rectangle().padding(-reach)`).
    cutMask.frame = cornerHolder.bounds.insetBy(dx: -reach, dy: -reach)
    cutRest.frame = cutMask.bounds
    // A cover made now (or a mask coming back on) takes its card's place at once; one already there moves with its card.
    let moving = cornerHolder.mask === cutMask ? cutCovers.count : 0
    while cutCovers.count < cards.count {
      let cover = TwinStillLayer()
      cover.backgroundColor = CGColor(gray: 0, alpha: 1)
      cover.cornerCurve = WindowCorners.layerCurve
      cutMask.insertSublayer(cover, below: cutRest)
      cutCovers.append(cover)
    }
    for (k, cover) in cutCovers.enumerated() {
      cover.isHidden = k >= cards.count
      guard k < cards.count else { continue }
      cover.cornerRadius = cards[k].coverRadius
      TwinLayerMotion.set(cover, frame: cards[k].rect.offsetBy(dx: reach, dy: reach), animation: k < moving ? animation : nil, gated: gated)
    }
    if cornerHolder.mask !== cutMask { cornerHolder.mask = cutMask }
  }

  /// Bakes the cut once the cards have stood still for `settleQuiet` after their last motion (a later change starts over).
  private var settleTask: Task<Void, Never>?

  private func scheduleSettle() {
    settleGeneration &+= 1
    let generation = settleGeneration
    let wait = max(0, motionEnds - CACurrentMediaTime()) + Self.settleQuiet
    // One sleeper at a time: a split drag changes the cards every frame.
    settleTask?.cancel()
    settleTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(wait))
      guard !Task.isCancelled, let self, self.settleGeneration == generation else { return }
      self.settleTask = nil
      self.settle()
    }
  }

  /// The cards are at rest in split screen: each piece gets its own picture with every card's cover cut out, exactly what
  /// the mask cut from it, and the mask comes off, so the running pages' frames no longer pay its offscreen pass. In one
  /// transaction with no actions: the same pixels before and after. The next change gives the pieces their slices again
  /// and puts the mask back, moving from here.
  private func settle() {
    guard let layer, layer.mask === maskLayer, let shown else { return }
    // Still moving (a motion that began later, a live resize): later.
    if inLiveResize || CACurrentMediaTime() < motionEnds {
      scheduleSettle()
      return
    }
    // Every picture or none: a piece that can't be made keeps the mask on.
    let started = Self.bakeTiming ? CACurrentMediaTime() : 0
    guard let pictures = bakedPieces(shown) else { return }
    if Self.bakeTiming {
      let pixels = pictures.joined().reduce(0) { $0 + $1.width * $1.height }
      let line = String(format: "twin.shadow.bake ms=%.3f px=%d cards=%d\n", (CACurrentMediaTime() - started) * 1000, pixels, pictures.count)
      FileHandle.standardError.write(Data(line.utf8))
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (layers, images) in zip(pieceLayers, pictures) where images.count == layers.count {
      for (piece, image) in zip(layers, images) { piece.contents = image }
    }
    layer.mask = nil
    CATransaction.commit()
  }

  /// Each card's eight pieces with every card's cover shape cut out (the mask's even-odd cut: one minus the covers'
  /// antialiased coverage), as `show` laid them out; an empty list for a card whose pieces are hidden.
  private func bakedPieces(_ shown: Shown) -> [[CGImage]]? {
    let covers = (shown.cards + shown.cutouts).map { (rect: $0.rect, path: TwinShapes.roundedRect($0.rect, radius: $0.coverRadius)) }
    var result: [[CGImage]] = []
    for card in shown.cards {
      guard let slice = Self.slice(style, cornerRadius: card.cornerRadius, coverRadius: card.coverRadius, dark: shown.dark,
                                   scale: shown.scale),
            card.rect.width >= 2 * slice.extent, card.rect.height >= 2 * slice.extent else {
        result.append([])
        continue
      }
      let frames = Self.pieceFrames(card.rect, reach: slice.reach, cap: slice.reach + slice.extent)
      var images: [CGImage] = []
      for (index, frame) in frames.enumerated() {
        guard let image = Self.cut(slice, piece: index, frame: frame, covers: covers, scale: shown.scale) else { return nil }
        images.append(image)
      }
      result.append(images)
    }
    return result
  }

  /// One piece as its layer shows it, with the covers cut out. Its pixels: a corner's are the slice's, 1:1; an edge's are
  /// stretched along the card as the layer stretches its slice (linear, edge pixels extended), to its frame's length in
  /// whole pixels. The covers are filled in the piece's own pixels, in this view's (top-down) points.
  ///
  /// The work is the piece's size only where it must be: a corner is copied, and an edge whose slice
  /// is the same all along it (`Slice.uniform`, every slice the cards use) is its slice's one row or column repeated, which
  /// is exactly what the stretch gives there; the cut is worked out only in the pixels the covers can reach. An edge that
  /// isn't uniform is stretched pixel by pixel (`stretched`). The same bytes either way.
  static func cut(_ slice: Slice, piece index: Int, frame: CGRect, covers: [(rect: CGRect, path: CGPath)],
                  scale: CGFloat) -> CGImage? {
    guard frame.width > 0, frame.height > 0 else { return slice.pieces[index] }
    let source = slice.rects[index]
    let sx = Int(source.minX), sy = Int(source.minY), sw = Int(source.width)
    let width = index == 4 || index == 5 ? max(1, Int((frame.width * scale).rounded())) : sw
    let height = index == 6 || index == 7 ? max(1, Int((frame.height * scale).rounded())) : Int(source.height)
    let count = width * height
    // The covers over this piece (one pixel's antialiasing past them included).
    let near = covers.filter { $0.rect.insetBy(dx: -1, dy: -1).intersects(frame) }
    var cover = [UInt8](repeating: 0, count: count)
    if !near.isEmpty {
      let drawn = cover.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        // Rows top-down (the slice's), in this view's points: the frame's top left at the first pixel.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / frame.width, y: -CGFloat(height) / frame.height)
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for item in near { context.addPath(item.path) }
        context.fillPath(using: .evenOdd)  // as the live mask's even-odd cut
        return true
      }
      guard drawn else { return nil }
    }
    guard slice.uniform[index] else {
      return stretched(slice, piece: index, width: width, height: height, cover: cover)
    }
    // Each cover's rect in the piece's pixels, two pixels wider each way: its fill and antialiasing lie inside.
    let toX = CGFloat(width) / frame.width, toY = CGFloat(height) / frame.height
    let boxes = near.compactMap { item -> (x: Range<Int>, y: Range<Int>)? in
      let x0 = max(0, Int(((item.rect.minX - frame.minX) * toX).rounded(.down)) - 2)
      let x1 = min(width, Int(((item.rect.maxX - frame.minX) * toX).rounded(.up)) + 2)
      let y0 = max(0, Int(((item.rect.minY - frame.minY) * toY).rounded(.down)) - 2)
      let y1 = min(height, Int(((item.rect.maxY - frame.minY) * toY).rounded(.up)) + 2)
      return x0 < x1 && y0 < y1 ? (x0..<x1, y0..<y1) : nil
    }
    let pixels = slice.pixels
    return slice.alpha.withUnsafeBufferPointer { alpha in
      // The slice's alpha at a piece pixel: a corner's own; an edge's row (top, bottom) or column (left, right), the same
      // all along it, so exactly the stretch's value.
      func base(_ x: Int, _ y: Int) -> UInt8 {
        switch index {
        case 4, 5: alpha[(sy + y) * pixels + sx]
        case 6, 7: alpha[sy * pixels + sx + x]
        default: alpha[(sy + y) * pixels + sx + x]
        }
      }
      return blackImage(width: width, height: height) { rgba in
        switch index {
        case 4, 5:
          for y in 0..<height {
            let row = rgba.baseAddress! + y * width
            row.update(repeating: Self.black(alpha[(sy + y) * pixels + sx]), count: width)
          }
        case 6, 7:
          for x in 0..<width { rgba[x] = Self.black(alpha[sy * pixels + sx + x]) }
          for y in 1..<max(1, height) { (rgba.baseAddress! + y * width).update(from: rgba.baseAddress!, count: width) }
        default:
          for y in 0..<height {
            for x in 0..<width { rgba[y * width + x] = Self.black(alpha[(sy + y) * pixels + sx + x]) }
          }
        }
        // The cut, as `stretched` makes it: alpha × (1 − cover), from the slice's value (two boxes may share pixels).
        for box in boxes {
          for y in box.y {
            for x in box.x {
              let i = y * width + x
              let c = cover[i]
              guard c != 0 else { continue }
              rgba[i] = Self.black(UInt8(max(0, min(255, (Float(base(x, y)) * (1 - Float(c) / 255)).rounded()))))
            }
          }
        }
      }
    }
  }

  /// An edge whose slice changes along it, stretched pixel by pixel (the layer's linear stretch, edge pixels extended), the
  /// covers cut out.
  private static func stretched(_ slice: Slice, piece index: Int, width: Int, height: Int, cover: [UInt8]) -> CGImage? {
    let source = slice.rects[index]
    let sx = Int(source.minX), sy = Int(source.minY), sw = Int(source.width), sh = Int(source.height)
    let count = width * height
    // Output pixel `i` of `to` over `from` source pixels: the two it reads and how far between them.
    func position(_ i: Int, _ to: Int, _ from: Int) -> (Int, Int, Float) {
      guard to != from else { return (i, i, 0) }
      let p = min(max((Float(i) + 0.5) * Float(from) / Float(to) - 0.5, 0), Float(from - 1))
      let low = Int(p.rounded(.down))
      return (low, min(low + 1, from - 1), p - Float(low))
    }
    let xs = (0..<width).map { position($0, width, sw) }
    var alpha = [Float](repeating: 0, count: count)
    for y in 0..<height {
      let (y0, y1, ty) = position(y, height, sh)
      let row0 = (sy + y0) * slice.pixels + sx, row1 = (sy + y1) * slice.pixels + sx
      for x in 0..<width {
        let (x0, x1, tx) = xs[x]
        let a0 = Float(slice.alpha[row0 + x0]), a1 = Float(slice.alpha[row0 + x1])
        let b0 = Float(slice.alpha[row1 + x0]), b1 = Float(slice.alpha[row1 + x1])
        let top = a0 + (a1 - a0) * tx, bottom = b0 + (b1 - b0) * tx
        alpha[y * width + x] = top + (bottom - top) * ty
      }
    }
    return blackImage(width: width, height: height) { rgba in
      for i in 0..<count {
        rgba[i] = black(UInt8(max(0, min(255, (alpha[i] * (1 - Float(cover[i]) / 255)).rounded()))))
      }
    }
  }

  /// The eight pieces' frames around `rect`, in the order of `Slice.pieces`: corners top left, top right, bottom left,
  /// bottom right (each `cap` square, reaching `cap − reach` into the card), then the edges top, bottom, left, right
  /// (`reach` thick, outside the card, between the corners).
  static func pieceFrames(_ rect: CGRect, reach: CGFloat, cap: CGFloat) -> [CGRect] {
    let outer = rect.insetBy(dx: -reach, dy: -reach)
    let between = CGSize(width: max(0, outer.width - 2 * cap), height: max(0, outer.height - 2 * cap))
    return [
      CGRect(x: outer.minX, y: outer.minY, width: cap, height: cap),
      CGRect(x: outer.maxX - cap, y: outer.minY, width: cap, height: cap),
      CGRect(x: outer.minX, y: outer.maxY - cap, width: cap, height: cap),
      CGRect(x: outer.maxX - cap, y: outer.maxY - cap, width: cap, height: cap),
      CGRect(x: outer.minX + cap, y: outer.minY, width: between.width, height: reach),
      CGRect(x: outer.minX + cap, y: outer.maxY - reach, width: between.width, height: reach),
      CGRect(x: outer.minX, y: outer.minY + cap, width: reach, height: between.height),
      CGRect(x: outer.maxX - reach, y: outer.minY + cap, width: reach, height: between.height),
    ]
  }

  /// Scales and fades the shadow with its card's own transition (SwiftUI's `.scale(…, anchor:)` and `.opacity` on a card
  /// whose shadow is its modifier: the shadow grows and shrinks with it). `point`: the scale's anchor in this view's
  /// (top-down) coordinates, the card's anchor point there. Inserting: from `scale` and clear to full size and opaque.
  func transition(scale: CGFloat, about point: CGPoint, inserting: Bool, animation: Animation, gated: Bool = true) {
    guard let layer else { return }
    let dx = point.x - layer.bounds.width * layer.anchorPoint.x
    let dy = point.y - layer.bounds.height * layer.anchorPoint.y
    var small = CATransform3DMakeTranslation(dx, dy, 0)
    small = CATransform3DScale(small, scale, scale, 1)
    small = CATransform3DTranslate(small, -dx, -dy, 0)
    if inserting {
      // A reused shadow may still be running its last card's leaving fade and shrink, and its presentation is that
      // card's last frame: both are stopped, and the new card's comes in from `scale` and clear explicitly (
      // it didn't scale in at all, or from the old anchor, part-visible).
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      TwinLayerMotion.stop(layer, "opacity")
      layer.removeAnimation(forKey: "twin.transform")
      layer.opacity = 0
      layer.transform = small
      CATransaction.commit()
      TwinLayerMotion.set(layer, "opacity", to: 1, animation: animation, gated: gated)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.transform = CATransform3DIdentity
      CATransaction.commit()
      if !gated || AnimationPolicy.app.enabled, let grow = animation.caAnimation(keyPath: "transform") as? CABasicAnimation {
        grow.fromValue = NSValue(caTransform3D: small)
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        TwinLayerMotion.startsShown(grow)
        layer.add(grow, forKey: "twin.transform")
      }
    } else {
      TwinLayerMotion.set(layer, "opacity", to: 0, animation: animation, gated: gated)
      TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: small), animation: animation, gated: gated)
    }
  }

  /// Back to full size and opaque at once (before the shadow is shown for another card).
  func resetTransition() {
    guard let layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: "twin.transform")
    TwinLayerMotion.stop(layer, "opacity")
    layer.opacity = 1
    layer.transform = CATransform3DIdentity
    CATransaction.commit()
  }

  // MARK: The slice

  private struct SliceKey: Hashable {
    var style: Style
    var cornerRadius: CGFloat
    var coverRadius: CGFloat
    var dark: Bool
    var scale: CGFloat
  }

  /// A card's shadow, cut into its eight pieces (`pieceFrames`' order), and how far its corners reach into the card.
  struct Slice {
    var pieces: [CGImage]
    /// The corner pieces before the cover is cut out (today's slice as it is), for `showCut`; the edges' are `pieces`'.
    var uncut: [CGImage]
    var extent: CGFloat
    /// The style's reach in whole pixels.
    var reach: CGFloat
    /// The whole slice's alpha (top-down rows, `pixels` square) and each piece's pixels in it (`pieces`' order): what a
    /// baked piece is made from.
    var alpha: [UInt8]
    var pixels: Int
    var rects: [CGRect]
    /// For each piece, whether it's the same all along the card (true for the corners, which aren't stretched): an edge
    /// whose every row (top, bottom) or column (left, right) is one value, so its stretch is that value repeated.
    var uniform: [Bool]
  }

  private static var slices: [SliceKey: Slice] = [:]

  private struct WholeKey: Hashable {
    var slice: SliceKey
    var width: Int
    var height: Int
  }
  private static var wholes: [WholeKey: (image: CGImage, reach: CGFloat)] = [:]

  /// A card's whole shadow at its own size, for a card too small to slice: the same layers, blur and cut-out as `slice`,
  /// on a square plane (the blur's) of the card's longer side, cropped to the card plus `reach` all round.
  static func whole(_ style: Style, size: CGSize, cornerRadius: CGFloat, coverRadius: CGFloat, dark: Bool,
                    scale: CGFloat) -> (image: CGImage, reach: CGFloat)? {
    guard scale > 0, size.width > 0, size.height > 0 else { return nil }
    let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
    let key = WholeKey(slice: SliceKey(style: style, cornerRadius: cornerRadius, coverRadius: coverRadius, dark: dark, scale: scale),
                       width: w, height: h)
    if let made = wholes[key] { return made }
    let reach = (style.reach * scale).rounded(.up) / scale
    let r = Int((reach * scale).rounded())
    let pixels = max(w, h) + 2 * r
    let count = pixels * pixels
    let side = CGFloat(pixels) / scale
    let cardW = CGFloat(w) / scale, cardH = CGFloat(h) / scale
    // The card at the plane's top left, `reach` in (Core Graphics' origin is at the bottom: its y from there).
    let cardY = side - reach - cardH
    func coverage(_ path: CGPath, alpha: Double) -> [Float]? {
      var mask = [UInt8](repeating: 0, count: count)
      let drawn = mask.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        context.scaleBy(x: scale, y: scale)
        context.setAlpha(alpha)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(path)
        context.fillPath()
        return true
      }
      return drawn ? mask.map { Float($0) / 255 } : nil
    }
    guard var total = layersCoverage(style, dark: dark, scale: scale, pixels: pixels, shape: { down, alpha in
      coverage(TwinShapes.roundedRect(CGRect(x: reach, y: cardY - down, width: cardW, height: cardH), radius: cornerRadius), alpha: alpha)
    }) else { return nil }
    guard let cover = coverage(TwinShapes.roundedRect(CGRect(x: reach, y: cardY, width: cardW, height: cardH), radius: coverRadius), alpha: 1)
    else { return nil }
    for i in 0..<count { total[i] *= 1 - cover[i] }
    let alpha = total.map { UInt8(max(0, min(255, ($0 * 255).rounded()))) }
    guard let image = blackImage(alpha: alpha, width: pixels, height: pixels)?
      .cropping(to: CGRect(x: 0, y: 0, width: w + 2 * r, height: h + 2 * r)) else { return nil }
    wholes[key] = (image, reach)
    return (image, reach)
  }

  /// The blurred shapes of a card just big enough for both corners, with `reach` around it (today's `Cast`), with the
  /// card's cover shape cut out (what the mask did), cut into its corners and edges. Blurred on the CPU by Accelerate, a
  /// true Gaussian with SwiftUI's radius as its sigma and the edges extended (Core Image's `clampedToExtent`), in the
  /// slice's own sRGB values as Core Image's sRGB working space did. Core Image was the first thing in the launch to use
  /// it, so the window's first layout paid its setup: 73 to 81 ms (the launch lines' `twin.shell.cardShadow`); a
  /// 240-pixel slice takes Accelerate well under a millisecond.
  ///
  /// The corners reach the corner's extent into the card, and at least the cover's corner (a continuous corner runs
  /// 1.53 radii along each edge), in whole pixels so the pieces cut cleanly; the 2 pt between them is the stretched edge.
  static func slice(_ style: Style, cornerRadius: CGFloat, coverRadius: CGFloat, dark: Bool, scale: CGFloat) -> Slice? {
    let key = SliceKey(style: style, cornerRadius: cornerRadius, coverRadius: coverRadius, dark: dark, scale: scale)
    if let slice = slices[key] { return slice }
    guard scale > 0 else { return nil }
    let started = bakeTiming ? CACurrentMediaTime() : 0
    defer {
      if bakeTiming, let made = slices[key] {
        let line = String(format: "twin.shadow.slice ms=%.3f px=%d route=%@\n", (CACurrentMediaTime() - started) * 1000, made.pixels * made.pixels,
                          style == .levitation ? TwinRenderPath.chosen.rawValue : "own")
        FileHandle.standardError.write(Data(line.utf8))
      }
    }
    let reach = (style.reach * scale).rounded(.up) / scale
    let extent = (max(style.cornerExtent(cornerRadius: cornerRadius), 1.52866483 * coverRadius) * scale).rounded(.up) / scale
    let inner = 2 * extent + 2
    let side = inner + 2 * reach
    let pixels = Int((side * scale).rounded())
    guard pixels > 0 else { return nil }
    let count = pixels * pixels
    // An alpha mask of `path`, at `alpha`.
    func coverage(_ path: CGPath, alpha: Double) -> [Float]? {
      var mask = [UInt8](repeating: 0, count: count)
      let drawn = mask.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        context.scaleBy(x: scale, y: scale)
        context.setAlpha(alpha)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(path)
        context.fillPath()
        return true
      }
      return drawn ? mask.map { Float($0) / 255 } : nil
    }
    // The layers' coverage, composited: each over the ones before it (`a + below × (1 − a)`), all black. The cards' own
    // style is today's `ImageRenderer` slice drawn by RenderBox (`TwinRenderBoxShadow`, exact: today's bytes on every Mac),
    // when today's slice is this one (the same canvas: its corners reach the corner's extent); `DEW_TWIN_RENDER=public`
    // (the default) draws it with the twin's Metal port of RenderBox's blur (`TwinBlurMetal`); otherwise, and for the
    // other styles (today's are live `.shadow`s) or with `DEW_TWIN_RENDER=cg`, the twin's own Gaussian.
    var total = [Float](repeating: 0, count: count)
    if let picture = renderBoxSlice(style, cornerRadius: cornerRadius, dark: dark, scale: scale, side: side, inner: inner, reach: reach,
                                    extent: extent), picture.width == pixels, picture.height == pixels {
      for i in 0..<count { total[i] = Float(picture.alpha[i]) / 255 }
    } else {
      // The card's shape moved down (Core Graphics' origin is at the bottom: "down" is −y).
      guard let layers = layersCoverage(style, dark: dark, scale: scale, pixels: pixels, shape: { down, alpha in
        coverage(TwinShapes.roundedRect(CGRect(x: reach, y: reach - down, width: inner, height: inner), radius: cornerRadius), alpha: alpha)
      }) else { return nil }
      total = layers
    }
    // The cut-out: nothing under the card's cover shape, its edge antialiased as the mask's was.
    guard let cover = coverage(TwinShapes.roundedRect(CGRect(x: reach, y: reach, width: inner, height: inner), radius: coverRadius), alpha: 1)
    else { return nil }
    let whole = total.map { UInt8(max(0, min(255, ($0 * 255).rounded()))) }
    for i in 0..<count { total[i] *= 1 - cover[i] }
    let alpha = total.map { UInt8(max(0, min(255, ($0 * 255).rounded()))) }
    guard let image = blackImage(alpha: alpha, width: pixels, height: pixels),
          let uncutImage = blackImage(alpha: whole, width: pixels, height: pixels) else { return nil }
    // The pieces, in the image's pixels (top-down rows, as it shows).
    let r = Int((reach * scale).rounded())
    let c = Int(((reach + extent) * scale).rounded())
    let mid = pixels - 2 * c
    guard mid > 0 else { return nil }
    let rects = [
      CGRect(x: 0, y: 0, width: c, height: c),
      CGRect(x: pixels - c, y: 0, width: c, height: c),
      CGRect(x: 0, y: pixels - c, width: c, height: c),
      CGRect(x: pixels - c, y: pixels - c, width: c, height: c),
      CGRect(x: c, y: 0, width: mid, height: r),
      CGRect(x: c, y: pixels - r, width: mid, height: r),
      CGRect(x: 0, y: c, width: r, height: mid),
      CGRect(x: pixels - r, y: c, width: r, height: mid),
    ]
    let pieces = rects.compactMap { image.cropping(to: $0) }
    let uncut = rects.prefix(4).compactMap { uncutImage.cropping(to: $0) }
    guard pieces.count == rects.count, uncut.count == 4 else { return nil }
    let uniform = rects.indices.map { index -> Bool in
      let x0 = Int(rects[index].minX), y0 = Int(rects[index].minY), w = Int(rects[index].width), h = Int(rects[index].height)
      switch index {
      case 4, 5: return (y0..<y0 + h).allSatisfy { y in (x0..<x0 + w).allSatisfy { alpha[y * pixels + $0] == alpha[y * pixels + x0] } }
      case 6, 7: return (x0..<x0 + w).allSatisfy { x in (y0..<y0 + h).allSatisfy { alpha[$0 * pixels + x] == alpha[y0 * pixels + x] } }
      default: return true
      }
    }
    let slice = Slice(pieces: pieces, uncut: uncut, extent: extent, reach: reach, alpha: alpha, pixels: pixels, rects: rects, uniform: uniform)
    slices[key] = slice
    return slice
  }

  /// Makes the cards' slices for the main screen's scale, light and dark, off the main thread (RenderBox's first picture
  /// is slow): the radius is the cards' at the OS's default window corner, as `WindowCorners` falls back to.
  static func warmUpSlices() {
    let windowRadius: CGFloat
    if #available(macOS 26, *) { windowRadius = 16 } else { windowRadius = 10 }
    let cornerRadius = ShellGeometry.cardCornerRadius(windowCornerRadius: windowRadius)
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    let style = Style.levitation
    let reach = (style.reach * scale).rounded(.up) / scale
    let extent = (max(style.cornerExtent(cornerRadius: cornerRadius), 1.52866483 * cornerRadius) * scale).rounded(.up) / scale
    guard reach == style.reach, extent == style.cornerExtent(cornerRadius: cornerRadius) else { return }
    let inner = 2 * extent + 2, side = inner + 2 * reach
    TwinRenderBoxShadow.warmUp([false, true].map { dark in
      TwinRenderBoxShadow.Request(canvas: CGSize(width: side, height: side), card: CGRect(x: reach, y: reach, width: inner, height: inner),
                                  cornerRadius: cornerRadius, continuous: WindowCorners.layerCurve == .continuous,
                                  layers: style.layers.map { .init(alpha: dark ? $0.darkOpacity : $0.lightOpacity, blur: $0.blur, y: $0.y) },
                                  scale: scale)
    })
  }

  /// Today's slice for the cards' levitation shadow, by RenderBox: `CardLevitationShadow.slice` pads a frame of
  /// `2 × cornerExtent + 2` by the reach and draws `Cast` (both layers, the corner in the window's style) through
  /// `ImageRenderer`. Nil for another style, a slice whose canvas isn't today's, or when RenderBox can't (the caller
  /// blurs on its own).
  private static func renderBoxSlice(_ style: Style, cornerRadius: CGFloat, dark: Bool, scale: CGFloat, side: CGFloat, inner: CGFloat,
                                     reach: CGFloat, extent: CGFloat) -> (alpha: [UInt8], width: Int, height: Int)? {
    guard style == .levitation, reach == style.reach, extent == style.cornerExtent(cornerRadius: cornerRadius) else { return nil }
    return TwinRenderBoxShadow.alpha(canvas: CGSize(width: side, height: side), card: CGRect(x: reach, y: reach, width: inner, height: inner),
                                     cornerRadius: cornerRadius, continuous: WindowCorners.layerCurve == .continuous,
                                     layers: style.layers.map { .init(alpha: dark ? $0.darkOpacity : $0.lightOpacity, blur: $0.blur, y: $0.y) },
                                     scale: scale)
  }

  /// Premultiplied black in sRGB: only the alpha byte carries anything.
  private static func blackImage(alpha: [UInt8], width: Int, height: Int) -> CGImage? {
    var rgba = [UInt8](repeating: 0, count: alpha.count * 4)
    for i in 0..<alpha.count { rgba[i * 4 + 3] = alpha[i] }
    return rgba.withUnsafeMutableBytes { bytes in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      return context.makeImage()
    }
  }

  /// A pixel of `blackImage`'s bytes as one word: premultiplied black, `alpha` in its alpha byte (the fourth).
  private static func black(_ alpha: UInt8) -> UInt32 { (UInt32(alpha) << 24).littleEndian }

  /// `blackImage`'s picture from its pixels as words (`black`), filled in place: the same bytes, made without the alpha
  /// plane and its pass.
  private static func blackImage(width: Int, height: Int, fill: (UnsafeMutableBufferPointer<UInt32>) -> Void) -> CGImage? {
    var rgba = [UInt32](repeating: 0, count: width * height)
    rgba.withUnsafeMutableBufferPointer { fill($0) }
    return rgba.withUnsafeMutableBytes { bytes in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      return context.makeImage()
    }
  }

  /// The layers' coverage, black, on a square plane of `pixels`; `shape(down, alpha)` is the card's shape moved `down`
  /// points at `alpha`. Side by side (`Cast`), each layer's blurred shape lies over the ones before it (`a + below ×
  /// (1 − a)`). Stacked (`Style.stacked`), each shadow is the blur of everything before it (the shape over its shadows so
  /// far) moved down, at the layer's opacity, under it: the shape's own coverage stays in, for the cover to cut out.
  private static func layersCoverage(_ style: Style, dark: Bool, scale: CGFloat, pixels: Int,
                                     shape: (_ down: CGFloat, _ alpha: Double) -> [Float]?) -> [Float]? {
    let count = pixels * pixels
    func opacity(_ layer: Layer) -> Double { dark ? layer.darkOpacity : layer.lightOpacity }
    guard style.stacked else {
      var total = [Float](repeating: 0, count: count)
      for layer in style.layers {
        guard var plane = shape(layer.y, opacity(layer)) else { return nil }
        gaussianBlur(&plane, side: pixels, sigma: Float(layer.blur * scale))
        for i in 0..<count { total[i] = plane[i] + total[i] * (1 - plane[i]) }
      }
      return total
    }
    // The view after `n` shadows, moved `down`: the one before over its shadow.
    func view(_ n: Int, down: CGFloat) -> [Float]? {
      guard n > 0 else { return shape(down, 1) }
      let layer = style.layers[n - 1]
      guard var above = view(n - 1, down: down), var cast = view(n - 1, down: down + layer.y) else { return nil }
      gaussianBlur(&cast, side: pixels, sigma: Float(layer.blur * scale))
      let alpha = Float(opacity(layer))
      for i in 0..<count { above[i] += alpha * cast[i] * (1 - above[i]) }
      return above
    }
    return view(style.layers.count, down: 0)
  }

  /// A separable Gaussian of `sigma` pixels over a square plane, 3 sigma each way, the edge pixels extended past the edges.
  private static func gaussianBlur(_ plane: inout [Float], side: Int, sigma: Float) {
    guard sigma > 0 else { return }
    let radius = Int((3 * sigma).rounded(.up))
    var kernel = (-radius...radius).map { x -> Float in exp(-Float(x * x) / (2 * sigma * sigma)) }
    let sum = kernel.reduce(0, +)
    kernel = kernel.map { $0 / sum }
    var scratch = [Float](repeating: 0, count: plane.count)
    let rowBytes = side * MemoryLayout<Float>.stride
    plane.withUnsafeMutableBytes { src in
      scratch.withUnsafeMutableBytes { dst in
        var a = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: rowBytes)
        var b = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: rowBytes)
        let n = UInt32(kernel.count)
        // Across, into the scratch plane; then down, back into the plane.
        vImageConvolve_PlanarF(&a, &b, nil, 0, 0, kernel, 1, n, 0, vImage_Flags(kvImageEdgeExtend))
        vImageConvolve_PlanarF(&b, &a, nil, 0, 0, kernel, n, 1, 0, vImage_Flags(kvImageEdgeExtend))
      }
    }
  }
}
