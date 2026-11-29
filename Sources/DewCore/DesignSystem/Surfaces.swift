import Accelerate
import AppKit
import os
import SwiftUI

// Corner clipping, the content-card overlay, shadows and elevation.

extension View {
  /// Internal `if` helper for modifier chains.
  @ViewBuilder
  func applyIf<Transformed: View>(_ condition: Bool, _ transform: (Self) -> Transformed) -> some View {
    if condition { transform(self) } else { self }
  }
}

// MARK: - Liquid Glass

public extension View {
  /// Dew's glass behind the view, in `shape` (macOS 26+; the view alone before): ours (MaxGlass.swift), never Apple's
  /// Liquid Glass; our flat colour where ours can't draw (`MaxGlassRecipe.drawsFlat`).
  @ViewBuilder
  func liquidGlass(in shape: some Shape) -> some View {
    if #available(macOS 26, *) {
      #if DEW_MAX_GLASS_LAB
      // The lab's arm is fixed at launch, so this never switches on a live view.
      switch MaxGlass.mode {
      case .own: modifier(MaxGlassModifier(shape: shape))
      case .system: glassEffect(.regular, in: shape)   // APPLE-ARM
      case .off, .offAll: self
      }
      #else
      modifier(MaxGlassModifier(shape: shape))
      #endif
    } else {
      self
    }
  }
}

public extension View {
  /// The thin edge line round a small glass of ours (`MaxGlassRimOverlay`: tooltips, a page's hover card, a folder
  /// peek), as Apple's Liquid Glass has.
  @ViewBuilder
  func maxGlassRim(_ shape: some Shape) -> some View {
    overlay { MaxGlassRimOverlay(shape) }
  }
}

public extension View {
  /// Our glass's Increase Contrast edge drawn `inset` in from the glass's shape inside (`maxGlassEdgeInset`): for a panel
  /// whose clip cuts its outer `inset` away (`PanelGlass` under `panelOverlay`).
  @ViewBuilder
  func maxGlassEdgeInset(_ inset: CGFloat) -> some View {
    environment(\.maxGlassEdgeInset, inset)
  }
}

public extension NSWindow {
  /// `addChildWindow`, then tells the child's glass at once that it has an owner (`MaxGlassKeyLook.ownerDidChange`), so
  /// its first frame already has its owner's key look.
  func addChildPanel(_ child: NSWindow, ordered place: NSWindow.OrderingMode) {
    addChildWindow(child, ordered: place)
    NotificationCenter.default.post(name: MaxGlassKeyLook.ownerDidChange, object: child)
  }
}

// MARK: - Corner radius

private struct CornerRadiusModifier: ViewModifier {
  let radius: CGFloat
  let style: RoundedCornerStyle
  let inset: CGFloat

  func body(content: Content) -> some View {
    content.clipShape(
      RoundedRectangle(cornerRadius: radius, style: style)
        .inset(by: inset)
    )
  }
}

public extension View {
  /// Clip to a rounded rect.
  func cornerRadius(_ radius: CGFloat, style: RoundedCornerStyle, insetBy inset: CGFloat = 0) -> some View {
    modifier(CornerRadiusModifier(radius: radius, style: style, inset: inset))
  }

  /// The standard clip, continuous like the window's corners and the outlines and glass drawn on it.
  func smoothCornerRadius(_ radius: CGFloat, insetBy inset: CGFloat = 0) -> some View {
    cornerRadius(radius, style: .continuous, insetBy: inset)
  }
}

// MARK: - Panel overlay (content card look)

private struct PanelOverlayModifier: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(Palette.self) private var palette: Palette?

  let showShadow: Bool
  let showOverlay: Bool
  let heavyShadow: Bool
  let highlighted: Bool
  let accentOverride: Color?
  let cornerRadius: CGFloat

  static let highlightedLineWidth: CGFloat = 2

  private var accent: Color { accentOverride ?? palette?.accent ?? .accentMain }

  private var inset: CGFloat {
    if highlighted { return colorScheme == .dark ? -1.5 : 1 }
    return 0.5
  }

  @ViewBuilder
  private var overlay: some View {
    if showOverlay {
      RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .inset(by: inset)
        .stroke(highlighted ? accent : Color.primary.opacity(0.05), lineWidth: highlighted ? Self.highlightedLineWidth : 1)
    }
  }

  @ViewBuilder
  private var background: some View {
    if showOverlay && heavyShadow {
      RoundedRectangle(cornerRadius: 10)
        .fill(Color(white: 0.1))
        .offset(y: 12)
        .scaleEffect(x: 1.02, y: 1.05)
        .blur(radius: 8)
        .opacity(0.06)
        .allowsHitTesting(false)
    }
  }

  func body(content: Content) -> some View {
    content
      .smoothCornerRadius(cornerRadius, insetBy: 1)
      .overlay(overlay)
      .background(background)
      .modifier(PanelOverlayShadows(showOverlay: showOverlay, showShadow: showShadow, highlighted: highlighted,
                                    accent: showOverlay && highlighted ? accent : nil))
  }
}

/// Applies the active shadow pass(es) for `PanelOverlayModifier` in a single unconditional modifier chain (preserving
/// child view identity if `showOverlay`/`highlighted`/`showShadow` ever toggle dynamically) while zeroing out inactive
/// blur radii and reusing slot 1 between the resting shadow and highlight glow #1.
private struct PanelOverlayShadows: ViewModifier {
  let showOverlay: Bool
  let showShadow: Bool
  let highlighted: Bool
  let accent: Color?

  func body(content: Content) -> some View {
    let glowActive = showOverlay && highlighted
    let glow = glowActive ? (accent ?? .accentMain).opacity(0.12) : .clear
    let restActive = showOverlay && !highlighted
    let shadowActive = showOverlay && showShadow
    content
      .compositingGroup()
      .shadow(color: glowActive ? glow : (restActive ? Color(white: 0.1).opacity(0.03) : .clear),
              radius: glowActive ? 4 : (restActive ? 3 : 0),
              y: restActive ? 1 : 0)
      .shadow(color: glow, radius: glowActive ? 4 : 0, y: 0)
      .shadow(color: glow, radius: glowActive ? 4 : 0, y: 0)
      .shadow(color: shadowActive ? Color(white: 0.1).opacity(0.045) : .clear,
              radius: shadowActive ? 5 : 0, x: 0, y: 0)
  }
}

