import DewCore
import SwiftUI

/// A button pressed in, on a workspace tile another window shows. Lit from the top left, as the emboss's shadow falls:
/// a soft shadow inside the edge from low on the bottom-left corner's curve, up the left side, along the top and round
/// the top-right corner to the middle of the right side, deepest under the top; from there a soft light round the
/// bottom-right corner and along the bottom, fading out on the bottom-left corner where the shadow starts. The inside
/// is left as it is. No dashes round it.
struct PressedInGlass: View {
  var cornerRadius: CGFloat = Metrics.tabRowCornerRadius
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    GeometryReader { g in
      let axis = PressedInLight(size: g.size, cornerRadius: cornerRadius)
      ZStack {
        // Thicker under the top edge than along the sides; the light thicker along the bottom.
        shape.stroke(axis.gradient(axis.shadowStops(peak: dark ? 0.5 : 0.14)), lineWidth: 5)
          .blur(radius: 2)
          .offset(y: 0.75)
        shape.stroke(axis.gradient(axis.lightStops(peak: dark ? 0.16 : 0.9)), lineWidth: 4)
          .blur(radius: 1.5)
          .offset(y: -0.5)
      }
      .mask(shape)
    }
  }
}

/// Where `PressedInGlass`'s shadow ends and its light starts, and the shading across the tile. The two meet on a line from
/// the bottom-left corner's curve, 63° round from the left side, to the middle of the right side (the reference).
/// One linear gradient at right angles to that line, from the tile's farthest point on the shadow's side (the top-left
/// corner) to its farthest on the light's (the bottom-right one), shades the rim: the shadow's colour fading to nothing
/// on the line, the light's growing from it, so each fades out just where the other starts. A linear gradient rather than
/// an angular mask, which rendered differently on screen than off it (`EmbossedEdges`).
struct PressedInLight {
  let start: UnitPoint
  let end: UnitPoint
  /// Where the line falls between `start` and `end`.
  let line: CGFloat

  init(size: CGSize, cornerRadius: CGFloat) {
    let w = max(size.width, 1), h = max(size.height, 1)
    let r = min(cornerRadius, w / 2, h / 2)
    let turn = Angle.degrees(63).radians
    let a = CGPoint(x: r - r * cos(turn), y: h - r + r * sin(turn))
    let b = CGPoint(x: w, y: h / 2)
    let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    // At right angles to the line, toward the light's side (down and right).
    let length = max(hypot(b.x - a.x, b.y - a.y), 0.001)
    let n = CGVector(dx: (a.y - b.y) / length, dy: (b.x - a.x) / length)
    let reach = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)]
      .map { ($0.x - mid.x) * n.dx + ($0.y - mid.y) * n.dy }
    let near = reach.min() ?? -1, far = reach.max() ?? 1
    start = UnitPoint(x: (mid.x + near * n.dx) / w, y: (mid.y + near * n.dy) / h)
    end = UnitPoint(x: (mid.x + far * n.dx) / w, y: (mid.y + far * n.dy) / h)
    line = -near / max(far - near, 0.001)
  }

  func gradient(_ stops: [Gradient.Stop]) -> LinearGradient {
    LinearGradient(stops: stops, startPoint: start, endPoint: end)
  }

  /// Black: full over the top-left, still 80 % three quarters of the way to the line (the top-right corner's curve), none
  /// on it.
  func shadowStops(peak: Double) -> [Gradient.Stop] {
    [.init(color: .black.opacity(peak), location: 0), .init(color: .black.opacity(peak * 0.8), location: line * 0.75),
     .init(color: .black.opacity(0), location: line), .init(color: .black.opacity(0), location: 1)]
  }

  /// White: none on the line, three quarters of it a quarter of the way to the bottom-right corner, full there.
  func lightStops(peak: Double) -> [Gradient.Stop] {
    [.init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(0), location: line),
     .init(color: .white.opacity(peak * 0.75), location: line + (1 - line) * 0.25), .init(color: .white.opacity(peak), location: 1)]
  }
}

