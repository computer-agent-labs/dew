import DewCore
import SwiftUI

/// The applets' emboss, on the applet tiles and the selected pages' pills. On the tiles since 2026-09-30, after trying
/// an embossed rim. A 0.75 pt light just inside the edge from the bottom-right corner, up the right side and along the
/// top to the top-left corner (fading in and out at its ends), 1.2 pt around the top-right corner; and a very soft
/// shadow outside the shape only, shifted down and a little right (none on the top edge; clipped to the outside so it
/// doesn't show through a translucent fill). The shadow reaches `EmbossedEdges.shadowReach` beyond the shape's right
/// and bottom edges. Off, the content is left alone (same identity, so turning it on or off doesn't restart the
/// content's animations).
///
/// In a light sidebar (the light theme, and Magic's light frames) the light is white at 55 % (it was 90 %, a near-white
/// line on a tinted pill): over the translucent pill a partly white line is the pill's own colour lifted toward white,
/// so it takes the tab's hue in every theme, over the solid frame and the glass alike, and costs nothing more to draw.
/// A light mixed from the tab's tint instead vanished on the light theme's pale pills, which carry as much tint as it
/// does.
struct EmbossedEdges: ViewModifier {
  var isOn = true
  var cornerRadius: CGFloat = Metrics.tabRowCornerRadius
  @Environment(\.colorScheme) private var colorScheme

  /// How far the shadow shows beyond the shape (offset plus blur: under half a level is left 4 pt out): a container that
  /// clips leaves this much room.
  static let shadowReach: CGFloat = 5

  /// The light's stops along the shape's top-left → bottom-right diagonal, placed from its size so every shape gets the
  /// light chosen for an applet tile (about 72 × 42 pt, where these are the tile's stops 0.09 / 0.75 / 0.9):
  /// fading in over the top edge's first 8.7 pt, brightest from the top-right corner, 85 % of it 61 % of the way down the
  /// right side, a quarter at the bottom-right corner. Fixed stops stretched with the shape: on a 247 × 36 pt page pill
  /// its right side got a third of a tile's light, and the top faded in over 23 pt.
  static func lightStops(for size: CGSize, peak: Double) -> [Gradient.Stop] {
    let w = size.width, h = size.height, d = w * w + h * h
    // Where a point on the top edge (x from the left) / the right side (y from the top) falls along the diagonal.
    func onTop(_ x: CGFloat) -> CGFloat { x * w / d }
    func onRight(_ y: CGFloat) -> CGFloat { (w * w + y * h) / d }
    let places: [CGFloat] = w > 9 && h > 2 ? [onTop(8.7), onRight(0.9), onRight(0.61 * h)] : [0.09, 0.75, 0.9]
    return [
      .init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(peak * 0.85), location: places[0]),
      .init(color: .white.opacity(peak), location: places[1]), .init(color: .white.opacity(peak * 0.85), location: places[2]),
      .init(color: .white.opacity(peak * 0.25), location: 1),
    ]
  }

  func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let peak = dark ? 0.2 : 0.55
    content
      .background {
        if isOn {
          // Light: 15 % stronger than the tiles' first 10 % (reviewing the selected pages).
          shape.fill(Color.black.opacity(dark ? 0.45 : 0.115))
            .blur(radius: 1.5)
            .offset(x: 0.75, y: 1.25)
            .maskedOutside(reach: 8) { shape.fill(Color.black) }
            .allowsHitTesting(false)
        }
      }
      .overlay {
        if isOn {
          GeometryReader { g in
            ZStack {
              // The light: along the top and down the right side, fading out inside the two corners it ends in. Drawn as
              // its own line with linear / radial shading (an angular-gradient mask rendered differently on screen than
              // off screen).
              EmbossLightPath(radius: cornerRadius, inset: 0.375)
                .stroke(LinearGradient(stops: Self.lightStops(for: g.size, peak: peak), startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: 0.75, lineCap: .round))
              // A touch thicker around the top-right corner.
              EmbossLightPath(radius: cornerRadius, inset: 0.6, cornerOnly: true)
                .stroke(RadialGradient(colors: [.white.opacity(peak), .white.opacity(0)], center: .topTrailing, startRadius: 4, endRadius: 12),
                        style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            }
          }
          .allowsHitTesting(false)
        }
      }
  }
}

extension View {
  /// `EmbossedEdges` around a rounded rectangle filling the view (10 pt corners, the page rows'), while `isOn`.
  func embossed(_ isOn: Bool = true, cornerRadius: CGFloat = Metrics.tabRowCornerRadius) -> some View {
    modifier(EmbossedEdges(isOn: isOn, cornerRadius: cornerRadius))
  }
}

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

/// The inner light line (start at the bottom-right corner, stop at the top-left one): from the middle of the
/// bottom-right corner's curve, up the right side, around the top-right corner, along the top, to the middle of the
/// top-left corner's curve; `cornerOnly`: just the top-right corner's curve (the slight thickening).
private struct EmbossLightPath: Shape {
  var radius: CGFloat
  var inset: CGFloat
  var cornerOnly = false

  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: inset, dy: inset)
    let cr = max(0, min(radius - inset, r.width / 2, r.height / 2))
    var p = Path()
    let topRight = CGPoint(x: r.maxX - cr, y: r.minY + cr)
    if cornerOnly {
      p.addArc(center: topRight, radius: cr, startAngle: .degrees(10), endAngle: .degrees(-100), clockwise: true)
      return p
    }
    p.addArc(center: CGPoint(x: r.maxX - cr, y: r.maxY - cr), radius: cr, startAngle: .degrees(45), endAngle: .degrees(0), clockwise: true)
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY + cr))
    p.addArc(center: topRight, radius: cr, startAngle: .degrees(0), endAngle: .degrees(-90), clockwise: true)
    p.addLine(to: CGPoint(x: r.minX + cr, y: r.minY))
    p.addArc(center: CGPoint(x: r.minX + cr, y: r.minY + cr), radius: cr, startAngle: .degrees(-90), endAngle: .degrees(-135), clockwise: true)
    return p
  }
}

/// The update card's background (2026-10-14), also under a mini-window's buttons: the frame's glass on a glass frame
/// (the new glass design), else the applet tiles' light chip; with the applets' and selected pages' emboss
/// (`EmbossedEdges`: the soft shadow down and right, the thin light along the top and right side).
struct EmbossedCardBackground: View {
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    Group {
      if palette.glassFrame {
        FrameGlass(fill: palette.background, shape: shape, fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : nil)
      } else {
        shape.fill(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.42))
      }
    }
    .embossed()
  }
}