public extension View {
  /// The content card look (`PanelOverlay`): clip r(8) inset 1, 1pt `primary@5%` outline and a
  /// resting shadow; `highlighted` (typing) swaps the outline for a 2pt accent ring with glow.
  /// `accent` defaults to the environment `Palette`'s accent (mandarin without one).
  func panelOverlay(showShadow: Bool = false, showOverlay: Bool, heavyShadow: Bool = false, highlighted: Bool = false, accent: Color? = nil, cornerRadius: CGFloat = Metrics.appCornerRadius) -> some View {
    modifier(PanelOverlayModifier(showShadow: showShadow, showOverlay: showOverlay, heavyShadow: heavyShadow, highlighted: highlighted, accentOverride: accent, cornerRadius: cornerRadius))
  }
}

// MARK: - Shadows & elevation

private let realisticShadowOpacities: [CGFloat] = [0.02 * 14.28, 0.028 * 14.28, 0.035 * 14.28, 0.042 * 14.28, 0.05 * 14.28, 0.07 * 14.28]
private let realisticShadowScales: [CGFloat] = [0.0275, 0.06625, 0.125, 0.2375, 0.4175, 1]

private struct RealisticShadowModifier: ViewModifier {
  let color: Color
  let radius: CGFloat
  let x: CGFloat
  let y: CGFloat
  let reverseAlpha: Bool

  func body(content: Content) -> some View {
    let o = reverseAlpha ? Array(realisticShadowOpacities.reversed()) : realisticShadowOpacities
    let s = realisticShadowScales
    content
      .shadow(color: color.opacity(o[0]), radius: radius * s[0], x: x * s[0], y: y * s[0])
      .shadow(color: color.opacity(o[1]), radius: radius * s[1], x: x * s[1], y: y * s[1])
      .shadow(color: color.opacity(o[2]), radius: radius * s[2], x: x * s[2], y: y * s[2])
      .shadow(color: color.opacity(o[3]), radius: radius * s[3], x: x * s[3], y: y * s[3])
      .shadow(color: color.opacity(o[4]), radius: radius * s[4], x: x * s[4], y: y * s[4])
      .shadow(color: color.opacity(o[5]), radius: radius * s[5], x: x * s[5], y: y * s[5])
  }
}

private struct RealisticRectangleShadowModifier: ViewModifier {
  let cornerRadius: CGFloat
  let color: Color
  let radius: CGFloat
  let x: CGFloat
  let y: CGFloat
  let reverseAlpha: Bool

  func body(content: Content) -> some View {
    let o = reverseAlpha ? Array(realisticShadowOpacities.reversed()) : realisticShadowOpacities
    let s = realisticShadowScales
    content.background(
      ZStack {
        ForEach(0..<6, id: \.self) { i in
          RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(color.opacity(o[i]))
            // The old 4th layer used `x * x * 0.2375` (a typo); kept for pixel parity.
            .offset(x: i == 3 ? x * x * s[i] : x * s[i], y: y * s[i])
            .blur(radius: radius * s[i])
        }
      }
    )
  }
}

/// Shadow depth presets (`Elevation` in `RealisticShadow.swift`). The `.recessed` inner-shadow
/// variant is not ported.
public enum Elevation: Sendable {
  case base
  /// Apple "small": color @10%, r4, y2.
  case low
  /// Apple "big", reversed alpha: color @30% r10 y7 + @9% r80 y4.
  case high
}

private struct ElevationModifier: ViewModifier {
  let elevation: Elevation
  let color: Color

  func body(content: Content) -> some View {
    switch elevation {
    case .base:
      content
    case .low:
      content.shadow(color: color.opacity(0.1), radius: 4, x: 0, y: 2)
    case .high:
      content.appleShadowBig(color: color, reverseAlpha: true)
    }
  }
}

public extension View {
  func withElevation(_ elevation: Elevation, color: Color = .black) -> some View {
    modifier(ElevationModifier(elevation: elevation, color: color))
  }

  /// Six stacked shadows scaled {0.0275 … 1} × radius/offset for a natural falloff.
  func realisticShadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0, reverseAlpha: Bool = false) -> some View {
    modifier(RealisticShadowModifier(color: color, radius: radius, x: x, y: y, reverseAlpha: reverseAlpha))
  }

  /// `realisticShadow` drawn as blurred rounded rects behind the view (cheaper on large views).
  func realisticRectangleShadow(cornerRadius: CGFloat = 8, color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0, reverseAlpha: Bool = false) -> some View {
    modifier(RealisticRectangleShadowModifier(cornerRadius: cornerRadius, color: color, radius: radius, x: x, y: y, reverseAlpha: reverseAlpha))
  }

  func appleShadowBig(color: Color, reverseAlpha: Bool = false) -> some View {
    shadow(color: color.opacity(reverseAlpha ? 0.3 : 0.09), radius: 10, x: 0, y: 7)
      .shadow(color: color.opacity(reverseAlpha ? 0.09 : 0.3), radius: 80, x: 0, y: 4)
  }
}

public extension View {
  /// Masks the view to what lies outside `cutout` (laid out in the view's frame from its top-left corner), up to `reach`
  /// points past that frame: a shadow drawn behind a shape doesn't show through it, or through its translucent fill.
  func maskedOutside<Cutout: View>(reach: CGFloat, @ViewBuilder cutout: () -> Cutout) -> some View {
    mask {
      Rectangle().padding(-reach)
        .overlay(alignment: .topLeading) { cutout().blendMode(.destinationOut) }
        .compositingGroup()
    }
  }
}