/// The update card's background (2026-10-14), also under a mini-window's buttons: the frame's glass on a glass frame
/// (the new glass design), else the applet tiles' light chip; with the applets' and selected pages' emboss
/// (`EmbossedEdges`: the soft shadow down and right, the thin light along the top and right side).
struct EmbossedCardBackground: View {
  /// The page rows' 10 pt; half its height for a capsule (Dew Agent's suggestions).
  var cornerRadius: CGFloat = Metrics.tabRowCornerRadius
  /// Off for buttons (Dew Agent's prompt suggestions and option chips, a mini-window's header buttons): they keep the frame's
  /// fill, as before; only cards step up.
  var stepsUp = true
  /// How much of the theme's tint fills the card's glass: a card reads one level up from the frame under it while
  /// staying glass. In light, the frame lets more of the backdrop through (0.65), so a card on it lets less through
  /// (0.8) and sits a step lighter, still see-through; dark reads by its shadow and keeps the frame's, and incognito
  /// its ink glass.
  static func fillOpacity(dark: Bool, incognito: Bool, stepsUp: Bool = true) -> Double? {
    if incognito { return InkGlass.glassFillOpacity }
    if dark || !stepsUp || MaxGlass.fill != nil { return nil }
    return min(1, Palette.glassFillOpacity(dark: false) + 0.15)
  }
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    Group {
      if palette.glassFrame {
        FrameGlass(fill: palette.background, shape: shape,
                   fillOpacity: Self.fillOpacity(dark: colorScheme == .dark, incognito: palette.incognito, stepsUp: stepsUp))
          .environment(\.maxGlassOverDesktop, true)   // on the frame: clear over wallpaper glass (MaxGlassWallpaper)
      } else {
        shape.fill(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.42))
      }
    }
    .embossed(cornerRadius: cornerRadius)
  }
}

/// A key's edges, from the landing page's keys (site.css `.btn.light` / `.btn`; 2026-11-25: its bottom
/// rim, half the page's 3 pt depth, in light and dark), drawn as a keycap's are: a light along the top only
/// (white in light, white 22 % in dark), and below the face the key's side (slate in light, black in dark) over a soft
/// fall straight down, with a line pressed in along the face's bottom. Nothing runs down the sides, so the top and the
/// bottom never join round an end (2026-11-25). The side and the fall are drawn outside the face only, so glass
/// never shows them through.
struct KeyEdge: ViewModifier {
  var cornerRadius: CGFloat
  /// How far the side shows below the face (the landing page's is 3).
  var depth: CGFloat = 1.5
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    // The top edge band, fading out before the corners turn down into the sides.
    let topBand = LinearGradient(stops: [.init(color: .white, location: 0), .init(color: .white, location: 0.25),
                                         .init(color: .clear, location: 0.6)], startPoint: .top, endPoint: .bottom)
      .frame(height: cornerRadius)
    content
      .overlay {
        ZStack {
          shape.fill(dark ? Color.white.opacity(0.07) : Color.black.opacity(0.06))
            .maskedOutside(reach: 4) { shape.offset(y: -2) }
          shape.strokeBorder(dark ? Color.white.opacity(0.22) : Color.white, lineWidth: 1)
            .mask(alignment: .top) { topBand }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
      }
      .background {
        ZStack {
          shape.fill(Color.black).shadow(color: .black.opacity(dark ? 0.4 : 0.12), radius: 1.5, y: depth + 1)
          shape.fill(dark ? Color.black.opacity(0.55) : Color(red: 30 / 255, green: 40 / 255, blue: 70 / 255).opacity(0.24))
            .offset(y: depth)
        }
        .maskedOutside(reach: depth + 6) { shape }
        .allowsHitTesting(false)
      }
  }
}

extension View {
  /// `KeyEdge`: a keycap's edges round a raised face.
  func keyEdge(cornerRadius: CGFloat, depth: CGFloat = 1.5) -> some View {
    modifier(KeyEdge(cornerRadius: cornerRadius, depth: depth))
  }
}
