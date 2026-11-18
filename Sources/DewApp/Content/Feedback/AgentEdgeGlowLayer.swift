import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import DewCore
import QuartzCore
import SwiftUI

/// The agent glow's look, a soft light, the same for both ways of drawing
/// it (`AgentEdgeGlowLayer`, and the SwiftUI view it replaced, `AgentEdgeGlow`).
enum AgentGlowLook {
  /// The band of colour inside the card's edge (`strokeBorder`: the card's shape inset by half of it, stroked), in points.
  static let lineWidth: CGFloat = 18
  /// Its blur (Gaussian, SwiftUI's `blur(radius:)`), in points. What spreads past the card's edge is cut off (clipped to
  /// the card's shape).
  static let blurRadius: CGFloat = 14.5
  /// The colour's opacity at the breath's start (brightest) and its dimmest.
  static let brightOpacity: Double = 0.54
  static let dimOpacity: Double = 0.36
  /// Bright to dim, ease in-out, then back the same way: a whole breath is twice this.
  static let breathDuration: Double = 2.4
}

/// Which draws the glow: one Core Animation layer (the default), or the blurred band it replaced (`AgentEdgeGlow`,
/// `DEW_AGENT_GLOW_SWIFTUI=1`, the kill switch). Not observed: a glow already shown keeps its kind until it goes (the
/// perf E2E sets it between two marks).
@MainActor enum AgentGlowDrawing {
  static var swiftUI = ProcessInfo.processInfo.environment["DEW_AGENT_GLOW_SWIFTUI"] == "1"
  /// Both kinds held still at the breath's start, for the perf E2E's same-look capture (the app's own animation switch
  /// doesn't reach this view's environment).
  static var stillForTests = false
}

/// The glow round a card (`AgentEdgeGlows`) as one Core Animation layer: the band, blurred and clipped once into a
/// picture, and its breath an opacity animation that runs in the render server. The main thread does nothing for it from
/// one frame to the next (SwiftUI's `repeatForever` drives each frame of its own animation from the main thread). Still
/// under Reduce Motion or with animations off, at the breath's start, as before.
struct AgentEdgeGlowLayer: NSViewRepresentable {
  let colour: Color
  let cornerRadius: CGFloat

  func makeNSView(context: Context) -> AgentGlowLayerView { AgentGlowLayerView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: AgentGlowLayerView, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ view: AgentGlowLayerView, context: Context) {
    view.update(colour: NSColor(colour), cornerRadius: cornerRadius,
                breathes: context.environment.animationPolicy.enabled && !context.environment.accessibilityReduceMotion
                  && !AgentGlowDrawing.stillForTests)
  }
}

final class AgentGlowLayerView: NSView {
  /// The breath's animation on `glow` (the perf E2E checks it's there).
  static let breathKey = "agentGlow.breath"
  /// The one layer that draws: the glow's picture, its opacity breathing.
  let glow = CALayer()
  private var colour: NSColor?
  private var cornerRadius: CGFloat = -1
  private var breathes: Bool?
  private var drawn: AgentGlowPicture.Key?
  /// Which axes `drawn` stretches along: a short side just under the picture's length rounds up to the same key as a stretched one.
  private var drawnStretch: (x: Bool, y: Bool)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    // No implicit animations: a card that resizes stretches the picture at once, with its frame.
    glow.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "contentsCenter": NSNull(),
                    "contentsScale": NSNull(), "opacity": NSNull()]
    glow.contentsGravity = .resize
    glow.opacity = Float(AgentGlowLook.brightOpacity)
    layer?.addSublayer(glow)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// It takes no clicks.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glow.frame = bounds
    CATransaction.commit()
    redrawIfNeeded()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    redrawIfNeeded()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    redrawIfNeeded()
  }

  /// A colour that follows light / dark is drawn again in the new appearance.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    redrawIfNeeded()
  }

  func update(colour: NSColor, cornerRadius: CGFloat, breathes: Bool) {
    self.colour = colour
    self.cornerRadius = cornerRadius
    redrawIfNeeded()
    guard self.breathes != breathes else { return }
    self.breathes = breathes
    glow.removeAnimation(forKey: Self.breathKey)
    if breathes { glow.add(Self.breath(), forKey: Self.breathKey) }
  }

  /// The picture again when what it shows changed: colour, corner, scale, or (only along a side too short for the stretched
  /// picture, in whole points) size.
  private func redrawIfNeeded() {
    guard let colour, cornerRadius >= 0, bounds.width > 0, bounds.height > 0 else { return }
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    var resolved = colour.cgColor
    effectiveAppearance.performAsCurrentDrawingAppearance { resolved = colour.cgColor }
    let side = AgentGlowPicture.side(cornerRadius)
    // Each axis on its own: a long side stretches, a short one is drawn at its own length (rounded up to a whole point, so
    // a resize within the point draws nothing new).
    let stretchesX = bounds.width >= side, stretchesY = bounds.height >= side
    let size = CGSize(width: stretchesX ? side : ceil(bounds.width), height: stretchesY ? side : ceil(bounds.height))
    let key = AgentGlowPicture.Key(colour: resolved, cornerRadius: cornerRadius, scale: scale, size: size)
    guard key != drawn || drawnStretch?.x != stretchesX || drawnStretch?.y != stretchesY,
          let image = AgentGlowPicture.image(key, colour: resolved) else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glow.contents = image
    glow.contentsScale = scale
    // Stretched: the corners as drawn, each edge's middle one point long, drawn out along the card (far enough from the
    // corners that the blur is the same all along it, and from the other edges that none of theirs reaches it). Only along
    // the band's length: across it, the picture is as drawn.
    let margin = AgentGlowPicture.margin(cornerRadius)
    glow.contentsCenter = CGRect(x: stretchesX ? margin / side : 0, y: stretchesY ? margin / side : 0,
                                 width: stretchesX ? 1 / side : 1, height: stretchesY ? 1 / side : 1)
    CATransaction.commit()
    drawn = key
    drawnStretch = (stretchesX, stretchesY)
  }

  /// Bright to dim and back, ease in-out (SwiftUI's `easeInOut` is the same curve: 0.42, 0, 0.58, 1), for as long as it
  /// shows.
  private static func breath() -> CABasicAnimation {
    let a = CABasicAnimation(keyPath: "opacity")
    a.fromValue = Float(AgentGlowLook.brightOpacity)
    a.toValue = Float(AgentGlowLook.dimOpacity)
    a.duration = AgentGlowLook.breathDuration  // motion: as designed — an endless breath (its period isn't a move)
    a.autoreverses = true
    a.repeatCount = .infinity
    a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    a.isRemovedOnCompletion = false
    return a
  }

  /// The glow views in a view's tree (the perf E2E).
  @MainActor static func all(in view: NSView?) -> [AgentGlowLayerView] {
    guard let view else { return [] }
    if let glow = view as? AgentGlowLayerView { return [glow] }
    return view.subviews.flatMap { all(in: $0) }
  }
}