/// The page cards' levitation shadow: a soft lift below each card, black, stronger on a dark frame, where black shows
/// less. No contact line all round the card (design rule G2: downward only). The lift fades out inside the cards'
/// 8 pt margin: in a light window under 2 % is left at the window's bottom edge and under 1 % at its right one; in a
/// dark one about 4 % / 1.6 %, a level or two on a dark frame. One layer for all the window's cards, drawn under them
/// and cut out by all of them, so a card's shadow never falls on its neighbour, its outline's 1 pt ring or a
/// translucent page.
///
/// Drawn from a slice: the blurred shapes are rendered once for a small card (per radius, appearance and scale) and
/// stretched to each card's size between their corners (`resizable(capInsets:)`), where the blur is the same all along
/// an edge, so resizing a card (live resize, the sidebar and split screen animating) never blurs again. Blurred shapes
/// rather than `.shadow`, whose strength follows the content's alpha.
public struct CardLevitationShadow: View {
  /// A card casting the shadow: its outline (`rect`, `cornerRadius`) and the shape it covers (`coverRadius`: a page's
  /// clip, a touch sharper than the outline when the page sits inside it). A card with radius 0 (edge to edge) casts
  /// none.
  public struct Card: Equatable, Sendable {
    public var rect: CGRect
    public var cornerRadius: CGFloat
    public var coverRadius: CGFloat

    public init(rect: CGRect, cornerRadius: CGFloat, coverRadius: CGFloat? = nil) {
      self.rect = rect
      self.cornerRadius = cornerRadius
      self.coverRadius = coverRadius ?? cornerRadius
    }
  }

  struct Layer: Sendable {
    var lightOpacity: Double
    var darkOpacity: Double
    var blur: CGFloat
    var y: CGFloat
  }

  nonisolated static let lift = Layer(lightOpacity: 0.07, darkOpacity: 0.22, blur: 6, y: 3)
  nonisolated private static let layers = [lift]
  /// How far past a card its shadow reaches: an offset plus three blur radii, where a Gaussian is all but gone.
  nonisolated public static let reach = (layers.map { $0.y + 3 * $0.blur }.max() ?? 0).rounded(.up)
  /// How far into a card from its corner the shadow's edges change along the edge (the corner's curve, blurred and
  /// offset): the slice's caps, and half the smallest card drawn.
  nonisolated public static func cornerExtent(cornerRadius: CGFloat) -> CGFloat { cornerRadius + reach }

  let cards: [Card]
  /// Cards that cut the shadow out but cast none here (theirs is drawn in another layer: the sliding side card's, in its
  /// own host).
  let cutouts: [Card]
  let style: RoundedCornerStyle
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale

  public init(cards: [Card], cutouts: [Card] = [], style: RoundedCornerStyle = .continuous) {
    self.cards = cards.filter { $0.cornerRadius > 0 }
    self.cutouts = cutouts.filter { $0.cornerRadius > 0 }
    self.style = style
  }

