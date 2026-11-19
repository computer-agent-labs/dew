import AppKit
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
      .compositingGroup()
      .shadow(color: Color(white: 0.1).opacity(!highlighted && showOverlay ? 0.03 : 0), radius: 3, y: 1)
      .shadow(color: accent.opacity(highlighted && showOverlay ? 0.12 : 0), radius: 4, y: 0)
      .shadow(color: accent.opacity(highlighted && showOverlay ? 0.12 : 0), radius: 4, y: 0)
      .shadow(color: accent.opacity(highlighted && showOverlay ? 0.12 : 0), radius: 4, y: 0)
      .shadow(color: Color(white: 0.1).opacity(showOverlay && showShadow ? 0.045 : 0), radius: 5, x: 0, y: 0)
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

/// The page cards' levitation shadow: a soft lift below each card and a faint contact edge all around it, black,
/// stronger on a dark frame, where black shows less. The lift fades out inside the cards' 8 pt margin: in a light
/// window under 2 % is left at the window's bottom edge and under 1 % at its right one; in a dark one about 4 % /
/// 1.6 %, a level or two on a dark frame. One layer for all the window's cards, drawn under them and cut out by all of
/// them, so a card's shadow never falls on its neighbour, its outline's 1 pt ring or a translucent page.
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

  static let lift = Layer(lightOpacity: 0.07, darkOpacity: 0.22, blur: 6, y: 3)
  static let contact = Layer(lightOpacity: 0.04, darkOpacity: 0.14, blur: 1.5, y: 0.5)
  private static let layers = [lift, contact]
  /// How far past a card its shadow reaches: an offset plus three blur radii, where a Gaussian is all but gone.
  public static let reach = (layers.map { $0.y + 3 * $0.blur }.max() ?? 0).rounded(.up)
  /// How far into a card from its corner the shadow's edges change along the edge (the corner's curve, blurred and
  /// offset): the slice's caps, and half the smallest card drawn.
  public static func cornerExtent(cornerRadius: CGFloat) -> CGFloat { cornerRadius + reach }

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

  private struct SliceKey: Hashable {
    var cornerRadius: CGFloat
    var continuous: Bool
    var dark: Bool
    var scale: CGFloat
  }

  @MainActor private static var slices: [SliceKey: CGImage] = [:]

  /// The blurred shapes of a card just big enough for both corners, with `reach` around it.
  @MainActor public static func slice(cornerRadius: CGFloat, style: RoundedCornerStyle, dark: Bool, scale: CGFloat) -> CGImage? {
    let key = SliceKey(cornerRadius: cornerRadius, continuous: style == .continuous, dark: dark, scale: scale)
    if let image = slices[key] { return image }
    let side = 2 * cornerExtent(cornerRadius: cornerRadius) + 2
    let renderer = ImageRenderer(content: Cast(cornerRadius: cornerRadius, style: style, dark: dark)
      .frame(width: side, height: side)
      .padding(reach))
    renderer.scale = scale
    renderer.isOpaque = false
    let image = renderer.cgImage
    slices[key] = image
    return image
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
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    if #available(macOS 26, *) {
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
  func popoverFill(_ color: Color, bleed: CGFloat = 60) -> some View {
    modifier(PopoverFill(color: color, bleed: bleed)).dewPopoverFilled()
  }
}