/// The glow's picture: the band at the colour's full opacity (the layer's opacity is the breath), blurred, clipped to the
/// card's shape. Drawn once per colour, corner, scale and size on the main thread (a few hundred pixels square), then
/// kept: main and side glows, and the next command's, share it.
@MainActor enum AgentGlowPicture {
  struct Key: Hashable {
    var components: [CGFloat]
    var space: String
    var cornerRadius: CGFloat
    var scale: CGFloat
    var width: CGFloat
    var height: CGFloat

    init(colour: CGColor, cornerRadius: CGFloat, scale: CGFloat, size: CGSize) {
      components = colour.components ?? []
      space = (colour.colorSpace?.name as String?) ?? ""
      self.cornerRadius = cornerRadius
      self.scale = scale
      width = size.width
      height = size.height
    }
  }

  /// How far in from each edge the stretched picture keeps as drawn: past the corner, the band and three blur radii (where
  /// the blur has faded to nothing), with a point to spare.
  static func margin(_ cornerRadius: CGFloat) -> CGFloat {
    ceil(cornerRadius + AgentGlowLook.lineWidth + 3 * AgentGlowLook.blurRadius) + 2
  }

  /// The stretched picture's side: both margins and the one-point middle.
  static func side(_ cornerRadius: CGFloat) -> CGFloat { 2 * margin(cornerRadius) + 1 }

  private static var cache: [Key: CGImage] = [:]
  /// No colour management: the blur works on the pixels as drawn, as a Core Animation blur filter does.
  private static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

  static func image(_ key: Key, colour: CGColor) -> CGImage? {
    if let hit = cache[key] { return hit }
    // One 8-bit space for every colour (palette colours come in extended sRGB, which an 8-bit bitmap doesn't take): Display
    // P3 holds every sRGB colour as it is.
    let space = CGColorSpace(name: CGColorSpace.displayP3)!
    guard let colour = colour.converted(to: space, intent: .defaultIntent, options: nil) else { return nil }
    let size = CGSize(width: key.width, height: key.height)
    let rect = CGRect(origin: .zero, size: size)
    let pixelsWide = Int(ceil(size.width * key.scale)), pixelsHigh = Int(ceil(size.height * key.scale))
    func canvas() -> CGContext? {
      let c = CGContext(data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      c?.scaleBy(x: key.scale, y: key.scale)
      return c
    }
    let shape = RoundedRectangle(cornerRadius: key.cornerRadius, style: WindowCorners.style)

    // The band: SwiftUI's `strokeBorder` (the shape inset by half the line, stroked), at the colour's full opacity.
    guard let band = canvas() else { return nil }
    band.addPath(shape.inset(by: AgentGlowLook.lineWidth / 2).path(in: rect).cgPath)
    band.setStrokeColor(colour)
    band.setLineWidth(AgentGlowLook.lineWidth)
    band.strokePath()
    guard let bandImage = band.makeImage() else { return nil }

    // Blurred (in pixels), with nothing past the card's edge to draw in, back to the card's size.
    let input = CIImage(cgImage: bandImage)
    let blur = CIFilter.gaussianBlur()
    blur.inputImage = input
    blur.radius = Float(AgentGlowLook.blurRadius * key.scale)
    guard let blurred = blur.outputImage?.cropped(to: input.extent),
          let blurredImage = context.createCGImage(blurred, from: input.extent, format: .RGBA8, colorSpace: space) else { return nil }

    // Clipped to the card's shape.
    guard let out = canvas() else { return nil }
    out.addPath(shape.path(in: rect).cgPath)
    out.clip()
    out.draw(blurredImage, in: rect)
    guard let image = out.makeImage() else { return nil }
    if cache.count >= 8 { cache.removeAll() }
    cache[key] = image
    return image
  }
}