  public var body: some View {
    if !cards.isEmpty {
      ZStack(alignment: .topLeading) {
        ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
          slice(for: card)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .maskedOutside(reach: Self.reach) {
        ZStack(alignment: .topLeading) {
          ForEach(Array((cards + cutouts).enumerated()), id: \.offset) { _, card in
            RoundedRectangle(cornerRadius: card.coverRadius, style: style)
              .frame(width: card.rect.width, height: card.rect.height)
              .offset(x: card.rect.minX, y: card.rect.minY)
          }
        }
      }
      .allowsHitTesting(false)
    }
  }

  /// The card's shadow, the slice stretched to it; none for a card smaller than the slice's two corners.
  @ViewBuilder
  private func slice(for card: Card) -> some View {
    let extent = Self.cornerExtent(cornerRadius: card.cornerRadius)
    if card.rect.width >= 2 * extent, card.rect.height >= 2 * extent,
       let image = Self.slice(cornerRadius: card.cornerRadius, style: style, dark: colorScheme == .dark, scale: displayScale) {
      let cap = Self.reach + extent
      Image(decorative: image, scale: displayScale)
        .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap), resizingMode: .stretch)
        .frame(width: card.rect.width + 2 * Self.reach, height: card.rect.height + 2 * Self.reach)
        .offset(x: card.rect.minX - Self.reach, y: card.rect.minY - Self.reach)
    }
  }

  private struct SliceKey: Hashable, Sendable {
    var cornerRadius: CGFloat
    var coverRadius: CGFloat?
    var continuous: Bool
    var dark: Bool
    var scale: CGFloat
  }

  nonisolated private static let slicesLock = OSAllocatedUnfairLock<[SliceKey: CGImage]>(initialState: [:])

  /// The blurred shapes of a card just big enough for both corners, with `reach` around it.
  /// Rendered on the CPU with Accelerate's separable Gaussian (`vImageConvolve_PlanarF`) instead of SwiftUI's
  /// `ImageRenderer`, avoiding a ~70-150 ms cold start of RenderBox/Metal/CoreImage during launch layout.
  /// Pass `coverRadius` to pre-cutout the card's own interior in the slice so single-card native shadow hosts need no
  /// full-window `CAShapeLayer` mask pass.
  @MainActor public static func slice(cornerRadius: CGFloat, coverRadius: CGFloat? = nil, style: RoundedCornerStyle,
                                      dark: Bool, scale: CGFloat) -> CGImage? {
    cachedSlice(cornerRadius: cornerRadius, coverRadius: coverRadius, continuous: style == .continuous, dark: dark, scale: scale)
  }

  /// Pre-renders the light and dark slices for `cornerRadius` at `scale` off the main thread so Frame 0 hits warm cache.
  nonisolated public static func warmUp(cornerRadius: CGFloat, coverRadius: CGFloat? = nil, continuous: Bool = true, scale: CGFloat) {
    guard scale > 0, cornerRadius > 0 else { return }
    _ = cachedSlice(cornerRadius: cornerRadius, coverRadius: coverRadius, continuous: continuous, dark: false, scale: scale)
    _ = cachedSlice(cornerRadius: cornerRadius, coverRadius: coverRadius, continuous: continuous, dark: true, scale: scale)
  }

  nonisolated private static func cachedSlice(cornerRadius: CGFloat, coverRadius: CGFloat?, continuous: Bool,
                                              dark: Bool, scale: CGFloat) -> CGImage? {
    let key = SliceKey(cornerRadius: cornerRadius, coverRadius: coverRadius, continuous: continuous, dark: dark, scale: scale)
    if let image = slicesLock.withLock({ $0[key] }) { return image }
    guard let image = renderSlice(cornerRadius: cornerRadius, coverRadius: coverRadius, continuous: continuous,
                                  dark: dark, scale: scale) else { return nil }
    return slicesLock.withLock { cache in
      if let existing = cache[key] { return existing }
      cache[key] = image
      return image
    }
  }

  nonisolated private static func renderSlice(cornerRadius: CGFloat, coverRadius: CGFloat?, continuous: Bool,
                                              dark: Bool, scale: CGFloat) -> CGImage? {
    guard scale > 0 else { return nil }
    let style: RoundedCornerStyle = continuous ? .continuous : .circular
    let side = 2 * cornerExtent(cornerRadius: cornerRadius) + 2
    let totalPoints = side + 2 * reach
    let pixels = Int((totalPoints * scale).rounded())
    guard pixels > 0 else { return nil }
    let count = pixels * pixels
    var total = [Float](repeating: 0, count: count)
    var mask = [UInt8](repeating: 0, count: count)
    var scratch = [Float](repeating: 0, count: count)
    let gray = CGColorSpaceCreateDeviceGray()
    // `DeviceGray` + `.none` (8 bpc, 8 bpp) is universally supported by CoreGraphics (`.alphaOnly` requires a NULL
    // color space); filling white writes 255 for covered pixels into the zeroed mask buffer.
    let fillColor = CGColor(gray: 1, alpha: 1)

    for layer in layers {
      mask.withUnsafeMutableBufferPointer { buf in buf.initialize(repeating: 0) }
      let rect = CGRect(x: reach, y: reach + layer.y, width: side, height: side)
      let path = RoundedRectangle(cornerRadius: cornerRadius, style: style).path(in: rect).cgPath
      let drawn = mask.withUnsafeMutableBytes { bytes -> Bool in
        guard let ctx = CGContext(data: bytes.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: pixels, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
          return false
        }
        // Flip to SwiftUI's top-down coordinate system (+y down) so `layer.y` shifts toward the bottom of the image.
        ctx.translateBy(x: 0, y: CGFloat(pixels))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setFillColor(fillColor)
        ctx.addPath(path)
        ctx.fillPath()
        return true
      }
      guard drawn else { return nil }
      // Scale to float32 before blurring so low opacities (0.07) avoid 8-bit quantization error.
      let opacityScale = Float(dark ? layer.darkOpacity : layer.lightOpacity) / 255.0
      var plane = [Float](repeating: 0, count: count)
      for i in 0..<count {
        plane[i] = Float(mask[i]) * opacityScale
      }
      gaussianBlur(&plane, scratch: &scratch, side: pixels, sigma: Float(layer.blur * scale))
      for i in 0..<count {
        let a = plane[i]
        total[i] = a + total[i] * (1 - a)
      }
    }

    if let coverRadius {
      mask.withUnsafeMutableBufferPointer { buf in buf.initialize(repeating: 0) }
      let coverRect = CGRect(x: reach, y: reach, width: side, height: side)
      let coverPath = RoundedRectangle(cornerRadius: coverRadius, style: style).path(in: coverRect).cgPath
      let drawn = mask.withUnsafeMutableBytes { bytes -> Bool in
        guard let ctx = CGContext(data: bytes.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: pixels, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
          return false
        }
        ctx.translateBy(x: 0, y: CGFloat(pixels))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setFillColor(fillColor)
        ctx.addPath(coverPath)
        ctx.fillPath()
        return true
      }
      guard drawn else { return nil }
      for i in 0..<count {
        total[i] *= 1 - Float(mask[i]) / 255.0
      }
    }

    var rgba = [UInt8](repeating: 0, count: count * 4)
    for i in 0..<count {
      rgba[i * 4 + 3] = UInt8(max(0, min(255, (total[i] * 255).rounded())))
    }
    return rgba.withUnsafeMutableBytes { bytes in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(data: bytes.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8,
                                bytesPerRow: pixels * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        return nil
      }
      return ctx.makeImage()
    }
  }

  /// Separable Gaussian blur matching SwiftUI/RenderBox's `NarrowBlurKernel` tail truncation (downscaled to at most
  /// sigma = 5.25 with truncated tail mass folded back into the center tap, matching RenderBox to ~0.12/255).
  nonisolated private static func gaussianBlur(_ plane: inout [Float], scratch: inout [Float], side: Int, sigma: Float) {
    guard sigma > 0 else { return }
    let sigmaD = Double(sigma)
    let sRB = min(sigmaD, 5.25)
    let varianceRB = sRB * sRB
    let invRB = 1.0 / (2.0 * varianceRB)
    var wRB = [Double](repeating: 0, count: 16)
    var sumRB = 0.0
    for i in 1...15 {
      wRB[i] = exp(-Double(i * i) * invRB)
      sumRB += wRB[i]
    }
    let normRB = 1.0 / (1.0 + 2.0 * sumRB)
    for i in 1...15 { wRB[i] *= normRB }
    wRB[0] = normRB * 0.5
    var maxIRB = 0
    for k in 0..<8 {
      let weight = wRB[2 * k] + wRB[2 * k + 1]
      if (k > 3 && varianceRB <= 12.25) || (k > 5 && varianceRB <= 27.5625) || weight < 0.002 {
        continue
      }
      maxIRB = 2 * k + 1
    }
    let cutoff = (Double(maxIRB) + 0.5) / sRB
    let radius = max(1, Int(floor(cutoff * sigmaD)))
    let inv = 1.0 / (2.0 * sigmaD * sigmaD)
    let fullRadius = max(radius, Int(ceil(3.5 * sigmaD)))
    var fullSum = 1.0
    for i in 1...fullRadius { fullSum += 2.0 * exp(-Double(i * i) * inv) }
    var kernel = [Float](repeating: 0, count: 2 * radius + 1)
    var keptSum = 1.0 / fullSum
    kernel[radius] = Float(1.0 / fullSum)
    for i in 1...radius {
      let val = exp(-Double(i * i) * inv) / fullSum
      kernel[radius - i] = Float(val)
      kernel[radius + i] = Float(val)
      keptSum += 2.0 * val
    }
    kernel[radius] += Float(1.0 - keptSum)
    let rowBytes = side * MemoryLayout<Float>.stride
    let n = UInt32(kernel.count)
    plane.withUnsafeMutableBytes { src in
      scratch.withUnsafeMutableBytes { dst in
        var a = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: rowBytes)
        var b = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: rowBytes)
        vImageConvolve_PlanarF(&a, &b, nil, 0, 0, kernel, 1, n, 0, vImage_Flags(kvImageBackgroundColorFill))
        vImageConvolve_PlanarF(&b, &a, nil, 0, 0, kernel, n, 1, 0, vImage_Flags(kvImageBackgroundColorFill))
      }
    }
  }

  /// The blurred shapes for a card filling the view (what the slice is cut from).
  struct Cast: View {
    let cornerRadius: CGFloat
    let style: RoundedCornerStyle
    let dark: Bool

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: cornerRadius, style: style)
      ZStack {
        ForEach(CardLevitationShadow.layers.indices, id: \.self) { i in
          let layer = CardLevitationShadow.layers[i]
          shape.fill(Color.black.opacity(dark ? layer.darkOpacity : layer.lightOpacity))
            .blur(radius: layer.blur)
            .offset(y: layer.y)
        }
      }
    }
  }
}

/// Pre-rendered 9-slice outer shadow with its inner rounded-rectangle cutout already baked in (`FloatingSidebarShadow`,
/// `GlassPanelShadow`). Stretching the slice draws pixel-identical outer drop shadows with zero live Gaussian blur and
/// zero `.compositingGroup()` / `.destinationOut` mask per frame on panels, command bars, and modals.
@MainActor
public enum OuterShadowSlice {
  public struct Spec: Hashable, Sendable {
    public var primaryOpacity: Double
    public var primaryRadius: CGFloat
    public var primaryX: CGFloat
    public var primaryY: CGFloat
    public var secondaryOpacity: Double
    public var secondaryRadius: CGFloat
    public var secondaryY: CGFloat
    public var reach: CGFloat
    /// Nothing above the shape's top edge, and beside it the shadow fades in from nothing over this many points down
    /// (soft, so no line shows beside the top corners). 0: as it falls, all round.
    public var topFade: CGFloat

    public init(primaryOpacity: Double, primaryRadius: CGFloat, primaryX: CGFloat = 0, primaryY: CGFloat,
                secondaryOpacity: Double = 0, secondaryRadius: CGFloat = 0, secondaryY: CGFloat = 0, reach: CGFloat,
                topFade: CGFloat = 0) {
      self.primaryOpacity = primaryOpacity
      self.primaryRadius = primaryRadius
      self.primaryX = primaryX
      self.primaryY = primaryY
      self.secondaryOpacity = secondaryOpacity
      self.secondaryRadius = secondaryRadius
      self.secondaryY = secondaryY
      self.reach = reach
      self.topFade = topFade
    }

    /// A floating panel's shadow (design rule G9): one soft shadow falling under the panel and a
    /// little right, outside it only. None above it (its blur's tail is faded out from the top edge down, `topFade`),
    /// never all round, no contact line. Black 14 % light / 38 % dark, blur 12, 2 right and 10 down. `reach`: the room
    /// the caller leaves past the panel (its own layout's).
    nonisolated public static func floatingPanel(dark: Bool, reach: CGFloat) -> Spec {
      Spec(primaryOpacity: dark ? 0.38 : 0.14, primaryRadius: 12, primaryX: 2, primaryY: 10, reach: reach,
           topFade: floatingPanelTopFade)
    }

    /// How far down beside a floating panel its shadow fades in from nothing at the top edge.
    nonisolated public static let floatingPanelTopFade: CGFloat = 16

    /// The glass panel's shadow before 2026-11-25 (all round, with a contact line), kept only for the first-launch
    /// intro's card, which renders exactly as it did (design rules X8, P4). Never use it for anything else.
    nonisolated public static func introPanel(dark: Bool, reach: CGFloat) -> Spec {
      Spec(primaryOpacity: dark ? 0.32 : 0.11, primaryRadius: 16, primaryY: 3,
           secondaryOpacity: dark ? 0.3 : 0.07, secondaryRadius: 1.5, secondaryY: 0.5, reach: reach)
    }
  }

  private struct Key: Hashable {
    var spec: Spec
    var cornerRadius: CGFloat
    var continuous: Bool
    var scale: CGFloat
  }

  private static var cache: [Key: CGImage] = [:]

  /// Minimum half-dimension of a rounded rect where the straight edges are unaffected by the opposite edge's blur.
  /// SwiftUI `.shadow(radius:)` uses a tighter Gaussian kernel than `.blur(radius:)` and `maskedOutside(reach:)` clips
  /// at `spec.reach`, so `spec.reach` keeps 1-row Lazy Search (`111 pt` tall) on the 9-slice path while matching live
  /// `.shadow().maskedOutside()` to within rounding (`CardLevitationShadowRenderTests`).
  public nonisolated static func cornerExtent(spec: Spec, cornerRadius: CGFloat) -> CGFloat {
    cornerRadius + spec.reach
  }

  /// Cached 9-slice `CGImage` for `spec` and `cornerRadius`, with `spec.reach` padding on each side and the inner shape
  /// already punched out (`destinationOut`).
  public static func slice(spec: Spec, cornerRadius: CGFloat, style: RoundedCornerStyle, scale: CGFloat) -> CGImage? {
    let key = Key(spec: spec, cornerRadius: cornerRadius, continuous: style == .continuous, scale: scale)
    if let cached = cache[key] { return cached }
    let extent = cornerExtent(spec: spec, cornerRadius: cornerRadius)
    let side = 2 * extent + 2
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: style)
    let content = shape.fill(Color.black)
      .outerShadow(spec)
      .maskedOutside(reach: spec.reach) { shape.fill(Color.black) }
      .frame(width: side, height: side)
      .padding(spec.reach)
    let renderer = ImageRenderer(content: content)
    renderer.scale = scale
    renderer.isOpaque = false
    let image = renderer.cgImage
    cache[key] = image
    return image
  }
}

extension View {
  /// `spec`'s shadows on this view (a filled shape), before `maskedOutside` cuts the shape out: what `OuterShadowSlice`
  /// bakes, and the live fallback where a shape is too small for its slice. No second shadow when it has none; nothing
  /// above the top edge when it fades in there (`topFade`).
  @ViewBuilder nonisolated public func outerShadow(_ spec: OuterShadowSlice.Spec) -> some View {
    let primary = shadow(color: .black.opacity(spec.primaryOpacity), radius: spec.primaryRadius, x: spec.primaryX, y: spec.primaryY)
    let shadows = Group {
      if spec.secondaryOpacity > 0 {
        primary.shadow(color: .black.opacity(spec.secondaryOpacity), radius: spec.secondaryRadius, y: spec.secondaryY)
      } else {
        primary
      }
    }
    if spec.topFade > 0 {
      shadows.shadowFade(ShadowFade(top: spec.topFade), reach: spec.reach)
    } else {
      shadows
    }
  }

  /// This view, a shadow laid out at its shape's frame and drawing up to `reach` past it, with `fade`'s edges: one mask
  /// drawing only the fades asked for; this view as it is when none is (`ShadowFade.none`).
  @ViewBuilder nonisolated public func shadowFade(_ fade: ShadowFade, reach: CGFloat) -> some View {
    if fade.isNone {
      self
    } else {
      mask {
        Canvas { context, size in fade.drawMask(in: &context, size: size, reach: reach) }
          .padding(-reach)
      }
    }
  }
}

/// Where a shape's shadow stops short of its reach. `top`: nothing above the top edge, and beside the shape it fades in
/// from nothing over that many points down. `leading`, `bottom`, `trailing`: the room past that edge before something
/// cuts the shadow off (a window's edge): it fades to nothing within it, following the edges' rounded corners
/// (`cornerRadius`: a window's own where two of them meet), so it never ends in a hard line. nil, or room as far as the
/// shadow reaches: as it falls.
public struct ShadowFade: Hashable, Sendable {
  public var top: CGFloat?
  public var leading: CGFloat?
  public var bottom: CGFloat?
  public var trailing: CGFloat?
  /// The corner radius where two limited edges meet (a window's corner); 0: square.
  public var cornerRadius: CGFloat

  public init(top: CGFloat? = nil, leading: CGFloat? = nil, bottom: CGFloat? = nil, trailing: CGFloat? = nil,
              cornerRadius: CGFloat = 0) {
    self.top = top
    self.leading = leading
    self.bottom = bottom
    self.trailing = trailing
    self.cornerRadius = cornerRadius
  }

  /// No fades: the shadow as it falls.
  public static let none = ShadowFade()

  public var isNone: Bool { top == nil && leading == nil && bottom == nil && trailing == nil }

  /// Only the room under `reach` (the rest needs no fade); a gap of nothing fades within a quarter point.
  public func within(reach: CGFloat) -> ShadowFade {
    func room(_ value: CGFloat?) -> CGFloat? { value.flatMap { $0 < reach ? max(0.25, $0) : nil } }
    return ShadowFade(top: top, leading: room(leading), bottom: room(bottom), trailing: room(trailing), cornerRadius: cornerRadius)
  }

  /// The mask over the shape's frame grown by `reach` (`size`), the shape at (`reach`, `reach`): the top fade-in as a
  /// gradient, then each limited edge's room as a rectangle feathered inward on that edge alone, so it is nothing at
  /// the room's edge and whole at the shape's (Gaussian: 0.6 of that edge's own gap in, a fifth of it across): one
  /// edge with no gap never sharpens another's fade. Where a rounded corner joins two limited edges (`cornerRadius`, a
  /// window's corner) they are one rounded rectangle, feathered by the narrower of the two.
  func drawMask(in context: inout GraphicsContext, size: CGSize, reach: CGFloat) {
    let whole = CGRect(origin: .zero, size: size)
    if let top {
      let start = reach / max(size.height, 1), span = top / max(size.height, 1)
      let ease: [CGFloat] = [0, 0.156, 0.5, 0.844, 1]
      let stops = ease.enumerated().map { Gradient.Stop(color: .black.opacity($1), location: start + span * CGFloat($0) / 4) }
      context.fill(Path(whole), with: .linearGradient(Gradient(stops: stops), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
    } else {
      context.fill(Path(whole), with: .color(.black))
    }
    // Past an edge with no limit the room runs well off the mask, so nothing there fades.
    let outside = size.width + size.height + 2 * reach
    /// The room, feathered: each limited edge moved in by 0.6 of its own gap.
    func room(leading: CGFloat?, bottom: CGFloat?, trailing: CGFloat?) -> CGRect {
      let minX = leading.map { reach - $0 + 0.6 * $0 } ?? -outside
      let maxX = trailing.map { size.width - reach + $0 - 0.6 * $0 } ?? size.width + outside
      let maxY = bottom.map { size.height - reach + $0 - 0.6 * $0 } ?? size.height + outside
      return CGRect(x: minX, y: -outside, width: max(0, maxX - minX), height: max(0, maxY + outside))
    }
    func limit(_ rect: CGRect, blur: CGFloat, cornerRadius: CGFloat = 0) {
      context.drawLayer { layer in
        layer.addFilter(.blur(radius: blur))
        let path = cornerRadius > 0 ? Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous) : Path(rect)
        layer.fill(path, with: .color(.black))
      }
    }
    context.blendMode = .destinationIn
    let limited = [leading, bottom, trailing].compactMap { $0 }
    if cornerRadius > 0, bottom != nil, limited.count >= 2, let narrowest = limited.min() {
      limit(room(leading: leading, bottom: bottom, trailing: trailing), blur: 0.2 * narrowest,
            cornerRadius: max(0, cornerRadius - 0.6 * narrowest))
      return
    }
    if let leading { limit(room(leading: leading, bottom: nil, trailing: nil), blur: 0.2 * leading) }
    if let bottom { limit(room(leading: nil, bottom: bottom, trailing: nil), blur: 0.2 * bottom) }
    if let trailing { limit(room(leading: nil, bottom: nil, trailing: trailing), blur: 0.2 * trailing) }
  }
}

/// Native Core Animation host for `CardLevitationShadow`: renders each card's pre-rendered 9-slice shadow on its own
/// GPU `CALayer` (`contentsCenter`) under a single `CAShapeLayer` even-odd cutout mask, eliminating the full-window
/// SwiftUI `.compositingGroup()` `.destinationOut` offscreen pass on every animation frame AND animating Peek cut-back
/// on Core Animation's render server (`0` SwiftUI root layout passes during Peek open/close).
public final class CardLevitationShadowCanvasView: NSView {
  public var onBoundsChange: (() -> Void)?
  private let host = CALayer()
  private let cutoutMask = CAShapeLayer()
  private var shadowLayers: [CALayer] = []
  private var renderedCards: [CardLevitationShadow.Card] = []
  private var renderedCutouts: [CardLevitationShadow.Card] = []
  private var style: RoundedCornerStyle = .continuous
  private var isDark = false
  private var displayScale: CGFloat = 2
  private var peekInset: CGFloat = 0
  private var sideShrinksWithPeek = false
  private var maskedCutoutCards: [CardLevitationShadow.Card]?
  private var maskedBounds: CGRect = .zero
  private var maskedStyle: RoundedCornerStyle?

  public override var isFlipped: Bool { true }
  public override func hitTest(_ point: NSPoint) -> NSView? { nil }
  public override func isAccessibilityElement() -> Bool { false }
  public override func accessibilityChildren() -> [Any]? { [] }

  public override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    clipsToBounds = false
    host.masksToBounds = false
    cutoutMask.fillRule = .evenOdd
    cutoutMask.fillColor = NSColor.black.cgColor
    layer?.masksToBounds = false
    layer?.addSublayer(host)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  public override func layout() {
    super.layout()
    guard host.frame != bounds else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    host.frame = bounds
    cutoutMask.frame = bounds
    CATransaction.commit()
    if let onBoundsChange {
      onBoundsChange()
      if maskedCutoutCards != nil, maskedBounds != bounds {
        applyGeometry(animated: false, springFactory: nil)
      }
    } else {
      applyGeometry(animated: false, springFactory: nil)
    }
  }

  /// Updates the card set, extra cutout cards, appearance, and Peek inset. When only `peekInset` changes and
  /// `springFactory` is provided, the shadow layers and cutout mask animate smoothly in Core Animation without
  /// triggering SwiftUI layout passes.
  public func update(cards: [CardLevitationShadow.Card], cutouts: [CardLevitationShadow.Card] = [],
                     style: RoundedCornerStyle, dark: Bool, scale: CGFloat,
                     peekInset: CGFloat = 0, sideShrinksWithPeek: Bool = false,
                     springFactory: ((_ keyPath: String, _ from: Any?, _ to: Any) -> CASpringAnimation)? = nil) {
    let filtered = cards.filter { $0.cornerRadius > 0 }
    let filteredCutouts = cutouts.filter { $0.cornerRadius > 0 }
    let peekChanged = peekInset != self.peekInset
    let onlyPeekChanged = peekChanged
      && filtered == renderedCards
      && filteredCutouts == renderedCutouts
      && style == self.style
      && dark == isDark
      && scale == displayScale
      && sideShrinksWithPeek == self.sideShrinksWithPeek
    if !peekChanged
        && filtered == renderedCards
        && filteredCutouts == renderedCutouts
        && style == self.style
        && dark == isDark
        && scale == displayScale
        && sideShrinksWithPeek == self.sideShrinksWithPeek
        && (maskedCutoutCards == nil || maskedBounds == bounds) {
      return
    }
    let animatePeek = onlyPeekChanged && springFactory != nil && !bounds.isEmpty && !filtered.isEmpty
    renderedCards = filtered
    renderedCutouts = filteredCutouts
    self.style = style
    isDark = dark
    displayScale = scale
    self.peekInset = peekInset
    self.sideShrinksWithPeek = sideShrinksWithPeek
    applyGeometry(animated: animatePeek, springFactory: springFactory)
  }

  private func effectiveCards() -> [CardLevitationShadow.Card] {
    guard peekInset > 0 else { return renderedCards }
    return renderedCards.enumerated().map { index, card in
      guard index == 0 || sideShrinksWithPeek else { return card }
      var shrunk = card
      shrunk.rect = card.rect.insetWithin(dx: peekInset, dy: peekInset)
      return shrunk
    }
  }

  private func effectiveCutouts() -> [CardLevitationShadow.Card] {
    guard peekInset > 0, sideShrinksWithPeek else { return renderedCutouts }
    return renderedCutouts.map { card in
      var shrunk = card
      shrunk.rect = card.rect.insetWithin(dx: peekInset, dy: peekInset)
      return shrunk
    }
  }

  private func cutoutPath(for cards: [CardLevitationShadow.Card]) -> CGPath {
    let reach = CardLevitationShadow.reach
    let path = CGMutablePath()
    path.addRect(bounds.insetBy(dx: -reach, dy: -reach))
    for card in cards where card.rect.width > 0 && card.rect.height > 0 {
      let rounded = RoundedRectangle(cornerRadius: card.coverRadius, style: style).path(in: card.rect).cgPath
      path.addPath(rounded)
    }
    return path
  }

  private func applyGeometry(animated: Bool, springFactory: ((_ keyPath: String, _ from: Any?, _ to: Any) -> CASpringAnimation)?) {
    let cards = effectiveCards()
    let reach = CardLevitationShadow.reach
    let scale = max(1, displayScale)

    // Capture current presentation state before mutating model values when animating Peek.
    let oldFrames: [CGRect] = animated ? shadowLayers.map { ($0.presentation() ?? $0).frame } : []
    let oldHidden: [Bool] = animated ? shadowLayers.map(\.isHidden) : []
    let oldPath: CGPath? = animated ? (cutoutMask.presentation()?.path ?? cutoutMask.path) : nil

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    if layer?.contentsScale != scale { layer?.contentsScale = scale }
    if host.contentsScale != scale { host.contentsScale = scale }
    if cutoutMask.contentsScale != scale { cutoutMask.contentsScale = scale }
    if host.frame != bounds { host.frame = bounds }
    if cutoutMask.frame != bounds { cutoutMask.frame = bounds }

    while shadowLayers.count > cards.count {
      shadowLayers.removeLast().removeFromSuperlayer()
    }
    while shadowLayers.count < cards.count {
      let layer = CALayer()
      layer.magnificationFilter = .linear
      layer.minificationFilter = .linear
      host.addSublayer(layer)
      shadowLayers.append(layer)
    }

    let extraCutouts = effectiveCutouts()
    // Single-card hosts bake their own cover cutout into the 9-slice image so single-pane frames (`1.01`, `1.04`,
    // `1.08`, `1.09-close`, `1.10-close`, single-pane resize/Peek) drop the full-window `CAShapeLayer` mask entirely.
    // Guard that the cover's corner curve stays strictly inside the unstretched corner cap (`extent`), and keep
    // multi-card hosts on the uncut slice + shared even-odd mask so corners aren't double-antialiased.
    let usePreCutoutSlice: Bool = {
      guard cards.count == 1 else { return false }
      let card = cards[0]
      let extent = CardLevitationShadow.cornerExtent(cornerRadius: card.cornerRadius)
      let curveLead: CGFloat = style == .continuous ? 1.55 : 1.0
      return card.coverRadius >= 0 && card.coverRadius * curveLead + 1 <= extent
    }()
    let maskCards: [CardLevitationShadow.Card] = usePreCutoutSlice ? extraCutouts : (cards + extraCutouts)
    let needsMask = !maskCards.isEmpty && !cards.isEmpty

    for (index, card) in cards.enumerated() {
      let layer = shadowLayers[index]
      let extent = CardLevitationShadow.cornerExtent(cornerRadius: card.cornerRadius)
      let sliceCoverRadius: CGFloat? = usePreCutoutSlice ? card.coverRadius : nil
      guard card.rect.width >= 2 * extent, card.rect.height >= 2 * extent,
            let image = CardLevitationShadow.slice(cornerRadius: card.cornerRadius, coverRadius: sliceCoverRadius,
                                                   style: style, dark: isDark, scale: scale) else {
        layer.isHidden = true
        layer.removeAnimation(forKey: "dew.peek.bounds")
        layer.removeAnimation(forKey: "dew.peek.position")
        continue
      }
      if layer.isHidden { layer.isHidden = false }
      let side = 2 * extent + 2
      let total = side + 2 * reach
      let cap = reach + extent
      let centerOrigin = cap / total
      let centerSpan = (total - 2 * cap) / total
      let centerRect = CGRect(x: centerOrigin, y: centerOrigin, width: centerSpan, height: centerSpan)
      if (layer.contents as AnyObject?) !== image { layer.contents = image }
      if layer.contentsScale != scale { layer.contentsScale = scale }
      if layer.contentsCenter != centerRect { layer.contentsCenter = centerRect }
      let targetFrame = CGRect(x: card.rect.minX - reach, y: card.rect.minY - reach,
                               width: card.rect.width + 2 * reach, height: card.rect.height + 2 * reach)
      layer.frame = targetFrame
      layer.removeAnimation(forKey: "dew.peek.bounds")
      layer.removeAnimation(forKey: "dew.peek.position")
      if animated, let springFactory, index < oldFrames.count, !oldHidden[index] {
        let old = oldFrames[index]
        if old.size != targetFrame.size {
          let fromBounds = CGRect(origin: .zero, size: old.size)
          layer.add(springFactory("bounds", NSValue(rect: fromBounds), NSValue(rect: layer.bounds)), forKey: "dew.peek.bounds")
        }
        let oldPos = CGPoint(x: old.midX, y: old.midY)
        let newPos = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        if oldPos != newPos {
          layer.add(springFactory("position", NSValue(point: oldPos), NSValue(point: newPos)), forKey: "dew.peek.position")
        }
      }
    }

    if needsMask {
      if host.mask !== cutoutMask { host.mask = cutoutMask }
      if maskedCutoutCards != maskCards || maskedBounds != bounds || maskedStyle != style {
        let newPath = cutoutPath(for: maskCards)
        cutoutMask.removeAnimation(forKey: "dew.peek.path")
        cutoutMask.path = newPath
        maskedCutoutCards = maskCards
        maskedBounds = bounds
        maskedStyle = style
        if animated, let springFactory, let oldPath {
          cutoutMask.add(springFactory("path", oldPath, newPath), forKey: "dew.peek.path")
        }
      }
    } else {
      if host.mask != nil { host.mask = nil }
      cutoutMask.removeAnimation(forKey: "dew.peek.path")
      cutoutMask.path = nil
      maskedCutoutCards = nil
      maskedStyle = nil
    }
    host.isHidden = cards.isEmpty
    CATransaction.commit()
  }
}

public extension View {
  /// Old `whenHovered`: hover tracking that also reports exit when the view disappears.
  func cmdHover(_ action: @escaping (Bool) -> Void) -> some View {
    onHover(perform: action).onDisappear { action(false) }
  }
}

// MARK: - Popover fill

/// A popover's fill, oversized by `bleed` so it also paints the arrow (workspace settings, the translator, Preferences'
/// help bubbles…). From macOS 26 the popover is Liquid Glass itself, and the fill is the frame's
/// (`Palette.frameGlassFillOpacity`, the incognito frame's in a private window) so it's as frosted as the frame
/// (2026-10-29); before, a solid colour.
private struct PopoverFill: ViewModifier {
  let color: Color
  let bleed: CGFloat
  /// Solid: a list over a card's words, whose rows must read over them (the twin's lists: `TwinDewMenuList`).
  var opaque = false
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    if opaque {
      content.background(Color(nsColor: NSColor(color).withAlphaComponent(1)).padding(-bleed))
    } else if #available(macOS 26, *) {
      let dark = colorScheme == .dark
      content.background(color.opacity(palette?.frameGlassFillOpacity(dark: dark) ?? Palette.glassFillOpacity(dark: dark))
        .padding(-bleed))
    } else {
      content.background(color.padding(-bleed))
    }
  }
}

public extension View {
  /// With our glass, also tells Dew's own popover (`dewPopover`) that its content has its fill, so it adds none.
  @ViewBuilder
  func popoverFill(_ color: Color, bleed: CGFloat = 60, opaque: Bool = false) -> some View {
    modifier(PopoverFill(color: color, bleed: bleed, opaque: opaque)).dewPopoverFilled()
  }
}
